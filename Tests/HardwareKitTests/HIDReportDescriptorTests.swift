import Foundation
import Testing
@testable import HardwareKit

@Suite("HID Report Descriptor Parser")
struct HIDReportDescriptorTests {
    /// A minimal boot-mouse descriptor: 3 button bits, 5 bits padding,
    /// then two signed 16-bit relative axes.
    private let mouseDescriptor: [UInt8] = [
        0x05, 0x01,        // Usage Page (Generic Desktop)
        0x09, 0x02,        // Usage (Mouse)
        0xA1, 0x01,        // Collection (Application)
        0x09, 0x01,        //   Usage (Pointer)
        0xA1, 0x00,        //   Collection (Physical)
        0x05, 0x09,        //     Usage Page (Buttons)
        0x19, 0x01,        //     Usage Minimum (1)
        0x29, 0x03,        //     Usage Maximum (3)
        0x15, 0x00,        //     Logical Minimum (0)
        0x25, 0x01,        //     Logical Maximum (1)
        0x95, 0x03,        //     Report Count (3)
        0x75, 0x01,        //     Report Size (1)
        0x81, 0x02,        //     Input (Data, Var, Abs)
        0x95, 0x01,        //     Report Count (1)
        0x75, 0x05,        //     Report Size (5)
        0x81, 0x03,        //     Input (Const, Var, Abs) — padding
        0x05, 0x01,        //     Usage Page (Generic Desktop)
        0x09, 0x30,        //     Usage (X)
        0x09, 0x31,        //     Usage (Y)
        0x16, 0x01, 0x80,  //     Logical Minimum (-32767)
        0x26, 0xFF, 0x7F,  //     Logical Maximum (32767)
        0x75, 0x10,        //     Report Size (16)
        0x95, 0x02,        //     Report Count (2)
        0x81, 0x06,        //     Input (Data, Var, Rel)
        0xC0,              //   End Collection
        0xC0               // End Collection
    ]

    @Test("Flattens main items into report items")
    func parseMouse() {
        let descriptor = HIDReportDescriptor(bytes: mouseDescriptor)

        let inputs = descriptor.items(in: .input)
        #expect(inputs.count == 3)

        let buttons = inputs[0]
        #expect(buttons.usagePage == 0x09)
        #expect(buttons.reportCount == 3)
        #expect(buttons.reportSize == 1)
        #expect(buttons.isSigned == false)
        #expect(buttons.usages == [1, 2, 3])
        #expect(!buttons.isRelative)
        #expect(!buttons.isConstant)

        let padding = inputs[1]
        #expect(padding.reportSize == 5)
        #expect(padding.reportCount == 1)
        #expect(padding.usages.isEmpty)
        #expect(padding.isConstant)
        #expect(!padding.isRelative)

        let axes = inputs[2]
        #expect(axes.usagePage == 0x01)
        #expect(axes.usages == [0x30, 0x31])
        #expect(axes.reportSize == 16)
        #expect(axes.isSigned)
        #expect(axes.isRelative)
        #expect(axes.logicalMinimum == -32767)
        #expect(axes.logicalMaximum == 32767)
    }

    @Test("Filters by usage page and usage")
    func filterItems() {
        let descriptor = HIDReportDescriptor(bytes: mouseDescriptor)
        // Buttons and the 5-bit padding item both carry Usage Page (Buttons).
        #expect(descriptor.items(in: .input, usagePage: 0x09).count == 2)
        #expect(descriptor.items(in: .input, usagePage: 0x01, usage: 0x30).count == 1)
        #expect(descriptor.items(in: .output).isEmpty)
        #expect(descriptor.items(in: .input, usage: 0x39).isEmpty)
    }

    @Test("Sign-extends narrow negative values")
    func signExtension() {
        // UsagePage(0xFF00 vendor) + LogicalMinimum(-1) + LogicalMaximum(127) + Input.
        let bytes: [UInt8] = [
            0x06, 0x00, 0xFF,  // Usage Page (0xFF00)
            0x15, 0xFF,        // Logical Minimum (-1)
            0x25, 0x7F,        // Logical Maximum (127)
            0x75, 0x08,
            0x95, 0x01,
            0x81, 0x02
        ]
        let descriptor = HIDReportDescriptor(bytes: bytes)
        #expect(descriptor.items.count == 1)
        #expect(descriptor.items[0].logicalMinimum == -1)
        #expect(descriptor.items[0].logicalMaximum == 0x7F)
        #expect(descriptor.items[0].usagePage == 0xFF00)
        #expect(descriptor.vendorUsagePages == [0xFF00])
    }

