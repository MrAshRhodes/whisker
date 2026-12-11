import Foundation
import OSLog
import WhiskerCore

enum Log {
    static let app = Logger(subsystem: WhiskerInfo.bundleIdentifier, category: "app")
    static let events = Logger(subsystem: WhiskerInfo.bundleIdentifier, category: "events")
    static let settings = Logger(subsystem: WhiskerInfo.bundleIdentifier, category: "settings")
    static let devices = Logger(subsystem: WhiskerInfo.bundleIdentifier, category: "devices")
    static let pointer = Logger(subsystem: WhiskerInfo.bundleIdentifier, category: "pointer")
    static let permissions = Logger(subsystem: WhiskerInfo.bundleIdentifier, category: "permissions")

    /// A device id as it may be logged: `vendor:product`, and `+serial` when the id carried a serial number. The
    /// serial number is a permanent hardware identifier, so it never reaches the log.
    static func deviceLabel(_ id: String) -> String {
        guard let identity = DeviceIdentity(id: id) else { return "unrecognised device" }
        let base = String(format: "%04x:%04x", identity.vendorID & 0xFFFF, identity.productID & 0xFFFF)
        return identity.serial == nil ? base : base + "+serial"
    }

    /// Text from a settings repair, with the serial number taken out of any `devices[vendor:product:serial]` path.
    static func redactingDeviceSerials(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"devices\[([0-9A-Fa-f]{4}:[0-9A-Fa-f]{4}):[^\]]+\]"#, with: "devices[$1+serial]", options: .regularExpression
        )
    }
}
