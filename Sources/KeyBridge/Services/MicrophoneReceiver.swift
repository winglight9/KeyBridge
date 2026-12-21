import Foundation
import CoreAudio
import KeyBridgeCore

/// Writes small PCM packets through CoreAudio's authenticated custom property IPC.
/// No audio is written to disk. All driver writes share one serial queue.
final class MicrophoneReceiver {
    private let queue = DispatchQueue(label: "org.keybridge.microphone.receiver", qos: .userInteractive)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var session: UInt64 = 0
    private var sessionOpen = false
    private var sequence: UInt64 = 0
    private var pending = 0
    private var generation: String?
    private let lock = NSLock()
    var onFailure: ((String, String) -> Void)?
    static func findDevice() -> AudioObjectID {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var uid: CFString = "org.keybridge.audio.microphone" as CFString
        var result = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &uid) { pointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                UInt32(MemoryLayout<CFString>.size), pointer, &size, &result)
        }
        return status == noErr ? result : AudioObjectID(kAudioObjectUnknown)
    }
    static func diagnostics(device: AudioObjectID? = nil) -> [String:Any] {
        let device = device ?? findDevice()
        guard device != kAudioObjectUnknown else { return [:] }
        var value: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
        var address = AudioObjectPropertyAddress(mSelector: 0x6b627374, mScope:kAudioObjectPropertyScopeGlobal, mElement:kAudioObjectPropertyElementMain)
        let status = withUnsafeMutablePointer(to:&value) { pointer in
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let value else { return [:] }
        return value.takeRetainedValue() as NSDictionary as? [String:Any] ?? [:]
    }
    static var available: Bool { findDevice() != kAudioObjectUnknown }
    func start(streamID: String, completion: @escaping (String?) -> Void) {
        lock.lock(); generation = streamID; lock.unlock()
        queue.async { [self] in
            guard isCurrent(streamID) else {
                DispatchQueue.main.async { completion("Virtual microphone start was cancelled.") }
                return
            }
            end(); device = Self.findDevice()
            guard device != kAudioObjectUnknown else {
                DispatchQueue.main.async { completion("Virtual microphone component is not loaded.") }; return
            }
            session = UInt64.random(in: 1...UInt64.max); sequence = 0; sessionOpen = false
            let status = write(flags: 1, samples: [], sequence: 0)
            if status == noErr {
                sessionOpen = true
                if isCurrent(streamID) {
                    DispatchQueue.main.async { [weak self] in
                        guard self?.isCurrent(streamID) == true else {
                            completion("Virtual microphone start was cancelled.")
                            return
                        }
                        completion(nil)
                    }
                } else {
                    end()
                    DispatchQueue.main.async { completion("Virtual microphone start was cancelled.") }
                }
            } else {
                let details = Self.diagnostics(device: device)
                end()
                let reason = "Virtual microphone rejected connection (\(status)); authentication stage=\(details["authenticationStage"] ?? "unavailable"), code=\(details["authenticationCode"] ?? "unavailable")."
                DispatchQueue.main.async { completion(reason) }
            }
        }
    }
    func push(_ pcm: Data, accepted: @escaping () -> Void) {
        lock.lock()
        guard let token = generation, pending < 8 else { lock.unlock(); return }
        pending += 1; lock.unlock()
        queue.async { [self] in
            defer { lock.lock(); pending -= 1; lock.unlock() }
            guard isCurrent(token), sessionOpen, session != 0, pcm.count == AudioPacket.bytesPerFrame else { return }
            let bytes = [UInt8](pcm)
            let samples = stride(from: 0, to: bytes.count, by: 2).map { index -> Float in
                let value = Int16(bitPattern: UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8)
                return Float(value) / 32768
            }
            let nextSequence = sequence + 1
            let status = write(flags: 0, samples: samples, sequence: nextSequence)
            if status == noErr {
                sequence = nextSequence
                DispatchQueue.main.async { [weak self] in
                    guard self?.isCurrent(token) == true else { return }; accepted()
                }
            } else {
                end()
                guard isCurrent(token) else { return }
                DispatchQueue.main.async { [weak self] in
                    guard self?.isCurrent(token) == true else { return }
                    self?.onFailure?(token, "Virtual microphone write failed (\(status)).")
                }
            }
        }
    }
    func stop() {
        lock.lock(); generation = nil; lock.unlock()
        queue.async { [self] in end() }
    }
    private func isCurrent(_ token: String) -> Bool {
        lock.lock(); defer { lock.unlock() }; return generation == token
    }
    private func end() {
        if sessionOpen && session != 0 { _ = write(flags: 2, samples: [], sequence: sequence + 1) }
        sessionOpen = false; session = 0; sequence = 0; device = AudioObjectID(kAudioObjectUnknown)
    }
    private func write(flags: UInt32, samples: [Float], sequence: UInt64) -> OSStatus {
        var packet = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian; withUnsafeBytes(of: &little) { packet.append(contentsOf: $0) }
        }
        append(UInt32(0x314d424b)); append(UInt32(1)); append(session); append(sequence)
        append(UInt32(samples.count)); append(flags)
        for sample in samples { append(sample.bitPattern) }
        var data = packet as CFData
        var address = AudioObjectPropertyAddress(mSelector: 0x6b627772,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return withUnsafePointer(to: &data) { pointer in
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<CFData>.size), pointer)
        }
    }
}
