@_exported import struct Foundation.UUID

public enum HardwareKit {
    public static func start(registry: HardwareRegistry = .shared) {
        registry.bootstrapIfNeeded()
    }
}
