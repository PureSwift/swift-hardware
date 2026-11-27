#if os(Linux)
import Foundation
import Netlink
import Synchronization

/// Bridges `PureSwift/Netlink` (`NETLINK_KOBJECT_UEVENT` & `NETLINK_ROUTE`) into `HardwareRegistry`.
///
/// The baseline scan currently precedes subscription. Subscribe-before-scan
/// buffering and route dumps remain part of the Phase 2 startup work.
public final class NetlinkMonitor: Sendable {
    public static let shared = NetlinkMonitor()

    /// `NETLINK_KOBJECT_UEVENT` (15); not yet exported by PureSwift/Netlink.
    private static let kobjectUevent = NetlinkSocketProtocol(rawValue: 15)

    /// Multicast group mask 1 — carries kernel kobject uevents on the uevent socket.
    private static let kobjectUeventGroup: Int32 = 1

    /// `RTNLGRP_LINK` (1) — interface add/remove/change notifications.
    private static let rtnlGroupLink: CInt = 1

    private let isRunning = Mutex(false)

    private let scanner: SysfsScanner

    public init(scanner: SysfsScanner = SysfsScanner()) {
        self.scanner = scanner
    }

    public func start(into registry: HardwareRegistry) {
        let shouldStart = isRunning.withLock { running -> Bool in
            guard !running else { return false }
            running = true
            return true
        }
        guard shouldStart else { return }

        // Cold-plug: the initial network population happened in `bootstrapIfNeeded`
        // via `SysfsScanner.populateBaseline`; from here on only deltas arrive.
        Task.detached(priority: .utility) {
            await self.runUeventLoop(registry: registry)
        }
        Task.detached(priority: .utility) {
            await self.runRouteLoop(registry: registry)
        }
    }

    // MARK: - Uevents (hot-plug)

    private func runUeventLoop(registry: HardwareRegistry) async {
        guard let socket = try? await NetlinkSocket(Self.kobjectUevent, group: Self.kobjectUeventGroup) else {
            return
        }
        while true {
            guard let data = try? await socket.recieve(), !data.isEmpty else { break }
            if let message = UeventMessage.parse([UInt8](data)) {
                apply(message, to: registry)
            }
        }
    }

    /// Applies a kernel uevent to the registry: re-reads sysfs for the affected device
    /// (uevent fields lack MAC addresses and other details) or removes its entry.
    internal func apply(_ message: UeventMessage, to registry: HardwareRegistry) {
        let name = message.deviceName ?? basename(of: message.devpath)

        switch (message.subsystem, message.action) {
        case ("hidraw", .add), ("hidraw", .change), ("hidraw", .bind):
            scanner.populateHIDDevice(named: name, into: registry)
        case ("hidraw", .remove), ("hidraw", .unbind):
            registry.removeService(pathKey: "/sys/class/hidraw/\(name)")
        case ("power_supply", .add), ("power_supply", .change):
            scanner.populatePowerSupply(named: name, into: registry)
        case ("power_supply", .remove):
            registry.removeService(pathKey: "/sys/class/power_supply/\(name)")
        case ("usb", .add), ("usb", .change):
            // Interface uevents ("1-1:1.0") belong to their parent device entry.
            if !name.contains(":") {
                scanner.populateUSBDevice(named: name, into: registry)
            }
        case ("usb", .remove):
            if !name.contains(":") {
                registry.removeService(pathKey: "/sys/bus/usb/devices/\(name)")
            }
        case ("tty", .add), ("tty", .change):
            scanner.populateSerialDevice(named: name, into: registry)
        case ("tty", .remove):
            registry.removeService(pathKey: "/sys/class/tty/\(name)")
        case ("net", .add), ("net", .change):
            scanner.populateNetworkInterface(
                named: name,
                into: registry,
                bsdName: registry.bsdName(for: name)
            )
        case ("net", .remove):
            registry.removeService(pathKey: "/net/interface/\(name)")
            registry.removeService(pathKey: "/net/controller/\(name)")
        default:
            break
        }
    }

    // MARK: - Route messages (live carrier status)

    private func runRouteLoop(registry: HardwareRegistry) async {
        guard let socket = try? await NetlinkSocket(.route) else { return }
        do {
            try socket.addMembership(to: Self.rtnlGroupLink)
        } catch {
            return
        }
        while true {
            guard let data = try? await socket.recieve(), !data.isEmpty else { break }
            for message in RouteLinkMessage.parse([UInt8](data)) {
                apply(message, to: registry)
            }
        }
    }

    internal func apply(_ message: RouteLinkMessage, to registry: HardwareRegistry) {
        let pathKey = "/net/interface/\(message.interfaceName)"
        switch message.kind {
        case .delLink:
            registry.removeService(pathKey: pathKey)
            registry.removeService(pathKey: "/net/controller/\(message.interfaceName)")
        case .newLink:
            guard message.interfaceName != "lo" else { return }
            if registry.entry(forPathKey: pathKey) == nil {
                scanner.populateNetworkInterface(
                    named: message.interfaceName,
                    into: registry,
                    bsdName: registry.bsdName(for: message.interfaceName)
                )
            }
            var properties: [String: PropertyValue] = [
                "LinkStatus": .string(message.isCarrierUp ? "Up" : "Down"),
                "LinkActive": .bool(message.isCarrierUp),
                "InterfaceIndex": .uint(UInt64(message.interfaceIndex)),
                "InterfaceEnabled": .bool(message.isAdminUp)
            ]
            if let address = message.macAddress, address.count == 6 {
                properties["IOMACAddress"] = .data(address)
                registry.updateProperties(
                    ["IOMACAddress": .data(address)],
                    forServiceAt: "/net/controller/\(message.interfaceName)"
                )
            }
            registry.updateProperties(properties, forServiceAt: pathKey)
        }
    }

    private func basename(of devpath: String) -> String {
        devpath.split(separator: "/").last.map(String.init) ?? devpath
    }
}
#endif
