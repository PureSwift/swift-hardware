import Foundation
import Testing
@testable import HardwareKit

@Suite("HardwareRegistry Core Tests")
struct HardwareRegistryTests {
    @Test("Register, query, and remove service")
    func serviceLifecycle() {
        let registry = HardwareRegistry()
        let entry = registry.registerService(
            pathKey: "/test/usb/1",
            className: "IOUSBHostDevice",
            name: "TestGamepad",
            superclasses: ["IORegistryEntry", "IOService", "IOUSBHostDevice"],
            properties: [
                "idVendor": .int(0x045E),
                "idProduct": .int(0x028E)
            ]
        )

        #expect(entry.conforms(to: "IOService"))
        #expect(entry.conforms(to: "IOUSBHostDevice"))

        let matches = registry.matchingServices(
            .matching(className: "IOUSBHostDevice", properties: ["idVendor": .int(0x045E)])
        )
        #expect(matches.count == 1)
        #expect(matches.first?.name == "TestGamepad")

        registry.removeService(pathKey: "/test/usb/1")
        // Scope to the test's unique vendor: host root-hub devices may also
        // bootstrap as IOUSBHostDevice on a real Linux machine.
        #expect(
            registry.matchingServices(
                .matching(className: "IOUSBHostDevice", properties: ["idVendor": .int(0x045E)])
            ).isEmpty
        )
        #expect(registry.entry(forPathKey: "/test/usb/1") == nil)
    }

    @Test("Re-registering the same path updates properties instead of duplicating")
    func idempotentRegistration() {
        let registry = HardwareRegistry()
        registry.registerService(
            pathKey: "/test/dup",
            className: "IOHIDDevice",
            name: "Dup",
            properties: ["VendorID": .int(1)]
        )
        registry.registerService(
            pathKey: "/test/dup",
            className: "IOHIDDevice",
            name: "Dup",
            properties: ["VendorID": .int(2)]
        )

        let matches = registry.matchingServices(.matching(name: "Dup"))
        #expect(matches.count == 1)
        #expect(matches.first?.property(forKey: "VendorID")?.intValue == 2)
    }

    @Test("Service queries match on class, name, BSD name, and properties")
    func queryMatching() {
        let registry = HardwareRegistry()
        registry.registerService(
            pathKey: "/test/en0",
            className: "IOEthernetInterface",
            name: "en0",
            properties: ["BSD Name": .string("en0"), "IOPrimaryInterface": .bool(true)]
        )

        #expect(registry.firstMatchingService(.matching(bsdName: "en0")) != nil)
        #expect(registry.firstMatchingService(.matching(name: "en0")) != nil)
        #expect(
            registry.firstMatchingService(
                .matching(className: "IOEthernetInterface", properties: ["IOPrimaryInterface": .bool(true)])
            ) != nil
        )
        // Host-dependent: bootstrap may register real NICs, so only check
        // a BSD name far beyond any plausible host interface count.
        #expect(registry.firstMatchingService(.matching(bsdName: "en99")) == nil)
    }

    @Test("Notifications deliver initial matches, then live events")
    func notificationStream() async throws {
        let registry = HardwareRegistry()

        // Unique test class so bootstrap-populated host devices never match.
        let stream = registry.notifications(matching: .matching(name: "LateDevice"))
        var iterator = stream.makeAsyncIterator()

        // Registering after subscribing delivers a live .matched event.
        registry.registerService(
            pathKey: "/test/notif/1",
            className: "IOUSBHostDevice",
            name: "LateDevice"
        )

        let matched = await iterator.next()
        guard case .matched(let entry) = matched, entry.name == "LateDevice" else {
            Issue.record("expected .matched for LateDevice, got \(String(describing: matched))")
            return
        }

        // Property updates deliver .propertiesChanged.
        registry.updateProperties(["idVendor": .int(0x045E)], forServiceAt: "/test/notif/1")
        let changed = await iterator.next()
        guard case .propertiesChanged = changed else {
            Issue.record("expected .propertiesChanged, got \(String(describing: changed))")
            return
        }

        // Removal delivers .terminated.
        registry.removeService(pathKey: "/test/notif/1")
        let terminated = await iterator.next()
        guard case .terminated = terminated else {
            Issue.record("expected .terminated, got \(String(describing: terminated))")
            return
        }
    }

    @Test("BSD name allocation is stable and reuses freed indexes")
    func bsdNameAllocation() {
        let registry = HardwareRegistry()
        #expect(registry.nextAvailableBSDName() == "en0")
        registry.recordBSDName("en0", for: "enp0s3")
        #expect(registry.nextAvailableBSDName() == "en1")
        registry.recordBSDName("en1", for: "wlan0")
        #expect(registry.bsdName(for: "wlan0") == "en1")

        // Removing the interface releases its BSD name.
        registry.removeService(pathKey: "/net/interface/wlan0")
        #expect(registry.bsdName(for: "wlan0") == nil)
        #expect(registry.nextAvailableBSDName() == "en1")
    }

    @Test("Entries form a parent/child graph per plane")
    func registryGraph() {
        let registry = HardwareRegistry()
        let parent = registry.registerService(
            pathKey: "/test/parent",
            className: "IOPlatformExpertDevice",
            name: "Parent"
        )
        let child = registry.registerService(
            pathKey: "/test/parent/child",
            className: "IOUSBHostDevice",
            name: "Child",
            parentPathKey: "/test/parent"
        )

        #expect(child.parent(in: .service)?.id == parent.id)
        #expect(parent.children(in: .service).map(\.id) == [child.id])

        registry.removeService(pathKey: "/test/parent/child")
        #expect(parent.children(in: .service).isEmpty)
    }
}

@Suite("PropertyValue Tests")
struct PropertyValueTests {
    @Test("Numeric conversions never trap")
    func conversions() {
        #expect(PropertyValue.uint(UInt64(UInt64.max)).intValue == nil)
        #expect(PropertyValue.int(-1).uintValue == nil)
        #expect(PropertyValue.int(42).uintValue == 42)
        #expect(PropertyValue.string("x").intValue == nil)
        #expect(PropertyValue.bool(true).boolValue == true)
        #expect(PropertyValue.data([1, 2]).dataValue == [1, 2])
    }
}
