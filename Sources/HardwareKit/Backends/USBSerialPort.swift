/// A serial port on a USB CDC-ACM device (Arduino, modems, most USB-to-serial boards), driven
/// with bulk transfers over a `USBConnection`. This is the serial port where `/dev/tty*` is out
/// of reach, as on Android; it works on any platform that has `USBConnection`.
public struct USBSerialPort: ~Copyable {
    /// Where the data flows, read from the configuration descriptor.
    public struct Endpoints: Sendable, Equatable {
        /// The communications interface, which takes the line settings; nil when the device has none.
        public var control: Int?
        public var data: Int
        public var bulkIn: UInt8
        public var bulkOut: UInt8
    }

    /// Finds the CDC data interface and its bulk endpoints in descriptors as `USBConnection.rawDescriptors()`
    /// returns them.
    public static func endpoints(inDescriptors bytes: [UInt8]) -> Endpoints? {
        var control: Int?
        var data: Int?
        var bulkIn: UInt8?
        var bulkOut: UInt8?
        var interfaceClass: UInt8 = 0
        var interfaceNumber = 0
        var offset = 0
        while offset + 2 <= bytes.count {
            let length = Int(bytes[offset])
            guard length >= 2, offset + length <= bytes.count else { break }
            switch bytes[offset + 1] {
            case 0x04 where length >= 9:
                interfaceNumber = Int(bytes[offset + 2])
                interfaceClass = bytes[offset + 5]
                if interfaceClass == 0x02, bytes[offset + 6] == 0x02, control == nil { control = interfaceNumber }
                if interfaceClass == 0x0A, data == nil { data = interfaceNumber }
            case 0x05 where length >= 7 && interfaceClass == 0x0A && data == interfaceNumber:
                let address = bytes[offset + 2]
                guard bytes[offset + 3] & 0x03 == 2 else { break }  // bulk
                if address & 0x80 != 0 { bulkIn = bulkIn ?? address } else { bulkOut = bulkOut ?? address }
            default:
                break
            }
            offset += length
        }
        guard let data, let bulkIn, let bulkOut else { return nil }
        return Endpoints(control: control, data: data, bulkIn: bulkIn, bulkOut: bulkOut)
    }

    /// `SET_LINE_CODING`'s seven bytes: the rate, then stop bits, parity and data bits.
    static func lineCoding(baudRate: UInt32, dataBits: Int, parity: SerialParity, stopBits: Int) -> [UInt8] {
        [
            UInt8(truncatingIfNeeded: baudRate), UInt8(truncatingIfNeeded: baudRate >> 8),
            UInt8(truncatingIfNeeded: baudRate >> 16), UInt8(truncatingIfNeeded: baudRate >> 24),
            stopBits == 2 ? 2 : 0,
            parity == .odd ? 1 : (parity == .even ? 2 : 0),
            UInt8(dataBits),
        ]
    }

    public let endpoints: Endpoints
    private let connection: USBConnection

    /// Claims the interfaces, sets the line and raises DTR and RTS.
    public init(
        connection: consuming USBConnection,
        configuration: SerialPortConfiguration = SerialPortConfiguration()
    ) throws(IOError) {
        let descriptors = try connection.rawDescriptors()
        guard let endpoints = Self.endpoints(inDescriptors: descriptors) else { throw .notFound }
        if let control = endpoints.control { try connection.claimInterface(control) }
        try connection.claimInterface(endpoints.data)
        if let control = endpoints.control {
            // SET_LINE_CODING, then SET_CONTROL_LINE_STATE with DTR and RTS.
            _ = try connection.controlTransfer(USBControlTransfer(
                direction: .hostToDevice, recipient: .interface, requestType: 1, request: 0x20,
                index: UInt16(control),
                data: Self.lineCoding(
                    baudRate: configuration.baudRate.rawValue, dataBits: configuration.dataBits,
                    parity: configuration.parity, stopBits: configuration.stopBits
                )
            ))
            _ = try connection.controlTransfer(USBControlTransfer(
                direction: .hostToDevice, recipient: .interface, requestType: 1, request: 0x22,
                value: 0x03, index: UInt16(control)
            ))
        }
        self.endpoints = endpoints
        self.connection = connection
    }

    public func write(_ bytes: [UInt8], timeout: UInt32 = 5000) throws(IOError) {
        _ = try connection.bulkTransfer(endpoint: endpoints.bulkOut, data: bytes, timeout: timeout)
    }

    /// Reads what the device has sent, up to `maxLength` bytes.
    public func read(maxLength: Int = 512, timeout: UInt32 = 1000) throws(IOError) -> [UInt8] {
        try connection.bulkTransfer(endpoint: endpoints.bulkIn, data: [], maxLength: maxLength, timeout: timeout)
    }

    public consuming func close() {
        connection.close()
    }
}
