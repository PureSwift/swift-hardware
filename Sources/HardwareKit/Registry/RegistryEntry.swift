import Synchronization

public final class RegistryEntry: Sendable, Identifiable {
    public let id: UInt64
    public let pathKey: String
    public let className: String
    public let name: String
    public let superclasses: [String]

    private struct Storage: Sendable {
        var properties: [String: PropertyValue]
        var parents: [Plane: WeakEntry]
        var children: [Plane: [WeakEntry]]
    }

    private struct WeakEntry: @unchecked Sendable {
        weak var value: RegistryEntry?
    }

    private let storage: Mutex<Storage>

    public init(
        id: UInt64,
        pathKey: String,
        className: String,
        name: String,
        superclasses: [String] = ["IORegistryEntry", "IOService"],
        properties: [String: PropertyValue] = [:]
    ) {
        self.id = id
        self.pathKey = pathKey
        self.className = className
        self.name = name
        self.superclasses = superclasses
        self.storage = Mutex(Storage(properties: properties, parents: [:], children: [:]))
    }

    public func conforms(to targetClass: String) -> Bool {
        className == targetClass || superclasses.contains(targetClass)
    }

    public func property(forKey key: String) -> PropertyValue? {
        storage.withLock { $0.properties[key] }
    }

    public func properties() -> [String: PropertyValue] {
        storage.withLock { $0.properties }
    }

    public func setProperty(_ value: PropertyValue?, forKey key: String) {
        storage.withLock { state in
            state.properties[key] = value
        }
    }

    public func updateProperties(_ updates: [String: PropertyValue]) {
        storage.withLock { state in
            for (k, v) in updates {
                state.properties[k] = v
            }
        }
    }

    internal func replaceProperties(_ properties: [String: PropertyValue]) -> Bool {
        storage.withLock { state in
            guard state.properties != properties else { return false }
            state.properties = properties
            return true
        }
    }

    public func parent(in plane: Plane = .service) -> RegistryEntry? {
        storage.withLock { $0.parents[plane]?.value }
    }

    public func children(in plane: Plane = .service) -> [RegistryEntry] {
        storage.withLock { state in
            (state.children[plane] ?? []).compactMap(\.value)
        }
    }

    internal func attachChild(_ child: RegistryEntry, in plane: Plane = .service) {
        storage.withLock { state in
            var list = state.children[plane] ?? []
            list.removeAll { $0.value == nil || $0.value?.id == child.id }
            list.append(WeakEntry(value: child))
            state.children[plane] = list
        }
        child.storage.withLock { state in
            state.parents[plane] = WeakEntry(value: self)
        }
    }

    internal func detachFromParent(in plane: Plane = .service) {
        guard let parentEntry = parent(in: plane) else { return }
        parentEntry.storage.withLock { state in
            state.children[plane]?.removeAll { $0.value == nil || $0.value?.id == self.id }
        }
        storage.withLock { state in
            state.parents[plane] = nil
        }
    }

    internal func matches(_ query: ServiceQuery) -> Bool {
        if let requiredClass = query.className, !conforms(to: requiredClass) {
            return false
        }
        if let requiredName = query.name, name != requiredName {
            return false
        }
        let currentProps = properties()
        if let requiredBSD = query.bsdName {
            guard currentProps["BSD Name"]?.stringValue == requiredBSD else {
                return false
            }
        }
        for (key, expected) in query.properties {
            guard currentProps[key] == expected else {
                return false
            }
        }
        return true
    }
}
