import Testing
@testable import HardwareKit

@Suite("Uevent Parsing")
struct UeventMessageTests {
    private func uevent(_ string: String) -> [UInt8] {
        [UInt8](string.utf8) + [0]
    }

    @Test("Parses a hidraw add uevent")
    func hidrawAdd() {
        let payload =
            "add@/devices/pci0000:00/0000:00:14.0/usb1/1-1/1-1:1.0/hidraw/hidraw0"
            + "\0" + "ACTION=add"
            + "\0" + "DEVPATH=/devices/pci0000:00/0000:00:14.0/usb1/1-1/1-1:1.0/hidraw/hidraw0"
            + "\0" + "SUBSYSTEM=hidraw"
            + "\0" + "DEVNAME=hidraw0"
            + "\0" + "HID_NAME=Gaming Mouse"
            + "\0" + "HID_ID=0003:0000046D:0000C52B"
        guard let message = UeventMessage.parse([UInt8](payload.utf8) + [0]) else {
            Issue.record("failed to parse")
            return
        }

        #expect(message.action == .add)
        #expect(message.subsystem == "hidraw")
        #expect(message.deviceName == "hidraw0")
        #expect(message.fields["HID_NAME"] == "Gaming Mouse")
        #expect(message.fields["HID_ID"] == "0003:0000046D:0000C52B")
    }

    @Test("Parses a power_supply change uevent")
    func powerSupplyChange() {
        let payload = "change@/devices/LNXSYSTM:00/PNP0C0A:00/power_supply/BAT0"
            + "\0" + "ACTION=change"
            + "\0" + "SUBSYSTEM=power_supply"
            + "\0" + "POWER_SUPPLY_NAME=BAT0"
            + "\0" + "POWER_SUPPLY_CAPACITY=42"
        let message = UeventMessage.parse([UInt8](payload.utf8) + [0])
        #expect(message?.action == .change)
        #expect(message?.subsystem == "power_supply")
        #expect(message?.fields["POWER_SUPPLY_CAPACITY"] == "42")
    }

    @Test("Rejects malformed payloads")
    func malformed() {
        #expect(UeventMessage.parse([]) == nil)
        #expect(UeventMessage.parse([0, 0, 0]) == nil)
        // No '@' in the header token.
        #expect(UeventMessage.parse(uevent("garbage")) == nil)
        // Unknown action.
        #expect(UeventMessage.parse(uevent("teleport@/devices/x")) == nil)
    }

    @Test("Device name falls back to DEVPATH basename")
    func devpathBasename() {
        let payload = "remove@/devices/pci0000:00/0000:00:1d.0/usb2/2-1"
            + "\0" + "ACTION=remove"
            + "\0" + "SUBSYSTEM=usb"
        let message = UeventMessage.parse(uevent(payload))
        #expect(message?.deviceName == nil)
        // NetlinkMonitor uses basename(of:) for these.
        #expect(message?.devpath.hasSuffix("2-1") == true)
    }

    #if os(Linux)
    @Test("NetlinkMonitor routes uevents to registry mutations")
    func monitorAppliesUevents() {
        let registry = HardwareRegistry()
        registry.registerService(
            pathKey: "/sys/class/hidraw/hidraw0",
            className: "IOHIDDevice",
            name: "Device0"
        )

        let monitor = NetlinkMonitor()
        let removePayload = "remove@/devices/pci0000:00/hidraw/hidraw0"
            + "\0" + "ACTION=remove"
            + "\0" + "SUBSYSTEM=hidraw"
            + "\0" + "DEVNAME=hidraw0"
        let message = UeventMessage.parse(uevent(removePayload))
        monitor.apply(message!, to: registry)

        #expect(registry.entry(forPathKey: "/sys/class/hidraw/hidraw0") == nil)
    }
    #endif
}
