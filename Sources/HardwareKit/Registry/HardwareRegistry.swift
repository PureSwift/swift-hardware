import Foundation
import Synchronization

public enum RegistryEvent: Sendable {
    case matched(RegistryEntry)
    case terminated(RegistryEntry)
    case propertiesChanged(RegistryEntry)
}

public final class HardwareRegistry: Sendable {
    public static let shared = HardwareRegistry()

    private struct Subscription {
        let query: ServiceQuery
        let continuation: AsyncStream<RegistryEvent>.Continuation
    }

    private struct State {
        var nextID: UInt64 = 1
        var entriesByPath: [String: RegistryEntry] = [:]
        var entriesByID: [UInt64: RegistryEntry] = [:]
        var roots: [Plane: RegistryEntry] = [:]
        var subscriptions: [UInt64: Subscription] = [:]
        var nextSubscriptionID: UInt64 = 1
        var isBootstrapped: Bool = false
        // Linux netdev name -> Darwin BSD name ("wlan0" -> "en1"), stable across hot-plug.
        var bsdNamesByInterface: [String: String] = [:]
    }

    private let state = Mutex(State())
    private let bootstrapLock = NSLock()
    private let backend: any HardwareBackend
    private let monitorsChanges: Bool

    public convenience init(monitorsChanges: Bool = true) {
        self.init(backend: PlatformHardwareBackend.make(), monitorsChanges: monitorsChanges)
    }

    /// Use a captured filesystem and disable monitoring for deterministic offline inspection.
    public convenience init(scanner: SysfsScanner, monitorsChanges: Bool = true) {
        self.init(backend: LinuxHardwareBackend(scanner: scanner), monitorsChanges: monitorsChanges)
    }

    public init(backend: any HardwareBackend, monitorsChanges: Bool = true) {
        self.backend = backend
        self.monitorsChanges = monitorsChanges
        let root = RegistryEntry(
            id: 1,
            pathKey: "/",
            className: "IORegistryEntry",
            name: "Root",
            superclasses: []
        )
        state.withLock { s in
            s.nextID = 2
            s.entriesByPath["/"] = root
            s.entriesByID[1] = root
            s.roots[.service] = root
            s.roots[.deviceTree] = root
            s.roots[.power] = root
        }
    }

    func backendPowerSources() -> [PowerSourceSnapshot]? {
        (backend as? any PowerSourceBackend)?.currentPowerSources()
    }

    public func bootstrapIfNeeded() {
        // Queries from other threads wait until the baseline is complete.
        // Backend startup writes directly to the registry without querying it.
        bootstrapLock.lock()
        defer { bootstrapLock.unlock() }
        guard !state.withLock({ $0.isBootstrapped }) else { return }
        backend.populateBaseline(into: self)
        state.withLock { $0.isBootstrapped = true }
        if monitorsChanges { backend.startMonitoring(into: self) }
    }

    public func rootEntry(in plane: Plane = .service) -> RegistryEntry {
        state.withLock { $0.roots[plane] ?? $0.entriesByID[1]! }
    }

    public func entry(forID id: UInt64) -> RegistryEntry? {
        state.withLock { $0.entriesByID[id] }
    }

    public func entry(forPathKey pathKey: String) -> RegistryEntry? {
        state.withLock { $0.entriesByPath[pathKey] }
    }

    @discardableResult
    public func registerService(
        pathKey: String,
        className: String,
        name: String,
        superclasses: [String] = ["IORegistryEntry", "IOService"],
        properties: [String: PropertyValue] = [:],
        parentPathKey: String = "/",
        plane: Plane = .service
    ) -> RegistryEntry {
        let (entry, isNew, listeners) = state.withLock { s -> (RegistryEntry, Bool, [Subscription]) in
            if let existing = s.entriesByPath[pathKey] {
                existing.updateProperties(properties)
                let parent = s.entriesByPath[parentPathKey] ?? s.roots[plane]
                if existing.parent(in: plane)?.id != parent?.id {
                    existing.detachFromParent(in: plane)
                    parent?.attachChild(existing, in: plane)
                }
                let matchingSubs = s.subscriptions.values.filter { existing.matches($0.query) }
                return (existing, false, matchingSubs)
            }

            let id = s.nextID
            s.nextID += 1
            let created = RegistryEntry(
                id: id,
                pathKey: pathKey,
                className: className,
                name: name,
                superclasses: superclasses,
                properties: properties
            )
            s.entriesByPath[pathKey] = created
            s.entriesByID[id] = created

            let parent = s.entriesByPath[parentPathKey] ?? s.roots[plane] ?? s.entriesByID[1]!
            parent.attachChild(created, in: plane)

            let matchingSubs = s.subscriptions.values.filter { created.matches($0.query) }
            return (created, true, matchingSubs)
        }

        let event: RegistryEvent = isNew ? .matched(entry) : .propertiesChanged(entry)
        for sub in listeners {
            sub.continuation.yield(event)
        }
        return entry
    }

