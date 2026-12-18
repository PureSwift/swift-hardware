#if os(macOS)
import IOKit.ps
import Testing
@testable import HardwareKit

@Suite("macOS power sources")
struct IOKitPowerProviderTests {
    @Test func powerSourceDescriptionsPreserveCapacityAndPowerState() throws {
        var properties: [String: Any] = [
            kIOPSNameKey: "Battery",
            kIOPSCurrentCapacityKey: 42,
            kIOPSMaxCapacityKey: 100,
            kIOPSIsChargingKey: true,
            kIOPSPowerSourceStateKey: kIOPSACPowerValue,
        ]
        #expect(IOKitPowerProvider.snapshot(from: properties) == PowerSourceSnapshot(
            name: "Battery", currentCapacity: 42, maxCapacity: 100,
            isCharging: true, externalConnected: true
        ))

        properties[kIOPSIsChargingKey] = false
        properties[kIOPSPowerSourceStateKey] = kIOPSBatteryPowerValue
        let battery = try #require(IOKitPowerProvider.snapshot(from: properties))
        #expect(!battery.isCharging)
        #expect(!battery.externalConnected)

        properties[kIOPSMaxCapacityKey] = 0
        #expect(IOKitPowerProvider.snapshot(from: properties) == nil)
        properties[kIOPSMaxCapacityKey] = 100
        properties[kIOPSIsPresentKey] = false
        #expect(IOKitPowerProvider.snapshot(from: properties) == nil)
    }

    @Test func customRegistriesStillUseRegisteredPowerSources() {
        let registry = HardwareRegistry(backend: AndroidHardwareBackend())
        registry.registerService(
            pathKey: "/test/battery",
            className: "IOPMPowerSource",
            name: "Fixture Battery",
            properties: ["CurrentCapacity": .int(42), "MaxCapacity": .int(100)]
        )
        #expect(PowerManagement.currentPowerSources(in: registry).map(\.name) == ["Fixture Battery"])
    }
}
#endif
