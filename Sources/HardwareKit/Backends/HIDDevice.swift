// MARK: - HID Report Descriptor Parser

/// A parsed HID report descriptor: the global/local state machine flattened into
/// one `ReportItem` per Input/Output/Feature main item, mirroring what
/// `IOHIDManager` exposes as element dictionaries.
public struct HIDReportDescriptor: Sendable, Equatable {
    /// A usage ID together with its page, including extended four-byte usages.
    public struct Usage: Sendable, Equatable {
        public let page: UInt16
        public let id: UInt16
    }

    public struct ReportItem: Sendable, Equatable {
        public enum Direction: String, Sendable, Equatable {
            case input
            case output
            case feature
        }

        public let usagePage: UInt16
        public let usageReferences: [Usage]
        public var usages: [UInt16] { usageReferences.map(\.id) }
        public let direction: Direction
        public let isSigned: Bool
        public let isRelative: Bool
        public let isConstant: Bool
        public let reportID: UInt8
        public let reportSize: UInt32
        public let reportCount: UInt32
        public let logicalMinimum: Int32
        /// Int64 also represents the unsigned 32-bit maximum when the minimum is nonnegative.
        public let logicalMaximum: Int64
    }

    public let items: [ReportItem]
    public let vendorUsagePages: Set<UInt16>

    public init(items: [ReportItem], vendorUsagePages: Set<UInt16>) {
        self.items = items
        self.vendorUsagePages = vendorUsagePages
    }

    /// Parses complete items, stopping at truncated data or invalid global values.
    /// Unknown items are skipped. Local state is reset after every main item.
    public init(bytes: [UInt8]) {
        struct GlobalState {
            var usagePage: UInt16 = 0
            var reportSize: UInt32 = 0
            var reportCount: UInt32 = 0
            var reportID: UInt8 = 0
            var logicalMinimum: Int32 = 0
            var logicalMaximum: Int64 = 0
        }
        var global = GlobalState()
        var stack: [GlobalState] = []
        var usages: [Usage] = []
        var usageMinimum: Usage?
        var items: [ReportItem] = []
        var vendorPages = Set<UInt16>()
        var index = 0

        parsing: while index < bytes.count {
            let prefix = bytes[index]
            index += 1
            if prefix == 0xFE {
                guard bytes.count - index >= 2 else { break }
                let length = Int(bytes[index])
                guard bytes.count - index - 2 >= length else { break }
                index += 2 + length
                continue
            }

            // Size code 3 means four bytes, not three.
            let sizeCode = Int(prefix & 0x03)
            let size = sizeCode == 3 ? 4 : sizeCode
            guard bytes.count - index >= size else { break }
            var unsigned: UInt32 = 0
            for offset in 0..<size {
                unsigned |= UInt32(bytes[index + offset]) << (offset * 8)
            }
            index += size
            let shift = (4 - size) * 8
            let signed: Int32 = size == 0 ? 0 : Int32(bitPattern: unsigned << shift) >> shift
            let tag = prefix >> 4

            switch (prefix >> 2) & 0x03 {
            case 0: // Main
                let direction: ReportItem.Direction?
                switch tag {
                case 0x8: direction = .input
                case 0x9: direction = .output
                case 0xB: direction = .feature
                default: direction = nil
                }
                if let direction {
                    items.append(ReportItem(
                        usagePage: global.usagePage,
                        usageReferences: usages,
                        direction: direction,
                        isSigned: global.logicalMinimum < 0,
                        isRelative: unsigned & 0x04 != 0,
                        isConstant: unsigned & 0x01 != 0,
                        reportID: global.reportID,
                        reportSize: global.reportSize,
                        reportCount: global.reportCount,
                        logicalMinimum: global.logicalMinimum,
                        logicalMaximum: global.logicalMaximum
                    ))
                }
                usages = []
                usageMinimum = nil
            case 1: // Global
                switch tag {
                case 0x0:
                    guard let page = UInt16(exactly: unsigned) else { break parsing }
                    global.usagePage = page
                    if page >= 0xFF00 { vendorPages.insert(page) }
                case 0x1: global.logicalMinimum = signed
                case 0x2:
                    global.logicalMaximum = global.logicalMinimum < 0 ? Int64(signed) : Int64(unsigned)
                case 0x7: global.reportSize = unsigned
                case 0x8:
                    guard let id = UInt8(exactly: unsigned), id != 0 else { break parsing }
                    global.reportID = id
                case 0x9: global.reportCount = unsigned
                case 0xA: stack.append(global)
                case 0xB:
                    if let restored = stack.popLast() { global = restored }
                default: break
                }
            case 2: // Local
                let usage = Usage(
                    page: size == 4 ? UInt16(unsigned >> 16) : global.usagePage,
                    id: UInt16(truncatingIfNeeded: unsigned)
                )
                switch tag {
                case 0x0:
                    usages.append(usage)
                    if usage.page >= 0xFF00 { vendorPages.insert(usage.page) }
                case 0x1: usageMinimum = usage
                case 0x2:
                    if let minimum = usageMinimum,
                       minimum.page == usage.page, minimum.id <= usage.id {
                        usages.append(contentsOf: (minimum.id...usage.id).map {
                            Usage(page: usage.page, id: $0)
                        })
                        if usage.page >= 0xFF00 { vendorPages.insert(usage.page) }
                    }
                    usageMinimum = nil
                default: break
                }
            default: break
            }
        }
        self.items = items
        self.vendorUsagePages = vendorPages
    }

