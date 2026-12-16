#if canImport(DBus)
import DBus
import HardwareKit
import Testing
@testable import HardwareKitDBus

private func variants(_ values: [(String, DBusMessageArgument)]) -> DBusMessageArgument.Dictionary {
    DBusMessageArgument.Dictionary(keyType: .string, valueType: .variant, values.map {
        .init(key: .string($0.0), value: .variant(.init($0.1)))
    })!
}

private let propertiesType = DBusSignature.DictionaryType(key: .string, value: .variant)!

@Test func readsHowWornABatteryIs() {
    let battery: [String: DBusMessageArgument] = [
        "Type": .uint32(2), "PowerSupply": .boolean(true), "Capacity": .double(87.4), "ChargeCycles": .int32(212),
    ]
    #expect(PowerClient.health(of: battery) == BatteryHealth(capacity: 87.4, cycles: 212))
    // UPower says -1 when the battery doesn't count, and 0 when it doesn't
    // say what it holds.
    #expect(PowerClient.health(of: battery.merging(["ChargeCycles": .int32(-1)]) { $1 })?.cycles == nil)
    #expect(PowerClient.health(of: battery.merging(["Capacity": .double(0)]) { $1 }) == nil)
    // A mouse's battery isn't the computer's.
    #expect(PowerClient.health(of: battery.merging(["PowerSupply": .boolean(false)]) { $1 }) == nil)
    #expect(PowerClient.limit(of: battery, at: "/b") == nil)
}

@Test func readsPowerFromItsServices() {
    func profile(_ name: String) -> DBusMessageArgument {
        .dictionary(variants([("Profile", .string(name)), ("Driver", .string("placeholder"))]))
    }
    let profiles: [String: DBusMessageArgument] = [
        "ActiveProfile": .string("balanced"),
        "PerformanceDegraded": .string(""),
        "Profiles": .array(DBusMessageArgument.Array(
            type: .dictionary(propertiesType),
            [profile("power-saver"), profile("balanced"), profile("something-new")]
        )!),
    ]
    let battery: [String: DBusMessageArgument] = [
        "IsPresent": .boolean(true), "Type": .uint32(2), "Percentage": .double(64.5),
        "State": .uint32(2), "TimeToEmpty": .int64(5400), "TimeToFull": .int64(0),
    ]
    let state = PowerClient.state(battery: battery, profiles: profiles)
    #expect(state.modes == [.powerSaver, .balanced])
    #expect(state.activeMode == .balanced)
    #expect(state.battery == Battery(percentage: 64.5, charge: .discharging, secondsToEmpty: 5400))

    // A desktop computer's display device isn't a battery.
    let desktop = PowerClient.state(battery: ["IsPresent": .boolean(false), "Type": .uint32(0)], profiles: [:])
    #expect(desktop.battery == nil)
    #expect(desktop.modes.isEmpty)
    #expect(desktop.activeMode == nil)
}

#endif
