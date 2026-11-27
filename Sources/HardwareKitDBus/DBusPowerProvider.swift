#if os(Linux) || os(macOS)
import DBus
import Foundation
import HardwareKit
import Login1
import ScreenSaver
import Synchronization
import UPower
#if canImport(System)
import System
#else
import SystemPackage
#endif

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
        #if os(Linux)
        installSystemSleepAssertions()
        #else
        await installSleepAssertionBackend()
        #endif
    }

    // MARK: - UPower

    /// Pulls `org.freedesktop.UPower.Device` properties for the composite
    /// `DisplayDevice` into the registry's battery entry (or the root domain
    /// when no sysfs battery exists).
    public func refreshPowerSources(on connection: DBusConnection, registry: HardwareRegistry) async {
        guard let device = try? UPower.Device(
            connection: connection,
            path: "/org/freedesktop/UPower/devices/DisplayDevice"
        ), let values = try? await device.properties() else { return }

        var properties: [String: PropertyValue] = [:]
        for (name, value) in values {
            switch value {
            case .boolean(let value): properties[name] = .bool(value)
            case .uint32(let value): properties[name] = .uint(UInt64(value))
            case .int64(let value): properties[name] = .int(value)
            case .double(let value):
                // Preserve the existing integer representation without trapping on
                // non-finite or out-of-range values received from the service.
                if let integer = Int64(exactly: value.rounded(.towardZero)) {
                    properties[name] = .int(integer)
                }
            default: break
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
        guard let device = try? UPower.Device(
            connection: connection,
            path: "/org/freedesktop/UPower/devices/DisplayDevice"
        ) else { return }
        Task.detached(priority: .utility) { [weak self] in
            guard let stream = try? await device.propertyChanges() else { return }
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
        guard let manager = try? Login1.Manager(connection: connection) else { return }
        Task.detached(priority: .utility) { [weak self] in
            guard let stream = try? await manager.signals() else { return }
            for await signal in stream {
                // The generated client scopes the stream to the manager's owner,
                // path, and interface; select and validate the sleep signal here.
                guard signal.member?.rawValue == "PrepareForSleep",
                      signal.arguments.count == 1,
                      case .boolean(let isSleeping)? = signal.arguments.first else { continue }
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

    // MARK: - Sleep assertions

    /// Install synchronously before returning assertion handles to callers.
    /// Each Linux assertion connects independently, avoiding a bus-registration race.
    public func installSystemSleepAssertions() {
        #if os(Linux)
        PowerManagement.setSleepAssertionBackendFactory(LogindInhibitFactory())
        #endif
    }

    private struct LogindInhibitFactory: SleepAssertionBackendFactory {
        func makeBackend(reason: String) -> any SleepAssertionBackend {
            LogindInhibit(reason: reason)
        }
    }

    private final class LogindInhibit: SleepAssertionBackend {
        private struct State: Sendable {
            var descriptor: Int32?
            var released = false
        }
        private let state = Mutex(State())

        init(reason: String) {
            Task {
                guard let connection = try? await DBusConnection.connect(to: .system) else { return }
                do {
                    let manager = try Login1.Manager(connection: connection)
                    let descriptor = try await manager.inhibit(
                        what: "idle", who: ProcessInfo.processInfo.processName,
                        why: reason, mode: "block"
                    )
                    let closeImmediately = state.withLock { state in
                        guard !state.released else { return true }
                        state.descriptor = descriptor.rawValue
                        return false
                    }
                    if closeImmediately { try? FileDescriptor(rawValue: descriptor.rawValue).close() }
                } catch {
                    // The service or policy may deny inhibition.
                }
                await connection.close()
            }
        }

        func releaseAssertion() {
            let descriptor = state.withLock { state in
                state.released = true
                defer { state.descriptor = nil }
                return state.descriptor
            }
            if let descriptor { try? FileDescriptor(rawValue: descriptor).close() }
        }

        deinit { releaseAssertion() }
    }


    private func installSleepAssertionBackend() async {
        guard let session = try? await DBusConnection.connect(to: .session) else { return }
        sessionConnection.withLock { $0 = session }
        PowerManagement.setSleepAssertionBackendFactory(
            ScreenSaverInhibitFactory(provider: self)
        )
    }

    /// One `org.freedesktop.ScreenSaver.Inhibit` cookie per assertion.
    private final class ScreenSaverInhibit: SleepAssertionBackend {
        private let client: ScreenSaver
        private let state = Mutex(ScreenSaverAssertionState())

        init(client: ScreenSaver, applicationName: String, reason: String) {
            self.client = client
            Task.detached(priority: .utility) {
                guard let cookie = try? await client.inhibit(
                    applicationName: applicationName, reason: reason
                ) else { return }
                // Release may already have been requested while the reply was in flight.
                let releaseImmediately = self.state.withLock { $0.receive(cookie: cookie) }
                if releaseImmediately {
                    self.uninhibit(cookie: cookie)
                }
            }
        }

        func releaseAssertion() {
            let cookie = state.withLock { $0.release() }
            if let cookie {
                uninhibit(cookie: cookie)
            }
        }

        private func uninhibit(cookie: UInt32) {
            Task.detached(priority: .utility) {
                try? await self.client.unInhibit(cookie: cookie)
            }
        }
    }

    private struct ScreenSaverInhibitFactory: SleepAssertionBackendFactory {
        let provider: DBusPowerProvider

        func makeBackend(reason: String) -> any SleepAssertionBackend {
            guard let connection = provider.sessionConnection.withLock({ $0 }),
                  let client = try? ScreenSaver(connection: connection) else {
                return NoOpSleepAssertionBackend()
            }
            return ScreenSaverInhibit(
                client: client,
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

/// Serializes the asynchronous Inhibit reply with synchronous assertion release.
struct ScreenSaverAssertionState: Sendable {
    private var cookie: UInt32?
    private var isReleased = false

    /// Returns true when a late reply must be released immediately.
    mutating func receive(cookie: UInt32) -> Bool {
        guard !isReleased else { return true }
        self.cookie = cookie
        return false
    }

    mutating func release() -> UInt32? {
        isReleased = true
        defer { cookie = nil }
        return cookie
    }
}
#endif