    /// Updates properties on an existing service and notifies matching subscribers
    /// with a `propertiesChanged` event. No-op when the path is not registered.
    public func updateProperties(_ updates: [String: PropertyValue], forServiceAt pathKey: String) {
        let listeners = state.withLock { s -> [Subscription]? in
            guard let entry = s.entriesByPath[pathKey] else { return nil }
            entry.updateProperties(updates)
            return s.subscriptions.values.filter { entry.matches($0.query) }
        }
        guard let listeners, let entry = entry(forPathKey: pathKey) else { return }
        for sub in listeners {
            sub.continuation.yield(.propertiesChanged(entry))
        }
    }

    internal func refreshService(
        at pathKey: String,
        properties: [String: PropertyValue]?,
        parentPathKey: String
    ) {
        let change = state.withLock { s -> (RegistryEntry, [Subscription])? in
            guard let entry = s.entriesByPath[pathKey], let parent = s.entriesByPath[parentPathKey] else {
                return nil
            }
            let propertiesChanged = properties.map { entry.replaceProperties($0) } ?? false
            let parentChanged = entry.parent()?.id != parent.id
            if parentChanged {
                entry.detachFromParent()
                parent.attachChild(entry)
            }
            guard propertiesChanged || parentChanged else { return nil }
            return (entry, s.subscriptions.values.filter { entry.matches($0.query) })
        }
        guard let (entry, listeners) = change else { return }
        for sub in listeners {
            sub.continuation.yield(.propertiesChanged(entry))
        }
    }

    public func removeService(pathKey: String) {
        // Release the stable BSD-name mapping even when no entry exists
        // (e.g. a net interface unregistered before its sysfs entry existed).
        if pathKey.hasPrefix("/net/interface/") {
            let iface = String(pathKey.dropFirst("/net/interface/".count))
            _ = state.withLock { s in
                s.bsdNamesByInterface.removeValue(forKey: iface)
            }
        }

        let removedInfo = state.withLock { s -> (RegistryEntry, [Subscription])? in
            guard let entry = s.entriesByPath.removeValue(forKey: pathKey) else {
                return nil
            }
            s.entriesByID.removeValue(forKey: entry.id)
            let matchingSubs = s.subscriptions.values.filter { entry.matches($0.query) }
            return (entry, matchingSubs)
        }

        guard let (entry, listeners) = removedInfo else { return }
        entry.detachFromParent(in: .service)
        entry.detachFromParent(in: .deviceTree)
        entry.detachFromParent(in: .power)

        for sub in listeners {
            sub.continuation.yield(.terminated(entry))
        }
    }

    public func matchingServices(_ query: ServiceQuery) -> [RegistryEntry] {
        bootstrapIfNeeded()
        return state.withLock { s in
            s.entriesByID.values
                .filter { $0.id != 1 && $0.matches(query) }
                .sorted { $0.id < $1.id }
        }
    }

    public func firstMatchingService(_ query: ServiceQuery) -> RegistryEntry? {
        matchingServices(query).first
    }

    /// Atomically reserves one stable BSD name for a Linux interface.
    public func allocateBSDName(for interfaceName: String, preferred: String? = nil) -> String {
        state.withLock { state in
            if let existing = state.bsdNamesByInterface[interfaceName] { return existing }
            let used = Set(state.bsdNamesByInterface.values)
            let name: String
            if let preferred, !used.contains(preferred) {
                name = preferred
            } else {
                var index = 0
                while used.contains("en\(index)") { index += 1 }
                name = "en\(index)"
            }
            state.bsdNamesByInterface[interfaceName] = name
            return name
        }
    }

    /// Returns the next unused `en<N>` BSD name for a newly seen network interface.
    public func nextAvailableBSDName() -> String {
        state.withLock { s in
            let used = Set(s.bsdNamesByInterface.values)
            var index = 0
            while used.contains("en\(index)") { index += 1 }
            return "en\(index)"
        }
    }

    /// Records the stable Linux netdev -> BSD name mapping (see `SysfsScanner`).
    public func recordBSDName(_ bsdName: String, for interfaceName: String) {
        state.withLock { s in
            s.bsdNamesByInterface[interfaceName] = bsdName
        }
    }

    /// The stable BSD name previously assigned to a Linux netdev, if any.
    public func bsdName(for interfaceName: String) -> String? {
        state.withLock { $0.bsdNamesByInterface[interfaceName] }
    }

    public func notifications(matching query: ServiceQuery) -> AsyncStream<RegistryEvent> {
        bootstrapIfNeeded()
        return AsyncStream { continuation in
            let (subID, initialMatches) = state.withLock { s -> (UInt64, [RegistryEntry]) in
                let id = s.nextSubscriptionID
                s.nextSubscriptionID += 1
                s.subscriptions[id] = Subscription(query: query, continuation: continuation)
                let existing = s.entriesByID.values
                    .filter { $0.id != 1 && $0.matches(query) }
                    .sorted { $0.id < $1.id }
                return (id, existing)
            }

            // Deliver existing matching services immediately, matching IOServiceAddMatchingNotification semantics
            for entry in initialMatches {
                continuation.yield(.matched(entry))
            }

            continuation.onTermination = { [weak self] _ in
                self?.state.withLock { s in
                    _ = s.subscriptions.removeValue(forKey: subID)
                }
            }
        }
    }
}
