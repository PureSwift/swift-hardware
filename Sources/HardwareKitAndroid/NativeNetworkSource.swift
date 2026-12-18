#if os(Android)
import Android
import AndroidContent
import AndroidNet

/// Lists the interfaces with `getifaddrs`, which an app may call from API 24.
struct NativeNetworkSource: AndroidNetworkSource {
    let handle: JavaContextHandle

    /// The interfaces `ConnectivityManager` has a network on. An app can read neither the link
    /// state nor `IFF_RUNNING` from `getifaddrs` (API 30), but it may ask which networks it has.
    /// Needs `android.permission.ACCESS_NETWORK_STATE`; without it every interface reads as down.
    private func connectedInterfaces() -> Set<String> {
        guard let context = handle.context(),
              let manager = context.getSystemService("connectivity")?.as(ConnectivityManager.self)
        else { return [] }
        var names = Set<String>()
        for network in manager.getAllNetworks() {
            guard let name = manager.getLinkProperties(network)?.getInterfaceName(), !name.isEmpty else { continue }
            names.insert(name)
        }
        return names
    }

    func interfaces() -> [AndroidNetworkInterface] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(first) }
        var byName: [String: AndroidNetworkInterface] = [:]
        var order: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let namePointer = entry.pointee.ifa_name else { continue }
            let name = String(cString: namePointer)
            let flags = entry.pointee.ifa_flags
            if byName[name] == nil { order.append(name) }
            var interface = byName[name] ?? AndroidNetworkInterface(
                name: name, isUp: false, isLoopback: flags & UInt32(IFF_LOOPBACK.rawValue) != 0
            )
            byName[name] = interface
        }
        let connected = connectedInterfaces()
        return order.compactMap { byName[$0] }.map { interface in
            var interface = interface
            interface.isUp = connected.contains(interface.name)
            return interface
        }
    }
}
#endif
