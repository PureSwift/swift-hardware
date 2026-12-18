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

#if os(iOS)
/// iOS lets apps see no hardware: the registry stays empty.
private struct UnavailableHardwareBackend: HardwareBackend {
    func populateBaseline(into registry: HardwareRegistry) {}
    func startMonitoring(into registry: HardwareRegistry) {}
}
#endif

enum PlatformHardwareBackend {
    static func make() -> any HardwareBackend {
        #if os(Android)
        AndroidHardwareBackend()
        #elseif os(Linux)
        LinuxHardwareBackend()
        #elseif canImport(IOKit)
        IOKitHardwareBackend()
        #elseif os(iOS)
        UnavailableHardwareBackend()
        #else
        #error("HardwareKit requires Linux, Android, iOS, or IOKit.")
        #endif
    }
}
