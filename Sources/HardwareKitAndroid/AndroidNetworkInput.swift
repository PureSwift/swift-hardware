import HardwareKit

/// A network interface as `getifaddrs` lists it.
public struct AndroidNetworkInterface: Sendable, Hashable {
    public var name: String
    public var isUp: Bool
    public var isLoopback: Bool
    /// From API 30 an app can no longer read the hardware address, so this is usually empty.
    public var macAddress: [UInt8]

    public init(name: String, isUp: Bool, isLoopback: Bool = false, macAddress: [UInt8] = []) {
        self.name = name
        self.isUp = isUp
        self.isLoopback = isLoopback
        self.macAddress = macAddress
    }

    /// Android names Wi-Fi `wlan0`; the rest that are Ethernet-like are cellular (`rmnet`),
    /// `eth0` and USB tethering (`rndis0`, `usb0`).
    var isWireless: Bool { name.hasPrefix("wlan") }

    /// Only ports a person would call a network card: not loopback, tunnels or dummies.
    var isPort: Bool {
        guard !isLoopback else { return false }
        return ["wlan", "eth", "rmnet", "rndis", "usb", "ccmni", "swlan", "ap"].contains { name.hasPrefix($0) }
    }
}

public protocol AndroidNetworkSource: Sendable {
    func interfaces() -> [AndroidNetworkInterface]
}

/// An input device from `InputManager`: a keyboard, a mouse, a game controller or a touchscreen.
public struct AndroidInputDevice: Sendable, Hashable {
    public var id: Int
    public var name: String
    public var vendorID: Int
    public var productID: Int
    public var isExternal: Bool
    public var isVirtual: Bool
    /// `InputDevice.getDescriptor()`, stable across reboots.
    public var descriptor: String

    public init(
        id: Int, name: String, vendorID: Int = 0, productID: Int = 0,
        isExternal: Bool = false, isVirtual: Bool = false, descriptor: String = ""
    ) {
        self.id = id
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.isExternal = isExternal
        self.isVirtual = isVirtual
        self.descriptor = descriptor
    }

    var pathKey: String { "/android/input/\(descriptor.isEmpty ? String(id) : descriptor)" }

    var properties: [String: PropertyValue] {
        var props: [String: PropertyValue] = [
            "Product": .string(name),
            "Transport": .string(isExternal ? "USB" : "Internal"),
            "BSD Name": .string("input\(id)"),
        ]
        if vendorID != 0 { props["VendorID"] = .int(Int64(vendorID)) }
        if productID != 0 { props["ProductID"] = .int(Int64(productID)) }
        return props
    }
}

public protocol AndroidInputSource: Sendable {
    func devices() -> [AndroidInputDevice]
}
