import Foundation
import IOKit.pwr_mgt

enum AwakeAssertionMode: String {
    case off
    case systemOnly
    case display
}

/// Holds a power assertion while KeyBridge is connected.
/// `.systemOnly` keeps the Mac awake without blocking display sleep; `.display` also keeps the display awake.
/// Neither mode unlocks the Mac or overrides an explicit lock, lid close, or sleep.
final class AutomaticLockPrevention {
    private var assertionID: IOPMAssertionID = 0
    private(set) var activeMode: AwakeAssertionMode = .off
    var isActive: Bool { activeMode != .off }
    private(set) var lastError = ""

    @discardableResult
    func setMode(_ mode: AwakeAssertionMode) -> Bool {
        if mode == activeMode {
            return true
        }

        if activeMode != .off {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
            activeMode = .off
        }

        guard mode != .off else {
            lastError = ""
            return true
        }

        let assertionType: String
        let reason: String
        switch mode {
        case .off:
            return true
        case .systemOnly:
            assertionType = kIOPMAssertPreventUserIdleSystemSleep
            reason = "KeyBridge keeps the connected Mac awake while allowing display sleep"
        case .display:
            assertionType = kIOPMAssertPreventUserIdleDisplaySleep
            reason = "KeyBridge keeps the connected display awake"
        }

        var identifier: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            assertionType as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &identifier
        )
        guard result == kIOReturnSuccess else {
            lastError = "Unable to prevent automatic sleep (\(result))."
            return false
        }
        assertionID = identifier
        activeMode = mode
        lastError = ""
        return true
    }

    deinit {
        if activeMode != .off {
            IOPMAssertionRelease(assertionID)
        }
    }
}