    public func items(
        in direction: ReportItem.Direction,
        usagePage: UInt16? = nil,
        usage: UInt16? = nil
    ) -> [ReportItem] {
        items.filter { item in
            guard item.direction == direction else { return false }
            if let usage {
                return item.usageReferences.contains { reference in
                    reference.id == usage && usagePage.map { $0 == reference.page } ?? true
                }
            }
            return usagePage.map { page in
                item.usagePage == page || item.usageReferences.contains { $0.page == page }
            } ?? true
        }
    }
}

// MARK: - Linux input_event (/dev/input/event*)

/// A decoded `struct input_event` from `/dev/input/event*`: its time, two
/// `unsigned long`s (16 bytes on 64-bit hosts, 8 on 32-bit ones), then
/// `type` u16 + `code` u16 + `value` i32, in the host's byte order.
public struct HIDInputEvent: Sendable, Equatable {
    public let type: UInt16
    public let code: UInt16
    public let value: Int32

    public init(type: UInt16, code: UInt16, value: Int32) {
        self.type = type
        self.code = code
        self.value = value
    }

    /// The time's size: seconds and microseconds, each an `unsigned long`.
    static let timeSize = 2 * MemoryLayout<UInt>.size

    public static let size = timeSize + 8

    /// Standard event types (`EV_*`).
    public static let evSyn: UInt16 = 0x00
    public static let evKey: UInt16 = 0x01
    public static let evRel: UInt16 = 0x02
    public static let evAbs: UInt16 = 0x03
    public static let evMSC: UInt16 = 0x04

    public static func parse(_ bytes: [UInt8]) -> [HIDInputEvent] {
        var events: [HIDInputEvent] = []
        var offset = 0
        while offset + HIDInputEvent.size <= bytes.count {
            // Skip the time; read type/code/value in the host's byte order.
            let fields = offset + HIDInputEvent.timeSize
            let type = bytes.hostInteger(at: fields, as: UInt16.self)
            let code = bytes.hostInteger(at: fields + 2, as: UInt16.self)
            let value = bytes.hostInteger(at: fields + 4, as: Int32.self)
            events.append(HIDInputEvent(type: type, code: code, value: value))
            offset += HIDInputEvent.size
        }
        return events
    }
}

// MARK: - hidraw connection

#if !os(Android)
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#else
import Darwin
#endif

/// A `~Copyable` RAII handle to a `/dev/hidraw*` device node.
public struct HIDConnection: ~Copyable {
    public let entry: RegistryEntry
    public let descriptor: HIDReportDescriptor?
    private var fd: Int32

    /// `HIDIOCGRDESC_SIZE` / `HIDIOCGRDESC` (`_IOR('H', …)` on `struct hidraw_report_descriptor`).
    private static let hidiocgrdescSize: UInt = 0x8004_4801
    private static let hidiocgrdesc: UInt = 0x9004_4802
    private static let maxDescriptorSize = 4096

