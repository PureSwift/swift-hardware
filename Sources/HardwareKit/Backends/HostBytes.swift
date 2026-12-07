extension Array where Element == UInt8 {
    /// The integer at `offset`, in the host's byte order, as the kernel
    /// writes netlink headers and input events: big-endian on PowerPC.
    func hostInteger<T: FixedWidthInteger>(at offset: Int, as type: T.Type = T.self) -> T {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
    }
}
