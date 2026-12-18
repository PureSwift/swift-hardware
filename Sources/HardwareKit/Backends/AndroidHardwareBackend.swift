import Synchronization

/// The backend a registry uses on Android.
///
/// An Android app reaches hardware only through Java services such as `UsbManager`, which need
/// an application `Context`. `HardwareKit` itself carries no Java dependency, so this backend
/// forwards to an implementation installed by the `HardwareKitAndroid` module
/// (`HardwareKitAndroid.configure(context:)`). Until one is installed the registry stays empty.
public struct AndroidHardwareBackend: HardwareBackend {
    private static let installed = Mutex<(any HardwareBackend)?>(nil)

    /// Installs the implementation that new registries (including `HardwareRegistry.shared`
    /// if it has not started yet) forward to. Pass nil to remove it.
    public static func install(_ backend: (any HardwareBackend)?) {
        installed.withLock { $0 = backend }
    }

    /// The installed implementation, if any.
    public static var current: (any HardwareBackend)? {
        installed.withLock { $0 }
    }

    private let override: (any HardwareBackend)?

    /// - Parameter backend: Forward to this backend instead of the installed one.
    public init(backend: (any HardwareBackend)? = nil) {
        self.override = backend
    }

    private var target: (any HardwareBackend)? {
        override ?? Self.current
    }

    public func populateBaseline(into registry: HardwareRegistry) {
        target?.populateBaseline(into: registry)
    }

    public func startMonitoring(into registry: HardwareRegistry) {
        target?.startMonitoring(into: registry)
    }
}

/// The name this backend had while it was a Binder placeholder.
@available(*, deprecated, renamed: "AndroidHardwareBackend")
public typealias AndroidBinderBackend = AndroidHardwareBackend
