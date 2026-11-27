/// Provides hardware discovery and monitoring for one registry.
/// Create a separate backend instance for each registry.
public protocol HardwareBackend: Sendable {
    /// Populates the initial registry synchronously.
    ///
    /// During startup, use the registry's mutation and direct lookup methods.
    /// Matching queries and notification subscriptions wait for startup to finish.
    func populateBaseline(into registry: HardwareRegistry)

    /// Starts delivering live changes after initial discovery.
    func startMonitoring(into registry: HardwareRegistry)
}

enum PlatformHardwareBackend {
    static func make() -> any HardwareBackend {
        #if os(Android)
        AndroidBinderBackend()
        #elseif os(Linux)
        LinuxHardwareBackend()
        #elseif canImport(IOKit)
        IOKitHardwareBackend()
        #else
        #error("HardwareKit requires Linux, Android, or IOKit.")
        #endif
    }
}
