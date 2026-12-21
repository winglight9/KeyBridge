import Foundation
import CryptoKit
import SystemConfiguration
import KeyBridgeCore
import Darwin

final class IdentityVault {
    let signingKey: Curve25519.Signing.PrivateKey
    let id: String
    init() throws {
        let directory = Diagnostics.directory
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:directory.path)
        let file = directory.appendingPathComponent("device-identity.key")
        let existingFD = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if existingFD >= 0 {
            defer { Darwin.close(existingFD) }
            signingKey = try Self.readKey(from: existingFD)
        } else if errno != ENOENT {
            throw BridgeError.invalid("Cannot open device identity")
        } else {
            let key = Curve25519.Signing.PrivateKey()
            let raw = Array(key.rawRepresentation)
            let tempFile = directory.appendingPathComponent("device-identity.key.tmp.\(UUID().uuidString)")
            let descriptor = Darwin.open(tempFile.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
            guard descriptor >= 0 else { throw BridgeError.invalid("Cannot create device identity") }
            var closed = false
            var tempUnlinked = false
            defer {
                if !closed { Darwin.close(descriptor) }
                if !tempUnlinked { Darwin.unlink(tempFile.path) }
            }
            guard Darwin.fchmod(descriptor, mode_t(0o600)) == 0 else { throw BridgeError.invalid("Cannot secure device identity") }
            var totalWritten = 0
            while totalWritten < raw.count {
                let count = raw.withUnsafeBytes { buffer in
                    Darwin.write(descriptor, buffer.baseAddress!.advanced(by: totalWritten), raw.count - totalWritten)
                }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw BridgeError.invalid("Cannot write device identity")
                }
                if count == 0 { throw BridgeError.invalid("Cannot write device identity") }
                totalWritten += count
            }
            let flushed = Darwin.fsync(descriptor) == 0
            let closeRC = Darwin.close(descriptor)
            closed = true
            guard flushed, closeRC == 0 else {
                throw BridgeError.invalid("Cannot flush device identity")
            }
            if Darwin.link(tempFile.path, file.path) == 0 {
                if Darwin.unlink(tempFile.path) == 0 { tempUnlinked = true }
                let dirFD = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY)
                guard dirFD >= 0 else { throw BridgeError.invalid("Cannot open device identity directory") }
                let dirFlushed = Darwin.fsync(dirFD) == 0
                let dirClosed = Darwin.close(dirFD) == 0
                guard dirFlushed, dirClosed else {
                    throw BridgeError.invalid("Cannot flush device identity directory")
                }
                signingKey = key
            } else if errno == EEXIST {
                if Darwin.unlink(tempFile.path) == 0 { tempUnlinked = true }
                let raceFD = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                guard raceFD >= 0 else { throw BridgeError.invalid("Cannot open device identity") }
                defer { Darwin.close(raceFD) }
                signingKey = try Self.readKey(from: raceFD)
            } else {
                throw BridgeError.invalid("Cannot save device identity")
            }
        }
        id = SHA256.hash(data: signingKey.publicKey.rawRepresentation).map { String(format: "%02x", $0) }.joined()
    }
    private static func readKey(from descriptor: Int32) throws -> Curve25519.Signing.PrivateKey {
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0,
              (attributes.st_mode & S_IFMT) == S_IFREG,
              attributes.st_uid == getuid(),
              attributes.st_mode & 0o077 == 0,
              attributes.st_size == 32 else {
            throw BridgeError.invalid("Device identity permissions or length invalid")
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        var totalRead = 0
        while totalRead < 32 {
            let count = bytes.withUnsafeMutableBytes { buffer in
                Darwin.read(descriptor, buffer.baseAddress!.advanced(by: totalRead), 32 - totalRead)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw BridgeError.invalid("Cannot read device identity")
            }
            if count == 0 { throw BridgeError.invalid("Cannot read device identity") }
            totalRead += count
        }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: Data(bytes))
    }
    static var networkName: String {
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty { return name + ".local" }
        return Host.current().localizedName ?? ProcessInfo.processInfo.hostName
    }
    func pinned(_ peerID: String) -> String? { UserDefaults.standard.string(forKey: "peer." + peerID) }
    func trust(_ peerID: String, fingerprint: String) { UserDefaults.standard.set(fingerprint, forKey: "peer." + peerID) }
    func forgetPeers() {
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("peer.") {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}