    @Test("Push/Pop restores global state")
    func pushPop() {
        let bytes: [UInt8] = [
            0x05, 0x01,        // Usage Page (Generic Desktop)
            0x75, 0x08,        // Report Size (8)
            0xA4,              // Push (global tag A)
            0x05, 0x0C,        // Usage Page (Consumer)
            0x75, 0x10,        // Report Size (16)
            0x81, 0x02,        // Input
            0xB4,              // Pop (global tag B)
            0x81, 0x02         // Input
        ]
        let descriptor = HIDReportDescriptor(bytes: bytes)
        #expect(descriptor.items.count == 2)
        #expect(descriptor.items[0].usagePage == 0x0C)
        #expect(descriptor.items[0].reportSize == 16)
        #expect(descriptor.items[1].usagePage == 0x01)
        #expect(descriptor.items[1].reportSize == 8)
    }

    @Test("Long items and truncated streams are skipped safely")
    func robustness() {
        // A long item (0xFE, length 2) followed by a valid Input, then a truncated item.
        let bytes: [UInt8] = [
            0x05, 0x01,
            0xFE, 0x02, 0xAA, 0xBB, 0xCC,  // long item (2 data bytes + tag byte)
            0x95, 0x01,
            0x81, 0x02,
            0x26, 0xFF  // truncated 2-byte item
        ]
        let descriptor = HIDReportDescriptor(bytes: bytes)
        #expect(descriptor.items.count == 1)
    }

    @Test("Parses Linux input_event stream (64-bit layout)")
    func inputEvents() {
        var data = [UInt8]()
        func append64(_ value: UInt64, into data: inout [UInt8]) {
            for shift in stride(from: 0, to: 64, by: 8) {
                data.append(UInt8((value >> UInt64(shift)) & 0xFF))
            }
        }
        append64(1_700_000_000, into: &data)  // tv_sec
        append64(500, into: &data)  // tv_usec
        data.append(0x01)  // EV_KEY
        data.append(0x00)
        data.append(0x10)  // BTN_LEFT = 0x110
        data.append(0x01)
        data.append(0x01)  // value = 1 (down)
        data.append(0x00)
        data.append(0x00)
        data.append(0x00)

        let events = HIDInputEvent.parse(data)
        #expect(events.count == 1)
        #expect(events[0].type == HIDInputEvent.evKey)
        #expect(events[0].code == 0x110)
        #expect(events[0].value == 1)
    }
}

@Suite("HID descriptor edge cases")
struct HIDDescriptorEdgeCaseTests {
    @Test("Four-byte items preserve alignment and full-width values")
    func fullWidthValues() throws {
        let descriptor = HIDReportDescriptor(bytes: [
            0x17, 0x00, 0x00, 0x00, 0x80, // signed minimum
            0x27, 0xFF, 0xFF, 0xFF, 0x7F,
            0x77, 0x00, 0x00, 0x01, 0x00, // report size 65536
            0x97, 0x01, 0x00, 0x01, 0x00, // report count 65537
            0x81, 0x04,
            0x15, 0x00,
            0x27, 0xFF, 0xFF, 0xFF, 0xFF, // unsigned maximum
            0x91, 0x02
        ])
        #expect(descriptor.items.count == 2)
        let first = try #require(descriptor.items.first)
        #expect(first.logicalMinimum == Int32.min)
        #expect(first.logicalMaximum == Int64(Int32.max))
        #expect(first.reportSize == 65536)
        #expect(first.reportCount == 65537)
        #expect(first.isRelative)
        let output = try #require(descriptor.items(in: .output).first)
        #expect(output.logicalMaximum == 4294967295)
        #expect(!output.isRelative)
    }

    @Test("Unsigned narrow maxima and negative signed maxima")
    func logicalLimits() throws {
        let descriptor = HIDReportDescriptor(bytes: [
            0x15, 0x00, 0x25, 0xFF, 0x81, 0x00,
            0x26, 0xFF, 0xFF, 0x81, 0x00,
            0x15, 0x80, 0x25, 0xFF, 0x81, 0x00
        ])
        #expect(descriptor.items.map(\.logicalMaximum) == [255, 65535, -1])
    }

