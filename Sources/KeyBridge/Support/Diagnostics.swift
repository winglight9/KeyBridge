import Foundation
import AppKit
import Darwin
import KeyBridgeCore

enum Diagnostics {
    private static let writeQueue = DispatchQueue(label: "org.keybridge.diagnostics", qos: .utility)
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("KeyBridge", isDirectory: true)
    }
    static var statusFile: URL { directory.appendingPathComponent("status.json") }
    private static func snapshot(store: BridgeStore) -> [String: Any] {
        [
            "version":"1.7.3", "updatedAt":ISO8601DateFormatter().string(from:Date()),
            "microphone":store.microphoneDiagnostics,
            "networkName":store.local.name, "mode":store.mode.rawValue,
            "state":String(describing:store.phase), "authenticated":store.ready,
            "forwarding":store.forwarding, "inputMonitoring":store.inputPermission,
            "accessibility":store.receivePermission,
            "preventAutomaticLock":store.preventAutomaticLock,
            "automaticLockPreventionActive":store.automaticLockPreventionActive,
            "automaticLockPreventionError":store.automaticLockPreventionError,
            "launchAtLogin":LaunchAtLogin.status.rawValue,
            "nativeGesturesEnabled":store.gestureForwardingEnabled,
            "peerNativeGestureVersion":store.peer?.nativeGestureVersion ?? 0, "peerNativeKeyboardVersion":store.peer?.nativeKeyboardVersion ?? 0,
            "hasKeyboard":store.local.keyboard, "hasSupportedTrackpad":store.local.trackpad,
            "source":store.options.first(where: { $0.id == store.sourceID })?.name ?? "",
            "target":store.options.first(where: { $0.id == store.targetID })?.name ?? "",
            "peer":store.peer?.name ?? "", "roundTripMS":store.latency.flatMap { $0.isFinite ? $0 : nil } ?? -1,
            "detail":store.detail, "error":store.error,
            "identityLoading":store.identityLoading,"identityNeedsAuthorization":store.identityNeedsAuthorization,
            "discoveredDevices":store.discoveries.map(\.name),
            "routeToken":store.routeToken ?? "", "receivedInputCounters":store.receivedInputStatistics, "inputCounters":store.inputStatistics, "wired":store.wiredDiagnostics
        ]
    }
    private static func writeAtomicPrivate(_ data: Data, to destination: URL) -> Bool {
        let tempPath = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp").path
        let fd = Darwin.open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return false }
        let wrote = data.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return true }
            var offset = 0
            while offset < rawBuffer.count {
                let count = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if count == 0 { return false }
                offset += count
            }
            return true
        }
        let closed = Darwin.close(fd) == 0
        guard wrote, closed, Darwin.rename(tempPath, destination.path) == 0 else {
            Darwin.unlink(tempPath)
            return false
        }
        return true
    }
    private static func persist(_ dictionary: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(dictionary) else { return }
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let data = try JSONSerialization.data(withJSONObject:dictionary,options:[.sortedKeys,.prettyPrinted])
            _ = writeAtomicPrivate(data, to: statusFile)
        } catch { /* Diagnostic writes must never interrupt input recovery. */ }
    }
    static func write(store: BridgeStore) {
        let dictionary = snapshot(store: store)
        writeQueue.async {
            persist(dictionary)
        }
    }
    static func jsonString(store: BridgeStore) -> String? {
        let dictionary = snapshot(store: store)
        writeQueue.async {
            persist(dictionary)
        }
        guard JSONSerialization.isValidJSONObject(dictionary),
              let data = try? JSONSerialization.data(withJSONObject: dictionary, options: [.sortedKeys, .prettyPrinted]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func printHardware() {
        let devices = HIDCatalog.scan()
        let snapshot: [String:Any] = ["networkName":IdentityVault.networkName,
            "supportedInputs":devices.map { ["product":$0.product,"kind":$0.kind == .keyboard ? "keyboard" : "trackpad"] },
            "thunderboltInterfaces":Array(WiredTransport.thunderboltBridges()),
            "wiredDiagnosis":WiredSystemSnapshot.read().diagnosis.stage.rawValue,
            "note":"Read-only hardware inventory; no HID devices opened and no input injected."]
        if let data = try? JSONSerialization.data(withJSONObject:snapshot,options:[.prettyPrinted,.sortedKeys]), let string = String(data:data,encoding:.utf8) { print(string) }
    }
}
