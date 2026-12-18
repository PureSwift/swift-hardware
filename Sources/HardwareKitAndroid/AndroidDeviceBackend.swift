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
    private let network: (any AndroidNetworkSource)?
    private let input: (any AndroidInputSource)?
    private let pollInterval: Duration
    private let knownPaths = Mutex<Set<String>>([])
    private let knownVolumes = Mutex<Set<String>>([])
    private let knownInterfaces = Mutex<Set<String>>([])
    private let knownInputs = Mutex<Set<String>>([])
    private let registries = Mutex<[Weak]>([])

    private struct Weak { weak var registry: HardwareRegistry? }
    private let monitor = Mutex<Task<Void, Never>?>(nil)

    public init(
        platform: AndroidPlatform,
        usb: any AndroidUSBSource,
        battery: (any AndroidBatterySource)? = nil,
        storage: (any AndroidStorageSource)? = nil,
        network: (any AndroidNetworkSource)? = nil,
        input: (any AndroidInputSource)? = nil,
        pollInterval: Duration = .seconds(2)
    ) {
        self.platform = platform
        self.usb = usb
        self.battery = battery
        self.storage = storage
        self.network = network
        self.input = input
        self.pollInterval = pollInterval
    }

    deinit {
        monitor.withLock { $0?.cancel() }
    }

    public func populateBaseline(into registry: HardwareRegistry) {
        registries.withLock { $0.append(Weak(registry: registry)) }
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
        refreshNetwork(into: registry)
        refreshInput(into: registry)
    }

    /// Looks at the devices now, without waiting for the next poll. An app's own
    /// `BroadcastReceiver` for `ACTION_USB_DEVICE_ATTACHED` and `ACTION_USB_DEVICE_DETACHED`
    /// calls this through `HardwareKitAndroid.refresh()`.
    public func refreshNow() {
        let live = registries.withLock { all -> [HardwareRegistry] in
            all.removeAll { $0.registry == nil }
            return all.compactMap(\.registry)
        }
        for registry in live { refresh(registry) }
    }

    /// Registers each Ethernet-like interface as a controller and interface pair, as the Linux
    /// backend does, numbering them `en0`, `en1`, … with Wi-Fi first.
    func refreshNetwork(into registry: HardwareRegistry) {
        guard let network else { return }
        let ports = network.interfaces().filter(\.isPort)
            .sorted { ($0.isWireless ? 0 : 1, $0.name) < ($1.isWireless ? 0 : 1, $1.name) }
        for port in ports {
            let controllerPath = "/net/controller/\(port.name)"
            let bsdName = registry.allocateBSDName(for: port.name)
            var props: [String: PropertyValue] = ["LinuxInterfaceName": .string(port.name)]
            if !port.macAddress.isEmpty { props["IOMACAddress"] = .data(port.macAddress) }
            let controllerClass = port.isWireless ? "IO80211Controller" : "IOEthernetController"
            registry.registerService(
                pathKey: controllerPath,
                className: controllerClass,
                name: port.name,
                superclasses: ["IORegistryEntry", "IOService", "IONetworkController", controllerClass],
                properties: props,
                parentPathKey: "/platform"
            )
            var interfaceProps = props
            interfaceProps["BSD Name"] = .string(bsdName)
            interfaceProps["IOBSDName"] = .string(bsdName)
            interfaceProps["IOPrimaryInterface"] = .bool(bsdName == "en0")
            interfaceProps["LinkStatus"] = .string(port.isUp ? "Up" : "Down")
            interfaceProps["LinkActive"] = .bool(port.isUp)
            let interfaceClass = port.isWireless ? "IO80211Interface" : "IOEthernetInterface"
            registry.registerService(
                pathKey: "/net/interface/\(port.name)",
                className: interfaceClass,
                name: bsdName,
                superclasses: ["IORegistryEntry", "IOService", "IONetworkInterface", interfaceClass],
                properties: interfaceProps,
                parentPathKey: controllerPath
            )
        }
        let current = Set(ports.map(\.name))
        let gone = knownInterfaces.withLock { known -> Set<String> in
            let gone = known.subtracting(current)
            known = current
            return gone
        }
        for name in gone.sorted() {
            registry.removeService(pathKey: "/net/interface/\(name)")
            registry.removeService(pathKey: "/net/controller/\(name)")
        }
    }

    /// Registers each input device as an `IOHIDDevice` and removes the ones that left.
    func refreshInput(into registry: HardwareRegistry) {
        guard let input else { return }
        let devices = input.devices().filter { !$0.isVirtual }
        for device in devices {
            registry.registerService(
                pathKey: device.pathKey,
                className: "IOHIDDevice",
                name: device.name,
                superclasses: ["IORegistryEntry", "IOService", "IOHIDDevice"],
                properties: device.properties,
                parentPathKey: "/platform"
            )
        }
        let current = Set(devices.map(\.pathKey))
        let gone = knownInputs.withLock { known -> Set<String> in
            let gone = known.subtracting(current)
            known = current
            return gone
        }
        for path in gone.sorted() { registry.removeService(pathKey: path) }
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
