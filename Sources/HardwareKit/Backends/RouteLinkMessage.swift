import Foundation

/// A link notification from `NETLINK_ROUTE` (`RTM_NEWLINK` / `RTM_DELLINK`).
public struct RouteLinkMessage: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case newLink
        case delLink
    }

    public let kind: Kind
    public let interfaceIndex: UInt32
    public let interfaceName: String
    public let macAddress: [UInt8]?
    /// Link-layer is up (`IFF_LOWER_UP`) — i.e. carrier / cable connected.
    public let isCarrierUp: Bool
    /// Admin state (`IFF_UP`).
    public let isAdminUp: Bool

    public init(
        kind: Kind,
        interfaceIndex: UInt32,
        interfaceName: String,
        macAddress: [UInt8]?,
        isCarrierUp: Bool,
        isAdminUp: Bool
    ) {
        self.kind = kind
        self.interfaceIndex = interfaceIndex
        self.interfaceName = interfaceName
        self.macAddress = macAddress
        self.isCarrierUp = isCarrierUp
        self.isAdminUp = isAdminUp
    }
}

enum NetlinkConstants {
    /// `nlmsghdr.nlmsg_len` (4) + `nlmsg_type` (2) + `nlmsg_flags` (2) + `nlmsg_seq` (4) + `nlmsg_pid` (4)
    static let netlinkMessageHeaderSize = 16
    static let rtmNewLink: UInt16 = 16
    static let rtmDelLink: UInt16 = 17
    /// `sizeof(struct ifinfomsg)`: family(1) + pad(1) + type(2) + ifindex(4) + flags(4) + change(4)
    static let ifinfoMessageSize = 16

    static let iflaAddress: UInt16 = 1
    static let iflaIfName: UInt16 = 3

    static let iffUp: UInt32 = 0x1
    static let iffLowerUp: UInt32 = 0x10000
}

extension RouteLinkMessage {
    /// Parses a `NETLINK_ROUTE` datagram into zero or more link messages.
    /// Ignores acknowledgements, errors, and unrelated message types.
    public static func parse(_ data: [UInt8]) -> [RouteLinkMessage] {
        var messages: [RouteLinkMessage] = []
        var offset = 0

        while offset + NetlinkConstants.netlinkMessageHeaderSize <= data.count {
            let length = UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
            let messageStart = offset
            offset += NetlinkConstants.netlinkMessageHeaderSize

            guard length >= NetlinkConstants.netlinkMessageHeaderSize,
                Int(length) <= data.count - messageStart else { break }
            let bodyEnd = messageStart + Int(length)

            let messageType = UInt16(data[messageStart + 4]) | (UInt16(data[messageStart + 5]) << 8)
            let kind: Kind
            switch messageType {
            case NetlinkConstants.rtmNewLink: kind = .newLink
            case NetlinkConstants.rtmDelLink: kind = .delLink
            default:
                offset = bodyEnd
                continue
            }

            guard offset + NetlinkConstants.ifinfoMessageSize <= bodyEnd else {
                offset = bodyEnd
                continue
            }

            // struct ifinfomsg: skip family (1) + pad (1) + type (2).
            let ifindex = UInt32(data[offset + 4]) | (UInt32(data[offset + 5]) << 8)
                | (UInt32(data[offset + 6]) << 16) | (UInt32(data[offset + 7]) << 24)
            let flags = UInt32(data[offset + 8]) | (UInt32(data[offset + 9]) << 8)
                | (UInt32(data[offset + 10]) << 16) | (UInt32(data[offset + 11]) << 24)
            var attributeOffset = offset + NetlinkConstants.ifinfoMessageSize
            offset = bodyEnd

            // Parse rtattrs.
            var interfaceName = ""
            var macAddress: [UInt8]? = nil
            while attributeOffset + 4 <= bodyEnd {
                let attrLength = Int(UInt16(data[attributeOffset]) | (UInt16(data[attributeOffset + 1]) << 8))
                let attrType = UInt16(data[attributeOffset + 2]) | (UInt16(data[attributeOffset + 3]) << 8)
                guard attrLength >= 4, attributeOffset + attrLength <= bodyEnd else { break }
                let payload = data[(attributeOffset + 4)..<(attributeOffset + attrLength)]
                switch attrType {
                case NetlinkConstants.iflaIfName:
                    interfaceName = String(decoding: payload.prefix { $0 != 0 }, as: UTF8.self)
                case NetlinkConstants.iflaAddress where !payload.isEmpty:
                    macAddress = Array(payload)
                default:
                    break
                }
                // rtattrs are aligned to 4 bytes.
                attributeOffset += (attrLength + 3) & ~3
            }

            guard !interfaceName.isEmpty else { continue }

            messages.append(RouteLinkMessage(
                kind: kind,
                interfaceIndex: ifindex,
                interfaceName: interfaceName,
                macAddress: macAddress,
                isCarrierUp: flags & NetlinkConstants.iffLowerUp != 0,
                isAdminUp: flags & NetlinkConstants.iffUp != 0
            ))
        }

        return messages
    }
}
