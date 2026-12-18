import HardwareKit

/// One USB device as Android's `UsbManager` reports it.
public struct AndroidUSBDevice: Sendable, Hashable {
    /// `UsbDevice.getDeviceName()`: the usbfs node, `/dev/bus/usb/BBB/DDD`.
    public var deviceName: String
    public var vendorID: Int
    public var productID: Int
    /// Product, manufacturer and serial are nil until the app holds permission for the device (API 29+).
    public var productName: String?
    public var manufacturerName: String?
    public var serialNumber: String?

    public init(
        deviceName: String,
        vendorID: Int,
        productID: Int,
        productName: String? = nil,
        manufacturerName: String? = nil,
        serialNumber: String? = nil
    ) {
        self.deviceName = deviceName
        self.vendorID = vendorID
        self.productID = productID
        self.productName = productName
        self.manufacturerName = manufacturerName
        self.serialNumber = serialNumber
    }

    /// The registry path: the same shape the Linux backend uses, keyed by the usbfs node.
    var pathKey: String { "/sys/bus/usb/devices" + deviceName }

    /// The registry properties, named as `SysfsScanner` names them for the same device.
    var properties: [String: PropertyValue] {
        var props: [String: PropertyValue] = [
            "idVendor": .int(Int64(vendorID)),
            "idProduct": .int(Int64(productID)),
            "USB Product ID": .int(Int64(productID)),
            "USB Vendor ID": .int(Int64(vendorID)),
            "DevicePath": .string(deviceName),
        ]
        if let productName { props["USB Product Name"] = .string(productName) }
        if let manufacturerName { props["USB Vendor Name"] = .string(manufacturerName) }
        if let serialNumber { props["USB Serial Number"] = .string(serialNumber) }
        return props
    }
}

/// Lists the USB devices attached to the phone. The Java implementation reads `UsbManager`.
public protocol AndroidUSBSource: Sendable {
    func devices() -> [AndroidUSBDevice]
}
