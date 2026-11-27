/// Baud rates supported by `SerialConnection` (`cfsetspeed` values on Linux).
public enum SerialBaudRate: UInt32, Sendable, Hashable, CaseIterable {
    case baud300 = 300
    case baud600 = 600
    case baud1200 = 1200
    case baud2400 = 2400
    case baud4800 = 4800
    case baud9600 = 9600
    case baud19200 = 19200
    case baud38400 = 38400
    case baud57600 = 57600
    case baud115200 = 115200
    case baud230400 = 230400
}

public enum SerialParity: Sendable, Hashable {
    case none
    case even
    case odd
}

/// termios line configuration, mirroring the "8-N-1" style setup from
/// "Communicating with a Modem on a Serial Port".
public struct SerialPortConfiguration: Sendable, Hashable {
    public var baudRate: SerialBaudRate
    public var dataBits: Int  // 7 or 8
    public var parity: SerialParity
    public var stopBits: Int  // 1 or 2
    /// Raw mode: no echo, no line buffering, no input translation.
    public var isRaw: Bool

    public init(
        baudRate: SerialBaudRate = .baud115200,
        dataBits: Int = 8,
        parity: SerialParity = .none,
        stopBits: Int = 1,
        isRaw: Bool = true
    ) {
        self.baudRate = baudRate
        self.dataBits = dataBits
        self.parity = parity
        self.stopBits = stopBits
        self.isRaw = isRaw
    }

    public static let modemDefault = SerialPortConfiguration()
}

#if !os(Android)
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#else
import Darwin
#endif

/// A `~Copyable` RAII handle to a serial port backing an `IOSerialBSDClient`
/// registry entry (opened via its `DevicePath`, typically the dial-in node).
public struct SerialConnection: ~Copyable {
    public let entry: RegistryEntry
    public let devicePath: String
    private let fd: Int32

    public init(entry: RegistryEntry) throws(IOError) {
        guard let devPath = entry.property(forKey: "DevicePath")?.stringValue else {
            throw .notFound
        }
        // O_NOCTTY: never become the controlling terminal; NDELAY avoids blocking
        // on DCD until configured (matching the classic modem open sequence).
        let descriptor = open(devPath, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            let err = errno
            throw err == EACCES ? .notPrivileged : .systemError(errno: err)
        }
        self.entry = entry
        self.devicePath = devPath
        self.fd = descriptor
    }

    /// Applies a termios line configuration. Raises DTR/RTS so modems on the far
    /// end see the data-terminal-ready signal.
    public func configure(_ configuration: SerialPortConfiguration = .modemDefault) throws(IOError) {
        var attributes = termios()
        guard tcgetattr(fd, &attributes) == 0 else {
            throw .systemError(errno: errno)
        }

        if configuration.isRaw {
            cfmakeraw(&attributes)
        }

        // Baud rate.
        guard cfsetspeed(&attributes, speed_t(configuration.baudRate.rawValue)) == 0 else {
            throw .systemError(errno: errno)
        }

        // Data bits.
        attributes.c_cflag &= ~tcflag_t(CSIZE)
        switch configuration.dataBits {
        case 7: attributes.c_cflag |= tcflag_t(CS7)
        default: attributes.c_cflag |= tcflag_t(CS8)
        }

        // Parity.
        switch configuration.parity {
        case .none:
            attributes.c_cflag &= ~tcflag_t(PARENB)
            attributes.c_cflag &= ~tcflag_t(PARODD)
        case .even:
            attributes.c_cflag |= tcflag_t(PARENB)
            attributes.c_cflag &= ~tcflag_t(PARODD)
        case .odd:
            attributes.c_cflag |= tcflag_t(PARENB)
            attributes.c_cflag |= tcflag_t(PARODD)
        }

        // Stop bits.
        if configuration.stopBits == 2 {
            attributes.c_cflag |= tcflag_t(CSTOPB)
        } else {
            attributes.c_cflag &= ~tcflag_t(CSTOPB)
        }

        // Enable receiver, keep local line ownership; raise DTR/RTS below.
        attributes.c_cflag |= tcflag_t(CREAD)
        attributes.c_cflag |= tcflag_t(CLOCAL)

        // VMIN/VTIME for raw non-blocking reads (Linux: VMIN 6, VTIME 5; the
        // tuple index differs per platform, so write through the raw buffer).
        withUnsafeMutableBytes(of: &attributes.c_cc) { raw in
            raw[Int(VTIME)] = 0
            raw[Int(VMIN)] = 1
        }

        guard tcsetattr(fd, TCSANOW, &attributes) == 0 else {
            throw .systemError(errno: errno)
        }

        // Raise DTR and RTS.
        var status: Int32 = 0
        if ioctl(fd, UInt(TIOCMGET), &status) == 0 {
            status |= Int32(TIOCM_DTR) | Int32(TIOCM_RTS)
            _ = ioctl(fd, UInt(TIOCMSET), &status)
        }
    }

    public func write(_ bytes: [UInt8]) throws(IOError) -> Int {
        let written = bytes.withUnsafeBufferPointer { buf -> Int in
            guard let base = buf.baseAddress else { return 0 }
            return systemWrite(fd, base, buf.count)
        }
        if written < 0 {
            let err = errno
            if err == EAGAIN || err == EWOULDBLOCK { return 0 }
            throw .systemError(errno: err)
        }
        return written
    }

    /// Reads currently available bytes (never blocks; the fd is non-blocking).
    public func read(maxLength: Int = 4096) throws(IOError) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: maxLength)
        let count = buffer.withUnsafeMutableBufferPointer { buf -> Int in
            guard let base = buf.baseAddress else { return 0 }
            return systemRead(fd, base, buf.count)
        }
        if count < 0 {
            let err = errno
            if err == EAGAIN || err == EWOULDBLOCK || err == EINTR {
                return []
            }
            throw .systemError(errno: err)
        }
        return Array(buffer.prefix(count))
    }

    /// An `AsyncStream` of chunks read from the port; ends when cancelled,
    /// the port disappears, or an error occurs.
    public func dataStream() -> AsyncStream<[UInt8]> {
        let fd = self.fd
        return AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                var pollDescriptor = pollfd()
                pollDescriptor.fd = fd
                pollDescriptor.events = Int16(POLLIN)
                while !Task.isCancelled {
                    guard poll(&pollDescriptor, 1, 250) > 0 else { continue }
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    let count = buffer.withUnsafeMutableBufferPointer { buf -> Int in
                        guard let base = buf.baseAddress else { return 0 }
                        return systemRead(fd, base, buf.count)
                    }
                    if count > 0 {
                        continuation.yield(Array(buffer.prefix(count)))
                    } else if count == 0 {
                        break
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

    /// Flushes both directions (`TCIOFLUSH` discards pending data).
    public func discardPendingData() {
        _ = tcflush(fd, TCIOFLUSH)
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
#endif
