public struct Plane: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }

    public static let service = Plane("IOService")
    public static let deviceTree = Plane("IODeviceTree")
    public static let power = Plane("IOPower")
    public static let usb = Plane("IOUSB")
}
