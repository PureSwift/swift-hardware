import Foundation

/// Cold-plug scanner that synthesizes `IOKit`-shaped registry entries from Linux sysfs.
///
/// Every `populate*(named:)` function is idempotent and safe to call from the
/// hot-plug path (`NetlinkMonitor`) for a single device.
public enum SysfsScanner {
    public static func populateBaseline(into registry: HardwareRegistry) {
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
    static func readTrimmed(_ path: String) -> String? {
        guard let str = readFileAsString(path) else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func readFileAsString(_ path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func listDirectory(_ path: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: path))?.sorted() ?? []
    }

    /// Parses a kernel `uevent` file (`KEY=VALUE` per line) into a dictionary.
    static func parseUevent(_ contents: String) -> [String: String] {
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
    static func parseMACAddress(_ string: String) -> [UInt8]? {
        let bytes = string.split(separator: ":").compactMap { UInt8($0, radix: 16) }
        return bytes.count == 6 ? bytes : nil
    }

    /// Formats the hex digits of `/etc/machine-id` as a UUID, matching `IOPlatformUUID` shape.
    static func formatMachineUUID(_ raw: String) -> String {
        let hex = raw.filter(\.isHexDigit).uppercased()
        guard hex.count >= 32 else { return "00000000-0000-0000-0000-000000000000" }
        let s = Array(hex.prefix(32))
        return "\(String(s[0..<8]))-\(String(s[8..<12]))-\(String(s[12..<16]))-\(String(s[16..<20]))-\(String(s[20..<32]))"
    }

    // MARK: - Platform Identity

    static func populatePlatformExpert(into registry: HardwareRegistry) {
        let rawUUID = readTrimmed("/etc/machine-id") ?? "00000000000000000000000000000000"
        let formattedUUID = formatMachineUUID(rawUUID)
        let productName = readTrimmed("/sys/class/dmi/id/product_name") ?? "LinuxPC"
        let serial = readTrimmed("/sys/class/dmi/id/product_serial") ?? "PERRY-00000001"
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

    static func populatePowerSupplies(into registry: HardwareRegistry) {
        for item in listDirectory("/sys/class/power_supply") {
            populatePowerSupply(named: item, into: registry)
        }
    }

    public static func populatePowerSupply(named name: String, into registry: HardwareRegistry) {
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
                    properties: ["ExternalConnected": .bool(true)],
                    parentPathKey: "/platform",
                    plane: .power
                )
            }
            return
        }

        // Prefer coulomb counters (µWh / µAh) over the coarse percentage when present.
        let energyNow = Int64(readTrimmed("\(supplyPath)/energy_now") ?? "")
            ?? Int64(readTrimmed("\(supplyPath)/charge_now") ?? "")
        let energyFull = Int64(readTrimmed("\(supplyPath)/energy_full") ?? "")
            ?? Int64(readTrimmed("\(supplyPath)/charge_full") ?? "")

        var currentCapacity: Int64
        var maxCapacity: Int64
        if let now = energyNow, let full = energyFull, full > 0 {
            currentCapacity = now
            maxCapacity = full
        } else {
            maxCapacity = 100
            currentCapacity = Int64(readTrimmed("\(supplyPath)/capacity") ?? "100") ?? 100
        }

        let status = readTrimmed("\(supplyPath)/status") ?? "Full"
        let isCharging = (status == "Charging")
        let externalConnected = (status == "Charging" || status == "Full" || status == "Not charging")

        var props: [String: PropertyValue] = [
            "CurrentCapacity": .int(currentCapacity),
            "MaxCapacity": .int(maxCapacity),
            "IsCharging": .bool(isCharging),
            "ExternalConnected": .bool(externalConnected),
            "BatteryInstalled": .bool(true)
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

    static func populateThermalSensors(into registry: HardwareRegistry) {
        for chip in listDirectory("/sys/class/hwmon") {
            populateThermalSensor(named: chip, into: registry)
        }
    }

    public static func populateThermalSensor(named name: String, into registry: HardwareRegistry) {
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

    static func populateHIDDevices(into registry: HardwareRegistry) {
        for node in listDirectory("/sys/class/hidraw") {
            populateHIDDevice(named: node, into: registry)
        }
    }

    public static func populateHIDDevice(named name: String, into registry: HardwareRegistry) {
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

    static func busName(_ bus: Int64) -> String {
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

    static func populateSerialDevices(into registry: HardwareRegistry) {
        for node in listDirectory("/sys/class/tty") {
            populateSerialDevice(named: node, into: registry)
        }
    }

    public static func populateSerialDevice(named name: String, into registry: HardwareRegistry) {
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

    static func serialBaseType(of name: String) -> String {
        // Strip the trailing index digits: "ttyUSB0" -> "ttyUSB", "ttyS12" -> "ttyS".
        if let lastNonDigit = name.lastIndex(where: { !$0.isNumber }) {
            return String(name[...lastNonDigit])
        }
        return name
    }

    // MARK: - USB Devices

    static func populateUSBDevices(into registry: HardwareRegistry) {
        for node in listDirectory("/sys/bus/usb/devices") {
            // Interfaces ("1-1:1.0") are exposed as children of their device, not as devices.
            guard !node.contains(":") else { continue }
            populateUSBDevice(named: node, into: registry)
        }
    }

    public static func populateUSBDevice(named name: String, into registry: HardwareRegistry) {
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

    static func populateNetworkInterfaces(into registry: HardwareRegistry) {
        for iface in listDirectory("/sys/class/net") where iface != "lo" {
            populateNetworkInterface(named: iface, into: registry, bsdName: nil)
        }
    }

    /// Registers (or refreshes) the controller + interface pair for a Linux netdev.
    /// Pass `bsdName` to pin the `en<N>` mapping; otherwise the next free index is used.
    public static func populateNetworkInterface(
        named iface: String,
        into registry: HardwareRegistry,
        bsdName: String?
    ) {
        let netBase = "/sys/class/net"
        var macBytes: [UInt8] = []
        if let macStr = readTrimmed("\(netBase)/\(iface)/address"), macStr != "00:00:00:00:00:00" {
            macBytes = parseMACAddress(macStr) ?? []
        }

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

        let isWireless = FileManager.default.fileExists(atPath: "\(netBase)/\(iface)/wireless")
            || readTrimmed("\(netBase)/\(iface)/type") == "801"
        let controllerPath = "/net/controller/\(iface)"

        let bsdName = bsdName ?? registry.nextAvailableBSDName()
        registry.recordBSDName(bsdName, for: iface)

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
            "LinkStatus": .string(carrierUp ? "Up" : "Down")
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
