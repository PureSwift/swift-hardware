# swift-hardware

HardwareKit provides a shared Swift hardware registry with a backend selected at build time.

| Platform | Discovery and monitoring |
| --- | --- |
| Linux | Discovers devices through sysfs and monitors hardware and network changes through Netlink. |
| macOS | Mirrors the native IOKit service plane, including class inheritance and supported properties. Refreshes the registry every five seconds when monitoring is enabled. |
| Android | Selects a Binder stub. Discovery and monitoring are no-ops. |

`HardwareRegistry()` selects the platform backend. Pass `monitorsChanges: false` for a one-time snapshot, or provide a custom `HardwareBackend` with `HardwareRegistry(backend:)`. To inspect a captured Linux filesystem, pass a `SysfsScanner(rootPath:)` and disable monitoring.

On macOS, `PowerManagement.currentPowerSources()` reads battery and UPS status directly from IOKit. Capacity values use the units reported by each source. `PowerManagement.createSleepAssertion(reason:)` holds a native idle-sleep assertion until the returned handle is released or deinitialized.
