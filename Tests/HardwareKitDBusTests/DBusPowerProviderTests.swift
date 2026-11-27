#if os(Linux) || os(macOS)
import DBus
import Foundation
import HardwareKit
import Testing
@testable import HardwareKitDBus

@Suite("ScreenSaver assertion lifetime")
struct ScreenSaverAssertionTests {
    @Test func holdsCookieUntilRelease() {
        var state = ScreenSaverAssertionState()
        let releaseImmediately = state.receive(cookie: 42)
        #expect(!releaseImmediately)
        #expect(state.release() == 42)
        #expect(state.release() == nil)
    }

    @Test func releasesLateCookie() {
        var state = ScreenSaverAssertionState()
        #expect(state.release() == nil)
        let releaseImmediately = state.receive(cookie: 42)
        #expect(releaseImmediately)
        #expect(state.release() == nil)
    }
}

@Suite(.serialized, .enabled(
    if: ProcessInfo.processInfo.environment["HARDWAREKIT_DBUS_TEST_BUS"] == "1",
    "Run under a private dbus-run-session with HARDWAREKIT_DBUS_TEST_BUS=1"
))
struct DBusPowerProviderWireTests {
    @Test func refreshUsesGeneratedDeviceProperties() async throws {
        let server = try await DBusConnection.connect(to: .session)
        let client = try await DBusConnection.connect(to: .session)
        do {
            let path = try #require(DBusObjectPath(rawValue: "/org/freedesktop/UPower/devices/DisplayDevice"))
            let interface = try #require(DBusInterface(rawValue: "org.freedesktop.UPower.Device"))
            await server.export(DBusExportedObject([
                DBusInterfaceImplementation(name: interface, properties: [
                    .init(name: "State", type: .uint32, access: .read, get: { .uint32(1) }),
                    .init(name: "Percentage", type: .double, access: .read, get: { .double(73.5) }),
                    .init(name: "IsPresent", type: .boolean, access: .read, get: { .boolean(true) }),
                    .init(name: "TimeToFull", type: .int64, access: .read, get: { .int64(1200) }),
                    .init(name: "Energy", type: .double, access: .read, get: { .double(.nan) })
                ])
            ]), at: path)
            _ = try await server.requestName(try #require(DBusBusName(rawValue: "org.freedesktop.UPower")))
            let registry = HardwareRegistry()
            let battery = registry.registerService(
                pathKey: "/test/battery", className: "IOPMPowerSource", name: "Battery"
            )
            await DBusPowerProvider().refreshPowerSources(on: client, registry: registry)
            #expect(battery.property(forKey: "IsCharging") == .bool(true))
            #expect(battery.property(forKey: "ExternalConnected") == .bool(true))
            #expect(battery.property(forKey: "Percentage") == .int(73))
            #expect(battery.property(forKey: "TimeToFull") == .int(1200))
            #expect(battery.property(forKey: "IsPresent") == .bool(true))
            #expect(battery.property(forKey: "Energy") == nil)
            await client.close()
            await server.close()
        } catch {
            await client.close()
            await server.close()
            throw error
        }
    }
}
#endif
