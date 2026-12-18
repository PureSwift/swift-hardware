# swift-hardware

HardwareKit provides a shared Swift hardware registry with a backend selected at build time.

| Platform | Discovery and monitoring |
| --- | --- |
| Linux | Discovers devices through sysfs and monitors hardware and network changes through Netlink. |
| macOS | Mirrors the native IOKit service plane, including class inheritance and supported properties. Refreshes the registry every five seconds when monitoring is enabled. |
| Android | `AndroidHardwareBackend` forwards to the backend `HardwareKitAndroid.configure(context:)` installs: USB devices from `UsbManager` (polled), and a platform entry from `android.os.Build`, the battery (from `ACTION_BATTERY_CHANGED`) as an `AppleSmartBattery` power source, storage volumes as `IOMedia` entries, a `PowerManager` wake lock (needs `WAKE_LOCK`) behind `PowerManagement.createSleepAssertion`, the screen's brightness for `Backlight.screen()` (`HardwareKitAndroid.setScreenBrightness` needs the modify-system-settings grant), and the model in `SystemInformation.read()`. Network interfaces (`getifaddrs`, with the link state from `ConnectivityManager`; needs `ACCESS_NETWORK_STATE`) appear as `IOEthernetInterface`/`IO80211Interface` with Wi-Fi as `en0`, and `InputManager` devices as `IOHIDDevice`. `USBSerialPort` drives CDC-ACM USB serial devices over a `USBConnection`. USB hot-plug is polled every 2 seconds; copy `Java/com/pureswift/hardwarekit/HardwareKitReceiver.java` into the app and call `HardwareKitReceiver.register(this)` from `Application.onCreate` for immediate updates on USB, power, storage and connectivity changes (or call `HardwareKitAndroid.refresh()` from your own receiver). The registry stays empty until `configure` runs. Open a device with `HardwareKitAndroid.openUSBConnection(for:)`, which asks the user for access. |

`HardwareRegistry()` selects the platform backend. Pass `monitorsChanges: false` for a one-time snapshot, or provide a custom `HardwareBackend` with `HardwareRegistry(backend:)`. To inspect a captured Linux filesystem, pass a `SysfsScanner(rootPath:)` and disable monitoring.

On macOS, `PowerManagement.currentPowerSources()` reads battery and UPS status directly from IOKit. Capacity values use the units reported by each source. `PowerManagement.createSleepAssertion(reason:)` holds a native idle-sleep assertion until the returned handle is released or deinitialized.

`SystemInformation.read()` reports a Linux computer's model, processor and memory, and `Backlight` its screen and keyboard lights. In `HardwareKitDBus`, `PowerClient` reads the battery, power modes, charge limit and whether the computer can sleep, and changes them and the lights' brightness; `ClockClient` reads and sets the time, time zone and network time through `timedate1`.
