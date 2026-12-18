#if os(Android)
/// The Swift side of `com.pureswift.hardwarekit.HardwareKitReceiver` (see `Java/`): the
/// receiver's `nativeRefresh()` lands here when USB, power, storage or connectivity changes.
@_cdecl("Java_com_pureswift_hardwarekit_HardwareKitReceiver_nativeRefresh")
public func hardwareKitReceiverRefresh(_ environment: UnsafeMutableRawPointer?, _ receiver: UnsafeMutableRawPointer?) {
    HardwareKitAndroid.refresh()
}
#endif
