/// Placeholder for Android hardware discovery and monitoring through Binder.
public struct AndroidBinderBackend: HardwareBackend {
    public init() {}

    public func populateBaseline(into registry: HardwareRegistry) {}

    public func startMonitoring(into registry: HardwareRegistry) {}
}