    @Test("Extended usages retain their page and filters match both fields")
    func extendedUsages() {
        let descriptor = HIDReportDescriptor(bytes: [
            0x05, 0x01,
            0x0B, 0x30, 0x00, 0x00, 0xFF,
            0x09, 0x31,
            0x81, 0x02
        ])
        #expect(descriptor.items(in: .input, usagePage: 0xFF00, usage: 0x30).count == 1)
        #expect(descriptor.items(in: .input, usagePage: 1, usage: 0x30).isEmpty)
        #expect(descriptor.items(in: .input, usagePage: 1, usage: 0x31).count == 1)
        #expect(descriptor.vendorUsagePages == [0xFF00])
    }

    @Test("Ranges reset at collections and main items; reversed ranges are ignored")
    func localRanges() {
        let descriptor = HIDReportDescriptor(bytes: [
            0x05, 0x09,
            0x19, 0x01, 0xA1, 0x01, // collection clears pending minimum
            0x29, 0x03, 0x81, 0x02,
            0x19, 0x03, 0x29, 0x01, 0x81, 0x02,
            0x19, 0xFE, 0x29, 0xFF, 0xB1, 0x02,
            0x81, 0x02
        ])
        #expect(descriptor.items.map(\.usages) == [[], [], [254, 255], []])
    }

    @Test("Invalid globals and every truncated four-byte prefix stop without trapping")
    func malformedDescriptors() {
        for count in 0..<4 {
            let descriptor = HIDReportDescriptor(bytes: [0x81, 0x00, 0x27] + Array(repeating: 0xFF, count: count))
            #expect(descriptor.items.count == 1)
        }
        for invalid: [UInt8] in [
            [0x87, 0x00, 0x01, 0x00, 0x00], // oversized report ID
            [0x85, 0x00],                   // reserved report ID
            [0x07, 0x00, 0x00, 0x01, 0x00], // oversized usage page
            [0xFE, 0x04, 0x01, 0x00]        // truncated long item
        ] {
            let descriptor = HIDReportDescriptor(bytes: [0x81, 0x00] + invalid + [0x81, 0x00])
            #expect(descriptor.items.count == 1)
        }
    }

    @Test("Report IDs and logical limits survive Push and Pop")
    func restoredGlobals() {
        let descriptor = HIDReportDescriptor(bytes: [
            0x85, 0x01, 0x15, 0x00, 0x25, 0xFF, 0xA4,
            0x85, 0x02, 0x15, 0xFF, 0x25, 0x7F, 0xB1, 0x00,
            0xB4, 0x81, 0x00
        ])
        #expect(descriptor.items.map(\.reportID) == [2, 1])
        #expect(descriptor.items.map(\.logicalMaximum) == [127, 255])
    }

    #if !os(Android)
    @Test("A report stream remains readable after its connection closes", .timeLimit(.minutes(1)))
    func streamOwnsDescriptor() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bytes: [UInt8] = [1, 2, 3, 4]
        try Data(bytes).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let entry = RegistryEntry(
            id: 1, pathKey: url.path, className: "IOHIDDevice", name: "fixture",
            properties: ["DevicePath": .string(url.path)]
        )
        let connection = try HIDConnection(entry: entry)
        let stream = connection.reportStream()
        connection.close()
        var reports: [[UInt8]] = []
        for await report in stream { reports.append(report) }
        #expect(reports == [bytes])
    }

    @Test("Invalid read lengths produce badArgument")
    func invalidReadLengths() throws {
        let entry = RegistryEntry(
            id: 1, pathKey: "/dev/null", className: "IOHIDDevice", name: "fixture",
            properties: ["DevicePath": .string("/dev/null")]
        )
        let connection = try HIDConnection(entry: entry)
        do {
            _ = try connection.readReport(maxLength: -1)
            Issue.record("Expected badArgument")
        } catch {
            #expect(error == .badArgument)
        }
        do {
            _ = try connection.readReport(maxLength: 0)
            Issue.record("Expected badArgument")
        } catch {
            #expect(error == .badArgument)
        }
    }
    #endif
}
