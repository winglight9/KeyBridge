import Foundation
import CryptoKit
import CoreGraphics
@testable import KeyBridgeCore


private enum CheckState { static var failures = 0 }
private func checkTrue(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) {
    if !value { CheckState.failures += 1; print("FAIL \(file):\(line)") }
}
private func checkFalse(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) { checkTrue(!value,file:file,line:line) }
private func checkEqual<T:Equatable>(_ a:T,_ b:T,file:StaticString = #filePath,line:UInt = #line) { checkTrue(a == b,file:file,line:line) }
private func checkEqual(_ a:Double,_ b:Double,accuracy:Double,file:StaticString = #filePath,line:UInt = #line) { checkTrue(abs(a-b) <= accuracy,file:file,line:line) }
private func checkGreaterThan(_ a:Int,_ b:Int,file:StaticString = #filePath,line:UInt = #line) { checkTrue(a>b,file:file,line:line) }
private func checkThrows(_ expression:@autoclosure () throws -> Any,file:StaticString = #filePath,line:UInt = #line) {
    do { _ = try expression(); checkTrue(false,file:file,line:line) } catch {}
}

private func identityID(for key: Curve25519.Signing.PrivateKey) -> String {
    SHA256.hash(data: key.publicKey.rawRepresentation).map { String(format: "%02x", $0) }.joined()
}

private final class PairHarness {
    let a: SecureSession
    let b: SecureSession
    let keyA = Curve25519.Signing.PrivateKey()
    let keyB = Curve25519.Signing.PrivateKey()
    let idA: String
    let idB: String
    var queue: [(Bool, Data)] = []
    var codes: [String] = []
    var receivedA: [Message] = []
    var receivedB: [Message] = []
    var failures: [String] = []
    init(pin: @escaping (String) -> String? = { _ in nil }) {
        idA = identityID(for: keyA)
        idB = identityID(for: keyB)
        a = SecureSession(identity: DeviceIdentity(id:idA, name:"A.local", keyboard:true, trackpad:true, canReceive:true), signingKey: keyA, pin:pin)
        b = SecureSession(identity: DeviceIdentity(id:idB, name:"B.local", keyboard:true, trackpad:false, canReceive:true), signingKey: keyB, pin:pin)
        a.sendWire = { [weak self] in self?.queue.append((true,$0)) }
        b.sendWire = { [weak self] in self?.queue.append((false,$0)) }
        a.onPairing = { [weak self] _,code,_ in self?.codes.append(code) }
        b.onPairing = { [weak self] _,code,_ in self?.codes.append(code) }
        a.onFailure = { [weak self] in self?.failures.append($0) }
        b.onFailure = { [weak self] in self?.failures.append($0) }
        a.onMessage = { [weak self] in self?.receivedA.append($0) }
        b.onMessage = { [weak self] in self?.receivedB.append($0) }
    }
    func pump() {
        var budget = 1000
        while !queue.isEmpty, budget > 0 {
            budget -= 1; let (fromA,data) = queue.removeFirst()
            if fromA { b.receive(data) } else { a.receive(data) }
        }
        checkGreaterThan(budget, 0)
    }
    func handshake() { a.start(); b.start(); pump() }
    func paired() { handshake(); a.approve(); b.approve(); pump() }
}

final class KeyBridgeCoreTests {
    private func nativeGesture(subtype: Int64 = 8, value: Double = 0.125) -> CGEvent {
        let event = CGEvent(source:nil)!
        event.type = CGEventType(rawValue:NativeGestureEvent.eventType)!
        event.setIntegerValueField(CGEventField(rawValue:0x6E)!,value:subtype)
        event.setIntegerValueField(CGEventField(rawValue:0x84)!,value:1)
        // Quartz stores magnification and rotation in the same subtype-dependent slot.
        // Build one realistic subtype per event rather than overwriting its value.
        event.setDoubleValueField(CGEventField(rawValue:subtype == 5 ? 0x72 : 0x71)!,value:value)
        return event
    }
    func testNativeGestureRetainsMetadataWithoutActionMapping() {
        let original = nativeGesture()
        let packet = NativeGestureEvent.encode(original)!
        checkEqual(packet.kind,.gesture); checkTrue(packet.isValid)
        let decoded = NativeGestureEvent.decode(packet.nativeEvent!)!
        checkEqual(decoded.type.rawValue,NativeGestureEvent.eventType)
        checkEqual(decoded.getIntegerValueField(CGEventField(rawValue:0x6E)!),8)
        checkEqual(decoded.getIntegerValueField(CGEventField(rawValue:0x84)!),1)
        checkEqual(decoded.getDoubleValueField(CGEventField(rawValue:0x71)!),0.125,accuracy:0.00001)
    }
    func testNativeRotationRetainsItsSubtypeAndValue() {
        let original = nativeGesture(subtype:5,value:-12.5)
        let packet = NativeGestureEvent.encode(original)!
        let decoded = NativeGestureEvent.decode(packet.nativeEvent!)!
        checkTrue(packet.isValid)
        checkEqual(decoded.getIntegerValueField(CGEventField(rawValue:0x6E)!),5)
        checkEqual(decoded.getDoubleValueField(CGEventField(rawValue:0x72)!),-12.5,accuracy:0.00001)
    }
    func testNativeScrollRetainsDirectionAndPhaseMetadata() {
        let original = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:-7,wheel2:3,wheel3:0)!
        original.setIntegerValueField(.scrollWheelEventIsContinuous,value:1)
        original.setIntegerValueField(.scrollWheelEventScrollPhase,value:2)
        original.setIntegerValueField(CGEventField(rawValue:137)!,value:1)
        let packet = NativeGestureEvent.encode(original)!
        checkEqual(packet.kind,.gesture)
        checkEqual(packet.code,Int(NativeGestureEvent.scrollEventType))
        checkTrue(packet.isValid)
        let decoded = NativeGestureEvent.decode(packet.nativeEvent!)!
        checkTrue(NativeGestureEvent.isScroll(decoded))
        checkEqual(decoded.getDoubleValueField(.scrollWheelEventPointDeltaAxis1),-7,accuracy:0.00001)
        checkEqual(decoded.getDoubleValueField(.scrollWheelEventPointDeltaAxis2),3,accuracy:0.00001)
        checkEqual(decoded.getIntegerValueField(.scrollWheelEventScrollPhase),2)
        checkEqual(decoded.getIntegerValueField(CGEventField(rawValue:137)!),1)
        checkTrue(NativeGestureEvent.isComplete(decoded))
        checkTrue(NativeGestureEvent.cancelledCopy(of:decoded) == nil)
    }
    func testMicrophonePauseAndResumeUseTheAuthenticatedAudioStream() {
        let pair = PairHarness(); pair.paired()
        pair.a.send(Message(.identity, identity:DeviceIdentity(id:pair.idA,name:"A.local",keyboard:true,trackpad:true,canReceive:true)))
        pair.b.send(Message(.identity, identity:DeviceIdentity(id:pair.idB,name:"B.local",keyboard:true,trackpad:false,canReceive:true)))
        pair.pump()
        let stream = UUID().uuidString
        pair.a.send(Message(.audioStart, audio:AudioPacket(streamID:stream)))
        pair.a.send(Message(.audioPaused, audio:AudioPacket(streamID:stream)))
        pair.a.send(Message(.audioResumed, audio:AudioPacket(streamID:stream)))
        pair.pump()
        checkEqual(pair.receivedB.suffix(3).map(\.kind),[.audioStart,.audioPaused,.audioResumed])
        checkTrue(pair.receivedB.suffix(3).allSatisfy { $0.audio?.streamID == stream })
        checkTrue(pair.failures.isEmpty)
    }
    func testEncryptedNativeScrollSurvivesBluetoothFraming() throws {
        let pair = PairHarness(); pair.paired()
        let route = Route(source:pair.idA,target:pair.idB)
        let event = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:-11,wheel2:2,wheel3:0)!
        event.setIntegerValueField(.scrollWheelEventScrollPhase,value:2)
        event.setIntegerValueField(CGEventField(rawValue:137)!,value:1)
        let packet = NativeGestureEvent.encode(event)!
        pair.a.send(Message(.input,route:route,input:packet))
        let wire = pair.queue.removeFirst().1
        let frame = try FrameDecoder.encode(wire); var decoder = FrameDecoder()
        for offset in stride(from:0,to:frame.count,by:5) {
            for received in try decoder.append(Data(frame.dropFirst(offset).prefix(5))) { pair.b.receive(received) }
        }
        checkEqual(pair.receivedB.last?.input,packet)
        checkEqual(pair.receivedB.last?.route?.token,route.token)
        checkTrue(pair.failures.isEmpty)
    }
    func testEncryptedNativeGestureSurvivesBluetoothFraming() throws {
        let pair = PairHarness(); pair.paired()
        let route = Route(source:pair.idA,target:pair.idB)
        let packet = NativeGestureEvent.encode(nativeGesture())!
        pair.a.send(Message(.input,route:route,input:packet))
        let wire = pair.queue.removeFirst().1
        checkFalse(String(data:wire,encoding:.utf8)?.contains("nativeEvent") == true)
        let frame = try FrameDecoder.encode(wire); var decoder = FrameDecoder()
        for offset in stride(from:0,to:frame.count,by:7) {
            for received in try decoder.append(Data(frame.dropFirst(offset).prefix(7))) { pair.b.receive(received) }
        }
        checkEqual(pair.receivedB.last?.input,packet)
        checkEqual(pair.receivedB.last?.route?.token,route.token)
        checkTrue(pair.failures.isEmpty)
    }
    func testNativeGestureRejectsOtherQuartzEventsAndUnboundedData() {
        let key = CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:true)!
        checkTrue(NativeGestureEvent.encode(key) == nil)
        checkTrue(NativeGestureEvent.decode(key.data! as Data) == nil)
        checkFalse(InputPacket(.gesture,code:29,nativeEvent:key.data! as Data).isValid)
        checkFalse(InputPacket(.gesture,code:29,nativeEvent:Data()).isValid)
        checkFalse(InputPacket(.gesture,code:29,nativeEvent:Data([1,2,3])).isValid)
        checkFalse(InputPacket(.gesture,code:29,nativeEvent:Data(repeating:0,count:NativeGestureEvent.maximumBytes+1)).isValid)
        checkFalse(InputPacket(.key,code:0,nativeEvent:NativeGestureEvent.encode(nativeGesture())!.nativeEvent).isValid)
        let pair = PairHarness(); pair.paired()
        pair.a.send(Message(.input,route:Route(source:pair.idA,target:pair.idB),input:InputPacket(.gesture,code:29,nativeEvent:key.data! as Data)))
        checkFalse(pair.a.ready); checkTrue(pair.receivedB.isEmpty); checkEqual(pair.failures.count,1)
    }
    func testNativeGestureReplayMarkerAndCancellation() {
        let original = nativeGesture()
        let event = NativeGestureEvent.decode(NativeGestureEvent.encode(original)!.nativeEvent!)!
        NativeGestureEvent.prepareForReplay(event,source:CGEventSource(stateID:.privateState),at:CGPoint(x:51,y:73),timestamp:123456)
        checkEqual(event.location,CGPoint(x:51,y:73)); checkEqual(event.timestamp,123456)
        checkTrue(NativeGestureEvent.encode(event) == nil)
        checkFalse(NativeGestureEvent.isComplete(event))
        let cancelled = NativeGestureEvent.cancelledCopy(of:event)!
        checkTrue(NativeGestureEvent.isComplete(cancelled))
        checkFalse(NativeGestureEvent.isComplete(original))
        checkEqual(cancelled.type.rawValue,29)
        checkEqual(cancelled.getDoubleValueField(CGEventField(rawValue:0x71)!),0.125,accuracy:0.00001)
    }
    func testLegacyPeerDoesNotAdvertiseNativeGestureSupport() throws {
        let json = Data(#"{"id":"old","name":"old.local","keyboard":true,"trackpad":true,"canReceive":true}"#.utf8)
        let old = try JSONDecoder().decode(DeviceIdentity.self,from:json)
        checkTrue(old.nativeGestureVersion == nil)
        let pair = PairHarness(); pair.paired()
        checkEqual(pair.a.peer?.nativeGestureVersion,NativeGestureEvent.version)
    }
    func testBothDevicesDisplaySamePairingCode() {
        let pair = PairHarness(); pair.handshake()
        checkEqual(pair.codes.count, 2); checkEqual(pair.codes.first, pair.codes.last)
        checkEqual(pair.codes.first?.count, 6); checkFalse(pair.a.ready); checkFalse(pair.b.ready)
    }
    func testOneApprovalDoesNotEnableInput() {
        let pair = PairHarness(); pair.handshake(); pair.a.approve(); pair.pump()
        checkFalse(pair.a.ready); checkFalse(pair.b.ready)
        pair.a.send(Message(.input, input: InputPacket(.key, code:0, down:true)))
        checkTrue(pair.queue.isEmpty); checkTrue(pair.receivedB.isEmpty)
    }
    func testApprovedEncryptedMessagesReachOnlyOtherDevice() {
        let pair = PairHarness(); pair.paired()
        checkTrue(pair.a.ready); checkTrue(pair.b.ready)
        pair.a.send(Message(.input, route: Route(source:pair.idA,target:pair.idB), input:InputPacket(.key,code:0,down:true)))
        checkTrue(pair.queue[0].1.count < 96)
        checkFalse(String(data:pair.queue[0].1,encoding:.utf8)?.contains("key") == true)
        pair.pump(); checkEqual(pair.receivedB.last?.input?.code, 0)
        checkTrue(pair.failures.isEmpty)
    }
    func testReplayIsRejectedBeforeSecondEvent() {
        let pair = PairHarness(); pair.paired(); pair.a.send(Message(.ping, stamp:1))
        let wire = pair.queue.removeFirst().1
        pair.b.receive(wire); pair.b.receive(wire)
        checkEqual(pair.receivedB.count, 1); checkEqual(pair.failures.count, 1)
        checkFalse(pair.b.ready)
    }
    func testCiphertextTamperingClosesSession() {
        let pair = PairHarness(); pair.paired(); pair.a.send(Message(.ping, stamp:1))
        var wire = pair.queue.removeFirst().1; wire[wire.count - 5] ^= 1
        pair.b.receive(wire); checkFalse(pair.b.ready); checkEqual(pair.failures.count, 1)
    }
    func testDirectionalKeysRejectReflection() {
        let pair = PairHarness(); pair.paired(); pair.a.send(Message(.ping, stamp:1))
        pair.a.receive(pair.queue.removeFirst().1)
        checkFalse(pair.a.ready); checkTrue(pair.receivedA.isEmpty); checkEqual(pair.failures.count, 1)
    }
    func testFramingSurvivesSingleByteBluetoothFragments() throws {
        let payload = Data((0..<2000).map { UInt8($0 % 256) })
        let frame = try FrameDecoder.encode(payload); var decoder = FrameDecoder(); var output:[Data] = []
        for byte in frame { output += try decoder.append(Data([byte])) }
        checkEqual(output,[payload])
    }
    func testFramingRejectsUnboundedOrEmptyMessages() {
        var decoder = FrameDecoder()
        checkThrows(try decoder.append(Data([255,255,255,255])))
        checkThrows(try FrameDecoder.encode(Data()))
        checkThrows(try FrameDecoder.encode(Data(repeating:0,count:FrameDecoder.maximum + 1)))
    }
    func testKeyboardPreservesModifierAndReleaseOrder() throws {
        var decoder = KeyboardReportDecoder()
        let down = try decoder.decode([1,2,0,4,0,0,0,0,0],reportID:1)
        checkTrue(down.contains { $0.code == 0 && $0.down && $0.flags == 1 << 17 })
        let release = try decoder.decode([1,0,0,0,0,0,0,0,0],reportID:1)
        checkEqual(Set(release.map(\.code)), [0,56]); checkTrue(release.allSatisfy { !$0.down && $0.flags == 0 })
    }
    func testKeyboardRolloverDoesNotReleaseHeldKey() throws {
        var decoder = KeyboardReportDecoder()
        _ = try decoder.decode([1,0,0,4,0,0,0,0,0],reportID:1)
        checkTrue(try decoder.decode([1,0,0,1,1,1,1,1,1],reportID:1).isEmpty)
        checkTrue(decoder.pressed.contains(4))
        checkEqual(try decoder.decode([1,0,0,0,0,0,0,0,0],reportID:1).first?.down, false)
    }
    func testAppleSPITrackpadDecodesContactCoordinates() throws {
        var bytes = [UInt8](repeating:0,count:76); bytes[0]=2; bytes[30]=1
        bytes[50]=0xE8; bytes[51]=3; bytes[52]=0xD0; bytes[53]=7; bytes[64]=1
        let frame = try AppleTrackpadReport.decode(bytes)
        checkEqual(frame.contacts,[TrackpadContact(x:1000,y:-2000)])
        bytes[30]=16; checkThrows(try AppleTrackpadReport.decode(bytes))
        checkThrows(try AppleTrackpadReport.decode([2,1,1,1]))
    }
    func testTrackpadOneFingerMovesTwoFingerScrolls() {
        var decoder = TrackpadInterpreter()
        _ = decoder.consume(TrackpadFrame(contacts:[.init(x:100,y:100)],pressed:false), time:0)
        let movement = decoder.consume(TrackpadFrame(contacts:[.init(x:110,y:120)],pressed:false),time:0.01)
        checkEqual(movement.first?.kind,.move); checkEqual(movement.first?.dx ?? 0,1.2,accuracy:0.001)
        _ = decoder.consume(TrackpadFrame(contacts:[.init(x:110,y:120),.init(x:210,y:220)],pressed:false),time:0.02)
        let scroll = decoder.consume(TrackpadFrame(contacts:[.init(x:120,y:130),.init(x:220,y:230)],pressed:false),time:0.03)
        checkEqual(scroll.first?.kind,.scroll)
    }
    func testTrackpadTapProducesBalancedClick() {
        var decoder = TrackpadInterpreter()
        _ = decoder.consume(TrackpadFrame(contacts:[.init(x:100,y:100)],pressed:false),time:0)
        let click = decoder.consume(TrackpadFrame(contacts:[],pressed:false),time:0.1)
        checkEqual(click.map(\.down),[true,false]); checkTrue(click.allSatisfy { $0.kind == .button })
    }
    func testInvalidInputCannotReachQuartz() {
        checkFalse(InputPacket(.move,dx:.nan).isValid)
        checkFalse(InputPacket(.move,dy:100_000).isValid)
        checkFalse(InputPacket(.key,code:999).isValid)
        checkFalse(InputPacket(.button,code:7).isValid)
        checkFalse(InputPacket(.move,code:-1).isValid)
        checkFalse(InputPacket(.move,code:256).isValid)
        checkFalse(InputPacket(.move,code:1).isValid)
        checkFalse(InputPacket(.scroll,code:-1).isValid)
        checkFalse(InputPacket(.scroll,code:300).isValid)
        checkTrue(InputPacket(.move,code:0,dx:5,dy:-3).isValid)
        checkTrue(InputPacket(.scroll,code:0,dx:0,dy:2).isValid)
    }
    func testMismatchedIdentityIDAndSigningKeyIsRejected() throws {
        struct WireHelloBody: Codable {
            var version: Int
            var identity: DeviceIdentity
            var ephemeral: Data
            var signing: Data
            var nonce: Data
        }
        struct WireHello: Codable { var body: WireHelloBody; var signature: Data }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let decoder = JSONDecoder()

        let pair = PairHarness()
        pair.a.start(); pair.b.start()
        guard pair.queue.count == 2 else { checkTrue(false); return }
        let helloFromA = pair.queue.removeFirst().1
        _ = pair.queue.removeFirst()
        var forged = try decoder.decode(WireHello.self, from: Data(helloFromA.dropFirst()))
        let malloryKey = Curve25519.Signing.PrivateKey()
        // Keep identity.id equal to A while swapping the signing key.
        forged.body.signing = malloryKey.publicKey.rawRepresentation
        forged.signature = try malloryKey.signature(for: encoder.encode(forged.body))
        let forgedWire = Data([1]) + (try encoder.encode(forged))

        pair.b.receive(forgedWire)
        checkTrue(pair.codes.isEmpty)
        checkFalse(pair.b.ready)
        checkEqual(pair.failures.count, 1)
    }
    func testSigningKeySubstitutionChangesPairingCodeAndBreaksKeys() throws {
        struct WireHelloBody: Codable {
            var version: Int
            var identity: DeviceIdentity
            var ephemeral: Data
            var signing: Data
            var nonce: Data
        }
        struct WireHello: Codable { var body: WireHelloBody; var signature: Data }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let decoder = JSONDecoder()

        var codesDiffered = false
        for _ in 0..<2 {
            let pair = PairHarness()
            pair.a.start(); pair.b.start()
            guard pair.queue.count == 2 else { checkTrue(false); return }
            let helloFromA = pair.queue.removeFirst().1
            let helloFromB = pair.queue.removeFirst().1
            var forged = try decoder.decode(WireHello.self, from: Data(helloFromA.dropFirst()))
            let malloryKey = Curve25519.Signing.PrivateKey()
            forged.body.identity.id = identityID(for: malloryKey)
            forged.body.signing = malloryKey.publicKey.rawRepresentation
            forged.signature = try malloryKey.signature(for: encoder.encode(forged.body))
            let forgedWire = Data([1]) + (try encoder.encode(forged))

            pair.a.receive(helloFromB)
            pair.b.receive(forgedWire)
            checkEqual(pair.codes.count, 2)
            if pair.codes.count == 2 && pair.codes[0] != pair.codes[1] { codesDiffered = true }

            // Even if both approve, derived session keys must not match.
            pair.a.approve(); pair.b.approve(); pair.pump()
            checkFalse(pair.a.ready)
            checkFalse(pair.b.ready)
            checkGreaterThan(pair.failures.count, 0)
            if codesDiffered { break }
        }
        checkTrue(codesDiffered)
    }
    func testCompactInputRejectsOutOfRangeCodesWithoutTrapping() throws {
        let pair1 = PairHarness(); pair1.paired()
        pair1.a.send(Message(.input, route: Route(source: pair1.idA, target: pair1.idB), input: InputPacket(.move, code: 300, dx: 1, dy: 1)))
        checkFalse(pair1.a.ready); checkTrue(pair1.receivedB.isEmpty); checkEqual(pair1.failures.count, 1)

        let pair2 = PairHarness(); pair2.paired()
        pair2.a.send(Message(.input, route: Route(source: pair2.idA, target: pair2.idB), input: InputPacket(.scroll, code: -1, dx: 0, dy: 1)))
        checkFalse(pair2.a.ready); checkTrue(pair2.receivedB.isEmpty); checkEqual(pair2.failures.count, 1)

        // InputPacket.isValid rejects out-of-range codes before CompactInput.encode reaches UInt8(exactly:),
        // so both direct encoding and decoding mutated compact packets must throw without trapping.
        let route = Route(source: pair1.idA, target: pair1.idB)
        checkThrows(try CompactInput.encode(sequence: 1, message: Message(.input, route: route, input: InputPacket(.move, code: 300, dx: 1, dy: 1))) as Any)
        checkThrows(try CompactInput.encode(sequence: 1, message: Message(.input, route: route, input: InputPacket(.scroll, code: -1, dx: 0, dy: 1))) as Any)
        checkThrows(try CompactInput.encode(sequence: 1, message: Message(.input, route: route, input: InputPacket(.key, code: 256, down: true))) as Any)
        checkThrows(try CompactInput.encode(sequence: 1, message: Message(.input, route: route, input: InputPacket(.button, code: 3, down: true))) as Any)

        guard let encodedKey = try CompactInput.encode(sequence: 7, message: Message(.input, route: route, input: InputPacket(.key, code: 127, down: true))) else {
            checkTrue(false); return
        }
        checkEqual(encodedKey.count, 40)
        let decodedKey = try CompactInput.decode(encodedKey)
        checkEqual(decodedKey?.0, 7)
        checkEqual(decodedKey?.1.input?.code, 127)
        var badKey = encodedKey; badKey[26] = 200
        checkThrows(try CompactInput.decode(badKey) as Any)

        guard let encodedMove = try CompactInput.encode(sequence: 8, message: Message(.input, route: route, input: InputPacket(.move, code: 0, dx: 2, dy: -1))) else {
            checkTrue(false); return
        }
        var badMove = encodedMove; badMove[26] = 1
        checkThrows(try CompactInput.decode(badMove) as Any)
    }
    func testIdentityBoundsAndGestureNegotiation() {
        func checkHelloRejected(_ makeBadIdentity: (Curve25519.Signing.PrivateKey) -> DeviceIdentity) {
            var failures: [String] = []
            var wireFromBad: [Data] = []
            let badKey = Curve25519.Signing.PrivateKey()
            let goodKey = Curve25519.Signing.PrivateKey()
            let bad = SecureSession(identity: makeBadIdentity(badKey), signingKey: badKey, pin: { _ in nil })
            let good = SecureSession(identity: DeviceIdentity(id: identityID(for: goodKey), name: "B.local", keyboard: true, trackpad: true, canReceive: true), signingKey: goodKey, pin: { _ in nil })
            bad.sendWire = { wireFromBad.append($0) }
            good.onFailure = { failures.append($0) }
            bad.start(); good.start()
            if let hello = wireFromBad.first { good.receive(hello) }
            checkEqual(failures.count, 1)
        }
        // Oversized identity.id, empty identity.id, and oversized name in Hello must be rejected.
        checkHelloRejected { _ in DeviceIdentity(id: String(repeating: "x", count: 129), name: "Bad.local", keyboard: true, trackpad: true, canReceive: true) }
        checkHelloRejected { _ in DeviceIdentity(id: "", name: "Bad.local", keyboard: true, trackpad: true, canReceive: true) }
        checkHelloRejected { key in
            DeviceIdentity(id: identityID(for: key), name: String(repeating: "n", count: 256), keyboard: true, trackpad: true, canReceive: true)
        }

        // Post-handshake .identity update with name > 255 bytes must fail session.
        let pair = PairHarness(); pair.paired()
        pair.a.send(Message(.identity, identity: DeviceIdentity(id: pair.idA, name: String(repeating: "n", count: 256), keyboard: true, trackpad: true, canReceive: true)))
        pair.pump()
        checkFalse(pair.b.ready); checkEqual(pair.failures.count, 1)

        func makeModernLegacyPair() -> (modern: SecureSession, modernID: String, legacy: SecureSession, legacyID: String, pump: () -> Void, drain: () -> [(Bool, Data)], modernFailures: () -> [String], legacyFailures: () -> [String], receivedLegacy: () -> [Message]) {
            var queue: [(Bool, Data)] = []
            var modernFailures: [String] = []
            var legacyFailures: [String] = []
            var receivedLegacy: [Message] = []
            let modernKey = Curve25519.Signing.PrivateKey()
            let legacyKey = Curve25519.Signing.PrivateKey()
            let modernID = identityID(for: modernKey)
            let legacyID = identityID(for: legacyKey)
            let modern = SecureSession(identity: DeviceIdentity(id: modernID, name: "M.local", keyboard: true, trackpad: true, canReceive: true, nativeGestureVersion: NativeGestureEvent.version, microphoneVersion: AudioPacket.version, nativeKeyboardVersion: NativeKeyboardEvent.version), signingKey: modernKey, pin: { _ in nil })
            let legacy = SecureSession(identity: DeviceIdentity(id: legacyID, name: "L.local", keyboard: true, trackpad: true, canReceive: true, nativeGestureVersion: nil, microphoneVersion: nil, nativeKeyboardVersion: nil), signingKey: legacyKey, pin: { _ in nil })
            modern.sendWire = { queue.append((true, $0)) }
            legacy.sendWire = { queue.append((false, $0)) }
            modern.onFailure = { modernFailures.append($0) }
            legacy.onFailure = { legacyFailures.append($0) }
            legacy.onMessage = { receivedLegacy.append($0) }
            let pump = {
                while !queue.isEmpty {
                    let (fromM, data) = queue.removeFirst()
                    if fromM { legacy.receive(data) } else { modern.receive(data) }
                }
            }
            modern.start(); legacy.start(); pump()
            modern.approve(); legacy.approve(); pump()
            checkTrue(modern.ready); checkTrue(legacy.ready)
            return (modern, modernID, legacy, legacyID, pump, { let out = queue; queue.removeAll(); return out }, { modernFailures }, { legacyFailures }, { receivedLegacy })
        }

        // .gesture must not be sent when peer does not advertise nativeGestureVersion.
        let gestureDrop = makeModernLegacyPair()
        let gesturePacket = NativeGestureEvent.encode(nativeGesture())!
        gestureDrop.modern.send(Message(.input, route: Route(source: gestureDrop.modernID, target: gestureDrop.legacyID), input: gesturePacket))
        checkTrue(gestureDrop.drain().isEmpty); checkTrue(gestureDrop.receivedLegacy().isEmpty)
        checkTrue(gestureDrop.modernFailures().isEmpty); checkTrue(gestureDrop.legacyFailures().isEmpty)

        // Receiver must also reject an unnegotiated .gesture even if the sender was tricked into sending it.
        let gestureReject = makeModernLegacyPair()
        gestureReject.legacy.send(Message(.identity, identity: DeviceIdentity(id: gestureReject.legacyID, name: "L.local", keyboard: true, trackpad: true, canReceive: true, nativeGestureVersion: NativeGestureEvent.version, microphoneVersion: nil, nativeKeyboardVersion: nil)))
        gestureReject.pump()
        gestureReject.modern.send(Message(.input, route: Route(source: gestureReject.modernID, target: gestureReject.legacyID), input: gesturePacket))
        gestureReject.pump()
        checkFalse(gestureReject.legacy.ready); checkTrue(gestureReject.receivedLegacy().isEmpty); checkEqual(gestureReject.legacyFailures().count, 1)

        // .nativeKey requires post-handshake capability negotiation on both ends.
        let fnEvent = CGEvent(keyboardEventSource: nil, virtualKey: 63, keyDown: true)!
        fnEvent.type = .flagsChanged
        fnEvent.flags = .maskSecondaryFn
        guard let nativeKeyPacket = NativeKeyboardEvent.encode(fnEvent) else { checkTrue(false); return }
        let nativeKeyPair = PairHarness(); nativeKeyPair.paired()
        nativeKeyPair.a.send(Message(.input, route: Route(source: nativeKeyPair.idA, target: nativeKeyPair.idB), input: nativeKeyPacket))
        checkTrue(nativeKeyPair.queue.isEmpty)
        nativeKeyPair.a.send(Message(.identity, identity: DeviceIdentity(id: nativeKeyPair.idA, name: "A.local", keyboard: true, trackpad: true, canReceive: true)))
        nativeKeyPair.b.send(Message(.identity, identity: DeviceIdentity(id: nativeKeyPair.idB, name: "B.local", keyboard: true, trackpad: false, canReceive: true)))
        nativeKeyPair.pump()
        nativeKeyPair.a.send(Message(.input, route: Route(source: nativeKeyPair.idA, target: nativeKeyPair.idB), input: nativeKeyPacket))
        nativeKeyPair.pump()
        checkEqual(nativeKeyPair.receivedB.last?.input, nativeKeyPacket)
        checkTrue(nativeKeyPair.failures.isEmpty)

        // Receiver must reject an unnegotiated .nativeKey.
        let nativeKeyReject = makeModernLegacyPair()
        nativeKeyReject.legacy.send(Message(.identity, identity: DeviceIdentity(id: nativeKeyReject.legacyID, name: "L.local", keyboard: true, trackpad: true, canReceive: true, nativeGestureVersion: nil, microphoneVersion: nil, nativeKeyboardVersion: NativeKeyboardEvent.version)))
        nativeKeyReject.pump()
        nativeKeyReject.modern.send(Message(.input, route: Route(source: nativeKeyReject.modernID, target: nativeKeyReject.legacyID), input: nativeKeyPacket))
        nativeKeyReject.pump()
        checkFalse(nativeKeyReject.legacy.ready); checkTrue(nativeKeyReject.receivedLegacy().isEmpty); checkEqual(nativeKeyReject.legacyFailures().count, 1)

        // validateAudio failure paths: format checks, outbound drops, and inbound rejection.
        let stream = UUID().uuidString
        let pcm = Data(repeating: 0, count: AudioPacket.bytesPerFrame)
        checkFalse(AudioPacket(streamID: "invalid").isValid)
        checkFalse(AudioPacket(streamID: stream, sampleRate: 44_100).isValidControl)
        checkFalse(AudioPacket(streamID: stream, channelCount: 2).isValidControl)
        checkFalse(AudioPacket(streamID: stream, samplesPerFrame: 480).isValidControl)
        checkFalse(AudioPacket(streamID: stream, sampleFormat: "f32le").isValidControl)
        checkFalse(AudioPacket(streamID: stream, sequence: 1).isValidControl)
        checkFalse(AudioPacket(streamID: stream, sequence: 0, pcm: pcm).isValidFrame)
        checkFalse(AudioPacket(streamID: stream, sequence: 1, pcm: Data([1, 2, 3])).isValidFrame)

        let audioPair = PairHarness(); audioPair.paired()
        // Stripped in Hello: audio cannot be sent until .identity negotiation.
        audioPair.a.send(Message(.audioStart, audio: AudioPacket(streamID: stream)))
        checkTrue(audioPair.queue.isEmpty)
        audioPair.a.send(Message(.identity, identity: DeviceIdentity(id: audioPair.idA, name: "A.local", keyboard: true, trackpad: true, canReceive: true)))
        audioPair.b.send(Message(.identity, identity: DeviceIdentity(id: audioPair.idB, name: "B.local", keyboard: true, trackpad: false, canReceive: true)))
        audioPair.pump()
        audioPair.a.send(Message(.ping, audio: AudioPacket(streamID: stream))) // audio payload on non-audio message
        audioPair.a.send(Message(.audioFrame, audio: AudioPacket(streamID: stream, sequence: 1, pcm: pcm))) // before start
        audioPair.a.send(Message(.audioStart, audio: AudioPacket(streamID: stream, sequence: 1))) // non-zero control seq
        audioPair.a.send(Message(.audioStart, audio: AudioPacket(streamID: stream, pcm: pcm))) // pcm on control
        checkTrue(audioPair.queue.isEmpty)
        audioPair.a.send(Message(.audioStart, audio: AudioPacket(streamID: stream)))
        audioPair.a.send(Message(.audioFrame, audio: AudioPacket(streamID: stream, sequence: 1, pcm: Data([1, 2, 3])))) // bad size
        audioPair.a.send(Message(.audioFrame, audio: AudioPacket(streamID: stream, sequence: 2, pcm: pcm)))
        audioPair.a.send(Message(.audioFrame, audio: AudioPacket(streamID: stream, sequence: 2, pcm: pcm))) // duplicate seq
        audioPair.a.send(Message(.audioFrame, audio: AudioPacket(streamID: stream, sequence: 1, pcm: pcm))) // regressed seq
        audioPair.a.send(Message(.audioFrame, audio: AudioPacket(streamID: stream, sequence: 5, pcm: pcm))) // gap allowed
        audioPair.a.send(Message(.audioStop, audio: AudioPacket(streamID: stream)))
        audioPair.a.send(Message(.audioFrame, audio: AudioPacket(streamID: stream, sequence: 6, pcm: pcm))) // after stop
        audioPair.pump()
        checkEqual(audioPair.receivedB.suffix(4).map(\.kind), [.audioStart, .audioFrame, .audioFrame, .audioStop])
        checkEqual(audioPair.receivedB.filter { $0.kind == .audioFrame }.compactMap { $0.audio?.sequence }, [2, 5])
        checkTrue(audioPair.failures.isEmpty)

        // Inbound rejection when receiver does not support microphoneVersion.
        let audioReject = makeModernLegacyPair()
        audioReject.legacy.send(Message(.identity, identity: DeviceIdentity(id: audioReject.legacyID, name: "L.local", keyboard: true, trackpad: true, canReceive: true, nativeGestureVersion: nil, microphoneVersion: AudioPacket.version, nativeKeyboardVersion: nil)))
        audioReject.pump()
        audioReject.modern.send(Message(.audioStart, audio: AudioPacket(streamID: stream)))
        audioReject.pump()
        checkFalse(audioReject.legacy.ready); checkTrue(audioReject.receivedLegacy().isEmpty); checkEqual(audioReject.legacyFailures().count, 1)
    }
}

@main
struct KeyBridgeCheckRunner {
    static func main() {
        let tests = KeyBridgeCoreTests()
        run("testBothDevicesDisplaySamePairingCode") { tests.testBothDevicesDisplaySamePairingCode() }
        run("testOneApprovalDoesNotEnableInput") { tests.testOneApprovalDoesNotEnableInput() }
        run("testApprovedEncryptedMessagesReachOnlyOtherDevice") { tests.testApprovedEncryptedMessagesReachOnlyOtherDevice() }
        run("testReplayIsRejectedBeforeSecondEvent") { tests.testReplayIsRejectedBeforeSecondEvent() }
        run("testCiphertextTamperingClosesSession") { tests.testCiphertextTamperingClosesSession() }
        run("testDirectionalKeysRejectReflection") { tests.testDirectionalKeysRejectReflection() }
        run("testFramingSurvivesSingleByteBluetoothFragments") { try tests.testFramingSurvivesSingleByteBluetoothFragments() }
        run("testFramingRejectsUnboundedOrEmptyMessages") { tests.testFramingRejectsUnboundedOrEmptyMessages() }
        run("testKeyboardPreservesModifierAndReleaseOrder") { try tests.testKeyboardPreservesModifierAndReleaseOrder() }
        run("testKeyboardRolloverDoesNotReleaseHeldKey") { try tests.testKeyboardRolloverDoesNotReleaseHeldKey() }
        run("testAppleSPITrackpadDecodesContactCoordinates") { try tests.testAppleSPITrackpadDecodesContactCoordinates() }
        run("testTrackpadOneFingerMovesTwoFingerScrolls") { tests.testTrackpadOneFingerMovesTwoFingerScrolls() }
        run("testTrackpadTapProducesBalancedClick") { tests.testTrackpadTapProducesBalancedClick() }
        run("testInvalidInputCannotReachQuartz") { tests.testInvalidInputCannotReachQuartz() }
        run("testNativeGestureRetainsMetadataWithoutActionMapping") { tests.testNativeGestureRetainsMetadataWithoutActionMapping() }
        run("testNativeRotationRetainsItsSubtypeAndValue") { tests.testNativeRotationRetainsItsSubtypeAndValue() }
        run("testNativeScrollRetainsDirectionAndPhaseMetadata") { tests.testNativeScrollRetainsDirectionAndPhaseMetadata() }
        run("testMicrophonePauseAndResumeUseTheAuthenticatedAudioStream") { tests.testMicrophonePauseAndResumeUseTheAuthenticatedAudioStream() }
        run("testEncryptedNativeGestureSurvivesBluetoothFraming") { try tests.testEncryptedNativeGestureSurvivesBluetoothFraming() }
        run("testEncryptedNativeScrollSurvivesBluetoothFraming") { try tests.testEncryptedNativeScrollSurvivesBluetoothFraming() }
        run("testNativeGestureRejectsOtherQuartzEventsAndUnboundedData") { tests.testNativeGestureRejectsOtherQuartzEventsAndUnboundedData() }
        run("testNativeGestureReplayMarkerAndCancellation") { tests.testNativeGestureReplayMarkerAndCancellation() }
        run("testLegacyPeerDoesNotAdvertiseNativeGestureSupport") { try tests.testLegacyPeerDoesNotAdvertiseNativeGestureSupport() }
        run("testMismatchedIdentityIDAndSigningKeyIsRejected") { try tests.testMismatchedIdentityIDAndSigningKeyIsRejected() }
        run("testSigningKeySubstitutionChangesPairingCodeAndBreaksKeys") { try tests.testSigningKeySubstitutionChangesPairingCodeAndBreaksKeys() }
        run("testCompactInputRejectsOutOfRangeCodesWithoutTrapping") { try tests.testCompactInputRejectsOutOfRangeCodesWithoutTrapping() }
        run("testIdentityBoundsAndGestureNegotiation") { tests.testIdentityBoundsAndGestureNegotiation() }
        CheckState.failures += runWiredDiagnosticChecks()
        print("Checks complete: \(CheckState.failures) failures")
        exit(CheckState.failures == 0 ? 0 : 1)
    }
    static func run(_ name:String,_ body:() throws -> Void) {
        let before = CheckState.failures
        do { try body() } catch { CheckState.failures += 1; print("FAIL \(name): \(error)") }
        if before == CheckState.failures { print("PASS \(name)") }
    }
}
