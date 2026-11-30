import Foundation
import Testing
@testable import HardwareKit

/// A captured Linux filesystem without any dependency on the test host's devices.
private final class LinuxFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ path: String, _ value: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: url)
    }

    var scanner: SysfsScanner { SysfsScanner(rootPath: root.path) }
    var registry: HardwareRegistry { HardwareRegistry(scanner: scanner, monitorsChanges: false) }
}

@Suite("Phase 1 baseline")
struct PhaseOneTests {
    @Test func identityAndPlanes() throws {
        let fixture = try LinuxFixture()
        try fixture.write("etc/machine-id", "0123456789abcdef0123456789abcdef\n")
        try fixture.write("sys/class/dmi/id/product_name", "Fixture Laptop\n")
        try fixture.write("sys/class/dmi/id/product_serial", "SERIAL-123\n")
        let registry = fixture.registry
        let platform = try #require(registry.firstMatchingService(.matching(className: "IOPlatformExpertDevice")))
        #expect(platform.property(forKey: "IOPlatformUUID") == .string("01234567-89AB-CDEF-0123-456789ABCDEF"))
        #expect(platform.property(forKey: "IOPlatformSerialNumber") == .string("SERIAL-123"))
        #expect(platform.property(forKey: "model") == .data(Array("Fixture Laptop".utf8) + [0]))
        for plane in [Plane.service, .deviceTree, .power] {
            #expect(platform.parent(in: plane)?.id == registry.rootEntry(in: plane).id)
        }
        #expect(registry.entry(forPathKey: "/power/root")?.parent(in: .power)?.id == platform.id)
    }

    @Test func batteriesAndMains() throws {
        let fixture = try LinuxFixture()
        try fixture.write("sys/class/power_supply/BAT0/type", "Battery")
        try fixture.write("sys/class/power_supply/BAT0/energy_now", "25000000")
        try fixture.write("sys/class/power_supply/BAT0/energy_full", "50000000")
        try fixture.write("sys/class/power_supply/BAT0/status", "Discharging")
        try fixture.write("sys/class/power_supply/AC/type", "Mains")
        try fixture.write("sys/class/power_supply/AC/online", "0")
        let registry = fixture.registry
        let snapshot = try #require(PowerManagement.currentPowerSources(in: registry).first)
        #expect(snapshot.currentCapacity == 25000000)
        #expect(snapshot.maxCapacity == 50000000)
        #expect(!snapshot.isCharging)
        #expect(!snapshot.externalConnected)
        #expect(registry.entry(forPathKey: "/power/root")?.property(forKey: "ExternalConnected") == .bool(false))

        try fixture.write("sys/class/power_supply/AC/online", "1")
        try fixture.write("sys/class/power_supply/BAT0/status", "Charging")
        fixture.scanner.populateBaseline(into: registry)
        #expect(registry.entry(forPathKey: "/power/root")?.property(forKey: "ExternalConnected") == .bool(true))
        #expect(PowerManagement.currentPowerSources(in: registry).first?.isCharging == true)
    }

    @Test func capacityUsesMatchingUnitsAndSafeFallbacks() throws {
        let fixture = try LinuxFixture()
        try fixture.write("sys/class/power_supply/BAT0/type", "Battery")
        try fixture.write("sys/class/power_supply/BAT0/energy_now", "999999")
        try fixture.write("sys/class/power_supply/BAT0/charge_now", "25")
        try fixture.write("sys/class/power_supply/BAT0/charge_full", "50")
        let registry = fixture.registry
        let snapshot = try #require(PowerManagement.currentPowerSources(in: registry).first)
        #expect(snapshot.currentCapacity == 25)
        #expect(snapshot.maxCapacity == 50)
        #expect(!snapshot.externalConnected)
        try fixture.write("sys/class/power_supply/BAT0/charge_full", "0")
        try fixture.write("sys/class/power_supply/BAT0/capacity", "150")
        fixture.scanner.populatePowerSupply(named: "BAT0", into: registry)
        #expect(PowerManagement.currentPowerSources(in: registry).first?.currentCapacity == 100)
    }

