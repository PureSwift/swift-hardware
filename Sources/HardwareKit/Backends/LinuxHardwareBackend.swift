/// Discovers Linux hardware through sysfs and monitors it through Netlink.
public struct LinuxHardwareBackend: HardwareBackend {
    private let scanner: SysfsScanner
    #if os(Linux)
    private let monitor: NetlinkMonitor
    #endif

    /// A custom scanner can also read captured sysfs trees on other platforms.
    public init(scanner: SysfsScanner = SysfsScanner()) {
        self.scanner = scanner
        #if os(Linux)
        self.monitor = NetlinkMonitor(scanner: scanner)
        #endif
    }

    public func populateBaseline(into registry: HardwareRegistry) {
        scanner.populateBaseline(into: registry)
    }

    public func startMonitoring(into registry: HardwareRegistry) {
        #if os(Linux)
        monitor.start(into: registry)
        #endif
    }
}
