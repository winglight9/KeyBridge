import AppKit
import Foundation
import CoreGraphics
import ApplicationServices
import IOKit
import Darwin
import KeyBridgeCore

/// macOS has no public Quartz field for a physical mouse/trackpad sender.
/// Resolve the system's optional IOHID copy accessor at runtime and fail closed if unavailable.
/// Unknown senders stay local. A sender ID alone does not prove an event was
/// never copied or synthesized by another application.
private final class PhysicalEventSource {
    typealias CopyEvent = @convention(c) (UnsafeRawPointer) -> UnsafeRawPointer?
    typealias SenderID = @convention(c) (UnsafeRawPointer) -> UInt64
    typealias Children = @convention(c) (UnsafeRawPointer) -> UnsafeRawPointer?
    private var handles: [UnsafeMutableRawPointer] = []
    private let copy: CopyEvent
    private let sender: SenderID
    private let children: Children?
    init() throws {
        var opened: [UnsafeMutableRawPointer] = []
        var committed = false
        defer { if !committed { for handle in opened { dlclose(handle) } } }
        guard let cg = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",RTLD_LAZY) else {
            throw BridgeError.invalid("Physical input identification unavailable")
        }
        opened.append(cg)
        guard let io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit",RTLD_LAZY) else {
            throw BridgeError.invalid("Physical input identification unavailable")
        }
        opened.append(io)
        guard let c = dlsym(cg,"CGEventCopyIOHIDEvent"), let s = dlsym(io,"IOHIDEventGetSenderID") else {
            throw BridgeError.invalid("Physical input identification unavailable")
        }
        handles = opened
        copy = unsafeBitCast(c,to:CopyEvent.self); sender = unsafeBitCast(s,to:SenderID.self)
        if let p = dlsym(io,"IOHIDEventGetChildren") { children = unsafeBitCast(p,to:Children.self) } else { children = nil }
        committed = true
    }
    func identifiers(_ event: CGEvent) -> Set<UInt64> {
        guard let hid = copy(Unmanaged.passUnretained(event).toOpaque()) else { return [] }
        defer { Unmanaged<CFTypeRef>.fromOpaque(hid).release() }
        var values = Set<UInt64>()
        func visit(_ object: UnsafeRawPointer, depth:Int) {
            let id = sender(object); if id != 0 { values.insert(id) }
            guard depth < 4, let pointer = children?(object) else { return }
            let array = Unmanaged<CFArray>.fromOpaque(pointer).takeUnretainedValue()
            for index in 0..<min(32,CFArrayGetCount(array)) {
                if let child = CFArrayGetValueAtIndex(array,index) { visit(child,depth:depth+1) }
            }
        }
        visit(hid,depth:0); return values
    }
    deinit { for handle in handles { dlclose(handle) } }
}

enum CaptureStopReason {
    case linkTimeout
    case emergencyReturn
    case tapDisabled
}

private final class CaptureContext {
    let generation: UInt64
    weak var owner: DeviceEventCapture?
    let resolver: PhysicalEventSource
    let allowed: Set<UInt64>
    let gestureAllowed: Set<UInt64>
    let gesturesEnabled: Bool
    let nativeKeyboardEnabled: Bool
    let onInput: (InputPacket) -> Void
    var localPointer: CGPoint
    var lastPhysicalGestureAt = -Double.infinity
    let exited = DispatchGroup()

    private let lock = NSLock()
    private var active = true
    private var loop: CFRunLoop?
    private var pressedModifiers = Set<Int>()

    init(
        generation: UInt64,
        owner: DeviceEventCapture,
        resolver: PhysicalEventSource,
        allowed: Set<UInt64>,
        gestureAllowed: Set<UInt64>,
        gesturesEnabled: Bool,
        nativeKeyboardEnabled: Bool,
        localPointer: CGPoint,
        onInput: @escaping (InputPacket) -> Void
    ) {
        self.generation = generation
        self.owner = owner
        self.resolver = resolver
        self.allowed = allowed
        self.gestureAllowed = gestureAllowed
        self.gesturesEnabled = gesturesEnabled
        self.nativeKeyboardEnabled = nativeKeyboardEnabled
        self.localPointer = localPointer
        self.onInput = onInput
    }

