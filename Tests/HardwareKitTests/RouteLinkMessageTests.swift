import Testing
@testable import HardwareKit

@Suite("RTNETLINK Link Message Parsing")
struct RouteLinkMessageTests {
    /// Builds a `RTM_NEWLINK` datagram: nlmsghdr + ifinfomsg + IFLA_IFNAME + IFLA_ADDRESS.
    private func linkDatagram(
        type: UInt16,
        ifindex: UInt32,
        flags: UInt32,
        name: String,
        mac: [UInt8]
    ) -> [UInt8] {
        var nameBytes = [UInt8](name.utf8) + [0]
        let nameAttrLength = UInt16(4 + nameBytes.count)
        let namePadding = (Int(nameAttrLength) + 3) & ~3 - Int(nameAttrLength)
        nameBytes += [UInt8](repeating: 0, count: namePadding)

        let macPadding = (4 + mac.count + 3) & ~3 - (4 + mac.count)
        let macPaddingBytes = [UInt8](repeating: 0, count: macPadding)

        let payloadLength = 16 + 4 + nameBytes.count + 4 + mac.count + macPaddingBytes.count
        var data = [UInt8]()
        // nlmsghdr
        append32(&data, UInt32(16 + payloadLength))
        append16(&data, type)
        append16(&data, 0)  // flags
        append32(&data, 0)  // seq
        append32(&data, 0)  // pid
        // ifinfomsg
        data.append(0)  // family
        data.append(0)  // pad
        append16(&data, 1)  // type: ethernet
        append32(&data, ifindex)
        append32(&data, flags)
        append32(&data, 0)  // change mask
        // IFLA_IFNAME
        append16(&data, nameAttrLength)
        append16(&data, 3)
        data += nameBytes
        // IFLA_ADDRESS
        append16(&data, UInt16(4 + mac.count))
        append16(&data, 1)
        data += mac
        data += macPaddingBytes
        return data
    }

    private func append16(_ data: inout [UInt8], _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8(value >> 8))
    }

    private func append32(_ data: inout [UInt8], _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    @Test("Parses RTM_NEWLINK with carrier up")
    func newLink() {
        let data = linkDatagram(
            type: 16, ifindex: 2, flags: 0x1 | 0x10000,
            name: "enp0s3", mac: [0x52, 0x54, 0x00, 0x12, 0x34, 0x56]
        )
        let messages = RouteLinkMessage.parse(data)
        #expect(messages.count == 1)
        let message = messages[0]
        #expect(message.kind == .newLink)
        #expect(message.interfaceIndex == 2)
        #expect(message.interfaceName == "enp0s3")
        #expect(message.macAddress == [0x52, 0x54, 0x00, 0x12, 0x34, 0x56])
        #expect(message.isCarrierUp)
        #expect(message.isAdminUp)
    }

    @Test("Parses RTM_DELLINK")
    func delLink() {
        let data = linkDatagram(
            type: 17, ifindex: 3, flags: 0,
            name: "wlan0", mac: []
        )
        let messages = RouteLinkMessage.parse(data)
        #expect(messages.count == 1)
        #expect(messages[0].kind == .delLink)
        #expect(messages[0].isCarrierUp == false)
    }

    @Test("Skips unrelated message types in a batch")
    func ignoresOtherTypes() {
        // NLMSG_DONE (3) carrying 4 bytes.
        var data = [UInt8]()
        append32(&data, 20)  // len = 16 + 4
        append16(&data, 3)  // NLMSG_DONE
        append16(&data, 0)
        append32(&data, 0)
        append32(&data, 0)
        data += [0, 0, 0, 0]
        #expect(RouteLinkMessage.parse(data).isEmpty)
    }

    #if os(Linux)
    @Test("Monitor updates LinkStatus on live entries")
    func monitorUpdatesCarrier() {
        let registry = HardwareRegistry()
        registry.registerService(
            pathKey: "/net/interface/enp0s3",
            className: "IOEthernetInterface",
            name: "en0",
            properties: ["LinkStatus": .string("Down")]
        )

        let monitor = NetlinkMonitor()
        monitor.apply(
            RouteLinkMessage(
                kind: .newLink, interfaceIndex: 2, interfaceName: "enp0s3",
                macAddress: nil, isCarrierUp: true, isAdminUp: true
            ),
            to: registry
        )

        #expect(
            registry.entry(forPathKey: "/net/interface/enp0s3")?
                .property(forKey: "LinkStatus")?.stringValue == "Up"
        )

        monitor.apply(
            RouteLinkMessage(
                kind: .delLink, interfaceIndex: 2, interfaceName: "enp0s3",
                macAddress: nil, isCarrierUp: false, isAdminUp: false
            ),
            to: registry
        )
        #expect(registry.entry(forPathKey: "/net/interface/enp0s3") == nil)
    }
    #endif
}
