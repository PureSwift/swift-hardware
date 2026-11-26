public enum IOError: Error, Sendable, Hashable {
    case unsupported
    case notFound
    case noDevice
    case notOpen
    case badArgument
    case notPrivileged
    case busy
    case timeout
    case systemError(errno: Int32)
}
