import Foundation
import CoreBluetooth

final class BluetoothTransport: NSObject, BridgeTransport, CBCentralManagerDelegate, CBPeripheralManagerDelegate, CBPeripheralDelegate {
    static let serviceID = CBUUID(string: "8B1909B4-CE0C-41CD-81FC-B943CD492E5A")
    static let streamID = CBUUID(string: "634A25C5-73C8-4AD6-B9F6-F1C77E907B42")
    private static let maxDiscoveredPeers = 64
    var onDevices: (([DiscoveredDevice]) -> Void)?
    var onLink: ((DataLink) -> Void)?
    var onStatus: ((String) -> Void)?
    private var central: CBCentralManager?
    private var server: CBPeripheralManager?
    private var localStream: CBMutableCharacteristic?
    private var peers: [String: CBPeripheral] = [:]
    private var names: [String: String] = [:]
    private var peerLastSeen: [String: TimeInterval] = [:]
    private var selected: CBPeripheral?
    private var pendingConnectID: String?
    private var remoteStream: CBCharacteristic?
    private var subscriber: CBCentral?
    private var link: DataLink?
    private var queue: [Data] = []
    private var queuedBytes = 0
    private var isCentral = false
    private var running = false
    private var earlyNotifications: [Data] = []
    private var recentSubscriptions: [UUID: [TimeInterval]] = [:]

