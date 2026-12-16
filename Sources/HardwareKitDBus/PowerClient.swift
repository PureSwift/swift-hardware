#if canImport(DBus)
import DBus
#endif
import HardwareKit

/// The computer's power on the system bus: its battery from UPower, its
/// power modes from power-profiles-daemon, and from logind whether it can
/// sleep and how bright its lights are, read, followed and changed.
public final class PowerClient: Sendable {

    #if canImport(DBus)

    private let connection: DBusConnection

    private init(connection: DBusConnection) {
        self.connection = connection
    }

    /// Connects to the system bus, or to the bus at `address`.
    public static func connect(address: String? = nil) async throws -> PowerClient {
        PowerClient(connection: try await SystemBusConnection.connect(address: address))
    }

    public func close() async {
        await connection.close()
    }

    /// Power as it is now. What isn't running has nothing to say: no
    /// battery, or no modes.
    public func read() async -> PowerState {
        let battery = try? await connection.getAllProperties(
            destination: SystemBus.batteryName,
            path: SystemBus.batteryPath,
            interface: SystemBus.batteryInterface
        )
        let profiles = try? await connection.getAllProperties(
            destination: SystemBus.powerProfilesName,
            path: SystemBus.powerProfilesPath,
            interface: SystemBus.powerProfilesInterface
        )
        var state = Self.state(battery: battery ?? [:], profiles: profiles ?? [:])
        if state.battery != nil {
            (state.chargeLimit, state.batteryHealth) = await batteries()
        }
        let sleeps = try? await connection.callMethod(
            destination: SystemBus.loginName,
            path: SystemBus.loginPath,
            interface: SystemBus.loginInterface,
            method: DBusMember(rawValue: "CanSuspend")!
        )
        state.canSleep = ["yes", "challenge"].contains(sleeps?.first?.stringValue)
        let chassis = try? await connection.getProperty(
            destination: SystemBus.hostnameName,
            path: SystemBus.hostnamePath,
            interface: SystemBus.hostnameInterface,
            name: "Chassis"
        )
        state.hasPowerButton = chassis?.stringValue != "vm"
        return state
    }

    /// The limit and the wear of the first battery that has each.
    private func batteries() async -> (limit: ChargeLimit?, health: BatteryHealth?) {
        let devices = try? await connection.callMethod(
            destination: SystemBus.batteryName,
            path: SystemBus.powerPath,
            interface: SystemBus.powerInterface,
            method: DBusMember(rawValue: "EnumerateDevices")!
        )
        var found: (limit: ChargeLimit?, health: BatteryHealth?)
        for path in SystemBusConnection.paths(devices?.first) {
            guard let device = try? await connection.getAllProperties(
                destination: SystemBus.batteryName, path: path, interface: SystemBus.batteryInterface
            ) else { continue }
            found.limit = found.limit ?? Self.limit(of: device, at: path.rawValue)
            found.health = found.health ?? Self.health(of: device)
        }
        return found
    }

    static func limit(of device: [String: DBusMessageArgument], at path: String) -> ChargeLimit? {
        guard device["ChargeThresholdSupported"] == .boolean(true) else { return nil }
        func percentage(_ name: String) -> UInt32 {
            guard case let .uint32(value)? = device[name] else { return 0 }
            return value
        }
        return ChargeLimit(
            battery: path,
            isOn: device["ChargeThresholdEnabled"] == .boolean(true),
            start: percentage("ChargeStartThreshold"),
            end: percentage("ChargeEndThreshold")
        )
    }

    /// The wear of one of the computer's batteries, and not of a mouse's.
    static func health(of device: [String: DBusMessageArgument]) -> BatteryHealth? {
        guard device["Type"] == .uint32(2), device["PowerSupply"] == .boolean(true),
              case let .double(capacity)? = device["Capacity"] else { return nil }
        var cycles: Int?
        if case let .int32(count)? = device["ChargeCycles"] { cycles = Int(count) }
        return BatteryHealth(capacity: capacity, cycles: cycles)
    }

