import DBus
import Foundation
import HardwareKit
import Synchronization

/// Bridges `PureSwift/DBus` (`org.freedesktop.UPower`, `org.freedesktop.login1`,
/// `org.freedesktop.ScreenSaver`) into `HardwareRegistry` and `PowerManagement`
/// without requiring root privileges.
public final class DBusPowerProvider: Sendable {
    public static let shared = DBusPowerProvider()

    private let systemConnection = Mutex<DBusConnection?>(nil)
    private let sessionConnection = Mutex<DBusConnection?>(nil)
    private let sleepListeners = Mutex<[SleepListenerBox]>([])

    /// `AsyncStream.Continuation` is a struct, so identity-based removal needs a class box.
    private final class SleepListenerBox: Sendable {
        let continuation: AsyncStream<Bool>.Continuation
        init(_ continuation: AsyncStream<Bool>.Continuation) {
            self.continuation = continuation
        }
    }
    /// Reasons a DisplayDevice refresh is already in flight (dedup coalescing).
    private let isRefreshing = Mutex(false)

    public init() {}

    /// Connects to the system bus, refreshes power sources from UPower, subscribes
    /// to `PrepareForSleep`, and installs the sleep-assertion backend factory.
    /// Fails soft: without a session bus the ScreenSaver backend is skipped;
    /// without a system bus the provider is inert.
    public func register(with registry: HardwareRegistry = .shared) async {
        guard let system = try? await DBusConnection.connect(to: .system) else { return }
        systemConnection.withLock { $0 = system }

        await refreshPowerSources(on: system, registry: registry)
        subscribeToUPowerChanges(on: system, registry: registry)
        subscribeToPrepareForSleep(on: system, registry: registry)
        await installSleepAssertionBackend()
    }

    // MARK: - UPower

    /// Pulls `org.freedesktop.UPower.Device` properties for the composite
    /// `DisplayDevice` into the registry's battery entry (or the root domain
    /// when no sysfs battery exists).
    public func refreshPowerSources(on connection: DBusConnection, registry: HardwareRegistry) async {
        guard let reply = try? await connection.callMethod(
            destination: DBusBusName(rawValue: "org.freedesktop.UPower")!,
            path: DBusObjectPath(rawValue: "/org/freedesktop/UPower/devices/DisplayDevice")!,
            interface: DBusInterface(rawValue: "org.freedesktop.DBus.Properties")!,
            method: DBusMember(rawValue: "GetAll")!,
            arguments: [.string("org.freedesktop.UPower.Device")],
            timeout: .seconds(5)
        ), reply.count == 1 else {
            return
        }

        var properties: [String: PropertyValue] = [:]
        if case .dictionary(let dict)? = reply.first {
            for entry in dict {
                guard case .string(let name) = entry.key,
                    case .variant(let variant) = entry.value else { continue }
                switch variant.element {
                case .boolean(let value): properties[name] = .bool(value)
                case .uint32(let value): properties[name] = .uint(UInt64(value))
                case .int64(let value): properties[name] = .int(value)
                case .double(let value): properties[name] = .int(Int64(value))
                default: break
                }
            }
        }
        guard !properties.isEmpty else { return }

        // UPower `DeviceState`: 1 = charging, 4 = fully charged.
        let state = properties["State"]?.uintValue ?? 0
        properties["IsCharging"] = .bool(state == 1 || state == 5)
        properties["ExternalConnected"] = .bool(state == 1 || state == 4 || state == 5)

        if let battery = registry.firstMatchingService(.matching(className: "IOPMPowerSource")) {
            registry.updateProperties(properties, forServiceAt: battery.pathKey)
        } else {
            registry.updateProperties(properties, forServiceAt: "/power/root")
        }
    }

    private func subscribeToUPowerChanges(on connection: DBusConnection, registry: HardwareRegistry) {
        let rule = DBusMatchRule(
            type: .signal,
            interface: DBusInterface(rawValue: "org.freedesktop.DBus.Properties")!,
            member: DBusMember(rawValue: "PropertiesChanged")!,
            pathNamespace: DBusObjectPath(rawValue: "/org/freedesktop/UPower")!
        )
        Task.detached(priority: .utility) { [weak self] in
            guard let stream = try? await connection.signals(matching: rule) else { return }
            for await _ in stream {
                guard let self else { return }
                // Coalesce bursts of PropertiesChanged into one refresh.
                let shouldRefresh = self.isRefreshing.withLock { busy -> Bool in
                    guard !busy else { return false }
                    busy = true
                    return true
                }
                guard shouldRefresh else { continue }
                await self.refreshPowerSources(on: connection, registry: registry)
                self.isRefreshing.withLock { $0 = false }
            }
        }
    }

