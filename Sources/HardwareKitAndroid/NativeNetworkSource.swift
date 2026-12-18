#if os(Android)
import Android

/// Lists the interfaces with `getifaddrs`, which an app may call from API 24.
struct NativeNetworkSource: AndroidNetworkSource {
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
            // An interface appears once per address; it is up when any entry says so. An app
            // cannot read the link state (`IFF_RUNNING`) since API 30, so up means enabled.
            let isUp = flags & UInt32(IFF_UP.rawValue) != 0
            var interface = byName[name] ?? AndroidNetworkInterface(
                name: name, isUp: false, isLoopback: flags & UInt32(IFF_LOOPBACK.rawValue) != 0
            )
            interface.isUp = interface.isUp || isUp
            byName[name] = interface
        }
        return order.compactMap { byName[$0] }
    }
}
#endif
