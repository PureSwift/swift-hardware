#if canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#else
import Darwin
#endif

public struct MappedRegion: ~Copyable {
    public let address: UnsafeMutableRawPointer
    public let size: Int
    private let unmapOnDeinit: Bool

    public init(address: UnsafeMutableRawPointer, size: Int, unmapOnDeinit: Bool = true) {
        self.address = address
        self.size = size
        self.unmapOnDeinit = unmapOnDeinit
    }

    deinit {
        if unmapOnDeinit, size > 0 {
            _ = munmap(address, size)
        }
    }
}
