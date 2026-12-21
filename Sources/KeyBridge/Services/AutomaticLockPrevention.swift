import AppKit
import Foundation
import IOKit.pwr_mgt

struct LockScreenRiskReport: Equatable {
    let hasRisk: Bool
    let reasonsEnglish: [String]
    let reasonsChinese: [String]
}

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

    static func inspectLockScreenRisk() -> LockScreenRiskReport {
        let screenLockOn: Bool = {
            guard let output = runReadOnlyProcess("/usr/sbin/sysadminctl", ["-screenLock", "status"]) else {
                return false
            }
            let combined = (output.stdout + "\n" + output.stderr).lowercased()
            return combined.contains("screenlock is on")
        }()

        let displaySleepMinutes: Int = {
            guard let output = runReadOnlyProcess("/usr/bin/pmset", ["-g"]) else {
                return 0
            }
            for line in output.stdout.split(whereSeparator: \.isNewline) {
                let tokens = line.split(whereSeparator: \.isWhitespace)
                if let index = tokens.firstIndex(where: { $0.lowercased() == "displaysleep" }),
                   tokens.indices.contains(index + 1),
                   let value = Int(tokens[index + 1]) {
                    return value
                }
            }
            return 0
        }()

        let screenSaverIdleSeconds: Int = {
            guard let output = runReadOnlyProcess("/usr/bin/defaults", ["-currentHost", "read", "com.apple.screensaver", "idleTime"]) else {
                return 0
            }
            return Int(output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }()

        let autoLogoutDelay: Int = {
            guard let plist = NSDictionary(contentsOfFile: "/Library/Preferences/.GlobalPreferences.plist"),
                  let value = plist["com.apple.autologout.AutoLogoutDelay"] as? NSNumber else {
                return 0
            }
            return value.intValue
        }()

        var reasonsEn: [String] = []
        var reasonsZh: [String] = []

        if screenLockOn && (displaySleepMinutes > 0 || screenSaverIdleSeconds > 0) {
            reasonsEn.append("Screen lock activates after display sleep or screen saver")
            reasonsZh.append("系统已开启息屏或屏保后自动锁屏")
        }
        if autoLogoutDelay > 0 {
            reasonsEn.append("macOS automatic logout is enabled")
            reasonsZh.append("系统已开启闲置自动注销")
        }

        return LockScreenRiskReport(
            hasRisk: !reasonsEn.isEmpty,
            reasonsEnglish: reasonsEn,
            reasonsChinese: reasonsZh
        )
    }

    static func openLockScreenSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func runReadOnlyProcess(_ executable: String, _ arguments: [String]) -> (stdout: String, stderr: String)? {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return nil
        }

        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""
        return (stdout, stderr)
    }
}
