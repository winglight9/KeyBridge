import AppKit

/// Setup appears only following an explicit microphone sharing request.
/// No settings, installer approval, or restart is performed on the user's behalf.
enum MicrophoneSetupPrompt {
    static func show(
        title: String,
        message: String,
        action: String,
        cancel: String? = nil,
        completion: @escaping (Bool) -> Void
    ) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: action)
            let cancelTitle: String
            if let cancel {
                cancelTitle = cancel
            } else if title.isEmpty {
                cancelTitle = Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "取消" : "Cancel"
            } else {
                cancelTitle = title.unicodeScalars.contains { !$0.isASCII } ? "取消" : "Cancel"
            }
            alert.addButton(withTitle: cancelTitle)
            NSApp.activate(ignoringOtherApps: true)
            completion(alert.runModal() == .alertFirstButtonReturn)
        }
    }
}
