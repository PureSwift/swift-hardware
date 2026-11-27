import Synchronization

public struct PowerSourceSnapshot: Sendable, Hashable {
    public let name: String
    public let currentCapacity: Int
    public let maxCapacity: Int
    public let isCharging: Bool
    public let externalConnected: Bool

    public init(
        name: String,
        currentCapacity: Int,
        maxCapacity: Int,
        isCharging: Bool,
        externalConnected: Bool
    ) {
        self.name = name
        self.currentCapacity = currentCapacity
        self.maxCapacity = maxCapacity
        self.isCharging = isCharging
        self.externalConnected = externalConnected
    }
}

/// Allows a hardware backend to supply power-source snapshots from its platform API.
protocol PowerSourceBackend: HardwareBackend {
    func currentPowerSources() -> [PowerSourceSnapshot]?
}

public protocol SleepAssertionBackend: AnyObject, Sendable {
    func releaseAssertion()
}

/// Creates one backend per `SleepAssertion` (each DBus inhibit lock gets its own
/// cookie); installed process-wide by `HardwareKitDBus`.
public protocol SleepAssertionBackendFactory: Sendable {
    func makeBackend(reason: String) -> any SleepAssertionBackend
}

/// RAII sleep-inhibition lock (`IOPMAssertionCreateWithName` analogue).
/// Releasing (or dropping) the assertion ends the inhibition.
public struct SleepAssertion: ~Copyable {
    public let reason: String
    private let backend: (any SleepAssertionBackend)?
    private var released = false

    public init(reason: String, backend: (any SleepAssertionBackend)? = nil) {
        self.reason = reason
        self.backend = backend
    }

    public consuming func release() {
        released = true
        backend?.releaseAssertion()
    }

    deinit {
        if !released {
            backend?.releaseAssertion()
        }
    }
}

public enum PowerManagement {
    /// An optional process-wide override for the platform sleep assertion.
    private static let sleepBackendFactory = Mutex<(any SleepAssertionBackendFactory)?>(nil)

    /// Snapshot of the batteries and UPS devices available to the selected backend.
    public static func currentPowerSources(
        in registry: HardwareRegistry = .shared
    ) -> [PowerSourceSnapshot] {
        if let sources = registry.backendPowerSources() { return sources }
        let batteries = registry.matchingServices(.matching(className: "IOPMPowerSource"))
        return batteries.map { entry in
            let props = entry.properties()
            return PowerSourceSnapshot(
                name: entry.name,
                currentCapacity: Int(props["CurrentCapacity"]?.intValue ?? 100),
                maxCapacity: Int(props["MaxCapacity"]?.intValue ?? 100),
                isCharging: props["IsCharging"]?.boolValue ?? false,
                externalConnected: props["ExternalConnected"]?.boolValue ?? true
            )
        }
    }

    /// Overrides sleep inhibition process-wide. Pass nil to restore the platform default.
    public static func setSleepAssertionBackendFactory(
        _ factory: (any SleepAssertionBackendFactory)?
    ) {
        sleepBackendFactory.withLock { $0 = factory }
    }

    /// Creates an idle-sleep assertion using the installed factory or the platform default.
    public static func createSleepAssertion(reason: String) -> SleepAssertion {
        if let factory = sleepBackendFactory.withLock({ $0 }) {
            return SleepAssertion(reason: reason, backend: factory.makeBackend(reason: reason))
        }
        #if os(macOS)
        return SleepAssertion(reason: reason, backend: IOKitPowerProvider.makeSleepAssertion(reason: reason))
        #else
        return SleepAssertion(reason: reason)
        #endif
    }
}
