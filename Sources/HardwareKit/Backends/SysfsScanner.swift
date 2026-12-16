import Foundation
#if canImport(System)
import System
#else
import SystemPackage
#endif

/// Cold-plug scanner that synthesizes `IOKit`-shaped registry entries from Linux sysfs.
///
/// Every `populate*(named:)` function is idempotent and safe to call from the
/// hot-plug path (`NetlinkMonitor`) for a single device.
public struct SysfsScanner: Sendable {
    /// A Linux filesystem root, or a captured filesystem tree for offline inspection.
    public let rootPath: String

    public init(rootPath: String = "/") {
        self.rootPath = rootPath
    }

    private func hostPath(_ path: String) -> String {
        rootPath == "/" ? path : rootPath + path
    }

    public func populateBaseline(into registry: HardwareRegistry) {
        populatePlatformExpert(into: registry)
        populatePowerSupplies(into: registry)
        populateThermalSensors(into: registry)
        populateHIDDevices(into: registry)
        populateSerialDevices(into: registry)
        populateUSBDevices(into: registry)
        populateNetworkInterfaces(into: registry)
    }

    // MARK: - Internal helpers (internal for @testable access)

    /// Reads a small sysfs attribute file and trims trailing whitespace.
    func readTrimmed(_ path: String) -> String? {
        guard let str = readFileAsString(path) else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func readFileAsString(_ path: String) -> String? {
        do {
            let descriptor = try FileDescriptor.open(
                FilePath(hostPath(path)), .readOnly, options: .closeOnExec
            )
            defer { try? descriptor.close() }
            var bytes: [UInt8] = []
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = try buffer.withUnsafeMutableBytes { try descriptor.read(into: $0) }
                if count == 0 { break }
                bytes.append(contentsOf: buffer.prefix(count))
            }
            return String(bytes: bytes, encoding: .utf8)
        } catch {
            return nil
        }
    }

