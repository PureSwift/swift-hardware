import Foundation
#if canImport(DBus)
import DBus
#endif

// MARK: - The computer's clock

/// The computer's clock, as timedate1 has it.
public struct ComputerClock: Hashable, Sendable {

    public var timeZone: String

    /// Whether it's set from the network, and whether it can be.
    public var isAutomatic: Bool

    public var canBeAutomatic: Bool

    public init(timeZone: String, isAutomatic: Bool = false, canBeAutomatic: Bool = false) {
        self.timeZone = timeZone
        self.isAutomatic = isAutomatic
        self.canBeAutomatic = canBeAutomatic
    }
}

/// The computer's clock and time zone on the system bus, through systemd's
/// timedate1 or one that does as it does.
public final class ClockClient: Sendable {

    #if canImport(DBus)

    private let connection: DBusConnection

    private init(connection: DBusConnection) {
        self.connection = connection
    }

    public static func connect(address: String? = nil) async throws -> ClockClient {
        ClockClient(connection: try await SystemBusConnection.connect(address: address))
    }

    public func close() async {
        await connection.close()
    }

    /// The clock now, or `nil` when the service isn't there.
    public func read() async -> ComputerClock? {
        guard let properties = try? await connection.getAllProperties(
            destination: SystemBus.timedateName, path: SystemBus.timedatePath, interface: SystemBus.timedateInterface
        ), let timeZone = properties["Timezone"]?.stringValue else { return nil }
        return ComputerClock(
            timeZone: timeZone.isEmpty ? "UTC" : timeZone,
            isAutomatic: properties["NTP"] == .boolean(true),
            canBeAutomatic: properties["CanNTP"] == .boolean(true)
        )
    }

    public func changes() async -> AsyncStream<Void> {
        await SystemBusConnection.changes(on: connection, matching: [
            .propertiesChanged(path: SystemBus.timedatePath),
        ])
    }

    /// The names of the time zones the system has.
    public func timeZones() async -> [String] {
        let reply = try? await connection.callMethod(
            destination: SystemBus.timedateName, path: SystemBus.timedatePath, interface: SystemBus.timedateInterface,
            method: DBusMember(rawValue: "ListTimezones")!
        )
        guard case let .array(names)? = reply?.first, !names.isEmpty else { return TimeZone.knownTimeZoneIdentifiers }
        return names.compactMap(\.stringValue)
    }

    public func setTimeZone(_ name: String) async throws {
        try await call("SetTimezone", [.string(name), .boolean(true)])
    }

    public func setAutomatic(_ isOn: Bool) async throws {
        try await call("SetNTP", [.boolean(isOn), .boolean(true)])
    }

    /// Sets the clock, which it lets be only while it isn't automatic.
    public func setTime(_ date: Date) async throws {
        let microseconds = Int64((date.timeIntervalSince1970 * 1_000_000).rounded())
        try await call("SetTime", [.int64(microseconds), .boolean(false), .boolean(true)])
    }

    private func call(_ method: String, _ arguments: [DBusMessageArgument]) async throws {
        try await connection.callAsking(
            destination: SystemBus.timedateName, path: SystemBus.timedatePath, interface: SystemBus.timedateInterface,
            method: method, arguments: arguments
        )
    }

    #else

    public static func connect(address: String? = nil) async throws -> ClockClient {
        throw SystemChangeFailure.unavailable
    }

    public func close() async { }

    public func read() async -> ComputerClock? { nil }

    public func changes() async -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }

    public func timeZones() async -> [String] { TimeZone.knownTimeZoneIdentifiers }

    public func setTimeZone(_ name: String) async throws { throw SystemChangeFailure.unavailable }

    public func setAutomatic(_ isOn: Bool) async throws { throw SystemChangeFailure.unavailable }

    public func setTime(_ date: Date) async throws { throw SystemChangeFailure.unavailable }

    #endif
}
