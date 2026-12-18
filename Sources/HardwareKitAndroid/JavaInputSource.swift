#if os(Android)
import AndroidContent
import AndroidView
import SwiftJava
import SwiftJavaJNICore

/// Lists `InputDevice.getDeviceIds()`.
struct JavaInputSource: AndroidInputSource {
    let handle: JavaContextHandle

    func devices() -> [AndroidInputDevice] {
        guard handle.context() != nil, let inputDevices = try? JavaClass<InputDevice>() else { return [] }
        return inputDevices.getDeviceIds().compactMap { id -> AndroidInputDevice? in
            guard let device = inputDevices.getDevice(id) else { return nil }
            return AndroidInputDevice(
                id: Int(id),
                name: device.getName(),
                vendorID: Int(device.getVendorId()),
                productID: Int(device.getProductId()),
                isExternal: device.isExternal(),
                isVirtual: device.isVirtual(),
                descriptor: device.getDescriptor()
            )
        }
    }
}
#endif