    func listDirectory(_ path: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: hostPath(path)))?.sorted() ?? []
    }

    /// Parses a kernel `uevent` file (`KEY=VALUE` per line) into a dictionary.
    func parseUevent(_ contents: String) -> [String: String] {
        var fields: [String: String] = [:]
        for line in contents.split(separator: "\n") {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<equals])
            let value = String(line[line.index(after: equals)...])
            guard !key.isEmpty else { continue }
            fields[key] = value
        }
        return fields
    }

    /// Parses a colon-separated MAC address (`aa:bb:cc:dd:ee:ff`) into bytes.
    func parseMACAddress(_ string: String) -> [UInt8]? {
        let components = string.split(separator: ":", omittingEmptySubsequences: false)
        guard components.count == 6, components.allSatisfy({ $0.count == 2 }) else { return nil }
        let bytes = components.compactMap { UInt8($0, radix: 16) }
        return bytes.count == 6 ? bytes : nil
    }

    /// Formats the hex digits of `/etc/machine-id` as a UUID, matching `IOPlatformUUID` shape.
    func formatMachineUUID(_ raw: String) -> String {
        let hex = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard hex.count == 32, hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else { return "00000000-0000-0000-0000-000000000000" }
        let s = Array(hex.prefix(32))
        return "\(String(s[0..<8]))-\(String(s[8..<12]))-\(String(s[12..<16]))-\(String(s[16..<20]))-\(String(s[20..<32]))"
    }

    // MARK: - Platform Identity

    func populatePlatformExpert(into registry: HardwareRegistry) {
        let rawUUID = readTrimmed("/etc/machine-id") ?? "00000000000000000000000000000000"
        let formattedUUID = formatMachineUUID(rawUUID)
        // A machine without DMI, as most ARM and PowerPC ones are, names
        // itself in its device tree.
        let productName = readTrimmed("/sys/class/dmi/id/product_name")
            ?? readFileAsString("/sys/firmware/devicetree/base/model").flatMap(SystemInformation.field)
            ?? "LinuxPC"
        let serial = readTrimmed("/sys/class/dmi/id/product_serial") ?? ""
        let manufacturer = readTrimmed("/sys/class/dmi/id/sys_vendor") ?? "Linux"

        var props: [String: PropertyValue] = [
            "IOPlatformUUID": .string(formattedUUID),
            "IOPlatformSerialNumber": .string(serial),
            "manufacturer": .data(Array(manufacturer.utf8) + [0]),
            "model": .data(Array(productName.utf8) + [0])
        ]

        if let boardID = readTrimmed("/sys/class/dmi/id/board_name") {
            props["board-id"] = .data(Array(boardID.utf8) + [0])
        }

        registry.registerService(
            pathKey: "/platform",
            className: "IOPlatformExpertDevice",
            name: productName,
            superclasses: ["IORegistryEntry", "IOService", "IOPlatformExpert", "IOPlatformExpertDevice"],
            properties: props,
            parentPathKey: "/",
            plane: .service
        )

        // The same platform entry participates in the device-tree and power graphs.
        for plane in [Plane.deviceTree, .power] {
            registry.registerService(
                pathKey: "/platform", className: "IOPlatformExpertDevice", name: productName,
                parentPathKey: "/", plane: plane
            )
        }

        registry.registerService(
            pathKey: "/power/root",
            className: "IOPMrootDomain",
            name: "IOPMrootDomain",
            superclasses: ["IORegistryEntry", "IOService", "IOPMrootDomain"],
            properties: [
                "SystemPowerProfileOverrideDict": .dictionary([:])
            ],
            parentPathKey: "/platform",
            plane: .power
        )
    }

    // MARK: - Power Supplies

    func populatePowerSupplies(into registry: HardwareRegistry) {
        for item in listDirectory("/sys/class/power_supply") {
            populatePowerSupply(named: item, into: registry)
        }
    }

    public func populatePowerSupply(named name: String, into registry: HardwareRegistry) {
        let supplyPath = "/sys/class/power_supply/\(name)"
        let type = readTrimmed("\(supplyPath)/type") ?? "Unknown"
        guard type == "Battery" || type == "UPS" else {
            // Mains adapters are represented as root-domain state, not as power sources.
            if type == "Mains" {
                registry.registerService(
                    pathKey: "/power/root",
                    className: "IOPMrootDomain",
                    name: "IOPMrootDomain",
                    superclasses: ["IORegistryEntry", "IOService", "IOPMrootDomain"],
                    properties: ["ExternalConnected": .bool(
                        listDirectory("/sys/class/power_supply").contains { supply in
                            readTrimmed("/sys/class/power_supply/\(supply)/type") == "Mains"
                                && readTrimmed("/sys/class/power_supply/\(supply)/online") == "1"
                        }
                    )],
                    parentPathKey: "/platform",
                    plane: .power
                )
            }
            return
        }

        // Prefer coulomb counters (µWh / µAh) over the coarse percentage when present.
        let energyNow = Int64(readTrimmed("\(supplyPath)/energy_now") ?? "")
        let energyFull = Int64(readTrimmed("\(supplyPath)/energy_full") ?? "")
        let chargeNow = Int64(readTrimmed("\(supplyPath)/charge_now") ?? "")
        let chargeFull = Int64(readTrimmed("\(supplyPath)/charge_full") ?? "")

        let currentCapacity: Int64
        let maxCapacity: Int64
        if let now = energyNow, let full = energyFull, full > 0 {
            currentCapacity = min(max(0, now), full)
            maxCapacity = full
        } else if let now = chargeNow, let full = chargeFull, full > 0 {
            currentCapacity = min(max(0, now), full)
            maxCapacity = full
        } else {
            maxCapacity = 100
            currentCapacity = min(100, max(0, Int64(readTrimmed("\(supplyPath)/capacity") ?? "") ?? 0))
        }

        let status = readTrimmed("\(supplyPath)/status") ?? "Unknown"
        let isCharging = (status == "Charging")
        let externalConnected = (status == "Charging" || status == "Full" || status == "Not charging")

        var props: [String: PropertyValue] = [
            "CurrentCapacity": .int(currentCapacity),
            "MaxCapacity": .int(maxCapacity),
            "IsCharging": .bool(isCharging),
            "ExternalConnected": .bool(externalConnected),
            "BatteryInstalled": .bool(readTrimmed("\(supplyPath)/present") != "0")
        ]
        if let cycleCount = Int64(readTrimmed("\(supplyPath)/cycle_count") ?? ""), cycleCount >= 0 {
            props["CycleCount"] = .int(cycleCount)
        }

        registry.registerService(
            pathKey: "/sys/class/power_supply/\(name)",
            className: "AppleSmartBattery",
            name: name,
            superclasses: ["IORegistryEntry", "IOService", "IOPMPowerSource", "AppleSmartBattery"],
            properties: props,
            parentPathKey: "/power/root",
            plane: .power
        )
    }

    // MARK: - Thermal Sensors (`AppleSMC`)

    func populateThermalSensors(into registry: HardwareRegistry) {
        for chip in listDirectory("/sys/class/hwmon") {
            populateThermalSensor(named: chip, into: registry)
        }
    }

    public func populateThermalSensor(named name: String, into registry: HardwareRegistry) {
        let basePath = "/sys/class/hwmon/\(name)"
        let chipName = readTrimmed("\(basePath)/name") ?? name

        var props: [String: PropertyValue] = [:]
        for file in listDirectory(basePath) where file.hasSuffix("_input") && file.hasPrefix("temp") {
            let key = String(file.dropLast("_input".count))
            guard let milli = Int64(readTrimmed("\(basePath)/\(file)") ?? "") else { continue }
            let label = readTrimmed("\(basePath)/\(key)_label") ?? key
            props[label] = .int(milli / 1000)
        }
        guard !props.isEmpty else { return }

        registry.registerService(
            pathKey: "/sys/class/hwmon/\(name)",
            className: "AppleSMC",
            name: chipName,
            superclasses: ["IORegistryEntry", "IOService", "AppleSMC"],
            properties: props,
            parentPathKey: "/platform",
            plane: .service
        )
    }

    // MARK: - HID Devices

    func populateHIDDevices(into registry: HardwareRegistry) {
        for node in listDirectory("/sys/class/hidraw") {
            populateHIDDevice(named: node, into: registry)
        }
    }

    public func populateHIDDevice(named name: String, into registry: HardwareRegistry) {
        let ueventPath = "/sys/class/hidraw/\(name)/device/uevent"
        guard let uevent = readFileAsString(ueventPath) else { return }
        let fields = parseUevent(uevent)

        var props: [String: PropertyValue] = [
            "BSD Name": .string(name),
            "DevicePath": .string("/dev/\(name)")
        ]

        if let hidName = fields["HID_NAME"] {
            props["Product"] = .string(hidName)
        }
        // Format: BUS:VID:PID (hex)
        if let hidID = fields["HID_ID"] {
            let parts = hidID.split(separator: ":")
            if parts.count == 3,
               let bus = Int64(parts[0], radix: 16),
               let vid = Int64(parts[1], radix: 16),
               let pid = Int64(parts[2], radix: 16) {
                props["Transport"] = .string(busName(bus))
                props["VendorID"] = .int(vid)
                props["ProductID"] = .int(pid)
            }
        }
        if let uniq = fields["HID_UNIQ"], !uniq.isEmpty {
            props["SerialNumber"] = .string(uniq)
        }

        let product = props["Product"]?.stringValue ?? name
        registry.registerService(
            pathKey: "/sys/class/hidraw/\(name)",
            className: "IOHIDDevice",
            name: product,
            superclasses: ["IORegistryEntry", "IOService", "IOHIDDevice"],
            properties: props,
            parentPathKey: "/platform",
            plane: .service
        )
    }

    func busName(_ bus: Int64) -> String {
        switch bus {
        case 0x01: return "USB"
        case 0x02: return "PCI"
        case 0x03: return "Bluetooth"
        case 0x05: return "I2C"
        case 0x11: return "SPI"
        default: return "Bus\(bus)"
        }
    }

    // MARK: - Serial Ports
    //
    // Mirrors the IOKit flow from "Communicating with a Modem on a Serial Port":
    // clients ask the registry for `IOSerialBSDClient` services and then open the
    // dial-in node from `DevicePath` with POSIX termios calls (see `SerialConnection`).

    func populateSerialDevices(into registry: HardwareRegistry) {
        for node in listDirectory("/sys/class/tty") {
            populateSerialDevice(named: node, into: registry)
        }
    }

    public func populateSerialDevice(named name: String, into registry: HardwareRegistry) {
        let ttyPath = "/sys/class/tty/\(name)"
        // Hardware-backed ttys expose a `dev` major:minor and a `device/driver` symlink;
        // virtual console ttys, ptys, and `console` do not.
        guard readTrimmed("\(ttyPath)/dev") != nil,
              (try? FileManager.default.destinationOfSymbolicLink(atPath: "\(ttyPath)/device/driver")) != nil else {
            return
        }

        var props: [String: PropertyValue] = [
            "BSD Name": .string(name),
            "IOBSDName": .string(name),
            "IOTTYDevice": .string(name),
            "IOTTYBaseType": .string(serialBaseType(of: name)),
            "DevicePath": .string("/dev/\(name)")
        ]
        if let driverLink = try? FileManager.default.destinationOfSymbolicLink(
            atPath: "\(ttyPath)/device/driver") {
            let base = driverLink.split(separator: "/").last.map(String.init) ?? driverLink
            props["IOTTYDriver"] = .string(base)
        }

        registry.registerService(
            pathKey: "/sys/class/tty/\(name)",
            className: "IOSerialBSDClient",
            name: name,
            superclasses: ["IORegistryEntry", "IOService", "IOSerialBSDClient"],
            properties: props,
            parentPathKey: "/platform",
            plane: .service
        )
    }

    func serialBaseType(of name: String) -> String {
        // Strip the trailing index digits: "ttyUSB0" -> "ttyUSB", "ttyS12" -> "ttyS".
        if let lastNonDigit = name.lastIndex(where: { !$0.isNumber }) {
            return String(name[...lastNonDigit])
        }
        return name
    }

    // MARK: - USB Devices

    func populateUSBDevices(into registry: HardwareRegistry) {
        for node in listDirectory("/sys/bus/usb/devices") {
            // Interfaces ("1-1:1.0") are exposed as children of their device, not as devices.
            guard !node.contains(":") else { continue }
            populateUSBDevice(named: node, into: registry)
        }
    }

    public func populateUSBDevice(named name: String, into registry: HardwareRegistry) {
        let basePath = "/sys/bus/usb/devices/\(name)"
        guard let bus = Int(readTrimmed("\(basePath)/busnum") ?? ""),
              let dev = Int(readTrimmed("\(basePath)/devnum") ?? ""),
              let vendorHex = readTrimmed("\(basePath)/idVendor"),
              let productHex = readTrimmed("\(basePath)/idProduct"),
              let vendor = Int64(vendorHex, radix: 16),
              let product = Int64(productHex, radix: 16) else {
            return
        }

        var props: [String: PropertyValue] = [
            "idVendor": .int(vendor),
            "idProduct": .int(product),
            "USB Product ID": .int(product),
            "USB Vendor ID": .int(vendor),
            "DevicePath": .string(String(format: "/dev/bus/usb/%03d/%03d", bus, dev))
        ]
        if let productName = readTrimmed("\(basePath)/product") {
            props["USB Product Name"] = .string(productName)
        }
        if let vendorName = readTrimmed("\(basePath)/manufacturer") {
            props["USB Vendor Name"] = .string(vendorName)
        }
        if let serial = readTrimmed("\(basePath)/serial") {
            props["USB Serial Number"] = .string(serial)
        }
        if let speed = readTrimmed("\(basePath)/speed") {
            props["Device Speed"] = .string(speed)
        }

        registry.registerService(
            pathKey: "/sys/bus/usb/devices/\(name)",
            className: "IOUSBHostDevice",
            name: readTrimmed("\(basePath)/product") ?? name,
            superclasses: ["IORegistryEntry", "IOService", "IOUSBDevice", "IOUSBHostDevice"],
            properties: props,
            parentPathKey: "/platform",
            plane: .service
        )
    }

    // MARK: - Network Interfaces

    /// Registers Ethernet-like interfaces, numbering them as Darwin numbers
    /// its ports: hardware devices first, then virtual ones with an address
    /// (bridges, veth pairs), then the rest (such as the zero-address
    /// `gretap0` and `erspan0` fallback tunnels), each by name, so `en0` is a
    /// port with a MAC address whenever there is one.
    func populateNetworkInterfaces(into registry: HardwareRegistry) {
        let ports = listDirectory("/sys/class/net").filter(isNetworkPort)
        func rank(_ iface: String) -> Int {
            if isHardwarePort(iface) { return 0 }
            return macAddress(of: iface) == nil ? 2 : 1
        }
        let ordered = ports.sorted { (rank($0), $0) < (rank($1), $1) }
        for iface in ordered {
            populateNetworkInterface(named: iface, into: registry, bsdName: nil)
        }
    }

    /// The interface's six-byte address, or nil when it has none or it is zero.
    func macAddress(of iface: String) -> [UInt8]? {
        guard let text = readTrimmed("/sys/class/net/\(iface)/address"),
              let bytes = parseMACAddress(text), bytes.contains(where: { $0 != 0 }) else { return nil }
        return bytes
    }

    /// Whether a `/sys/class/net` entry is an interface Darwin would present as
    /// `IOEthernetInterface` or `IO80211Interface`: a device directory (not a
    /// control file such as `bonding_masters`) whose link type, when the kernel
    /// reports one, is Ethernet (`ARPHRD_ETHER`, 1) or 802.11 (801). Tunnels
    /// (GRE, SIT, IPIP, ERSPAN) and loopback have other types.
    func isNetworkPort(_ iface: String) -> Bool {
        guard iface != "lo", !iface.contains("/") else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: hostPath("/sys/class/net/\(iface)"), isDirectory: &isDirectory),
              isDirectory.boolValue else { return false }
        guard let type = readTrimmed("/sys/class/net/\(iface)/type") else { return true }
        return type == "1" || type == "801"
    }

    /// Whether the interface belongs to a hardware device rather than a
    /// virtual one: only hardware interfaces have a `device` link.
    func isHardwarePort(_ iface: String) -> Bool {
        FileManager.default.fileExists(atPath: hostPath("/sys/class/net/\(iface)/device"))
    }

    /// Registers (or refreshes) the controller + interface pair for a Linux netdev.
    /// Pass `bsdName` to pin the `en<N>` mapping; otherwise the next free index is used.
    public func populateNetworkInterface(
        named iface: String,
        into registry: HardwareRegistry,
        bsdName: String?
    ) {
        let netBase = "/sys/class/net"
        guard isNetworkPort(iface) else { return }
        let macBytes = macAddress(of: iface) ?? []

        let carrierUp = (readTrimmed("\(netBase)/\(iface)/carrier") == "1")

        var controllerProps: [String: PropertyValue] = [
            "LinuxInterfaceName": .string(iface)
        ]
        if !macBytes.isEmpty {
            controllerProps["IOMACAddress"] = .data(macBytes)
        }
        if let uevent = readFileAsString("\(netBase)/\(iface)/device/uevent"),
           let driverLine = parseUevent(uevent)["DRIVER"] {
            controllerProps["IOEthernetControllerDriver"] = .string(driverLine)
        }

        let isWireless = FileManager.default.fileExists(atPath: hostPath("\(netBase)/\(iface)/wireless"))
            || readTrimmed("\(netBase)/\(iface)/type") == "801"
        let controllerPath = "/net/controller/\(iface)"

        let bsdName = registry.allocateBSDName(for: iface, preferred: bsdName)

        registry.registerService(
            pathKey: controllerPath,
            className: isWireless ? "IO80211Controller" : "IOEthernetController",
            name: iface,
            superclasses: [
                "IORegistryEntry", "IOService", "IONetworkController",
                isWireless ? "IO80211Controller" : "IOEthernetController"
            ],
            properties: controllerProps,
            parentPathKey: "/platform",
            plane: .service
        )

        var interfaceProps: [String: PropertyValue] = [
            "BSD Name": .string(bsdName),
            "IOBSDName": .string(bsdName),
            "IOPrimaryInterface": .bool(bsdName == "en0"),
            "LinkStatus": .string(carrierUp ? "Up" : "Down"),
            "LinkActive": .bool(carrierUp),
            "LinuxInterfaceName": .string(iface)
        ]
        if !macBytes.isEmpty {
            interfaceProps["IOMACAddress"] = .data(macBytes)
        }

        registry.registerService(
            pathKey: "/net/interface/\(iface)",
            className: isWireless ? "IO80211Interface" : "IOEthernetInterface",
            name: bsdName,
            superclasses: [
                "IORegistryEntry", "IOService", "IONetworkInterface",
                isWireless ? "IO80211Interface" : "IOEthernetInterface"
            ],
            properties: interfaceProps,
            parentPathKey: controllerPath,
            plane: .service
        )
    }
}

