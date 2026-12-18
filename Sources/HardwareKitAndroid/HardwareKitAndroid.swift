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
        source.withLock { $0 = usb }
        AndroidHardwareBackend.install(AndroidDeviceBackend(platform: platform, usb: usb))
    }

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
