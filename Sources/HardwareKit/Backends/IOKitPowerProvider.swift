#if os(macOS)
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import Synchronization

enum IOKitPowerProvider {
    static func currentPowerSources() -> [PowerSourceSnapshot]? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [AnyObject] else {
            return nil
        }
        return sources.compactMap { source in
            guard let properties = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                as? [String: Any] else { return nil }
            return snapshot(from: properties)
        }
    }

    static func snapshot(from properties: [String: Any]) -> PowerSourceSnapshot? {
        guard properties[kIOPSIsPresentKey] as? Bool != false,
              let name = properties[kIOPSNameKey] as? String,
              let currentCapacity = properties[kIOPSCurrentCapacityKey] as? Int,
              let maxCapacity = properties[kIOPSMaxCapacityKey] as? Int,
              currentCapacity >= 0, maxCapacity > 0 else { return nil }

        return PowerSourceSnapshot(
            name: name,
            currentCapacity: currentCapacity,
            maxCapacity: maxCapacity,
            isCharging: properties[kIOPSIsChargingKey] as? Bool ?? false,
            externalConnected: properties[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        )
    }

    static func makeSleepAssertion(reason: String) -> (any SleepAssertionBackend)? {
        var id: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &id
        )
        guard status == kIOReturnSuccess else { return nil }
        return IdleSleepAssertion(id: id)
    }

    private final class IdleSleepAssertion: SleepAssertionBackend {
        private let id: Mutex<IOPMAssertionID?>

        init(id: IOPMAssertionID) {
            self.id = Mutex(id)
        }

        func releaseAssertion() {
            let assertion = id.withLock { id in
                defer { id = nil }
                return id
            }
            if let assertion {
                IOPMAssertionRelease(assertion)
            }
        }

        deinit {
            releaseAssertion()
        }
    }
}
#endif
