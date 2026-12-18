#if os(Android)
import AndroidContent
import AndroidOS
import HardwareKit
import JavaUtil
import SwiftJava
import SwiftJavaJNICore

/// Reads `UsbManager.getDeviceList()` for an application `Context`.
///
/// The `Context` is held as a JNI global reference and rewrapped on whichever thread
/// asks, because a JNI environment belongs to the thread that created it.
struct JavaUSBSource: AndroidUSBSource, @unchecked Sendable {
    let context: jobject

    init(context: Context) {
        let environment = context.javaEnvironment
        self.context = environment.interface.NewGlobalRef(environment, context.javaThis)!
    }

    func devices() -> [AndroidUSBDevice] {
        guard let environment = try? JavaVirtualMachine.shared().environment() else { return [] }
        let context = Context(javaThis: context, environment: environment)
        guard let manager = context.getSystemService("usb")?.as(UsbManager.self),
              let list = manager.getDeviceList() else { return [] }
        var devices: [AndroidUSBDevice] = []
        guard let iterator = list.values()?.iterator() else { return [] }
        while iterator.hasNext() {
            guard let device = iterator.next() else { continue }
            devices.append(AndroidUSBDevice(
                deviceName: device.getDeviceName(),
                vendorID: Int(device.getVendorId()),
                productID: Int(device.getProductId()),
                productName: device.getProductName(),
                manufacturerName: device.getManufacturerName(),
                // Reading the serial throws a SecurityException until the user has allowed
                // the app to use the device (API 29+), and a Java exception is fatal here.
                serialNumber: manager.hasPermission(device) ? device.getSerialNumber() : nil
            ))
        }
        return devices
    }
}
#endif
