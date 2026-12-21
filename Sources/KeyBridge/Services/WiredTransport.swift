import Foundation
import Network
import SystemConfiguration
import Darwin
import KeyBridgeCore

/// Discovery and connections are confined to the system's Thunderbolt Bridge.
final class WiredTransport: BridgeTransport {
    var onDevices: (([DiscoveredDevice]) -> Void)?
    var onLink: ((DataLink) -> Void)?
    var onStatus: ((String) -> Void)?
    private let queue = DispatchQueue(label: "org.keybridge.wired", qos: .userInteractive)
    private let snapshotQueue = DispatchQueue(label: "org.keybridge.wired.snapshot", qos: .utility)
    private var monitor: NWPathMonitor?
    private var interfaceResolver: NWConnection?
    private var resolvingInterfaceName: String?
    private var resolverRetryItem: DispatchWorkItem?
    private var resolverRetryName: String?
    private var resolvedInterface: NWInterface?
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var results: [String: NWEndpoint] = [:]
    private var interfaceName: String?
    private var active: DataLink?
    private var pending: DataLink?
    private var pendingTimeout: DispatchWorkItem?
    private var generation = UUID()
    private var runToken = UUID()
    private var snapshotToken: UUID?
    private var snapshotInFlight = false
    private var pendingRefresh = false
    private var running = false
    private var poller: Timer?
    private var snapshot = WiredSystemSnapshot(configurationAvailable: false, bridges: [])
    private var lastStatus = ""
    private var networkIssues: [String:String] = [:]
    private var networkIssue: String? { networkIssues.keys.sorted().first.flatMap { networkIssues[$0] } }
    private var discoveryBegan = 0.0
    var diagnosticSummary: [String: Any] {
        ["stage": snapshot.diagnosis.stage.rawValue,
         "status": lastStatus,
         "interface": interfaceName ?? snapshot.diagnosis.interfaceName ?? "",
         "configuredBridges": snapshot.bridges.map { bridge -> [String: Any] in
             ["name": bridge.name, "enabled": bridge.enabled,
              "linkActive": bridge.linkActive.map { $0 as Any } ?? NSNull(), "hasAddress": bridge.hasAddress]
         }]
    }
    var needsAttention: Bool {
        snapshot.diagnosis.stage != .ready || interfaceName == nil || networkIssue != nil ||
        (active?.closed != false && results.isEmpty && ProcessInfo.processInfo.systemUptime - discoveryBegan >= 8)
    }
    private func report(_ message: String) {
        guard message != lastStatus else { return }
        lastStatus = message; onStatus?(message)
    }
    private func reportDiscovery() {
        guard active?.closed != false else { return }
        if let networkIssue { report(networkIssue) }
        else if !results.isEmpty { report("Thunderbolt network is ready; select the other Mac to connect.") }
        else if ProcessInfo.processInfo.systemUptime - discoveryBegan >= 8 {
            report("Thunderbolt network is ready, but no other KeyBridge was discovered. Open KeyBridge on the other Mac and check local-network permission.")
        } else { report(snapshot.diagnosis.message) }
    }
    private func report(_ error: NWError, source: String = "connection") {
        let message: String
        switch error {
        case .dns(let code) where code == -65570:
            message = "Network discovery was denied by macOS. Check local-network permission and network policies."
        case .posix(let code) where code == .EACCES || code == .EPERM:
            message = "Network access was denied by macOS. Check permissions and network security policies."
        default: message = "Wired network error: " + error.localizedDescription
        }
        networkIssues[source] = message; report(message)
    }

