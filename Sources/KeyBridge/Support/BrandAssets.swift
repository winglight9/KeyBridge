import AppKit

enum MenuIconStatus: Equatable {
    case connectedForwarding
    case connectedIdle
    case busy
    case disconnected
}

enum BrandAssets {
    static func menuIcon(active: Bool = false) -> NSImage? {
        menuIcon(status: active ? .connectedForwarding : .disconnected)
    }

    static func menuIcon(status: MenuIconStatus) -> NSImage? {
        let baseImage = Bundle.main.url(forResource: "MenuBar", withExtension: "pdf")
            .flatMap { NSImage(contentsOf: $0) }
            ?? NSImage(systemSymbolName: "keyboard", accessibilityDescription: "KeyBridge")
        let size = NSSize(width: 20, height: 20)
        let image = NSImage(size: size, flipped: false) { rect in
            NSGraphicsContext.saveGraphicsState()
            baseImage?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            NSColor.labelColor.set()
            rect.fill(using: .sourceAtop)
            NSGraphicsContext.restoreGraphicsState()

            NSGraphicsContext.current?.compositingOperation = .sourceOver
            let badgeColor: NSColor
            switch status {
            case .connectedForwarding:
                badgeColor = .systemGreen
            case .connectedIdle:
                badgeColor = .systemTeal
            case .busy:
                badgeColor = .systemOrange
            case .disconnected:
                badgeColor = .systemRed
            }
            badgeColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: 13.5, y: 1.5, width: 5.5, height: 5.5)).fill()
            return true
        }
        image.isTemplate = false
        switch status {
        case .connectedForwarding:
            image.accessibilityDescription = "KeyBridge · Forwarding"
        case .connectedIdle:
            image.accessibilityDescription = "KeyBridge · Connected"
        case .busy:
            image.accessibilityDescription = "KeyBridge · Connecting"
        case .disconnected:
            image.accessibilityDescription = "KeyBridge · Disconnected"
        }
        return image
    }

    static var appIcon: NSImage {
        Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
            .flatMap { NSImage(contentsOf: $0) }
            ?? NSImage(systemSymbolName: "keyboard", accessibilityDescription: "KeyBridge")!
    }
}
