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
