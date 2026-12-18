import Synchronization
import Testing
@testable import HardwareKit

@Suite("Hardware backends")
struct HardwareBackendTests {
    private final class Backend: HardwareBackend {
        let calls = Mutex<[String]>([])

        func populateBaseline(into registry: HardwareRegistry) {
            calls.withLock { $0.append("populate") }
            registry.registerService(pathKey: "/test/backend", className: "IOService", name: "Backend Device")
        }

        func startMonitoring(into registry: HardwareRegistry) {
            calls.withLock { $0.append("monitor") }
            registry.updateProperties(["Monitoring": .bool(true)], forServiceAt: "/test/backend")
        }
    }

    @Test func injectedBackendStartsOnce() {
        let backend = Backend()
        let registry = HardwareRegistry(backend: backend)
        let entry = registry.firstMatchingService(.matching(name: "Backend Device"))
        #expect(entry?.property(forKey: "Monitoring") == .bool(true))
        registry.bootstrapIfNeeded()
        #expect(backend.calls.withLock { $0 } == ["populate", "monitor"])
    }

    @Test func monitoringCanBeDisabled() {
        let backend = Backend()
        let registry = HardwareRegistry(backend: backend, monitorsChanges: false)
        #expect(registry.firstMatchingService(.matching(name: "Backend Device")) != nil)
        #expect(backend.calls.withLock { $0 } == ["populate"])
    }

    @Test func androidBackendForwardsToItsOverride() {
        let backend = Backend()
        let registry = HardwareRegistry(backend: AndroidHardwareBackend(backend: backend), monitorsChanges: false)
        #expect(registry.firstMatchingService(.matching(name: "Backend Device")) != nil)
        #expect(backend.calls.withLock { $0 } == ["populate"])
    }

    @Test func androidBackendWithoutImplementationLeavesRegistryEmpty() {
        let registry = HardwareRegistry(backend: AndroidHardwareBackend())
        registry.bootstrapIfNeeded()
        #expect(registry.rootEntry().children().isEmpty)
    }

    #if os(macOS)
    @Test func systemBackendMirrorsIOKitServices() throws {
        let registry = HardwareRegistry(monitorsChanges: false)
        let entries = registry.matchingServices(.matching(className: "IOService"))
        let entry = try #require(entries.first)
        #expect(entry.pathKey.hasPrefix("/iokit/"))
        #expect(entry.parent() != nil)
        #expect(entries.contains { !$0.properties().isEmpty })
    }
    #endif
}

@Suite("USB serial port")
struct USBSerialPortTests {
    // Configuration (9) + comm interface (9) + CDC functional (5) + interrupt IN (7)
    // + data interface (9) + bulk OUT 0x02 (7) + bulk IN 0x81 (7).
    private let descriptors: [UInt8] = [
        9, 2, 0x43, 0, 2, 1, 0, 0x80, 50,
        9, 4, 0, 0, 1, 0x02, 0x02, 0x01, 0,
        5, 0x24, 0x00, 0x10, 0x01,
        7, 5, 0x83, 0x03, 8, 0, 255,
        9, 4, 1, 0, 2, 0x0A, 0x00, 0x00, 0,
        7, 5, 0x02, 0x02, 64, 0, 0,
        7, 5, 0x81, 0x02, 64, 0, 0,
    ]

    @Test func findsTheCDCDataEndpoints() {
        let endpoints = USBSerialPort.endpoints(inDescriptors: descriptors)
        #expect(endpoints == USBSerialPort.Endpoints(control: 0, data: 1, bulkIn: 0x81, bulkOut: 0x02))
    }

    @Test func aDeviceWithoutACDCDataInterfaceHasNoPort() {
        let hid: [UInt8] = [9, 2, 25, 0, 1, 1, 0, 0x80, 50, 9, 4, 0, 0, 1, 0x03, 0, 0, 0, 7, 5, 0x81, 0x03, 8, 0, 10]
        #expect(USBSerialPort.endpoints(inDescriptors: hid) == nil)
    }

    @Test func lineCodingIsLittleEndian() {
        let coding = USBSerialPort.lineCoding(baudRate: 115_200, dataBits: 8, parity: .even, stopBits: 1)
        #expect(coding == [0x00, 0xC2, 0x01, 0x00, 0, 2, 8])
    }
}