    /// Keeps a battery from charging all the way, or no longer.
    public func set(_ limit: ChargeLimit, isOn: Bool) async throws {
        guard let path = DBusObjectPath(rawValue: limit.battery) else { return }
        try await connection.callMethod(
            destination: SystemBus.batteryName,
            path: path,
            interface: SystemBus.batteryInterface,
            method: DBusMember(rawValue: "EnableChargeThreshold")!,
            arguments: [.boolean(isOn)]
        )
    }

    /// Has logind make a light as bright as it says, which it does for
    /// whoever is at the computer.
    public func set(_ light: Backlight) async throws {
        try await connection.callMethod(
            destination: SystemBus.loginName,
            path: SystemBus.loginSessionPath,
            interface: SystemBus.loginSessionInterface,
            method: DBusMember(rawValue: "SetBrightness")!,
            arguments: [.string(light.subsystem), .string(light.name), .uint32(light.brightness)]
        )
    }

    /// Something each time the battery or the modes change: when to read
    /// again.
    public func changes() async -> AsyncStream<Void> {
        await SystemBusConnection.changes(on: connection, matching: [
            .propertiesChanged(path: SystemBus.batteryPath),
            // The batteries themselves, for their limit.
            SystemBusConnection.under(DBusObjectPath(rawValue: "/org/freedesktop/UPower/devices")!),
            .propertiesChanged(path: SystemBus.powerProfilesPath),
            .nameOwnerChanged(name: SystemBus.powerProfilesName),
            .nameOwnerChanged(name: SystemBus.batteryName),
        ])
    }

    /// Chooses a power mode. polkit may refuse it for a session that isn't
    /// at the computer.
    public func select(_ mode: PowerMode) async throws {
        try await connection.setProperty(
            destination: SystemBus.powerProfilesName,
            path: SystemBus.powerProfilesPath,
            interface: SystemBus.powerProfilesInterface,
            name: "ActiveProfile",
            value: .string(mode.rawValue)
        )
    }

    /// Power from the display device's properties and the daemon's.
    static func state(battery: [String: DBusMessageArgument], profiles: [String: DBusMessageArgument]) -> PowerState {
        var modes: [PowerMode] = []
        if case let .array(list)? = profiles["Profiles"] {
            for profile in list {
                guard case let .dictionary(entries) = profile else { continue }
                for entry in entries where entry.key.stringValue == "Profile" {
                    var value = entry.value
                    if case let .variant(variant) = value {
                        value = variant.element
                    }
                    if let name = value.stringValue, let mode = PowerMode(rawValue: name) {
                        modes.append(mode)
                    }
                }
            }
        }
        var state = PowerState(
            modes: modes,
            activeMode: profiles["ActiveProfile"]?.stringValue.flatMap(PowerMode.init(rawValue:)),
            degraded: profiles["PerformanceDegraded"]?.stringValue ?? ""
        )
        // 2 is a battery and 3 a UPS; the display device of a computer
        // with neither has type 0.
        if case let .boolean(isPresent)? = battery["IsPresent"], isPresent,
           case let .uint32(type)? = battery["Type"], type == 2 || type == 3 {
            var found = Battery(percentage: 0)
            if case let .double(value)? = battery["Percentage"] {
                found = Battery(percentage: value)
            }
            if case let .uint32(value)? = battery["State"] {
                found.charge = Battery.Charge(rawValue: value) ?? .unknown
            }
            if case let .int64(value)? = battery["TimeToEmpty"] {
                found.secondsToEmpty = value
            }
            if case let .int64(value)? = battery["TimeToFull"] {
                found.secondsToFull = value
            }
            state.battery = found
        }
        return state
    }

    #else

    /// This platform has no D-Bus, so there's nothing to ask.
    public static func connect(address: String? = nil) async throws -> PowerClient {
        throw SystemChangeFailure.unavailable
    }

    public func close() async { }

    public func read() async -> PowerState {
        PowerState()
    }

    public func changes() async -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }

    public func select(_ mode: PowerMode) async throws {
        throw SystemChangeFailure.unavailable
    }

    public func set(_ limit: ChargeLimit, isOn: Bool) async throws {
        throw SystemChangeFailure.unavailable
    }

    public func set(_ light: Backlight) async throws {
        throw SystemChangeFailure.unavailable
    }

    #endif
}