extension SysfsScanner {
    public static func populateBaseline(into registry: HardwareRegistry) {
        Self().populateBaseline(into: registry)
    }
    public static func populatePowerSupply(named name: String, into registry: HardwareRegistry) {
        Self().populatePowerSupply(named: name, into: registry)
    }
    public static func populateThermalSensor(named name: String, into registry: HardwareRegistry) {
        Self().populateThermalSensor(named: name, into: registry)
    }
    public static func populateHIDDevice(named name: String, into registry: HardwareRegistry) {
        Self().populateHIDDevice(named: name, into: registry)
    }
    public static func populateSerialDevice(named name: String, into registry: HardwareRegistry) {
        Self().populateSerialDevice(named: name, into: registry)
    }
    public static func populateUSBDevice(named name: String, into registry: HardwareRegistry) {
        Self().populateUSBDevice(named: name, into: registry)
    }
    public static func populateNetworkInterface(named name: String, into registry: HardwareRegistry, bsdName: String?) {
        Self().populateNetworkInterface(named: name, into: registry, bsdName: bsdName)
    }
    static func formatMachineUUID(_ raw: String) -> String { Self().formatMachineUUID(raw) }
    static func parseMACAddress(_ raw: String) -> [UInt8]? { Self().parseMACAddress(raw) }
    static func parseUevent(_ raw: String) -> [String: String] { Self().parseUevent(raw) }
    static func serialBaseType(of name: String) -> String { Self().serialBaseType(of: name) }
    static func busName(_ code: Int64) -> String { Self().busName(code) }
}
