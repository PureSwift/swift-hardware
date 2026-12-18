import Synchronization
import Testing
@testable import HardwareKit
@testable import HardwareKitAndroid

private final class FakeUSB: AndroidUSBSource {
    let current = Mutex<[AndroidUSBDevice]>([])
    func devices() -> [AndroidUSBDevice] { current.withLock { $0 } }
}

private let ipod = AndroidUSBDevice(
    deviceName: "/dev/bus/usb/001/004", vendorID: 0x05AC, productID: 0x1209,
    productName: "iPod", manufacturerName: "Apple Inc.", serialNumber: "ABC123"
)

@Suite("Android device backend")
struct AndroidDeviceBackendTests {
    private func makeRegistry(_ usb: FakeUSB) -> (HardwareRegistry, AndroidDeviceBackend) {
        let backend = AndroidDeviceBackend(
            platform: AndroidPlatform(manufacturer: "Google", model: "Pixel 9"), usb: usb
        )
        return (HardwareRegistry(backend: backend, monitorsChanges: false), backend)
    }

    @Test func listsAttachedUSBDevicesWithTheLinuxPropertyNames() throws {
        let usb = FakeUSB()
        usb.current.withLock { $0 = [ipod] }
        let (registry, _) = makeRegistry(usb)
        let entry = try #require(registry.matchingServices(.matching(className: "IOUSBHostDevice")).first)
        #expect(entry.name == "iPod")
        #expect(entry.property(forKey: "idVendor") == .int(0x05AC))
        #expect(entry.property(forKey: "USB Product ID") == .int(0x1209))
        #expect(entry.property(forKey: "DevicePath") == .string("/dev/bus/usb/001/004"))
        #expect(entry.property(forKey: "USB Serial Number") == .string("ABC123"))
        #expect(entry.property(forKey: "USB Vendor Name") == .string("Apple Inc."))
        #expect(entry.parent()?.className == "IOPlatformExpertDevice")
    }

    @Test func hasAPlatformExpert() throws {
        let (registry, _) = makeRegistry(FakeUSB())
        let platform = try #require(registry.matchingServices(.matching(className: "IOPlatformExpertDevice")).first)
        #expect(platform.name == "Pixel 9")
    }

    @Test func registersAttachedAndRemovesDetachedDevices() {
        let usb = FakeUSB()
        let (registry, backend) = makeRegistry(usb)
        #expect(registry.matchingServices(.matching(className: "IOUSBHostDevice")).isEmpty)

        usb.current.withLock { $0 = [ipod] }
        backend.refreshUSB(into: registry)
        #expect(registry.matchingServices(.matching(className: "IOUSBHostDevice")).count == 1)

        usb.current.withLock { $0 = [] }
        backend.refreshUSB(into: registry)
        #expect(registry.matchingServices(.matching(className: "IOUSBHostDevice")).isEmpty)
    }

    @Test func aDeviceThatGainsItsNameUpdatesInPlace() throws {
        let usb = FakeUSB()
        usb.current.withLock { $0 = [AndroidUSBDevice(deviceName: ipod.deviceName, vendorID: 0x05AC, productID: 0x1209)] }
        let (registry, backend) = makeRegistry(usb)
        usb.current.withLock { $0 = [ipod] }
        backend.refreshUSB(into: registry)
        let entries = registry.matchingServices(.matching(className: "IOUSBHostDevice"))
        #expect(entries.count == 1)
        #expect(entries.first?.property(forKey: "USB Product Name") == .string("iPod"))
    }
}
