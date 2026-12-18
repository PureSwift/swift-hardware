#if os(Android)
import Android
import AndroidApp
import AndroidContent
import HardwareKit
import SwiftJava
import SwiftJavaJNICore

extension JavaClass<PendingIntent> {
    @JavaStaticMethod
    func getBroadcast(_ context: Context?, _ requestCode: Int32, _ intent: Intent?, _ flags: Int32) -> PendingIntent!
}

extension JavaUSBSource {
    /// Opens a device for transfers: asks the user for access if the app has none, then
    /// returns a usbfs descriptor, duplicated so it outlives Android's `UsbDeviceConnection`.
    ///
    /// The system shows its dialog for `requestPermission` and offers no result without a
    /// receiver in the app, so this polls `hasPermission` until it is granted or `timeout`
    /// passes; a refusal and a dialog nobody answered both end as `.notPrivileged`.
    func openDescriptor(devicePath: String, timeout: Duration) async throws(IOError) -> Int32 {
        guard let environment = try? JavaVirtualMachine.shared().environment() else { throw .notFound }
        let app = Context(javaThis: context, environment: environment)
        guard let manager = app.getSystemService("usb")?.as(UsbManager.self),
              let device = Self.find(devicePath, in: manager) else { throw .notFound }

        if !manager.hasPermission(device) {
            let pendingIntents = try? JavaClass<PendingIntent>()
            // The system adds extras to this intent, so it must be mutable, and from API 34 a
            // mutable PendingIntent has to wrap an explicit intent: set the app's own package.
            let request = Intent(app.getPackageName() + ".USB_PERMISSION")
            _ = request.setPackage(app.getPackageName())
            let intent = pendingIntents?.getBroadcast(app, 0, request, pendingIntents?.FLAG_MUTABLE ?? 0)
            manager.requestPermission(device, intent)
            let deadline = ContinuousClock.now + timeout
            while !manager.hasPermission(device) {
                guard ContinuousClock.now < deadline else { throw .notPrivileged }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        guard let connection = manager.openDevice(device) else { throw .notPrivileged }
        defer { connection.close() }
        let descriptor = dup(connection.getFileDescriptor())
        guard descriptor >= 0 else { throw .systemError(errno: errno) }
        return descriptor
    }

    private static func find(_ devicePath: String, in manager: UsbManager) -> UsbDevice? {
        guard let iterator = manager.getDeviceList()?.values()?.iterator() else { return nil }
        while iterator.hasNext() {
            if let device = iterator.next(), device.getDeviceName() == devicePath { return device }
        }
        return nil
    }
}
#endif
