import HardwareKit
import Synchronization

/// Describes the phone for the registry's `IOPlatformExpertDevice` entry (`android.os.Build`).
public struct AndroidPlatform: Sendable, Hashable {
    public var manufacturer: String
    public var model: String
    public var serialNumber: String

    public init(manufacturer: String, model: String, serialNumber: String = "") {
        self.manufacturer = manufacturer
        self.model = model
        self.serialNumber = serialNumber
    }
}

/// Fills a registry from Android's Java services.
///
/// USB devices come from `UsbManager`, which has no change feed an app can use without a
/// receiver, so the backend polls the device list and registers what appeared and removes what left.
public final class AndroidDeviceBackend: HardwareBackend {
    private let platform: AndroidPlatform
    private let usb: any AndroidUSBSource
    private let battery: (any AndroidBatterySource)?
    private let storage: (any AndroidStorageSource)?
    private let pollInterval: Duration
    private let knownPaths = Mutex<Set<String>>([])
    private let knownVolumes = Mutex<Set<String>>([])
    private let monitor = Mutex<Task<Void, Never>?>(nil)

    public init(
        platform: AndroidPlatform,
        usb: any AndroidUSBSource,
        battery: (any AndroidBatterySource)? = nil,
        storage: (any AndroidStorageSource)? = nil,
        pollInterval: Duration = .seconds(2)
    ) {
        self.platform = platform
        self.usb = usb
        self.battery = battery
        self.storage = storage
        self.pollInterval = pollInterval
    }

    deinit {
        monitor.withLock { $0?.cancel() }
    }

    public func populateBaseline(into registry: HardwareRegistry) {
        registry.registerService(
            pathKey: "/platform",
            className: "IOPlatformExpertDevice",
            name: platform.model,
            superclasses: ["IORegistryEntry", "IOService", "IOPlatformExpert", "IOPlatformExpertDevice"],
            properties: [
                "IOPlatformSerialNumber": .string(platform.serialNumber),
                "manufacturer": .data(Array(platform.manufacturer.utf8) + [0]),
                "model": .data(Array(platform.model.utf8) + [0]),
            ],
            parentPathKey: "/"
        )
        refresh(registry)
    }

    public func startMonitoring(into registry: HardwareRegistry) {
        let interval = pollInterval
        monitor.withLock { task in
            guard task == nil else { return }
            task = Task.detached(priority: .utility) { [weak self, weak registry] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: interval) } catch { return }
                    guard let self, let registry else { return }
                    self.refresh(registry)
                }
            }
        }
    }

    func refresh(_ registry: HardwareRegistry) {
        refreshUSB(into: registry)
        refreshBattery(into: registry)
        refreshStorage(into: registry)
    }

    /// Registers the battery as the Linux backend does, under the power plane's root domain.
    func refreshBattery(into registry: HardwareRegistry) {
        guard let battery, let state = battery.battery() else { return }
        registry.registerService(
            pathKey: "/power/root",
            className: "IOPMrootDomain",
            name: "IOPMrootDomain",
            superclasses: ["IORegistryEntry", "IOService", "IOPMrootDomain"],
            properties: ["ExternalConnected": .bool(state.isPluggedIn)],
            parentPathKey: "/platform",
            plane: .power
        )
        registry.registerService(
            pathKey: "/sys/class/power_supply/battery",
            className: "AppleSmartBattery",
            name: "battery",
            superclasses: ["IORegistryEntry", "IOService", "IOPMPowerSource", "AppleSmartBattery"],
            properties: state.properties,
            parentPathKey: "/power/root",
            plane: .power
        )
    }

    /// Registers each storage volume as an `IOMedia` entry and removes the ones that left.
    func refreshStorage(into registry: HardwareRegistry) {
        guard let storage else { return }
        let volumes = storage.volumes()
        let current = Set(volumes.map(\.pathKey))
        for volume in volumes {
            registry.registerService(
                pathKey: volume.pathKey,
                className: "IOMedia",
                name: volume.name,
                superclasses: ["IORegistryEntry", "IOService", "IOMedia"],
                properties: volume.properties,
                parentPathKey: "/platform"
            )
        }
        let gone = knownVolumes.withLock { known -> Set<String> in
            let gone = known.subtracting(current)
            known = current
            return gone
        }
        for path in gone.sorted() { registry.removeService(pathKey: path) }
    }

    /// Registers the devices now attached and removes the ones that left since the last call.
    func refreshUSB(into registry: HardwareRegistry) {
        let devices = usb.devices()
        let current = Set(devices.map(\.pathKey))
        for device in devices {
            registry.registerService(
                pathKey: device.pathKey,
                className: "IOUSBHostDevice",
                name: device.productName ?? device.deviceName,
                superclasses: ["IORegistryEntry", "IOService", "IOUSBDevice", "IOUSBHostDevice"],
                properties: device.properties,
                parentPathKey: "/platform"
            )
        }
        let gone = knownPaths.withLock { known -> Set<String> in
            let gone = known.subtracting(current)
            known = current
            return gone
        }
        for path in gone.sorted() {
            registry.removeService(pathKey: path)
        }
    }
}