    @Test func thermalAndNetworkDiscoveryIsIdempotent() throws {
        let fixture = try LinuxFixture()
        try fixture.write("sys/class/hwmon/hwmon0/name", "coretemp")
        try fixture.write("sys/class/hwmon/hwmon0/temp1_input", "42500")
        try fixture.write("sys/class/hwmon/hwmon0/temp1_label", "CPU")
        try fixture.write("sys/class/net/eth0/address", "52:54:00:12:34:56")
        try fixture.write("sys/class/net/eth0/carrier", "1")
        try fixture.write("sys/class/net/eth1/address", "52:54:00:12:34:57")
        try fixture.write("sys/class/net/eth1/carrier", "0")
        let registry = fixture.registry
        let interface = try #require(registry.firstMatchingService(.matching(bsdName: "en0")))
        let id = interface.id
        #expect(interface.property(forKey: "IOMACAddress") == .data([0x52, 0x54, 0, 0x12, 0x34, 0x56]))
        #expect(interface.property(forKey: "LinkActive") == .bool(true))
        #expect(interface.parent()?.className == "IOEthernetController")
        #expect(registry.firstMatchingService(.matching(className: "AppleSMC"))?.property(forKey: "CPU") == .int(42))
        fixture.scanner.populateBaseline(into: registry)
        #expect(registry.firstMatchingService(.matching(bsdName: "en0"))?.id == id)
        #expect(registry.matchingServices(.matching(className: "IOEthernetInterface")).count == 2)
        #expect(registry.bsdName(for: "eth1") == "en1")
        fixture.scanner.populateNetworkInterface(named: "missing", into: registry, bsdName: nil)
        #expect(registry.entry(forPathKey: "/net/interface/missing") == nil)
    }

    /// A container's /sys/class/net: a bonding control file, tunnels with
    /// zero addresses, a bridge and the hardware port, whose name sorts last.
    @Test func en0IsTheHardwareEthernetPort() throws {
        let fixture = try LinuxFixture()
        try fixture.write("sys/class/net/bonding_masters", "")
        for (tunnel, type) in [("erspan0", "823"), ("gre0", "778"), ("sit0", "776")] {
            try fixture.write("sys/class/net/\(tunnel)/type", type)
            try fixture.write("sys/class/net/\(tunnel)/address", "00:00:00:00")
        }
        try fixture.write("sys/class/net/br0/type", "1")
        try fixture.write("sys/class/net/br0/address", "02:42:ac:11:00:01")
        try fixture.write("sys/class/net/wlp2s0/type", "1")
        try fixture.write("sys/class/net/wlp2s0/address", "52:54:00:12:34:56")
        try fixture.write("sys/class/net/wlp2s0/device/uevent", "DRIVER=iwlwifi\n")
        let registry = fixture.registry
        let en0 = try #require(registry.firstMatchingService(.matching(bsdName: "en0")))
        #expect(en0.property(forKey: "LinuxInterfaceName") == .string("wlp2s0"))
        #expect(en0.property(forKey: "IOMACAddress") == .data([0x52, 0x54, 0, 0x12, 0x34, 0x56]))
        #expect(registry.bsdName(for: "br0") == "en1")
        #expect(registry.matchingServices(.matching(className: "IOEthernetInterface")).count == 2)
        for ignored in ["bonding_masters", "erspan0", "gre0", "sit0"] {
            #expect(registry.entry(forPathKey: "/net/interface/\(ignored)") == nil)
        }
    }

    /// A container has no hardware port: its veth comes before the
    /// Ethernet-carrying fallback tunnels, whose addresses are zero.
    @Test func en0IsTheAddressedPortWithoutHardware() throws {
        let fixture = try LinuxFixture()
        for tunnel in ["erspan0", "gretap0"] {
            try fixture.write("sys/class/net/\(tunnel)/type", "1")
            try fixture.write("sys/class/net/\(tunnel)/address", "00:00:00:00:00:00")
        }
        try fixture.write("sys/class/net/eth0/type", "1")
        try fixture.write("sys/class/net/eth0/address", "e2:3e:e9:e0:95:05")
        let registry = fixture.registry
        let en0 = try #require(registry.firstMatchingService(.matching(bsdName: "en0")))
        #expect(en0.property(forKey: "LinuxInterfaceName") == .string("eth0"))
        #expect(en0.property(forKey: "IOMACAddress") == .data([0xe2, 0x3e, 0xe9, 0xe0, 0x95, 0x05]))
        #expect(registry.bsdName(for: "erspan0") == "en1")
        #expect(registry.bsdName(for: "gretap0") == "en2")
        #expect(registry.entry(forPathKey: "/net/interface/erspan0")?.property(forKey: "IOMACAddress") == nil)
    }

    @Test func concurrentBootstrapAndBSDAllocation() async throws {
        let fixture = try LinuxFixture()
        try fixture.write("etc/machine-id", "0123456789abcdef0123456789abcdef")
        let registry = fixture.registry
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<32 {
                group.addTask {
                    #expect(registry.matchingServices(.matching(className: "IOPlatformExpertDevice")).count == 1)
                    _ = registry.allocateBSDName(for: "test\(index)")
                }
            }
        }
        let names = (0..<32).compactMap { registry.bsdName(for: "test\($0)") }
        #expect(Set(names).count == 32)
    }

    @Test func malformedIdentityAndMACAreRejected() {
        #expect(SysfsScanner.parseMACAddress("52:54:00:12:34:56:invalid") == nil)
        #expect(SysfsScanner.parseMACAddress("5:54:00:12:34:56") == nil)
        #expect(SysfsScanner.formatMachineUUID("xx0123456789abcdef0123456789abcdef") == "00000000-0000-0000-0000-000000000000")
    }
}
