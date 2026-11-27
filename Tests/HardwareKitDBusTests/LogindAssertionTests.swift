#if os(Linux)
import DBus
import Foundation
import HardwareKit
import Login1
import Testing
@testable import HardwareKitDBus

@Suite(.serialized, .enabled(
    if: ProcessInfo.processInfo.environment["HARDWAREKIT_LOGIND_TEST"] == "1",
    "Requires a system bus with logind and permission to inhibit idle sleep"
))
struct LogindAssertionTests {
    @Test func assertionOwnsIdleInhibitor() async throws {
        let connection = try await DBusConnection.connect(to: .system)
        defer { Task { await connection.close() } }
        let manager = try Login1.Manager(connection: connection)
        let reason = "HardwareKit lifetime test " + UUID().uuidString
        DBusPowerProvider.shared.installSystemSleepAssertions()
        defer { PowerManagement.setSleepAssertionBackendFactory(nil) }

        func containsInhibitor() async throws -> Bool {
            try await manager.listInhibitors().contains { argument in
                guard case .struct(let fields) = argument, fields.count == 6 else { return false }
                return fields[0] == .string("idle") && fields[2] == .string(reason)
            }
        }

        func waitForInhibitor(_ present: Bool) async throws -> Bool {
            for _ in 0..<100 {
                if try await containsInhibitor() == present { return true }
                try await Task.sleep(for: .milliseconds(50))
            }
            return false
        }

        let assertion = PowerManagement.createSleepAssertion(reason: reason)
        #expect(try await waitForInhibitor(true))
        assertion.release()
        #expect(try await waitForInhibitor(false))

        // Release before asynchronous Inhibit replies arrive. Late descriptors
        // must be closed instead of leaving locks behind.
        for _ in 0..<8 {
            let early = PowerManagement.createSleepAssertion(reason: reason)
            early.release()
        }
        try await Task.sleep(for: .seconds(1))
        #expect(try await waitForInhibitor(false))
    }
}
#endif
