import AppKit
import ApplicationServices
import KeyBridgeCore

final class InputInjector {
    private static let modifierKeyCodes: Set<Int> = [54,55,56,57,58,59,60,61,62,63]
    private static let modifierReleaseMasks: [(CGEventFlags, Int, Int?)] = [
        (.maskShift, 56, 60),
        (.maskControl, 59, 62),
        (.maskAlternate, 58, 61),
        (.maskCommand, 55, 54),
        (.maskSecondaryFn, 63, nil)
    ]
    private static func mouseEvent(for code: Int, down: Bool) -> (CGEventType, CGMouseButton) {
        switch code {
        case 1: return (down ? .rightMouseDown : .rightMouseUp, .right)
        case 2: return (down ? .otherMouseDown : .otherMouseUp, .center)
        default: return (down ? .leftMouseDown : .leftMouseUp, .left)
        }
    }
    private var keys = Set<Int>()
    private var buttons = Set<Int>()
    private let source = CGEventSource(stateID: .privateState)
    private var scrollX = 0.0, scrollY = 0.0
    private var lastClick = 0.0
    private var lastPoint = CGPoint.zero
    private var lastButton: Int32?
    private var clickCount: Int64 = 1
    private var flags = CGEventFlags()
    private var lastNativeKeys: [Int:CGEvent] = [:]
    private var lastNativeGestures: [UInt32:CGEvent] = [:]
    private var cursor: CGPoint?
    private var postedPositions: [CGPoint] = []
    private var lastMoveAt = 0.0
    private var displayBounds: [CGRect] = []
    private var displayBoundsAt = 0.0
    private(set) var statistics: [String:Int] = [:]
    static var allowed: Bool { AXIsProcessTrusted() }
    static func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
    func apply(_ packet: InputPacket) {
        guard Self.allowed, packet.isValid else { return }
        statistics[packet.kind.rawValue, default: 0] += 1
        switch packet.kind {
        case .key:
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(packet.code), keyDown: packet.down) else { return }
            if Self.modifierKeyCodes.contains(packet.code) { event.type = .flagsChanged }
            flags = CGEventFlags(rawValue: packet.flags); event.flags = flags
            event.setIntegerValueField(.keyboardEventAutorepeat, value: packet.isRepeat ? 1 : 0)
            if packet.down { keys.insert(packet.code) } else { keys.remove(packet.code) }
            post(event, at: .cghidEventTap)
        case .move:
            let old = currentPointer()
            let point = clamp(CGPoint(x: old.x + packet.dx, y: old.y + packet.dy))
            cursor = point; lastMoveAt = ProcessInfo.processInfo.systemUptime
            postedPositions.append(point)
            if postedPositions.count > 64 { postedPositions.removeFirst(postedPositions.count - 64) }
            let type: CGEventType = buttons.contains(0) ? .leftMouseDragged : buttons.contains(1) ? .rightMouseDragged : buttons.contains(2) ? .otherMouseDragged : .mouseMoved
            let mouseButton: CGMouseButton = buttons.contains(0) ? .left : buttons.contains(1) ? .right : buttons.contains(2) ? .center : .left
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: mouseButton)
            event?.setIntegerValueField(.mouseEventDeltaX, value: Int64(packet.dx.rounded()))
            event?.setIntegerValueField(.mouseEventDeltaY, value: Int64(packet.dy.rounded()))
            event?.flags = flags
            post(event, at: .cghidEventTap)
        case .button:
            let point = currentPointer()
            let button = Int32(packet.code)
            let (type, mouseButton) = Self.mouseEvent(for: packet.code, down: packet.down)
            if packet.down {
                let now = ProcessInfo.processInfo.systemUptime
                clickCount = lastButton == button && now - lastClick < NSEvent.doubleClickInterval && hypot(point.x-lastPoint.x, point.y-lastPoint.y) < 5 ? min(3, clickCount + 1) : 1
                lastClick = now; lastPoint = point; lastButton = button; buttons.insert(packet.code)
            } else { buttons.remove(packet.code) }
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: mouseButton)
            event?.flags = flags; event?.setIntegerValueField(.mouseEventClickState, value: clickCount); post(event, at: .cghidEventTap)
        case .scroll:
            scrollX += packet.dx; scrollY += packet.dy
            let x = Int32(scrollX), y = Int32(scrollY); scrollX -= Double(x); scrollY -= Double(y)
            guard x != 0 || y != 0 else { return }
            let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0)
            event?.flags = flags; event?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1); post(event, at: .cghidEventTap)
        case .nativeKey:
            guard let data = packet.nativeEvent, let event = NativeKeyboardEvent.decode(data) else { return }
            flags = event.flags
            let key = NativeKeyboardEvent.key(event)
            lastNativeKeys[key] = NativeKeyboardEvent.isDown(event) ? event : nil
            postNativeKey(event)
        case .gesture:
            guard let bytes = packet.nativeEvent, let event = NativeGestureEvent.decode(bytes) else { return }
            if NativeGestureEvent.isScroll(event) {
                postNativeScroll(event)
                return
            }
            statistics["gestureAppKitType" + String(NSEvent(cgEvent:event)?.type.rawValue ?? 0), default:0] += 1
            postNativeGesture(event)
            statistics["gestureQuartzType" + String(event.type.rawValue), default:0] += 1
            lastNativeGestures[event.type.rawValue] = NativeGestureEvent.isComplete(event) ? nil : event
        }
    }
    func releaseAll() {
        let heldGestures = lastNativeGestures.keys.sorted().compactMap { lastNativeGestures[$0] }
        let heldNativeKeys = lastNativeKeys.keys.sorted().compactMap { lastNativeKeys[$0] }
        let heldKeys = keys.sorted()
        let heldKeySet = Set(heldKeys)
        let heldButtons = buttons.sorted()
        let heldFlags = flags
        let releasePoint = CGEvent(source: nil)?.location ?? cursor ?? .zero
        lastNativeKeys.removeAll()
        lastNativeGestures.removeAll()
        keys.removeAll(); buttons.removeAll(); scrollX = 0; scrollY = 0; flags = []
        lastButton = nil; clickCount = 1
        cursor = nil; postedPositions.removeAll(); lastMoveAt = 0
        guard Self.allowed else { return }
        for event in heldGestures {
            if let cancellation = NativeGestureEvent.cancelledCopy(of: event) {
                postNativeGesture(cancellation)
            }
        }
        for event in heldNativeKeys {
            if let released = NativeKeyboardEvent.releasedCopy(event) { postNativeKey(released) }
        }
        for key in heldKeys { postSyntheticKeyRelease(key) }
        for (mask, primary, secondary) in Self.modifierReleaseMasks {
            guard heldFlags.contains(mask),
                  !heldKeySet.contains(primary),
                  secondary.map({ !heldKeySet.contains($0) }) ?? true else { continue }
            postSyntheticKeyRelease(primary)
        }
        for button in heldButtons { postSyntheticButtonRelease(button, at: releasePoint) }
    }
    private func postSyntheticKeyRelease(_ code: Int) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false) else { return }
        if Self.modifierKeyCodes.contains(code) { event.type = .flagsChanged }
        event.flags = []
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        post(event, at: .cghidEventTap)
    }
    private func postSyntheticButtonRelease(_ code: Int, at point: CGPoint) {
        let (type, mouseButton) = Self.mouseEvent(for: code, down: false)
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: mouseButton)
        event?.flags = []
        event?.setIntegerValueField(.mouseEventClickState, value: 1)
        post(event, at: .cghidEventTap)
    }
    /// Mark every replay, including releases, before it reaches other event taps.
    /// Another remote-control app can replace this metadata, so this is not a
    /// guarantee against a loop spanning a separate remote-control connection.
    private func post(_ event: CGEvent?, at tap: CGEventTapLocation) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData, value:NativeGestureEvent.replayMarker)
        event.post(tap:tap)
    }
    private func postNativeKey(_ event: CGEvent) {
        let current = CGEvent(source:nil)
        NativeGestureEvent.prepareForReplay(event,source:source,at:current?.location ?? .zero,timestamp:current?.timestamp ?? 0)
        post(event, at:.cghidEventTap)
        statistics["nativeKeyboardPosted", default:0] += 1
        if event.type == .flagsChanged { statistics["fnPosted", default:0] += 1 }
    }
    private func postNativeGesture(_ event: CGEvent) {
        let current = CGEvent(source:nil)
        NativeGestureEvent.prepareForReplay(event,source:source,at:current?.location ?? .zero,timestamp:current?.timestamp ?? 0)
        // Quartz gesture payloads are already interpreted events; replay at the session layer.
        post(event, at:.cgSessionEventTap)
        statistics["gesturePosted", default:0] += 1
    }
    private func postNativeScroll(_ event: CGEvent) {
        let current = CGEvent(source:nil)
        NativeGestureEvent.prepareForReplay(event,source:source,at:current?.location ?? .zero,timestamp:current?.timestamp ?? 0)
        // Preserve the complete continuous-scroll event, including the source Mac's
        // direction-inverted flag, phases and momentum fields.
        post(event, at:.cghidEventTap)
        statistics["nativeScrollPosted", default:0] += 1
        statistics[event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1) < 0 ? "nativeScrollUp" : "nativeScrollDown", default:0] += 1
    }
    private func currentPointer() -> CGPoint {
        let actual = CGEvent(source:nil)?.location ?? cursor ?? .zero
        let now = ProcessInfo.processInfo.systemUptime
        // CGEvent.post is asynchronous. Do not restart each delta from a stale cursor sample.
        // A position outside our recent posts belongs to the independent local mouse.
        let ourPosition = postedPositions.contains { hypot($0.x-actual.x, $0.y-actual.y) < 1 }
        if cursor == nil || now-lastMoveAt > 0.1 || !ourPosition {
            cursor = actual; postedPositions = [actual]
        }
        return cursor ?? actual
    }
    private func clamp(_ point: CGPoint) -> CGPoint {
        let now = ProcessInfo.processInfo.systemUptime
        if displayBounds.isEmpty || now-displayBoundsAt >= 2 { refreshDisplayBounds(); displayBoundsAt = now }
        let bounds = displayBounds
        if bounds.contains(where: { $0.contains(point) }) { return point }
        return bounds.map { rect in CGPoint(x: max(rect.minX, min(rect.maxX - 1, point.x)), y: max(rect.minY, min(rect.maxY - 1, point.y))) }
            .min { hypot($0.x-point.x,$0.y-point.y) < hypot($1.x-point.x,$1.y-point.y) } ?? point
    }
    private func refreshDisplayBounds() {
        var displays = [CGDirectDisplayID](repeating: 0, count: 32); var count: UInt32 = 0
        guard CGGetActiveDisplayList(32, &displays, &count) == .success else { return }
        displayBounds = displays.prefix(Int(count)).map(CGDisplayBounds)
    }
}
