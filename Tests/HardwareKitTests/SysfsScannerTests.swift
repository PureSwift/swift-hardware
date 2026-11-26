import Testing
@testable import HardwareKit

@Suite("Sysfs Parsing Helpers")
struct SysfsScannerTests {
    @Test("machine-id hex becomes an IOPlatformUUID-shaped string")
    func machineUUID() {
        #expect(
            SysfsScanner.formatMachineUUID("0123456789abcdef0123456789abcdef")
                == "01234567-89AB-CDEF-0123-456789ABCDEF"
        )
        #expect(
            SysfsScanner.formatMachineUUID("0123456789abcdef0123456789abcde\n")
                == "00000000-0000-0000-0000-000000000000"
        )
        #expect(
            SysfsScanner.formatMachineUUID("")
                == "00000000-0000-0000-0000-000000000000"
        )
    }

    @Test("MAC addresses parse to six bytes")
    func macAddress() {
        #expect(SysfsScanner.parseMACAddress("52:54:00:12:34:56") == [0x52, 0x54, 0x00, 0x12, 0x34, 0x56])
        #expect(SysfsScanner.parseMACAddress("52:54:00:12:34") == nil)
        #expect(SysfsScanner.parseMACAddress("00:00:00:00:00:00") == [0, 0, 0, 0, 0, 0])
    }

    @Test("uevent KEY=VALUE files parse")
    func ueventFiles() {
        let contents = "HID_NAME=Test Keyboard\nHID_ID=0003:0000046D:0000C32B\nPHYS=usb-0000:00:14.0-3/input0\n"
        let fields = SysfsScanner.parseUevent(contents)
        #expect(fields["HID_NAME"] == "Test Keyboard")
        #expect(fields["HID_ID"] == "0003:0000046D:0000C32B")
        #expect(fields["PHYS"] == "usb-0000:00:14.0-3/input0")
        #expect(fields.count == 3)
        #expect(SysfsScanner.parseUevent("garbage").isEmpty)
    }

    @Test("serial base type strips the trailing index")
    func serialBaseTypes() {
        #expect(SysfsScanner.serialBaseType(of: "ttyUSB0") == "ttyUSB")
        #expect(SysfsScanner.serialBaseType(of: "ttyS12") == "ttyS")
        #expect(SysfsScanner.serialBaseType(of: "ttyACM3") == "ttyACM")
        #expect(SysfsScanner.serialBaseType(of: "ttyAMA0") == "ttyAMA")
    }

    @Test("HID bus codes map to transport names")
    func hidBuses() {
        #expect(SysfsScanner.busName(0x01) == "USB")
        #expect(SysfsScanner.busName(0x03) == "Bluetooth")
        #expect(SysfsScanner.busName(0x05) == "I2C")
        #expect(SysfsScanner.busName(0x99) == "Bus153")
    }
}