    // MARK: - PrepareForSleep

    /// `true` when the system is about to sleep, `false` right after waking.
    public func prepareForSleep() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let box = SleepListenerBox(continuation)
            sleepListeners.withLock { $0.append(box) }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.sleepListeners.withLock { listeners in
                    listeners.removeAll { $0 === box }
                }
            }
        }
    }

    private func subscribeToPrepareForSleep(on connection: DBusConnection, registry: HardwareRegistry) {
        let rule = DBusMatchRule(
            type: .signal,
            sender: DBusBusName(rawValue: "org.freedesktop.login1")!,
            interface: DBusInterface(rawValue: "org.freedesktop.login1.Manager")!,
            member: DBusMember(rawValue: "PrepareForSleep")!
        )
        Task.detached(priority: .utility) { [weak self] in
            guard let stream = try? await connection.signals(matching: rule) else { return }
            for await signal in stream {
                guard case .boolean(let isSleeping)? = signal.arguments.first else { continue }
                registry.updateProperties(
                    ["PrepareForSleep": .bool(isSleeping)],
                    forServiceAt: "/power/root"
                )
                guard let self else { return }
                self.sleepListeners.withLock { listeners in
                    for listener in listeners {
                        listener.continuation.yield(isSleeping)
                    }
                }
            }
        }
    }

    // MARK: - Sleep assertions (ScreenSaver inhibit)

    private func installSleepAssertionBackend() async {
        guard let session = try? await DBusConnection.connect(to: .session) else { return }
        sessionConnection.withLock { $0 = session }
        PowerManagement.setSleepAssertionBackendFactory(
            ScreenSaverInhibitFactory(provider: self)
        )
    }

    /// One `org.freedesktop.ScreenSaver.Inhibit` cookie per assertion.
    private final class ScreenSaverInhibit: SleepAssertionBackend {
        private let connection: DBusConnection
        private let state = Mutex<State>(State())

        private struct State {
            var cookie: UInt32?
            var isReleased = false
        }

        init(connection: DBusConnection, applicationName: String, reason: String) {
            self.connection = connection
            Task.detached(priority: .utility) {
                guard let reply = try? await connection.callMethod(
                    destination: DBusBusName(rawValue: "org.freedesktop.ScreenSaver")!,
                    path: DBusObjectPath(rawValue: "/org/freedesktop/ScreenSaver")!,
                    interface: DBusInterface(rawValue: "org.freedesktop.ScreenSaver")!,
                    method: DBusMember(rawValue: "Inhibit")!,
                    arguments: [.string(applicationName), .string(reason)],
                    timeout: .seconds(5)
                ), case .uint32(let cookie)? = reply.first else {
                    return
                }
                // Release may already have been requested while the reply was in flight.
                let unblock = self.state.withLock { state -> Bool in
                    guard state.cookie == nil else { return false }
                    state.cookie = cookie
                    return !state.isReleased
                }
                if unblock {
                    self.uninhibit(cookie: cookie)
                }
            }
        }

        func releaseAssertion() {
            let cookie = state.withLock { state -> UInt32? in
                state.isReleased = true
                let cookie = state.cookie
                state.cookie = nil
                return cookie
            }
            if let cookie {
                uninhibit(cookie: cookie)
            }
        }

        private func uninhibit(cookie: UInt32) {
            Task.detached(priority: .utility) {
                try? await self.connection.callMethod(
                    destination: DBusBusName(rawValue: "org.freedesktop.ScreenSaver")!,
                    path: DBusObjectPath(rawValue: "/org/freedesktop/ScreenSaver")!,
                    interface: DBusInterface(rawValue: "org.freedesktop.ScreenSaver")!,
                    method: DBusMember(rawValue: "UnInhibit")!,
                    arguments: [.uint32(cookie)],
                    timeout: .seconds(5)
                )
            }
        }
    }

    private struct ScreenSaverInhibitFactory: SleepAssertionBackendFactory {
        let provider: DBusPowerProvider

        func makeBackend(reason: String) -> any SleepAssertionBackend {
            guard let connection = provider.sessionConnection.withLock({ $0 }) else {
                return NoOpSleepAssertionBackend()
            }
            return ScreenSaverInhibit(
                connection: connection,
                applicationName: ProcessInfo.processInfo.processName,
                reason: reason
            )
        }
    }
}

/// Used when the session bus was unavailable at registration time.
final class NoOpSleepAssertionBackend: SleepAssertionBackend, Sendable {
    func releaseAssertion() {}
}
