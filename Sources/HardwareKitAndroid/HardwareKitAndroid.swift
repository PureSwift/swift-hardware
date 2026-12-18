import HardwareKit

/// Reaches Android's Java hardware services (`UsbManager`, `android.os.Build`, …) for `HardwareKit`.
public enum HardwareKitAndroid {}

#if os(Android)
import AndroidContent
import AndroidOS
import SwiftJava
import Synchronization

extension HardwareKitAndroid {
    /// Gives `HardwareKit` the application's `Context`. Call it once at startup, before the
    /// first use of `HardwareRegistry.shared`; until then the registry on Android is empty.
    public static func configure(context: Context) {
        let build = try! JavaClass<Build>()
        let platform = AndroidPlatform(manufacturer: build.MANUFACTURER, model: build.MODEL)
        let usb = JavaUSBSource(context: context)
        let handle = JavaContextHandle(context)
        source.withLock { $0 = usb }
        screen.withLock { $0 = JavaScreenBrightness(handle: handle) }
        let backend = AndroidDeviceBackend(
            platform: platform, usb: usb,
            battery: JavaBatterySource(handle: handle),
            storage: JavaStorageSource(handle: handle),
            network: NativeNetworkSource(handle: handle),
            input: JavaInputSource(handle: handle)
        )
        installed.withLock { $0 = backend }
        AndroidHardwareBackend.install(backend)
        PowerManagement.setSleepAssertionBackendFactory(WakeLockFactory(handle: handle))
        Backlight.installScreen { screen.withLock { $0 }?.backlight() }
    }

    /// Sets the screen's brightness. Returns false unless the user has allowed the app to
    /// modify system settings (`Settings.System.canWrite`).
    @discardableResult
    public static func setScreenBrightness(_ light: Backlight) -> Bool {
        screen.withLock { $0 }?.set(light) ?? false
    }

    /// Looks at USB, battery, storage, network and input now instead of at the next poll.
    /// Call it from the app's own `BroadcastReceiver` for `ACTION_USB_DEVICE_ATTACHED`,
    /// `ACTION_USB_DEVICE_DETACHED` or a connectivity change: a receiver must be a Java class
    /// declared in the app, so the library cannot register one itself.
    public static func refresh() {
        installed.withLock { $0 }?.refreshNow()
    }

    private static let installed = Mutex<AndroidDeviceBackend?>(nil)
    private static let screen = Mutex<JavaScreenBrightness?>(nil)

    /// Opens a registry USB device for transfers, asking the user for access first when the
    /// app has none (see `JavaUSBSource.openDescriptor`). Needs `configure(context:)` first.
    public static func openUSBConnection(
        for entry: RegistryEntry,
        timeout: Duration = .seconds(60)
    ) async throws(IOError) -> USBConnection {
        guard let path = entry.property(forKey: "DevicePath")?.stringValue,
              let usb = source.withLock({ $0 }) else { throw .notFound }
        let descriptor = try await usb.openDescriptor(devicePath: path, timeout: timeout)
        return USBConnection(entry: entry, fileDescriptor: descriptor)
    }

    private static let source = Mutex<JavaUSBSource?>(nil)
}
#endif
