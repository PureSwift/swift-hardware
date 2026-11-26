import Foundation

/// A kernel `NETLINK_KOBJECT_UEVENT` message.
///
/// Payload format (null-terminated strings):
///
///     add@/devices/pci0000:00/0000:00:14.0/usb1/1-1/1-1:1.0/hidraw/hidraw0
///     ACTION=add
///     DEVPATH=/devices/pci0000:00/.../hidraw/hidraw0
///     SUBSYSTEM=hidraw
///     DEVNAME=hidraw0
///     HID_NAME=...
public struct UeventMessage: Sendable, Equatable {
    public enum Action: String, Sendable {
        case add
        case remove
        case change
        case move
        case online
        case offline
        case bind
        case unbind
    }

    public let action: Action
    public let devpath: String
    public let subsystem: String?
    /// All `KEY=VALUE` fields after the `ACTION@DEVPATH` prefix (`DEVNAME`, `HID_NAME`, …).
    public let fields: [String: String]

    public init(
        action: Action,
        devpath: String,
        subsystem: String?,
        fields: [String: String] = [:]
    ) {
        self.action = action
        self.devpath = devpath
        self.subsystem = subsystem
        self.fields = fields
    }

    /// The device node basename (`DEVNAME`), e.g. `hidraw0`, `ttyUSB0`.
    public var deviceName: String? {
        fields["DEVNAME"]
    }

    /// Parses one netlink datagram. Returns nil for non-uevent or malformed payloads.
    public static func parse(_ data: [UInt8]) -> UeventMessage? {
        guard !data.isEmpty else { return nil }

        // Split on NUL terminators, dropping the trailing empty slice.
        var tokens: [String] = []
        var start = data.startIndex
        var index = data.startIndex
        while index < data.endIndex {
            if data[index] == 0 {
                if index > start {
                    tokens.append(String(decoding: data[start..<index], as: UTF8.self))
                }
                start = data.index(after: index)
            }
            index = data.index(after: index)
        }
        if start < data.endIndex {
            tokens.append(String(decoding: data[start...], as: UTF8.self))
        }
        guard let header = tokens.first else { return nil }

        // Header: "ACTION@DEVPATH"
        guard let at = header.firstIndex(of: "@") else { return nil }
        let actionName = String(header[..<at])
        let devpath = String(header[header.index(after: at)...])
        guard let action = Action(rawValue: actionName), !devpath.isEmpty else { return nil }

        var fields: [String: String] = [:]
        for token in tokens.dropFirst() {
            guard let equals = token.firstIndex(of: "=") else { continue }
            let key = String(token[..<equals])
            let value = String(token[token.index(after: equals)...])
            guard !key.isEmpty else { continue }
            fields[key] = value
        }

        return UeventMessage(
            action: action,
            devpath: devpath,
            subsystem: fields["SUBSYSTEM"],
            fields: fields
        )
    }
}
