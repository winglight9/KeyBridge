import Foundation
import IOKit.pwr_mgt

/// Holds a system-sleep power assertion while KeyBridge is connected.
/// Keeps the Mac awake without blocking the screen saver or display sleep,
/// and never unlocks the Mac or overrides an explicit lock, lid close, or sleep.
final class AutomaticLockPrevention {
    private var assertionID: IOPMAssertionID = 0
    private(set) var isActive = false
    private(set) var lastError = ""

    @discardableResult
    func setActive(_ active: Bool) -> Bool {
        if active == isActive {
            return true
        }

        if isActive {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
            isActive = false
        }

        guard active else {
            lastError = ""
            return true
        }

        var identifier: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertPreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "KeyBridge keeps the connected Mac awake while allowing screen saver and display sleep" as CFString,
            &identifier
        )
        guard result == kIOReturnSuccess else {
            lastError = "Unable to prevent automatic sleep (\(result))."
            return false
        }
        assertionID = identifier
        isActive = true
        lastError = ""
        return true
    }

    deinit {
        if isActive {
            IOPMAssertionRelease(assertionID)
        }
    }
}
