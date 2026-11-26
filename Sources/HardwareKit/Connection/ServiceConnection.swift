public protocol ConnectionBackend: AnyObject, Sendable {
    func callMethod(
        selector: UInt32,
        scalarInputs: [UInt64],
        structInput: UnsafeRawBufferPointer?,
        scalarOutputCount: Int,
        structOutput: UnsafeMutableRawBufferPointer?
    ) throws(IOError) -> (scalars: [UInt64], structBytesWritten: Int)

    func mapMemory(type: UInt32, options: UInt32) throws(IOError) -> MappedRegion
    func close()
}

public struct ServiceConnection: ~Copyable {
    public let service: RegistryEntry
    public let type: UInt32
    private let backend: any ConnectionBackend
    private var isClosed: Bool = false

    public init(service: RegistryEntry, type: UInt32, backend: any ConnectionBackend) {
        self.service = service
        self.type = type
        self.backend = backend
    }

    public func callMethod(
        selector: UInt32,
        scalarInputs: [UInt64] = [],
        structInput: UnsafeRawBufferPointer? = nil,
        scalarOutputCount: Int = 0,
        structOutput: UnsafeMutableRawBufferPointer? = nil
    ) throws(IOError) -> (scalars: [UInt64], structBytesWritten: Int) {
        guard !isClosed else { throw .notOpen }
        return try backend.callMethod(
            selector: selector,
            scalarInputs: scalarInputs,
            structInput: structInput,
            scalarOutputCount: scalarOutputCount,
            structOutput: structOutput
        )
    }

    public func mapMemory(type: UInt32, options: UInt32 = 0) throws(IOError) -> MappedRegion {
        guard !isClosed else { throw .notOpen }
        return try backend.mapMemory(type: type, options: options)
    }

    public consuming func close() {
        isClosed = true
        backend.close()
    }

    deinit {
        if !isClosed {
            backend.close()
        }
    }
}

/// Reference-counted box for C ABI handle tables (`PerryIOKit`) that cannot own `~Copyable` values directly.
public final class BoxedServiceConnection: Sendable {
    private let backend: any ConnectionBackend
    public let service: RegistryEntry
    public let type: UInt32

    public init(service: RegistryEntry, type: UInt32, backend: any ConnectionBackend) {
        self.service = service
        self.type = type
        self.backend = backend
    }

    public func callMethod(
        selector: UInt32,
        scalarInputs: [UInt64] = [],
        structInput: UnsafeRawBufferPointer? = nil,
        scalarOutputCount: Int = 0,
        structOutput: UnsafeMutableRawBufferPointer? = nil
    ) throws(IOError) -> (scalars: [UInt64], structBytesWritten: Int) {
        try backend.callMethod(
            selector: selector,
            scalarInputs: scalarInputs,
            structInput: structInput,
            scalarOutputCount: scalarOutputCount,
            structOutput: structOutput
        )
    }

    public func mapMemory(type: UInt32, options: UInt32 = 0) throws(IOError) -> MappedRegion {
        try backend.mapMemory(type: type, options: options)
    }

    public func close() {
        backend.close()
    }
}
