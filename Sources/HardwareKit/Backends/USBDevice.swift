#if canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#else
import Darwin
#endif

@inline(__always)
func systemClose(_ fd: Int32) -> Int32 {
    close(fd)
}

@inline(__always)
func systemWrite(_ fd: Int32, _ pointer: UnsafeRawPointer?, _ count: Int) -> Int {
    write(fd, pointer, count)
}

@inline(__always)
func systemRead(_ fd: Int32, _ pointer: UnsafeMutablePointer<UInt8>?, _ count: Int) -> Int {
    read(fd, pointer, count)
}


/// USB transfer direction.
public enum USBDirection: Sendable, Equatable {
    case hostToDevice
    case deviceToHost
}

/// Control transfer recipient.
public enum USBRecipient: UInt8, Sendable, Equatable {
    case device = 0
    case interface = 1
    case endpoint = 2
    case other = 3
}

/// A synchronous control transfer (`USBDEVFS_CONTROL`).
public struct USBControlTransfer: Sendable, Equatable {
    public let direction: USBDirection
    public let recipient: USBRecipient
    /// Standard (`0`) / class (`1`) / vendor (`2`) request type.
    public let requestType: UInt8
    public let request: UInt8
    public let value: UInt16
    public let index: UInt16
    public let data: [UInt8]
    /// Milliseconds; 0 = wait indefinitely.
    public let timeout: UInt32

    public init(
        direction: USBDirection,
        recipient: USBRecipient = .device,
        requestType: UInt8 = 0,
        request: UInt8,
        value: UInt16 = 0,
        index: UInt16 = 0,
        data: [UInt8] = [],
        timeout: UInt32 = 5000
    ) {
        self.direction = direction
        self.recipient = recipient
        self.requestType = requestType
        self.request = request
        self.value = value
        self.index = index
        self.data = data
        self.timeout = timeout
    }
}

/// `struct usbdevfs_bulktransfer` (24 bytes on 64-bit; Swift's natural layout matches).
struct USBDevfsBulkTransfer {
    var endpoint: UInt32 = 0
    var length: UInt32 = 0
    var timeout: UInt32 = 0
    var data: UnsafeMutableRawPointer? = nil
}

/// A `~Copyable` RAII handle to a `/dev/bus/usb/<bus>/<dev>` node, providing
/// `USBDEVFS_*` control/bulk/interrupt transfers, interface claiming, and resets.
public struct USBConnection: ~Copyable {
    public let entry: RegistryEntry
    private let fd: Int32

    // ioctl request numbers, computed from the kernel struct layouts
    // (`_IOWR/_IOR('U', nr, struct)`); documented per member.
    // struct usbdevfs_ctrltransfer ends in a pointer, so it is 20 bytes with 32-bit pointers
    // (pointer at 12) and 24 with 64-bit ones (pointer aligned to 16): _IOWR('U', 0, ...).
    private static let controlPointerOffset = MemoryLayout<UnsafeRawPointer>.size == 8 ? 16 : 12
    private static let controlSize = MemoryLayout<UnsafeRawPointer>.size == 8 ? 24 : 20
    private static let usbdevfsControl: UInt = MemoryLayout<UnsafeRawPointer>.size == 8 ? 0xC018_5500 : 0xC014_5500
    private static let usbdevfsBulk: UInt = 0xC018_5502     // _IOWR('U', 2, bulktransfer)
    private static let usbdevfsResetEndpoint: UInt = 0x8004_5503 // _IOR('U', 3, unsigned int)
    private static let usbdevfsSetInterface: UInt = 0x8008_5504   // _IOR('U', 4, setinterface)
    private static let usbdevfsSetConfiguration: UInt = 0x8004_5505 // _IOR('U', 5, unsigned int)
    private static let usbdevfsClaimInterface: UInt = 0x8004_550F // _IOR('U', 15, unsigned int)
    private static let usbdevfsReleaseInterface: UInt = 0x8004_5510 // _IOR('U', 16, unsigned int)
    private static let usbdevfsReset: UInt = 0x0000_5514   // _IO('U', 20)
    private static let usbdevfsClearHalt: UInt = 0x8004_5515 // _IOR('U', 21, unsigned int)

    /// Wraps a usbfs file descriptor obtained some other way, such as Android's
    /// `UsbDeviceConnection.getFileDescriptor()`. The connection takes ownership
    /// and closes the descriptor.
    public init(entry: RegistryEntry, fileDescriptor: Int32) {
        self.entry = entry
        self.fd = fileDescriptor
    }

    public init(entry: RegistryEntry) throws(IOError) {
        guard let devPath = entry.property(forKey: "DevicePath")?.stringValue else {
            throw .notFound
        }
        let descriptor = open(devPath, O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else {
            let err = errno
            throw err == EACCES ? .notPrivileged : .systemError(errno: err)
        }
        self.entry = entry
        self.fd = descriptor
    }

    /// The device and configuration descriptors the kernel keeps, which usbfs hands out when the
    /// node is read. This works on a descriptor Android opened, where sysfs is out of reach.
    public func rawDescriptors() throws(IOError) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = lseek(fd, 0, SEEK_SET) < 0 ? -1 : systemRead(fd, &buffer, buffer.count)
        guard count >= 0 else { throw .systemError(errno: errno) }
        return Array(buffer.prefix(count))
    }

    // MARK: - Control transfers

