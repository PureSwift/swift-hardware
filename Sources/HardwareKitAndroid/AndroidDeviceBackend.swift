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
    private let pollInterval: Duration
    private let knownPaths = Mutex<Set<String>>([])
    private let monitor = Mutex<Task<Void, Never>?>(nil)

    public init(
        platform: AndroidPlatform,
        usb: any AndroidUSBSource,
        pollInterval: Duration = .seconds(2)
    ) {
        self.platform = platform
        self.usb = usb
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
        refreshUSB(into: registry)
    }

    public func startMonitoring(into registry: HardwareRegistry) {
        let interval = pollInterval
        monitor.withLock { task in
            guard task == nil else { return }
            task = Task.detached(priority: .utility) { [weak self, weak registry] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: interval) } catch { return }
                    guard let self, let registry else { return }
                    self.refreshUSB(into: registry)
                }
            }
        }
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