    func start() {
        stop(); running = true
        central = CBCentralManager(delegate: self, queue: nil)
        server = CBPeripheralManager(delegate: self, queue: nil)
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard running else { return }
        if central.state == .poweredOn {
            central.scanForPeripherals(withServices: [Self.serviceID], options: [CBCentralManagerScanOptionAllowDuplicatesKey:false])
            onStatus?("Discovering Bluetooth devices")
        } else {
            pendingConnectID = nil; earlyNotifications.removeAll()
            onStatus?(stateDescription(central.state)); link?.close("Bluetooth unavailable")
        }
    }
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard running else { return }
        if peripheral.state == .poweredOn {
            // CoreBluetooth `.writeEncryptionRequired` forces OS-level SMP bonding between Macs,
            // which breaks unbonded macOS-to-macOS discovery/pairing. Traffic is end-to-end encrypted
            // and authenticated in SecureSession; inbound subscriptions are rate-limited below.
            let stream = CBMutableCharacteristic(type: Self.streamID, properties: [.write, .writeWithoutResponse, .notify], value: nil, permissions: [.writeable])
            localStream = stream
            let service = CBMutableService(type: Self.serviceID, primary: true); service.characteristics = [stream]
            peripheral.add(service)
        } else { onStatus?(stateDescription(peripheral.state)); link?.close("Bluetooth unavailable") }
    }
    private func stateDescription(_ state: CBManagerState) -> String {
        switch state {
        case .unauthorized: return "Bluetooth permission required"
        case .poweredOff: return "Bluetooth is off"
        case .unsupported: return "Bluetooth is unsupported"
        case .resetting: return "Bluetooth is resetting"
        default: return "Bluetooth is starting"
        }
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard running else { return }
        if let error { onStatus?(error.localizedDescription); return }
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey:[Self.serviceID], CBAdvertisementDataLocalNameKey:IdentityVault.networkName])
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String : Any], rssi RSSI: NSNumber) {
        guard running else { return }
        let id = peripheral.identifier.uuidString
        let now = ProcessInfo.processInfo.systemUptime
        if peers[id] == nil && peers.count >= Self.maxDiscoveredPeers {
            let selectedID = selected?.identifier.uuidString
            let candidates = peers.keys.filter { $0 != selectedID }
            let unnamed = candidates.filter { UserDefaults.standard.string(forKey: "bluetooth-name." + $0) == nil }
            let pool = unnamed.isEmpty ? candidates : unnamed
            if let evict = pool.min(by: { (peerLastSeen[$0] ?? 0) < (peerLastSeen[$1] ?? 0) }) {
                peers.removeValue(forKey: evict)
                names.removeValue(forKey: evict)
                peerLastSeen.removeValue(forKey: evict)
            } else {
                return
            }
        }
        peers[id] = peripheral
        peerLastSeen[id] = now
        let rawName = UserDefaults.standard.string(forKey:"bluetooth-name." + id) ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "Nearby Mac · " + String(id.suffix(4))
        names[id] = String(rawName.prefix(128))
        onDevices?(names.map { DiscoveredDevice(id: $0.key, name: $0.value) }.sorted { $0.name < $1.name })
    }
    func connect(_ id: String) {
        guard running, central?.state == .poweredOn, let peripheral = peers[id] else { onStatus?("Bluetooth device is unavailable"); return }
        let oldLink = link; link = nil; oldLink?.close("Replaced connection")
        if let old = selected {
            if old === peripheral && old.state != .disconnected {
                remoteStream = nil; subscriber = nil
                clearQueue()
                pendingConnectID = id
                isCentral = true
                old.delegate = self
                central?.cancelPeripheralConnection(old)
                onStatus?("Connecting Bluetooth")
                return
            }
            old.delegate = nil
            central?.cancelPeripheralConnection(old)
        }
        pendingConnectID = nil
        selected = nil; remoteStream = nil; subscriber = nil
        clearQueue()
        selected = peripheral; isCentral = true; peripheral.delegate = self
        central?.connect(peripheral, options: nil); onStatus?("Connecting Bluetooth")
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard running, peripheral == selected, pendingConnectID == nil else { central.cancelPeripheralConnection(peripheral); return }
        peripheral.discoverServices([Self.serviceID])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard running, peripheral == selected else { return }
        let reconnectID = pendingConnectID
        pendingConnectID = nil
        remoteStream = nil
        if link == nil { earlyNotifications.removeAll() }
        if central.state == .poweredOn, reconnectID == peripheral.identifier.uuidString, let target = peers[peripheral.identifier.uuidString] {
            selected = target; isCentral = true; target.delegate = self
            central.connect(target, options: nil)
            onStatus?("Connecting Bluetooth")
            return
        }
        peripheral.delegate = nil; selected = nil; clearQueue()
        onStatus?(error?.localizedDescription ?? "Bluetooth connection failed")
        if isCentral { link?.close("Bluetooth connection failed") }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral == selected else { return }
        let reconnectID = pendingConnectID
        pendingConnectID = nil
        remoteStream = nil
        if link == nil { earlyNotifications.removeAll() }
        if running, central.state == .poweredOn, reconnectID == peripheral.identifier.uuidString, let target = peers[peripheral.identifier.uuidString] {
            selected = target; isCentral = true; target.delegate = self
            central.connect(target, options: nil)
            onStatus?("Connecting Bluetooth")
            return
        }
        peripheral.delegate = nil; selected = nil
        if isCentral { link?.close(error?.localizedDescription ?? "Bluetooth disconnected") }
    }
    private func failCentralSetup(_ peripheral: CBPeripheral, message: String) {
        peripheral.delegate = nil
        if selected === peripheral {
            selected = nil
            remoteStream = nil
            pendingConnectID = nil
        }
        central?.cancelPeripheralConnection(peripheral)
        clearQueue()
        let oldLink = link; link = nil
        oldLink?.close(message)
        onStatus?(message)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard running, peripheral == selected, pendingConnectID == nil else { return }
        if let error { failCentralSetup(peripheral, message: error.localizedDescription); return }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceID }) else {
            failCentralSetup(peripheral, message: "Bluetooth service unavailable")
            return
        }
        peripheral.discoverCharacteristics([Self.streamID], for: service)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard running, peripheral == selected, pendingConnectID == nil, service.uuid == Self.serviceID else { return }
        if let error { failCentralSetup(peripheral, message: error.localizedDescription); return }
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == Self.streamID }) else {
            failCentralSetup(peripheral, message: "Bluetooth stream unavailable")
            return
        }
        remoteStream = characteristic; peripheral.setNotifyValue(true, for: characteristic)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard running, peripheral == selected, pendingConnectID == nil, characteristic == remoteStream else { return }
        if let error { failCentralSetup(peripheral, message: error.localizedDescription); return }
        guard characteristic.isNotifying else {
            failCentralSetup(peripheral, message: "Bluetooth notifications unavailable")
            return
        }
        if let existing = link, !existing.closed, isCentral, selected === peripheral, remoteStream === characteristic {
            return
        }
        let oldLink = link; link = nil; oldLink?.close("Replaced connection")
        subscriber = nil; queue.removeAll(); queuedBytes = 0
        let link = DataLink(name: names[peripheral.identifier.uuidString] ?? "Bluetooth Mac")
        self.link = link; isCentral = true
        link.writer = { [weak self, weak link] data in
            guard let self, let link, self.link === link else { return }
            self.enqueue(data, mtu: peripheral.maximumWriteValueLength(for: .withoutResponse))
        }
        link.closer = { [weak self, weak link, weak peripheral] in
            guard let self, let link, self.link === link else { return }
            self.link = nil; self.clearQueue()
            if let peripheral { self.central?.cancelPeripheralConnection(peripheral) }
        }
        onLink?(link)
        let early = earlyNotifications; earlyNotifications.removeAll()
        for data in early { link.receive(data) }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard running, peripheral == selected, pendingConnectID == nil else { return }
        if let error { link?.close(error.localizedDescription); return }
        if let data = characteristic.value {
            if let link, !link.closed { link.receive(data) }
            else if earlyNotifications.reduce(0, { $0 + $1.count }) + data.count <= 65_540 { earlyNotifications.append(data) }
            else { central?.cancelPeripheralConnection(peripheral) }
        }
    }
    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) { pump() }
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        guard running, characteristic.uuid == Self.streamID else { return }
        guard link == nil || link?.closed == true, selected == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        recentSubscriptions = recentSubscriptions.compactMapValues { timestamps in
            let kept = timestamps.filter { now - $0 <= 10 }
            return kept.isEmpty ? nil : kept
        }
        let centralID = central.identifier
        var history = recentSubscriptions[centralID] ?? []
        guard history.count < 8 else { return }
        if recentSubscriptions[centralID] == nil && recentSubscriptions.count >= Self.maxDiscoveredPeers {
            if let evict = recentSubscriptions.min(by: { ($0.value.last ?? 0) < ($1.value.last ?? 0) })?.key {
                recentSubscriptions.removeValue(forKey: evict)
            }
        }
        history.append(now)
        recentSubscriptions[centralID] = history
        let oldLink = link; link = nil; oldLink?.close("Replaced connection")
        remoteStream = nil; clearQueue()
        subscriber = central; isCentral = false
        peripheral.setDesiredConnectionLatency(.low, for:central)
        let link = DataLink(name: "Bluetooth Mac"); self.link = link
        link.writer = { [weak self, weak link] data in
            guard let self, let link, self.link === link else { return }
            self.enqueue(data, mtu: central.maximumUpdateValueLength)
        }
        link.closer = { [weak self, weak link] in
            guard let self, let link, self.link === link else { return }
            self.link = nil; self.subscriber = nil; self.clearQueue()
        }
        onLink?(link)
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        if central.identifier == subscriber?.identifier {
            subscriber = nil
            if !isCentral { link?.close("Bluetooth peer disconnected") }
        }
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        var values: [Data] = []
        values.reserveCapacity(requests.count)
        for request in requests {
            guard running,
                  request.characteristic.uuid == Self.streamID,
                  request.central.identifier == subscriber?.identifier,
                  request.offset == 0,
                  let value = request.value,
                  value.count <= 65_540 else {
                peripheral.respond(to: first, withResult: .writeNotPermitted)
                return
            }
            values.append(value)
        }
        peripheral.respond(to: first, withResult: .success)
        for value in values { link?.receive(value) }
    }
    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) { pump() }
    private func enqueue(_ data: Data, mtu: Int) {
        guard mtu > 0, queuedBytes + data.count < 131_072 else { link?.close("Bluetooth send queue full"); return }
        var offset = 0
        while offset < data.count {
            let end = min(data.count, offset + mtu)
            queue.append(Data(data[offset..<end])); offset = end
        }
        queuedBytes += data.count; pump()
    }
    private func pump() {
        while let data = queue.first, link?.closed == false {
            if isCentral {
                guard let selected, let remoteStream, selected.canSendWriteWithoutResponse else { return }
                selected.writeValue(data, for: remoteStream, type: .withoutResponse)
            } else {
                guard let server, let localStream, let subscriber,
                      server.updateValue(data, for: localStream, onSubscribedCentrals: [subscriber]) else { return }
            }
            queue.removeFirst(); queuedBytes -= data.count
        }
    }
    private func clearQueue() { queue.removeAll(); queuedBytes = 0; earlyNotifications.removeAll() }
    @discardableResult func rememberName(_ name:String) -> String? {
        if let id = selected?.identifier.uuidString ?? subscriber?.identifier.uuidString {
            UserDefaults.standard.set(name,forKey:"bluetooth-name." + id)
            if peers[id] != nil {
                names[id] = name
                onDevices?(names.map { DiscoveredDevice(id:$0.key,name:$0.value) }.sorted { $0.name < $1.name })
            }
            return id
        }
        return nil
    }
    func stop() {
        running = false
        link?.close(); link = nil
        if let selected { selected.delegate = nil; central?.cancelPeripheralConnection(selected) }
        central?.stopScan(); server?.stopAdvertising(); server?.removeAllServices()
        selected = nil; pendingConnectID = nil; subscriber = nil; remoteStream = nil; localStream = nil
        peers.removeAll(); names.removeAll(); peerLastSeen.removeAll(); recentSubscriptions.removeAll(); clearQueue(); onDevices?([])
        central = nil; server = nil
    }
}
