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

private final class FakeBattery: AndroidBatterySource {
    let current = Mutex<AndroidBattery?>(AndroidBattery(percentage: 80, isCharging: true, isPluggedIn: true))
    func battery() -> AndroidBattery? { current.withLock { $0 } }
}

private final class FakeStorage: AndroidStorageSource {
    let current = Mutex<[AndroidStorageVolume]>([])
    func volumes() -> [AndroidStorageVolume] { current.withLock { $0 } }
}

@Suite("Android power and storage")
struct AndroidPowerStorageTests {
    private let platform = AndroidPlatform(manufacturer: "Google", model: "Pixel 9")

    @Test func theBatteryIsAPowerSourceLikeLinuxsIs() throws {
        let backend = AndroidDeviceBackend(platform: platform, usb: FakeUSB(), battery: FakeBattery())
        let registry = HardwareRegistry(backend: backend, monitorsChanges: false)
        let sources = PowerManagement.currentPowerSources(in: registry)
        let source = try #require(sources.first)
        #expect(source.currentCapacity == 80)
        #expect(source.maxCapacity == 100)
        #expect(source.isCharging)
        #expect(source.externalConnected)
    }

    @Test func aPhoneWithoutABatteryHasNoPowerSource() {
        let battery = FakeBattery()
        battery.current.withLock { $0 = nil }
        let backend = AndroidDeviceBackend(platform: platform, usb: FakeUSB(), battery: battery)
        let registry = HardwareRegistry(backend: backend, monitorsChanges: false)
        #expect(PowerManagement.currentPowerSources(in: registry).isEmpty)
    }

    @Test func storageVolumesComeAndGo() throws {
        let storage = FakeStorage()
        storage.current.withLock { $0 = [
            AndroidStorageVolume(directory: "/storage/emulated/0", isPrimary: true, isEmulated: true),
            AndroidStorageVolume(directory: "/storage/1234-ABCD", uuid: "1234-ABCD", isRemovable: true),
        ] }
        let backend = AndroidDeviceBackend(platform: platform, usb: FakeUSB(), storage: storage)
        let registry = HardwareRegistry(backend: backend, monitorsChanges: false)
        let media = registry.matchingServices(.matching(className: "IOMedia"))
        #expect(media.count == 2)
        let card = try #require(media.first { $0.property(forKey: "UUID") == .string("1234-ABCD") })
        #expect(card.property(forKey: "Removable") == .bool(true))
        #expect(card.property(forKey: "Mount Point") == .string("/storage/1234-ABCD"))

        storage.current.withLock { $0.removeLast() }
        backend.refreshStorage(into: registry)
        #expect(registry.matchingServices(.matching(className: "IOMedia")).count == 1)
    }
}

private final class FakeNetwork: AndroidNetworkSource {
    let current = Mutex<[AndroidNetworkInterface]>([])
    func interfaces() -> [AndroidNetworkInterface] { current.withLock { $0 } }
}

private final class FakeInput: AndroidInputSource {
    let current = Mutex<[AndroidInputDevice]>([])
    func devices() -> [AndroidInputDevice] { current.withLock { $0 } }
}

@Suite("Android network and input")
struct AndroidNetworkInputTests {
    private let platform = AndroidPlatform(manufacturer: "Google", model: "Pixel 9")

    @Test func wifiIsEn0AndLoopbackIsLeftOut() throws {
        let network = FakeNetwork()
        network.current.withLock { $0 = [
            AndroidNetworkInterface(name: "lo", isUp: true, isLoopback: true),
            AndroidNetworkInterface(name: "rmnet_data0", isUp: true),
            AndroidNetworkInterface(name: "wlan0", isUp: true),
            AndroidNetworkInterface(name: "dummy0", isUp: false),
        ] }
        let backend = AndroidDeviceBackend(platform: platform, usb: FakeUSB(), network: network)
        let registry = HardwareRegistry(backend: backend, monitorsChanges: false)
        let interfaces = registry.matchingServices(.matching(className: "IONetworkInterface"))
        #expect(interfaces.count == 2)
        let wifi = try #require(registry.entry(forPathKey: "/net/interface/wlan0"))
        #expect(wifi.className == "IO80211Interface")
        #expect(wifi.property(forKey: "BSD Name") == .string("en0"))
        #expect(wifi.property(forKey: "LinkStatus") == .string("Up"))
        #expect(registry.entry(forPathKey: "/net/interface/lo") == nil)

        network.current.withLock { $0.removeAll { $0.name == "wlan0" } }
        backend.refreshNetwork(into: registry)
        #expect(registry.entry(forPathKey: "/net/interface/wlan0") == nil)
        #expect(registry.entry(forPathKey: "/net/controller/wlan0") == nil)
    }

    @Test func inputDevicesAreHIDDevicesWithoutTheVirtualOnes() throws {
        let input = FakeInput()
        input.current.withLock { $0 = [
            AndroidInputDevice(id: 3, name: "Magic Keyboard", vendorID: 0x05AC, productID: 0x029C, isExternal: true, descriptor: "abc"),
            AndroidInputDevice(id: -1, name: "Virtual", isVirtual: true),
        ] }
        let backend = AndroidDeviceBackend(platform: platform, usb: FakeUSB(), input: input)
        let registry = HardwareRegistry(backend: backend, monitorsChanges: false)
        let devices = registry.matchingServices(.matching(className: "IOHIDDevice"))
        let keyboard = try #require(devices.first)
        #expect(devices.count == 1)
        #expect(keyboard.property(forKey: "Product") == .string("Magic Keyboard"))
        #expect(keyboard.property(forKey: "VendorID") == .int(0x05AC))
        #expect(keyboard.property(forKey: "Transport") == .string("USB"))
    }

    @Test func refreshNowPicksUpANewDeviceAtOnce() {
        let usb = FakeUSB()
        let backend = AndroidDeviceBackend(platform: platform, usb: usb)
        let registry = HardwareRegistry(backend: backend, monitorsChanges: false)
        usb.current.withLock { $0 = [ipod] }
        backend.refreshNow()
        #expect(registry.matchingServices(.matching(className: "IOUSBHostDevice")).count == 1)
    }
}
