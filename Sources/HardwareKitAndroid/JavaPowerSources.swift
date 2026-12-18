#if os(Android)
import AndroidContent
import AndroidOS
import HardwareKit
import JavaUtil
import SwiftJava
import SwiftJavaJNICore

/// Holds the application `Context` as a JNI global reference and rewraps it on the calling
/// thread, because a JNI environment belongs to the thread that created it.
struct JavaContextHandle: @unchecked Sendable {
    let raw: jobject

    init(_ context: Context) {
        let environment = context.javaEnvironment
        raw = environment.interface.NewGlobalRef(environment, context.javaThis)!
    }

    func context() -> Context? {
        guard let environment = try? JavaVirtualMachine.shared().environment() else { return nil }
        return Context(javaThis: raw, environment: environment)
    }
}

/// Reads the sticky `ACTION_BATTERY_CHANGED` broadcast, which needs no receiver.
struct JavaBatterySource: AndroidBatterySource {
    let handle: JavaContextHandle

    func battery() -> AndroidBattery? {
        guard let context = handle.context(),
              let intent = context.registerReceiver(nil, IntentFilter("android.intent.action.BATTERY_CHANGED"))
        else { return nil }
        let level = intent.getIntExtra("level", -1)
        let scale = intent.getIntExtra("scale", 100)
        guard intent.getBooleanExtra("present", true), level >= 0, scale > 0 else { return nil }
        let status = intent.getIntExtra("status", 1)  // 2 charging, 5 full
        return AndroidBattery(
            percentage: Int(level) * 100 / Int(scale),
            isCharging: status == 2,
            isPluggedIn: intent.getIntExtra("plugged", 0) != 0
        )
    }
}

/// Lists `StorageManager.getStorageVolumes()`.
struct JavaStorageSource: AndroidStorageSource {
    let handle: JavaContextHandle

    func volumes() -> [AndroidStorageVolume] {
        guard let context = handle.context(),
              let manager = context.getSystemService("storage")?.as(StorageManager.self),
              let list = manager.getStorageVolumes() else { return [] }
        var volumes: [AndroidStorageVolume] = []
        for index in 0..<Int(list.size()) {
            guard let volume = list.get(Int32(index)) else { continue }
            let uuid = volume.getUuid()
            volumes.append(AndroidStorageVolume(
                directory: volume.getDirectory()?.getAbsolutePath(),
                uuid: uuid.isEmpty ? nil : uuid,
                isPrimary: volume.isPrimary(),
                isRemovable: volume.isRemovable(),
                isEmulated: volume.isEmulated(),
                state: volume.getState()
            ))
        }
        return volumes
    }
}

/// `PowerManager.WakeLock` as a sleep assertion. Needs `android.permission.WAKE_LOCK`.
final class WakeLockFactory: SleepAssertionBackendFactory {
    let handle: JavaContextHandle

    init(handle: JavaContextHandle) { self.handle = handle }

    func makeBackend(reason: String) -> any SleepAssertionBackend {
        WakeLockAssertion(handle: handle, reason: reason)
    }
}

final class WakeLockAssertion: SleepAssertionBackend, @unchecked Sendable {
    private let lock: PowerManager.WakeLock?

    init(handle: JavaContextHandle, reason: String) {
        let manager = handle.context()?.getSystemService("power")?.as(PowerManager.self)
        let lock = manager?.newWakeLock(1, reason)  // PARTIAL_WAKE_LOCK
        lock?.acquire()
        self.lock = lock
    }

    func releaseAssertion() {
        guard let lock, lock.isHeld() else { return }
        lock.release()
    }
}
#endif
