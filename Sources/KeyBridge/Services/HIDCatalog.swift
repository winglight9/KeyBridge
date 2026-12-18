import Foundation
import CoreGraphics
import IOKit
import IOKit.hid
import IOKit.hidsystem
import KeyBridgeCore

struct HIDEndpoint {
    enum Kind { case keyboard, trackpad }
    let device: IOHIDDevice
    let kind: Kind
    let product: String
}
enum HIDCatalog {
    static func isInternalTrackpad(builtIn: Bool, product: String, transport: String, page: Int, usage: Int) -> Bool {
        guard builtIn else { return false }
        let lower = product.lowercased()
        if lower.contains("internal keyboard / trackpad") { return true }
        return page == 1 && usage == 2 && transport == "SPI" && lower.contains("trackpad")
    }

    static func isKeyboard(builtIn: Bool, product: String, transport: String, page: Int, usage: Int) -> Bool {
        guard page == 1 && usage == 6 else { return false }
        if builtIn { return true }
        let lower = product.lowercased()
        // Exclude obvious virtual devices and mouse-only receivers exposing secondary keyboard usages.
        if lower.contains("keybridge") || lower.contains("virtual") { return false }
        if transport.lowercased() == "virtual" { return false }
        if lower.contains("mouse") && !lower.contains("keyboard") { return false }
        if lower.contains("trackball") && !lower.contains("keyboard") { return false }
        return true
    }

    static func scan() -> [HIDEndpoint] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [HIDEndpoint] = []
        while true {
            let service = IOIteratorNext(iterator); if service == 0 { break }
            defer { IOObjectRelease(service) }
            guard let device = IOHIDDeviceCreate(kCFAllocatorDefault, service) else { continue }
            let page = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? NSNumber)?.intValue ?? 0
            let usage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsageKey as CFString) as? NSNumber)?.intValue ?? 0
            let product = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "HID device"
            let builtIn = (IOHIDDeviceGetProperty(device, "Built-In" as CFString) as? NSNumber)?.boolValue == true
            let transport = IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String ?? ""
            if isKeyboard(builtIn: builtIn, product: product, transport: transport, page: page, usage: usage) {
                found.append(HIDEndpoint(device: device, kind: .keyboard, product: product))
            }
            if page == 1, usage == 2, isInternalTrackpad(builtIn: builtIn, product: product, transport: transport, page: page, usage: usage) {
                found.append(HIDEndpoint(device: device, kind: .trackpad, product: product))
            }
        }
        return found
    }

    static func senderIdentifiers(internalTrackpadOnly: Bool = false) -> Set<UInt64> {
        var iterator: io_iterator_t = 0
        var identifiers = Set<UInt64>()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        while true {
            let device = IOIteratorNext(iterator); if device == 0 { break }
            defer { IOObjectRelease(device) }
            func property(_ name: String) -> Any? {
                IORegistryEntryCreateCFProperty(device, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            let product = property("Product") as? String ?? ""
            let builtIn = (property("Built-In") as? NSNumber)?.boolValue == true
            let transport = property("Transport") as? String ?? ""
            let page = (property("PrimaryUsagePage") as? NSNumber)?.intValue ?? 0
            let usage = (property("PrimaryUsage") as? NSNumber)?.intValue ?? 0
            let internalDevice = isInternalTrackpad(builtIn: builtIn, product: product, transport: transport, page: page, usage: usage)
            let keyboardDevice = !internalTrackpadOnly && isKeyboard(builtIn: builtIn, product: product, transport: transport, page: page, usage: usage)
            guard internalDevice || keyboardDevice else { continue }
            var id: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(device, &id) == KERN_SUCCESS { identifiers.insert(id) }
            var descendants: io_iterator_t = 0
            if IORegistryEntryCreateIterator(device, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &descendants) == KERN_SUCCESS {
                defer { IOObjectRelease(descendants) }
                while true {
                    let child = IOIteratorNext(descendants); if child == 0 { break }
                    if IORegistryEntryGetRegistryEntryID(child, &id) == KERN_SUCCESS { identifiers.insert(id) }
                    IOObjectRelease(child)
                }
            }
        }
        return identifiers
    }
    static var allowed: Bool { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted }
    static func requestPermission() { _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }
}
