#if os(Android)
import AndroidContent
import HardwareKit
import SwiftJava
import SwiftJavaJNICore

@JavaClass("android.provider.Settings$System")
open class SettingsSystem: JavaObject {}

extension JavaClass<SettingsSystem> {
    @JavaStaticMethod
    public func getInt(_ resolver: ContentResolver?, _ name: String, _ defaultValue: Int32) -> Int32

    @JavaStaticMethod
    public func putInt(_ resolver: ContentResolver?, _ name: String, _ value: Int32) -> Bool
}

/// The screen's brightness, `Settings.System.SCREEN_BRIGHTNESS`, 0 to 255.
struct JavaScreenBrightness {
    let handle: JavaContextHandle
    static let maximum: UInt32 = 255

    func backlight() -> Backlight? {
        guard let resolver = handle.context()?.getContentResolver(),
              let settings = try? JavaClass<SettingsSystem>() else { return nil }
        let value = settings.getInt(resolver, "screen_brightness", -1)
        guard value >= 0 else { return nil }
        return Backlight(
            subsystem: "backlight", name: "screen_brightness",
            brightness: min(UInt32(value), Self.maximum), maximum: Self.maximum
        )
    }

    /// Needs the "modify system settings" grant (`Settings.System.canWrite`).
    func set(_ light: Backlight) -> Bool {
        guard let resolver = handle.context()?.getContentResolver(),
              let settings = try? JavaClass<SettingsSystem>() else { return false }
        let value = Int32(light.level * Double(Self.maximum))
        return settings.putInt(resolver, "screen_brightness", value)
    }
}
#endif
