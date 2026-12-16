import CHardwareVolumes

/// A volume on a USB mass-storage device: a partition, or a whole disk that
/// has none.
public struct MassStorageVolume: Hashable, Sendable {
    /// The device node, such as `/dev/sdd1`.
    public var devicePath: String
    /// The whole disk's device node, such as `/dev/sdd`.
    public var diskPath: String
    /// The partition's number, or `nil` for a whole disk.
    public var partition: Int?
    public var major: UInt32
    public var minor: UInt32
    /// The disk's place among the kernel's names (`sda` is 0), which stays the
    /// same while it is plugged in.
    public var diskIndex: Int
    public var size: UInt64
    public var diskSize: UInt64
    public var isRemovable: Bool
    public var usbVendorID: UInt16
    public var usbProductID: UInt16
    public var usbSerialNumber: String?
    /// The USB device's own strings.
    public var usbManufacturer: String?
    public var usbProduct: String?
    /// What the drive calls itself.
    public var vendor: String
    public var model: String
    /// The drive's firmware revision.
    public var revision: String
    public var mountPoint: String?
    public var fileSystem: String?
    public var isReadOnly: Bool

    /// Whether this is an iPod used as a disk.
    public var isIPod: Bool {
        usbVendorID == 0x05AC && model.hasPrefix("iPod")
    }

    /// The volumes plugged in now, ordered by disk and partition.
    ///
    /// - Parameter rootPath: A Linux filesystem root, or a captured tree of
    ///   its `sys` and `proc`.
    public static func all(rootPath: String = "/") -> [MassStorageVolume] {
        var buffer = [hwvol_volume]()
        var count = hwvol_list(rootPath, nil, 0)
        // A volume can arrive between the two calls.
        while count > buffer.count {
            buffer = [hwvol_volume](repeating: hwvol_volume(), count: count)
            count = buffer.withUnsafeMutableBufferPointer { hwvol_list(rootPath, $0.baseAddress, $0.count) }
        }
        return buffer.prefix(count).map(MassStorageVolume.init)
    }

    private init(_ volume: hwvol_volume) {
        devicePath = "/dev/" + Self.string(volume.device)
        diskPath = "/dev/" + Self.string(volume.disk)
        partition = volume.partition == 0 ? nil : Int(volume.partition)
        major = volume.major
        minor = volume.minor
        diskIndex = Int(volume.disk_index)
        size = volume.size_bytes
        diskSize = volume.disk_size_bytes
        isRemovable = volume.removable
        usbVendorID = volume.usb_vendor_id
        usbProductID = volume.usb_product_id
        let serial = Self.string(volume.usb_serial)
        usbSerialNumber = serial.isEmpty ? nil : serial
        vendor = Self.string(volume.vendor)
        model = Self.string(volume.model)
        revision = Self.string(volume.revision)
        let manufacturer = Self.string(volume.usb_manufacturer)
        usbManufacturer = manufacturer.isEmpty ? nil : manufacturer
        let product = Self.string(volume.usb_product)
        usbProduct = product.isEmpty ? nil : product
        let mount = Self.string(volume.mount_point)
        mountPoint = mount.isEmpty ? nil : mount
        let type = Self.string(volume.file_system)
        fileSystem = type.isEmpty ? nil : type
        isReadOnly = volume.read_only
    }

    /// A C character array's string.
    private static func string<Characters>(_ characters: Characters) -> String {
        withUnsafeBytes(of: characters) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