    var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return active
    }

    func attachRunLoop(_ runLoop: CFRunLoop) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard active else { return false }
        loop = runLoop
        return true
    }

    func detachRunLoop() {
        lock.lock()
        active = false
        loop = nil
        lock.unlock()
    }

    @discardableResult
    func invalidate() -> Bool {
        lock.lock()
        let wasActive = active
        active = false
        let current = loop
        lock.unlock()
        if let current {
            CFRunLoopStop(current)
            CFRunLoopWakeUp(current)
        }
        return wasActive
    }

    func modifierDown(code: Int, flags: CGEventFlags) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let down: Bool
        switch code {
        case 57: down = flags.contains(.maskAlphaShift)
        case 63: down = flags.contains(.maskSecondaryFn)
        case 56: down = resolvePaired(code: 56, sibling: 60, flags: flags, aggregate: .maskShift, sideMask: 0x00000002, pairMask: 0x00000006)
        case 60: down = resolvePaired(code: 60, sibling: 56, flags: flags, aggregate: .maskShift, sideMask: 0x00000004, pairMask: 0x00000006)
        case 59: down = resolvePaired(code: 59, sibling: 62, flags: flags, aggregate: .maskControl, sideMask: 0x00000001, pairMask: 0x00002001)
        case 62: down = resolvePaired(code: 62, sibling: 59, flags: flags, aggregate: .maskControl, sideMask: 0x00002000, pairMask: 0x00002001)
        case 58: down = resolvePaired(code: 58, sibling: 61, flags: flags, aggregate: .maskAlternate, sideMask: 0x00000020, pairMask: 0x00000060)
        case 61: down = resolvePaired(code: 61, sibling: 58, flags: flags, aggregate: .maskAlternate, sideMask: 0x00000040, pairMask: 0x00000060)
        case 55: down = resolvePaired(code: 55, sibling: 54, flags: flags, aggregate: .maskCommand, sideMask: 0x00000008, pairMask: 0x00000018)
        case 54: down = resolvePaired(code: 54, sibling: 55, flags: flags, aggregate: .maskCommand, sideMask: 0x00000010, pairMask: 0x00000018)
        default: down = !pressedModifiers.contains(code)
        }
        if down { pressedModifiers.insert(code) } else { pressedModifiers.remove(code) }
        return down
    }

    private func resolvePaired(code: Int, sibling: Int, flags: CGEventFlags, aggregate: CGEventFlags, sideMask: UInt64, pairMask: UInt64) -> Bool {
        guard flags.contains(aggregate) else {
            pressedModifiers.remove(code)
            pressedModifiers.remove(sibling)
            return false
        }
        let raw = flags.rawValue
        return (raw & pairMask) != 0 ? (raw & sideMask) != 0 : !pressedModifiers.contains(code)
    }
}

final class DeviceEventCapture {
    var onFailure: ((CaptureStopReason, String) -> Void)?
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var lease = 0.0
    private var currentContext: CaptureContext?
    private var lastContext: CaptureContext?
    private var counters = ["keyboard":0,"trackpad":0,"excluded":0,"unidentified":0]
    private var dynamicCounterKeys: [String: Set<String>] = [:]
    var statistics: [String:Int] {
        lock.lock(); defer { lock.unlock() }
        return counters
    }