    /// Performs a synchronous control transfer; returns the received bytes for
    /// device-to-host transfers (empty otherwise).
    public func controlTransfer(_ transfer: USBControlTransfer) throws(IOError) -> [UInt8] {
        var bmRequestType: UInt8 = transfer.requestType << 5
        bmRequestType |= transfer.recipient.rawValue
        bmRequestType |= (transfer.direction == .hostToDevice) ? 0x00 : 0x80

        var outBuffer = transfer.data
        var inBuffer = [UInt8](repeating: 0, count: transfer.data.count)
        var errnoOut: Int32 = 0

        let transferred = outBuffer.withUnsafeMutableBufferPointer { out -> Int in
            inBuffer.withUnsafeMutableBufferPointer { inp -> Int in
                let dataPointer: UnsafeMutableRawPointer? =
                    (transfer.direction == .deviceToHost)
                        ? inp.baseAddress.map(UnsafeMutableRawPointer.init)
                        : out.baseAddress.map(UnsafeMutableRawPointer.init)

                // struct usbdevfs_ctrltransfer is packed; build it at explicit offsets.
                let request = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.controlSize, alignment: 8)
                request.initializeMemory(as: UInt8.self, repeating: 0)
                defer { request.deallocate() }
                guard let requestPointer = request.baseAddress else { return 0 }
                request.storeBytes(of: bmRequestType, toByteOffset: 0, as: UInt8.self)
                request.storeBytes(of: transfer.request, toByteOffset: 1, as: UInt8.self)
                request.storeBytes(of: transfer.value, toByteOffset: 2, as: UInt16.self)
                request.storeBytes(of: transfer.index, toByteOffset: 4, as: UInt16.self)
                request.storeBytes(of: UInt16(transfer.data.count), toByteOffset: 6, as: UInt16.self)
                request.storeBytes(of: transfer.timeout, toByteOffset: 8, as: UInt32.self)
                request.storeBytes(
                    of: dataPointer, toByteOffset: Self.controlPointerOffset,
                    as: Optional<UnsafeMutableRawPointer>.self)

                let result = ioctl(fd, Self.usbdevfsControl, requestPointer)
                if result < 0 { errnoOut = errno }
                return Int(result)
            }
        }

        guard transferred >= 0 else {
            throw IOError.systemError(errno: errnoOut)
        }
        return transfer.direction == .deviceToHost ? Array(inBuffer.prefix(transferred)) : []
    }

    // MARK: - Bulk / interrupt transfers

    /// Performs a synchronous bulk or interrupt transfer against `endpoint`
    /// (0x01–0x0F OUT, 0x81–0x8F IN).
    public func bulkTransfer(
        endpoint: UInt8,
        data: [UInt8],
        maxLength: Int = 0,
        timeout: UInt32 = 5000
    ) throws(IOError) -> [UInt8] {
        let isIn = endpoint & 0x80 != 0
        let length = isIn ? max(maxLength, 0) : data.count

        var outBuffer = data
        var inBuffer = [UInt8](repeating: 0, count: isIn ? length : 0)
        var transfer = USBDevfsBulkTransfer(
            endpoint: UInt32(endpoint),
            length: UInt32(length),
            timeout: timeout
        )

        var errnoOut: Int32 = 0
        let transferred = outBuffer.withUnsafeMutableBufferPointer { out -> Int in
            inBuffer.withUnsafeMutableBufferPointer { inp -> Int in
                let pointer: UnsafeMutableRawPointer? =
                    isIn
                        ? inp.baseAddress.map(UnsafeMutableRawPointer.init)
                        : out.baseAddress.map(UnsafeMutableRawPointer.init)
                // The data pointer lives inside the usbdevfs_bulktransfer struct.
                transfer.data = pointer
                return withUnsafeMutableBytes(of: &transfer) { raw in
                    guard let structPointer = raw.baseAddress else { return 0 }
                    let result = ioctl(fd, Self.usbdevfsBulk, structPointer)
                    if result < 0 { errnoOut = errno }
                    return Int(result)
                }
            }
        }

        if transferred < 0 {
            throw IOError.systemError(errno: errnoOut)
        }
        return isIn ? Array(inBuffer.prefix(transferred)) : []
    }

    // MARK: - Interface management

    public func claimInterface(_ interface: Int) throws(IOError) {
        var number = UInt32(interface)
        guard ioctl(fd, Self.usbdevfsClaimInterface, &number) == 0 else {
            throw IOError.systemError(errno: errno)
        }
    }

    public func releaseInterface(_ interface: Int) throws(IOError) {
        var number = UInt32(interface)
        guard ioctl(fd, Self.usbdevfsReleaseInterface, &number) == 0 else {
            throw IOError.systemError(errno: errno)
        }
    }

    public func setInterfaceAlternateSetting(_ interface: Int, altSetting: Int) throws(IOError) {
        var values = (UInt32(interface), UInt32(altSetting))
        guard ioctl(fd, Self.usbdevfsSetInterface, &values) == 0 else {
            throw IOError.systemError(errno: errno)
        }
    }

    public func setConfiguration(_ configuration: Int) throws(IOError) {
        var number = UInt32(configuration)
        guard ioctl(fd, Self.usbdevfsSetConfiguration, &number) == 0 else {
            throw IOError.systemError(errno: errno)
        }
    }

    public func resetDevice() throws(IOError) {
        guard ioctl(fd, Self.usbdevfsReset) == 0 else {
            throw IOError.systemError(errno: errno)
        }
    }

    public func clearHalt(endpoint: UInt8) throws(IOError) {
        var number = UInt32(endpoint)
        guard ioctl(fd, Self.usbdevfsClearHalt, &number) == 0 else {
            throw IOError.systemError(errno: errno)
        }
    }

    public consuming func close() {
        if fd >= 0 {
            _ = systemClose(fd)
        }
    }

    deinit {
        if fd >= 0 {
            _ = systemClose(fd)
        }
    }
}
