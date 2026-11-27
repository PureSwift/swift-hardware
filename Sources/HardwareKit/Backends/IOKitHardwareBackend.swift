#if canImport(IOKit)
import CoreFoundation
import Foundation
import IOKit
import Synchronization

/// Mirrors the native IOKit service plane into a hardware registry.
public final class IOKitHardwareBackend: HardwareBackend {
    private struct Service {
        let pathKey: String
        let parentPathKey: String
        let className: String
        let name: String
        let superclasses: [String]
        let properties: [String: PropertyValue]?
    }

    private let paths = Mutex<[String]>([])
    private let monitor = Mutex<Task<Void, Never>?>(nil)

    public init() {}

    deinit {
        monitor.withLock { $0?.cancel() }
    }

    public func populateBaseline(into registry: HardwareRegistry) {
        refresh(registry)
    }

    public func startMonitoring(into registry: HardwareRegistry) {
        monitor.withLock { task in
            guard task == nil else { return }
            task = Task.detached(priority: .utility) { [weak self, weak registry] in
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: .seconds(5))
                    } catch {
                        return
                    }
                    guard let self, let registry else { return }
                    autoreleasepool { self.refresh(registry) }
                }
            }
        }
    }

    private func refresh(_ registry: HardwareRegistry) {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(root) }

        var services: [Service] = []
        var seen = Set<UInt64>()
        var superclasses: [String: [String]] = [:]
        guard collectChildren(
            of: root, parentPathKey: "/", services: &services, seen: &seen, superclasses: &superclasses
        ) else { return }

        let currentPaths = services.map(\.pathKey)
        let currentPathSet = Set(currentPaths)
        let previousPaths = paths.withLock { paths in
            defer { paths = currentPaths }
            return paths
        }
        for path in previousPaths.reversed() where !currentPathSet.contains(path) {
            registry.removeService(pathKey: path)
        }
        for service in services {
            if registry.entry(forPathKey: service.pathKey) != nil {
                registry.refreshService(
                    at: service.pathKey, properties: service.properties, parentPathKey: service.parentPathKey
                )
            } else {
                registry.registerService(
                    pathKey: service.pathKey,
                    className: service.className,
                    name: service.name,
                    superclasses: service.superclasses,
                    properties: service.properties ?? [:],
                    parentPathKey: service.parentPathKey
                )
            }
        }
    }

    private func collectChildren(
        of parent: io_registry_entry_t,
        parentPathKey: String,
        services: inout [Service],
        seen: inout Set<UInt64>,
        superclasses: inout [String: [String]]
    ) -> Bool {
        var iterator: io_iterator_t = IO_OBJECT_NULL
        guard IORegistryEntryGetChildIterator(parent, kIOServicePlane, &iterator) == KERN_SUCCESS else {
            return false
        }
        defer { IOObjectRelease(iterator) }

        while case let entry = IOIteratorNext(iterator), entry != IO_OBJECT_NULL {
            defer { IOObjectRelease(entry) }

            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS else { return false }
            guard seen.insert(id).inserted else { continue }
            guard let className = IOObjectCopyClass(entry)?.takeRetainedValue() as String? else {
                return false
            }
            let ancestors = superclasses[className] ?? Self.ancestors(of: className)
            superclasses[className] = ancestors

            var name = [CChar](repeating: 0, count: MemoryLayout<io_name_t>.size)
            let nameResult = IORegistryEntryGetNameInPlane(entry, kIOServicePlane, &name)
            let pathKey = "/iokit/\(id)"
            services.append(Service(
                pathKey: pathKey,
                parentPathKey: parentPathKey,
                className: className,
                name: nameResult == KERN_SUCCESS
                    ? String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                    : className,
                superclasses: ancestors,
                properties: Self.properties(of: entry)
            ))
            guard collectChildren(
                of: entry, parentPathKey: pathKey, services: &services, seen: &seen, superclasses: &superclasses
            ) else { return false }
        }
        return IOIteratorIsValid(iterator) != 0
    }

    private static func ancestors(of className: String) -> [String] {
        var result: [String] = []
        var current = className
        while let superclass = IOObjectCopySuperclassForClass(current as CFString)?.takeRetainedValue() as String? {
            result.append(superclass)
            current = superclass
        }
        return result
    }

    private static func properties(of entry: io_registry_entry_t) -> [String: PropertyValue]? {
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let values = properties?.takeRetainedValue() as? [String: Any] else { return nil }
        return values.compactMapValues(propertyValue)
    }

    private static func propertyValue(_ value: Any) -> PropertyValue? {
        switch value {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            switch String(cString: number.objCType) {
            case "f", "d": return nil
            case "C", "S", "I", "L", "Q":
                return Int64(exactly: number.uint64Value).map(PropertyValue.int) ?? .uint(number.uint64Value)
            default: return .int(number.int64Value)
            }
        case let string as String: return .string(string)
        case let data as Data: return .data(Array(data))
        case let array as [Any]:
            let elements = array.compactMap(propertyValue)
            return elements.count == array.count ? .array(elements) : nil
        case let dictionary as [String: Any]:
            return .dictionary(dictionary.compactMapValues(propertyValue))
        default: return nil
        }
    }
}
#endif

#if os(macOS)
extension IOKitHardwareBackend: PowerSourceBackend {
    func currentPowerSources() -> [PowerSourceSnapshot]? {
        IOKitPowerProvider.currentPowerSources()
    }
}
#endif
