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
    /// Process-wide backend factory installed by `HardwareKitDBus`
    /// (logind / ScreenSaver inhibit).
    private static let sleepBackendFactory = Mutex<(any SleepAssertionBackendFactory)?>(nil)

    /// Snapshot of every battery/UPS power source in the registry.
    public static func currentPowerSources(
        in registry: HardwareRegistry = .shared
    ) -> [PowerSourceSnapshot] {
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

    /// Installs the process-wide sleep-inhibition backend factory
    /// (used by `HardwareKitDBus`).
    public static func setSleepAssertionBackendFactory(
        _ factory: (any SleepAssertionBackendFactory)?
    ) {
        sleepBackendFactory.withLock { $0 = factory }
    }

    /// Creates a sleep assertion (`IOPMAssertionCreateWithName` analogue).
    /// Without a DBus backend installed this is a no-op lock that still enforces
    /// balanced create/release semantics.
    public static func createSleepAssertion(reason: String) -> SleepAssertion {
        guard let factory = sleepBackendFactory.withLock({ $0 }) else {
            return SleepAssertion(reason: reason)
        }
        return SleepAssertion(reason: reason, backend: factory.makeBackend(reason: reason))
    }
}