    func start(
        gesturesEnabled: Bool,
        nativeKeyboardEnabled: Bool,
        onInput: @escaping (InputPacket) -> Void,
        completion: @escaping (Result<Void,Error>) -> Void
    ) {
        stop()
        guard HIDCatalog.allowed else { completion(.failure(BridgeError.invalid("Input Monitoring permission required"))); return }
        guard AXIsProcessTrusted() else { completion(.failure(BridgeError.invalid("Accessibility permission required on input source"))); return }
        let resolver: PhysicalEventSource
        do { resolver = try PhysicalEventSource() } catch { completion(.failure(error)); return }
        let localPointer = CGEvent(source:nil)?.location ?? .zero
        let allowed = HIDCatalog.senderIdentifiers()
        let gestureAllowed = HIDCatalog.senderIdentifiers(internalTrackpadOnly:true)
        guard !allowed.isEmpty else { completion(.failure(BridgeError.invalid("No identifiable keyboard or internal trackpad"))); return }
        lock.lock()
        generation &+= 1
        let sessionGeneration = generation
        let contextToStop = currentContext
        let previous = lastContext
        lease = ProcessInfo.processInfo.systemUptime
        counters = ["keyboard":0,"trackpad":0,"excluded":0,"unidentified":0]
        dynamicCounterKeys = [:]
        let context = CaptureContext(
            generation: sessionGeneration,
            owner: self,
            resolver: resolver,
            allowed: allowed,
            gestureAllowed: gestureAllowed,
            gesturesEnabled: gesturesEnabled,
            nativeKeyboardEnabled: nativeKeyboardEnabled,
            localPointer: localPointer,
            onInput: onInput
        )
        context.exited.enter()
        currentContext = context
        lastContext = context
        lock.unlock()
        contextToStop?.invalidate()
        let thread = Thread { [weak self] in
            defer {
                self?.clearLastContext(context)
                context.exited.leave()
            }
            if let previous, previous.exited.wait(timeout: .now() + .seconds(2)) == .timedOut {
                context.invalidate()
                self?.clearCurrentContext(context)
                DispatchQueue.main.async { completion(.failure(BridgeError.invalid("Previous input session is still closing"))) }
                return
            }
            guard let self, context.isActive else {
                context.invalidate()
                self?.clearCurrentContext(context)
                DispatchQueue.main.async { completion(.failure(BridgeError.invalid("Input capture was cancelled"))) }
                return
            }
            self.run(context: context, completion: completion)
        }
        thread.name = "KeyBridge device event capture"; thread.qualityOfService = .userInteractive
        thread.start()
    }
    private func clearCurrentContext(_ context: CaptureContext) {
        lock.lock()
        if currentContext === context { currentContext = nil }
        lock.unlock()
    }
    private func clearLastContext(_ context: CaptureContext) {
        lock.lock()
        if lastContext === context { lastContext = nil }
        lock.unlock()
    }
    private func isCurrent(_ context: CaptureContext) -> Bool {
        guard context.isActive else { return false }
        lock.lock()
        let current = generation == context.generation
        lock.unlock()
        return current
    }
    private func run(context: CaptureContext, completion: @escaping (Result<Void,Error>) -> Void) {
        withExtendedLifetime(context) {
            let types: [CGEventType] = [CGEventType(rawValue:NativeKeyboardEvent.systemType)!, .keyDown,.keyUp,.flagsChanged,.mouseMoved,.leftMouseDown,.leftMouseUp,.rightMouseDown,.rightMouseUp,.leftMouseDragged,.rightMouseDragged,.scrollWheel]
            let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
            guard let port = CGEvent.tapCreate(tap:.cghidEventTap,place:.headInsertEventTap,options:.defaultTap,eventsOfInterest:mask,callback: { _,type,event,rawContext in
                guard let rawContext else { return Unmanaged.passUnretained(event) }
                let ctx = Unmanaged<CaptureContext>.fromOpaque(rawContext).takeUnretainedValue()
                guard let owner = ctx.owner else { return Unmanaged.passUnretained(event) }
                return owner.handle(type,event:event,context:ctx)
            },userInfo:Unmanaged.passUnretained(context).toOpaque()) else {
                context.invalidate()
                clearCurrentContext(context)
                DispatchQueue.main.async { completion(.failure(BridgeError.invalid("macOS refused the input event tap"))) }; return
            }
            let current = CFRunLoopGetCurrent()!
            guard context.attachRunLoop(current) else {
                CFMachPortInvalidate(port)
                clearCurrentContext(context)
                DispatchQueue.main.async { completion(.failure(BridgeError.invalid("Input capture was cancelled"))) }
                return
            }
            let source = CFMachPortCreateRunLoopSource(nil,port,0)
            CFRunLoopAddSource(current,source,.commonModes); CGEvent.tapEnable(tap:port,enable:true)
            // Capture interpreted gestures before delivery to apps and Dock. The HID layer
            // precedes gesture recognition, while pointer suppression must happen at HID.
            var gesturePort: CFMachPort?
            var gestureSource: CFRunLoopSource?
            if (context.gesturesEnabled && !context.gestureAllowed.isEmpty) || context.nativeKeyboardEnabled {
                let callback: CGEventTapCallBack = { _,type,event,rawContext in
                    guard let rawContext else { return Unmanaged.passUnretained(event) }
                    // Some special keys are generated above the HID tap. Observe only
                    // the native-key subset at session level; ordinary keys stay on HID.
                    if type == .keyDown || type == .keyUp || type == .flagsChanged {
                        guard NativeKeyboardEvent.accepts(event) else { return Unmanaged.passUnretained(event) }
                    }
                    let ctx = Unmanaged<CaptureContext>.fromOpaque(rawContext).takeUnretainedValue()
                    guard let owner = ctx.owner else { return Unmanaged.passUnretained(event) }
                    return owner.handle(type,event:event,context:ctx)
                }
                var gestureMask = context.gesturesEnabled ? [NativeGestureEvent.eventType, NativeGestureEvent.dockEventType].reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1) } : 0
                if context.nativeKeyboardEnabled {
                    for keyType in [CGEventType.keyDown, .keyUp, .flagsChanged, CGEventType(rawValue:NativeKeyboardEvent.systemType)!] {
                        gestureMask |= CGEventMask(1) << keyType.rawValue
                    }
                    count("nativeKeyboardTapSession")
                }
                gesturePort = CGEvent.tapCreate(tap:.cgSessionEventTap,place:.headInsertEventTap,options:.defaultTap,eventsOfInterest:gestureMask,callback:callback,userInfo:Unmanaged.passUnretained(context).toOpaque())
                count(gesturePort == nil ? "gestureTapUnavailable" : "gestureTapSession")
                if let gesturePort {
                    gestureSource = CFMachPortCreateRunLoopSource(nil,gesturePort,0)
                    CFRunLoopAddSource(current,gestureSource,.commonModes)
                    CGEvent.tapEnable(tap:gesturePort,enable:true)
                } else {
                    CGEvent.tapEnable(tap:port,enable:false)
                    CFMachPortInvalidate(port)
                    CFRunLoopRemoveSource(current,source,.commonModes)
                    context.detachRunLoop()
                    clearCurrentContext(context)
                    let message = context.gesturesEnabled ? "macOS refused the gesture event tap" : "macOS refused the keyboard event tap"
                    DispatchQueue.main.async { completion(.failure(BridgeError.invalid(message))) }
                    return
                }
            }
            let watchdog = DispatchSource.makeTimerSource(queue:DispatchQueue(label:"org.keybridge.capture-watchdog",qos:.userInteractive))
            watchdog.schedule(deadline: .now() + .milliseconds(100),repeating:.milliseconds(100))
            watchdog.setEventHandler { [weak self, weak context] in
                guard let self, let context, context.isActive else { return }
                self.lock.lock()
                let expired = ProcessInfo.processInfo.systemUptime - self.lease > 2.5
                self.lock.unlock()
                if expired { self.abort(context:context,reason:.linkTimeout,message:"Direct link timed out; local input restored") }
            }
            watchdog.resume()
            defer {
                watchdog.cancel()
                CGEvent.tapEnable(tap:port,enable:false); CFMachPortInvalidate(port)
                CFRunLoopRemoveSource(current,source,.commonModes)
                if let gesturePort {
                    CGEvent.tapEnable(tap:gesturePort,enable:false); CFMachPortInvalidate(gesturePort)
                    CFRunLoopRemoveSource(current,gestureSource,.commonModes)
                }
                context.detachRunLoop()
                clearCurrentContext(context)
            }
            guard context.isActive else {
                DispatchQueue.main.async { completion(.failure(BridgeError.invalid("Input capture was cancelled"))) }
                return
            }
            DispatchQueue.main.async { completion(.success(())) }
            while context.isActive {
                CFRunLoopRunInMode(.defaultMode, 0.05, true)
            }
        }
    }
    func renewLease() { lock.lock(); lease = ProcessInfo.processInfo.systemUptime; lock.unlock() }
    func stop() {
        lock.lock()
        generation &+= 1
        let context = currentContext
        currentContext = nil
        lock.unlock()
        context?.invalidate()
    }
    private func rememberLocalPointer(_ type:CGEventType, event:CGEvent, context: CaptureContext) {
        switch type {
        case .mouseMoved,.leftMouseDragged,.rightMouseDragged,.otherMouseDragged,
             .leftMouseDown,.leftMouseUp,.rightMouseDown,.rightMouseUp:
            context.localPointer = event.location
        default: break
        }
    }
    private func abort(context: CaptureContext, reason: CaptureStopReason, message: String) {
        guard context.invalidate() else { return }
        clearCurrentContext(context)
        let sessionGeneration = context.generation
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let isCurrent = self.generation == sessionGeneration
            self.lock.unlock()
            guard isCurrent else { return }
            self.onFailure?(reason, message)
        }
    }
    private func count(_ key:String) { lock.lock(); counters[key,default:0] += 1; lock.unlock() }
    private func countDynamic(_ prefix: String, value: String, limit: Int = 32) {
        let key = prefix + value
        lock.lock()
        var seen = dynamicCounterKeys[prefix] ?? []
        if seen.contains(key) {
            counters[key, default: 0] += 1
        } else if seen.count < limit {
            seen.insert(key)
            dynamicCounterKeys[prefix] = seen
            counters[key, default: 0] += 1
        } else {
            counters[prefix + "Other", default: 0] += 1
        }
        lock.unlock()
    }
    private func handle(_ type: CGEventType, event: CGEvent, context: CaptureContext) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            abort(context:context,reason:.tapDisabled,message:"Input capture stopped by macOS; local input restored")
            return Unmanaged.passUnretained(event)
        }
        guard context.isActive else { return Unmanaged.passUnretained(event) }
        guard event.getIntegerValueField(.eventSourceUserData) != NativeGestureEvent.replayMarker else { return Unmanaged.passUnretained(event) }
        if type == .flagsChanged, event.getIntegerValueField(.keyboardEventKeycode) == 63 { count("fnSeen") }
        if type == .keyDown || type == .keyUp {
            let specialCode = event.getIntegerValueField(.keyboardEventKeycode)
            if specialCode >= 128 { count("extendedKeySeenCode" + String(specialCode)) }
            if specialCode == 96 { count("f5Seen") }
        }
        if type.rawValue == NativeKeyboardEvent.systemType {
            count("systemKeySeen")
            if let ns = NSEvent(cgEvent:event) { count("systemKeySubtype" + String(ns.subtype.rawValue)); count("systemKeyCode" + String((ns.data1 >> 16) & 0xffff)) }
        }
        let nativeGestureEvent = NativeGestureEvent.isInterpretedGesture(event) ||
            (context.gesturesEnabled && NativeGestureEvent.isScroll(event))
        if nativeGestureEvent { count("gestureSeen") }
        if type == .scrollWheel { count("scrollSeen") }
        let senders = context.resolver.identifiers(event)
        // Quartz exposes the originating process, but does not promise that every
        // physical/driver event has PID zero. Preserve identified physical senders.
        // A process-originated pointer event without a physical sender must not
        // become the anchor used to restore the local trackpad position: remote
        // control tools may be moving that pointer from the other Mac.
        let pointerPositionEvent: Bool
        switch type {
        case .mouseMoved,.leftMouseDragged,.rightMouseDragged,.otherMouseDragged,
             .leftMouseDown,.leftMouseUp,.rightMouseDown,.rightMouseUp:
            pointerPositionEvent = true
        default: pointerPositionEvent = false
        }
        let sourcePID = event.getIntegerValueField(.eventSourceUnixProcessID)
        if pointerPositionEvent, sourcePID > 0 {
            count("processPointer"); countDynamic("processPointerPID", value: String(sourcePID))
            if senders.isEmpty {
                count("syntheticPointer"); count("syntheticPointerType" + String(type.rawValue))
                countDynamic("syntheticPointerPID", value: String(sourcePID))
                count("unidentified"); count("unidentifiedType" + String(type.rawValue))
                return Unmanaged.passUnretained(event)
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        let physicalGesture = nativeGestureEvent && !context.gestureAllowed.isDisjoint(with:senders)
        if physicalGesture { context.lastPhysicalGestureAt = now }
        // Dock's companion event may omit the HID sender. Accept it only next to an
        // identified internal-trackpad event, never arbitrary synthetic mouse input.
        let companion = nativeGestureEvent && event.type.rawValue == NativeGestureEvent.dockEventType && senders.isEmpty &&
            now-context.lastPhysicalGestureAt < 0.1 && event.getIntegerValueField(.eventSourceUnixProcessID) == 0
        // System-defined media/brightness keys (type 14, subtype 8) are synthesized above HID
        // and often omit the physical keyboard's IOHIDEvent sender ID.
        let systemMediaKey = context.nativeKeyboardEnabled && type.rawValue == NativeKeyboardEvent.systemType &&
            NativeKeyboardEvent.accepts(event) && senders.isEmpty && sourcePID == 0
        let fnKeyEvent = context.nativeKeyboardEnabled && type == .flagsChanged &&
            event.getIntegerValueField(.keyboardEventKeycode) == 63 &&
            sourcePID == 0
        guard !senders.isEmpty || companion || systemMediaKey || fnKeyEvent else {
            count("unidentified"); count("unidentifiedType" + String(type.rawValue)); if type == .scrollWheel { count("scrollUnidentified") }
            if nativeGestureEvent { count("gestureUnidentified") }
            rememberLocalPointer(type,event:event,context:context)
            return Unmanaged.passUnretained(event)
        }
        let eligible = nativeGestureEvent ? context.gestureAllowed : context.allowed
        guard companion || systemMediaKey || (fnKeyEvent && senders.isEmpty) || !eligible.isDisjoint(with:senders) else {
            count("excluded"); count("excludedType" + String(type.rawValue));
            for sender in senders.prefix(4) { countDynamic("excludedSender", value: String(sender)) }
            if type == .scrollWheel { count("scrollExcluded") }
            if nativeGestureEvent { count("gestureExcluded") }
            rememberLocalPointer(type,event:event,context:context)
            return Unmanaged.passUnretained(event)
        }
        if companion { count("gestureCompanionMatched") }
        if systemMediaKey { count("systemKeyCompanionMatched") }
        if fnKeyEvent && senders.isEmpty { count("fnCompanionMatched") }
        if nativeGestureEvent {
            count("gestureQuartzType" + String(event.type.rawValue))
            count("gestureAppKitType" + String(NSEvent(cgEvent:event)?.type.rawValue ?? 0))
            guard context.gesturesEnabled, let packet = NativeGestureEvent.encode(event), packet.isValid else {
                count("gestureInvalid"); return Unmanaged.passUnretained(event)
            }
            if NativeGestureEvent.isScroll(event) {
                count("nativeScrollForwarded")
                count(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1) < 0 ? "nativeScrollUp" : "nativeScrollDown")
            }
            guard isCurrent(context) else { return Unmanaged.passUnretained(event) }
            count("gestureForwarded"); context.onInput(packet); return nil
        }
        if context.nativeKeyboardEnabled, let packet = NativeKeyboardEvent.encode(event), packet.isValid {
            guard isCurrent(context) else { return Unmanaged.passUnretained(event) }
            count("nativeKeyboardForwarded"); count("nativeKeyboardType" + String(type.rawValue))
            if type == .flagsChanged { count("fnForwarded") }
            context.onInput(packet); return nil
        }
        let packet: InputPacket
        switch type {
        case .keyDown,.keyUp,.flagsChanged:
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if code == 53, event.flags.contains([.maskCommand,.maskAlternate,.maskControl]) {
                abort(context:context,reason:.emergencyReturn,message:"Emergency return to local input")
                return Unmanaged.passUnretained(event)
            }
            let down = type == .flagsChanged ? context.modifierDown(code: code, flags: event.flags) : type == .keyDown
            packet = InputPacket(.key,code:code,down:down,flags:event.flags.rawValue,isRepeat:event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
            count("keyboard")
        case .mouseMoved,.leftMouseDragged,.rightMouseDragged:
            packet = InputPacket(.move,dx:event.getDoubleValueField(.mouseEventDeltaX),dy:event.getDoubleValueField(.mouseEventDeltaY),flags:event.flags.rawValue); count("trackpad")
            // Dropping a Quartz event does not reliably undo the hardware cursor move.
            // Restore only an identified internal-trackpad move. Other mice pass through
            // unchanged and update the anchor; no global disassociation or delta replay.
            if !context.gestureAllowed.isDisjoint(with:senders) {
                guard isCurrent(context) else { return Unmanaged.passUnretained(event) }
                if CGWarpMouseCursorPosition(context.localPointer) == .success { count("localTrackpadPointerRestored") }
                else { count("localTrackpadPointerRestoreFailed") }
            }
        case .leftMouseDown,.leftMouseUp,.rightMouseDown,.rightMouseUp:
            packet = InputPacket(.button,code:(type == .rightMouseDown || type == .rightMouseUp) ? 1 : 0,down:type == .leftMouseDown || type == .rightMouseDown,flags:event.flags.rawValue); count("trackpad")
        case .scrollWheel:
            packet = InputPacket(.scroll,dx:event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2),dy:event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1),flags:event.flags.rawValue); count("trackpad")
            count("scrollMatched")
        default: return Unmanaged.passUnretained(event)
        }
        guard packet.isValid, isCurrent(context) else { return Unmanaged.passUnretained(event) }
        context.onInput(packet); return nil
    }
    deinit { stop() }
}
