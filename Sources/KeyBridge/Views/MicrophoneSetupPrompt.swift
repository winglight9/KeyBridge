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
            if let cancel, !cancel.isEmpty {
                alert.addButton(withTitle: cancel)
            }
            NSApp.activate(ignoringOtherApps: true)
            completion(alert.runModal() == .alertFirstButtonReturn)
        }
    }
}