    public init(entry: RegistryEntry) throws(IOError) {
        guard let devPath = entry.property(forKey: "DevicePath")?.stringValue else {
            throw .notFound
        }
        let descriptor = open(devPath, O_RDWR | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            let err = errno
            throw err == EACCES ? .notPrivileged : .systemError(errno: err)
        }
        self.entry = entry
        self.fd = descriptor
        self.descriptor = HIDConnection.readReportDescriptor(fd: descriptor)
    }

    /// Fetches and parses the HID report descriptor via `HIDIOCGRDESC`.
    private static func readReportDescriptor(fd: Int32) -> HIDReportDescriptor? {
        var size: UInt32 = 0
        guard ioctl(fd, Self.hidiocgrdescSize, &size) == 0, size > 0,
            size <= UInt32(maxDescriptorSize) else {
            return nil
        }
        // struct hidraw_report_descriptor { __u32 size; __u8 value[4096]; }
        var buffer = [UInt8](repeating: 0, count: 4 + maxDescriptorSize)
        buffer.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: size, as: UInt32.self)
        }
        let result = buffer.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return -1 }
            return ioctl(fd, Self.hidiocgrdesc, base)
        }
        guard result == 0 else { return nil }
        return HIDReportDescriptor(bytes: Array(buffer[4..<(4 + Int(size))]))
    }

    /// An `AsyncStream` of raw input reports read from the hidraw node.
    /// The poll loop ends when the stream is cancelled or the node disappears.
    public func reportStream() -> AsyncStream<[UInt8]> {
        // The task owns a duplicate so destroying the connection cannot invalidate
        // its descriptor or redirect reads to an unrelated, reused descriptor.
        let fd = fcntl(self.fd, F_DUPFD_CLOEXEC, 0)
        guard fd >= 0 else { return AsyncStream { $0.finish() } }
        return AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                defer { _ = systemClose(fd) }
                var pollDescriptor = pollfd()
                pollDescriptor.fd = fd
                pollDescriptor.events = Int16(POLLIN)
                while !Task.isCancelled {
                    // 250 ms poll so cancellation is noticed promptly.
                    let result = poll(&pollDescriptor, 1, 250)
                    if result < 0 {
                        if errno == EINTR { continue }
                        break
                    }
                    guard result > 0 else { continue }
                    if pollDescriptor.revents & Int16(POLLNVAL) != 0 { break }
                    if pollDescriptor.revents & Int16(POLLIN) == 0 {
                        if pollDescriptor.revents & Int16(POLLHUP | POLLERR) != 0 { break }
                        continue
                    }
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    let count = buffer.withUnsafeMutableBufferPointer { buf -> Int in
                        guard let base = buf.baseAddress else { return 0 }
                        return read(fd, base, buf.count)
                    }
                    if count > 0 {
                        continuation.yield(Array(buffer.prefix(count)))
                    } else if count == 0 {
                        break // device detached
                    } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                        break
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func writeReport(_ bytes: [UInt8]) throws(IOError) -> Int {
        let written = bytes.withUnsafeBufferPointer { buf -> Int in
            guard let base = buf.baseAddress else { return 0 }
            return write(fd, base, buf.count)
        }
        if written < 0 {
            throw .systemError(errno: errno)
        }
        return written
    }

    public func readReport(maxLength: Int = 64) throws(IOError) -> [UInt8] {
        guard maxLength > 0 else { throw .badArgument }
        var buffer = [UInt8](repeating: 0, count: maxLength)
        let count = buffer.withUnsafeMutableBufferPointer { buf -> Int in
            guard let base = buf.baseAddress else { return -1 }
            return read(fd, base, buf.count)
        }
        if count < 0 {
            let err = errno
            if err == EAGAIN || err == EWOULDBLOCK {
                return []
            }
            throw .systemError(errno: err)
        }
        return Array(buffer.prefix(count))
    }

    public consuming func close() {
        if fd >= 0 {
            _ = systemClose(fd)
            fd = -1
        }
    }

    deinit {
        if fd >= 0 {
            _ = systemClose(fd)
        }
    }
}
#endif