    func start() {
        stop(); running = true; runToken = UUID()
        let monitor = NWPathMonitor(); self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async { self?.refresh(path) }
        }
        monitor.start(queue: queue)
        poller = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, let path = self.monitor?.currentPath else { return }; self.refresh(path)
        }
        if let poller { RunLoop.main.add(poller, forMode: .common) }
    }
    private func refresh(_ path: NWPath) {
        guard running else { return }
        if snapshotInFlight { pendingRefresh = true; return }
        snapshotInFlight = true
        let token = UUID()
        snapshotToken = token
        let currentRunToken = runToken
        snapshotQueue.async { [weak self] in
            let snapshot = WiredSystemSnapshot.read()
            DispatchQueue.main.async {
                guard let self, self.running, self.runToken == currentRunToken, self.snapshotToken == token else { return }
                self.snapshotToken = nil
                self.snapshotInFlight = false
                let latestPath = self.monitor?.currentPath ?? path
                self.update(latestPath, snapshot: snapshot)
                if self.pendingRefresh {
                    self.pendingRefresh = false
                    self.refresh(latestPath)
                }
            }
        }
    }
    private func makeTCPParameters(interface: NWInterface, allowReuse: Bool = false) -> NWParameters {
        let params = NWParameters.tcp
        params.requiredInterface = interface
        params.includePeerToPeer = false
        params.serviceClass = .interactiveVideo
        if allowReuse { params.allowLocalEndpointReuse = true }
        if let options = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            options.noDelay = true
            options.enableKeepalive = true
            options.keepaliveIdle = 5
            options.keepaliveInterval = 2
            options.keepaliveCount = 3
        }
        return params
    }
    private func update(_ path: NWPath, snapshot: WiredSystemSnapshot) {
        guard running else { return }
        self.snapshot = snapshot
        let diagnosis = snapshot.diagnosis
        guard diagnosis.stage == .ready else {
            stopInterfaceResolver()
            if interfaceName != nil {
                closeConnections("Wired link disconnected"); stopNetwork()
            }
            interfaceName = nil; report(diagnosis.message); return
        }
        let candidate = path.availableInterfaces.first(where: { $0.name == diagnosis.interfaceName })
            ?? interfaceResolver?.currentPath?.availableInterfaces.first(where: { $0.name == diagnosis.interfaceName })
            ?? (resolvedInterface?.name == diagnosis.interfaceName ? resolvedInterface : nil)
        guard let interface = candidate else {
            resolvedInterface = nil
            if let name = diagnosis.interfaceName { resolveInterface(named: name) }
            if interfaceName != nil { closeConnections("Wired link disconnected"); stopNetwork() }
            interfaceName = nil
            report("Thunderbolt has a network address, but its interface is unavailable to the app. Retry or copy diagnostics."); return
        }
        resolvedInterface = interface
        cancelResolverRetry()
        cancelInterfaceResolver()
        guard interface.name != interfaceName else { reportDiscovery(); return }
        closeConnections("Wired link disconnected"); stopNetwork(); interfaceName = interface.name
        discoveryBegan = ProcessInfo.processInfo.systemUptime
        let params = makeTCPParameters(interface: interface, allowReuse: true)
        let token = UUID(); generation = token
        do {
            let server = try NWListener(using: params, on: .any)
            server.service = NWListener.Service(name: IdentityVault.networkName, type: "_keybridge._tcp")
            server.newConnectionHandler = { [weak self] connection in
                DispatchQueue.main.async { guard let self, self.generation == token else { connection.cancel(); return }; self.accept(connection, name: "Incoming direct link", replaceActive: false) }
            }
            server.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed(let error), .waiting(let error):
                    DispatchQueue.main.async { if self?.generation == token { self?.report(error, source: "listener") } }
                case .ready:
                    DispatchQueue.main.async { if self?.generation == token { self?.networkIssues.removeValue(forKey: "listener"); self?.reportDiscovery() } }
                default: break
                }
            }
            listener = server; server.start(queue: queue)
            let browser = NWBrowser(for: .bonjour(type: "_keybridge._tcp", domain: nil), using: params)
            browser.browseResultsChangedHandler = { [weak self] found, _ in
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    var entries: [DiscoveredDevice] = []; self.results.removeAll()
                    for result in found {
                        guard case .service(let name, _, _, _) = result.endpoint,
                              name != IdentityVault.networkName else { continue }
                        let id = "wired:" + String(describing: result.endpoint)
                        self.results[id] = result.endpoint; entries.append(DiscoveredDevice(id: id, name: name))
                    }
                    self.onDevices?(entries.sorted { $0.name < $1.name }); self.reportDiscovery()
                }
            }
            browser.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed(let error), .waiting(let error):
                    DispatchQueue.main.async { if self?.generation == token { self?.report(error, source: "browser") } }
                case .ready:
                    DispatchQueue.main.async { if self?.generation == token { self?.networkIssues.removeValue(forKey: "browser"); self?.reportDiscovery() } }
                default: break
                }
            }
            self.browser = browser; browser.start(queue: queue)
            reportDiscovery()
        } catch {
            let message = "Wired network error: " + error.localizedDescription
            networkIssues["listener"] = message; report(message)
        }
    }
    // A default NWPath can omit a direct bridge when Wi-Fi or a VPN owns the default route.
    // Resolve a path scoped to the bridge's IPv6 link-local multicast zone. No data is sent.
    // All discovery and TCP traffic still explicitly require the resulting bridge interface.
    private func resolveInterface(named name: String) {
        guard resolvingInterfaceName != name, resolverRetryName != name else { return }
        cancelResolverRetry()
        cancelInterfaceResolver()
        resolvingInterfaceName = name
        let currentRunToken = runToken
        let parameters = NWParameters.udp
        parameters.includePeerToPeer = false
        let resolver = NWConnection(host: NWEndpoint.Host("ff02::fb%" + name), port: 5353, using: parameters)
        interfaceResolver = resolver
        resolver.stateUpdateHandler = { [weak self, weak resolver] state in
            DispatchQueue.main.async {
                guard let self, let resolver, self.running, self.runToken == currentRunToken,
                      self.interfaceResolver === resolver else { return }
                switch state {
                case .failed, .cancelled:
                    let failedName = self.resolvingInterfaceName ?? name
                    self.cancelInterfaceResolver()
                    self.resolverRetryName = failedName
                    let item = DispatchWorkItem { [weak self] in
                        guard let self, self.running, self.runToken == currentRunToken else { return }
                        self.resolverRetryItem = nil
                        self.resolverRetryName = nil
                        if let path = self.monitor?.currentPath { self.refresh(path) }
                    }
                    self.resolverRetryItem = item
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: item)
                default:
                    if let path = self.monitor?.currentPath { self.refresh(path) }
                }
            }
        }
        resolver.start(queue: queue)
    }
    private func cancelResolverRetry() {
        resolverRetryItem?.cancel(); resolverRetryItem = nil
        resolverRetryName = nil
    }
    private func cancelInterfaceResolver() {
        let current = interfaceResolver
        interfaceResolver = nil
        resolvingInterfaceName = nil
        current?.cancel()
    }
    private func stopInterfaceResolver() {
        cancelResolverRetry()
        cancelInterfaceResolver()
        resolvedInterface = nil
    }
    func connect(_ id: String) {
        guard let endpoint = results[id], let interface = resolvedInterface, interface.name == interfaceName else {
            report("Direct device is no longer available"); return
        }
        let params = makeTCPParameters(interface: interface)
        accept(NWConnection(to: endpoint, using: params), name: String(describing: endpoint), replaceActive: true)
    }
    private func closeConnections(_ reason: String? = nil) {
        pendingTimeout?.cancel(); pendingTimeout = nil
        let oldPending = pending; pending = nil
        oldPending?.close(reason ?? "Wired link closed")
        let oldActive = active; active = nil
        oldActive?.close(reason ?? "Wired link closed")
        networkIssues.removeValue(forKey: "connection")
    }
    private func accept(_ connection: NWConnection, name: String, replaceActive: Bool = false) {
        if replaceActive {
            closeConnections("Replaced connection")
        } else if active?.closed == false || pending?.closed == false {
            connection.cancel(); return
        }
        let link = DataLink(name: name); pending = link
        link.writer = { [weak link] data in
            guard let link else { return }
            guard link.queuedBytes + data.count < 262_144 else { link.close("Send queue full"); return }
            link.queuedBytes += data.count
            connection.send(content: data, completion: .contentProcessed { [weak link] error in
                DispatchQueue.main.async { link?.queuedBytes -= data.count; if let error { link?.close(error.localizedDescription) } }
            })
        }
        link.closer = { [weak self, weak link] in
            connection.cancel()
            guard let self, let link else { return }
            if self.active === link {
                self.active = nil
                self.networkIssues.removeValue(forKey: "connection")
            }
            if self.pending === link {
                self.pendingTimeout?.cancel(); self.pendingTimeout = nil
                self.pending = nil
                self.networkIssues.removeValue(forKey: "connection")
            }
        }
        let timeout = DispatchWorkItem { [weak self, weak link] in
            guard let self, let link, self.pending === link, !link.closed else { return }
            self.pendingTimeout = nil
            link.close("Wired connection timed out")
        }
        pendingTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: timeout)
        var opened = false
        connection.stateUpdateHandler = { [weak self, weak link] state in
            DispatchQueue.main.async {
                guard let self, let link, !link.closed, (self.pending === link || self.active === link) else { return }
                switch state {
                case .ready:
                    self.networkIssues.removeValue(forKey: "connection")
                    if !opened {
                        opened = true
                        if self.pending === link {
                            self.pendingTimeout?.cancel(); self.pendingTimeout = nil
                            self.pending = nil
                            self.active = link
                        }
                        self.onLink?(link); self.receive(connection, link: link)
                    }
                case .failed(let error):
                    if self.pending === link { self.pendingTimeout?.cancel(); self.pendingTimeout = nil }
                    self.networkIssues.removeValue(forKey: "connection")
                    link.close(error.localizedDescription)
                case .waiting(let error): self.report(error)
                case .cancelled:
                    if self.pending === link { self.pendingTimeout?.cancel(); self.pendingTimeout = nil }
                    self.networkIssues.removeValue(forKey: "connection")
                    link.close("Wired link closed")
                default: break
                }
            }
        }
        connection.start(queue: queue)
    }
    private func receive(_ connection: NWConnection, link: DataLink) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self, weak link] data, _, complete, error in
            DispatchQueue.main.async {
                guard let self, let link, !link.closed else { return }
                if let data, !data.isEmpty { link.receive(data) }
                if let error { link.close(error.localizedDescription) }
                else if complete { link.close("Wired peer disconnected") }
                else if !link.closed { self.receive(connection, link: link) }
            }
        }
    }
    func stop() {
        running = false; runToken = UUID(); snapshotToken = nil; snapshotInFlight = false; pendingRefresh = false
        poller?.invalidate(); poller = nil; generation = UUID(); monitor?.cancel(); monitor = nil
        stopInterfaceResolver()
        closeConnections(); stopNetwork(); interfaceName = nil; lastStatus = ""
    }
    private func stopNetwork() {
        generation = UUID(); listener?.cancel(); browser?.cancel(); listener = nil; browser = nil
        results.removeAll(); networkIssues.removeAll(); onDevices?([])
    }
    static func thunderboltBridges() -> Set<String> {
        Set(WiredSystemSnapshot.read().bridges.map(\.name))
    }
}
