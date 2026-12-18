import HardwareKit

/// The battery as Android's sticky `ACTION_BATTERY_CHANGED` broadcast reports it.
public struct AndroidBattery: Sendable, Hashable {
    /// `EXTRA_LEVEL` over `EXTRA_SCALE`, in percent.
    public var percentage: Int
    public var isCharging: Bool
    /// `EXTRA_PLUGGED` is not zero: on AC, USB or a wireless pad.
    public var isPluggedIn: Bool
    public var isPresent: Bool

    public init(percentage: Int, isCharging: Bool, isPluggedIn: Bool, isPresent: Bool = true) {
        self.percentage = percentage
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.isPresent = isPresent
    }

    var properties: [String: PropertyValue] {
        [
            "CurrentCapacity": .int(Int64(min(max(percentage, 0), 100))),
            "MaxCapacity": .int(100),
            "IsCharging": .bool(isCharging),
            "ExternalConnected": .bool(isPluggedIn),
            "BatteryInstalled": .bool(isPresent),
        ]
    }
}

public protocol AndroidBatterySource: Sendable {
    /// The battery now, or nil for a device without one.
    func battery() -> AndroidBattery?
}

/// A volume `StorageManager` lists: the shared storage, an SD card or a USB drive.
public struct AndroidStorageVolume: Sendable, Hashable {
    /// The mount point, such as `/storage/1234-ABCD`; nil while the volume is not mounted.
    public var directory: String?
    public var uuid: String?
    public var isPrimary: Bool
    public var isRemovable: Bool
    public var isEmulated: Bool
    /// `Environment.MEDIA_MOUNTED` and its siblings.
    public var state: String

    public init(
        directory: String?, uuid: String? = nil, isPrimary: Bool = false,
        isRemovable: Bool = false, isEmulated: Bool = false, state: String = "mounted"
    ) {
        self.directory = directory
        self.uuid = uuid
        self.isPrimary = isPrimary
        self.isRemovable = isRemovable
        self.isEmulated = isEmulated
        self.state = state
    }

    /// The registry path: the mount point, or the UUID of one that is not mounted.
    var pathKey: String { "/storage/volumes/" + (uuid ?? directory.map { String($0.drop { $0 == "/" }) } ?? "primary") }

    var name: String { isPrimary ? "Internal Storage" : (uuid ?? directory ?? "Storage") }

    var properties: [String: PropertyValue] {
        var props: [String: PropertyValue] = [
            "Removable": .bool(isRemovable),
            "Internal": .bool(!isRemovable),
            "Primary": .bool(isPrimary),
            "Emulated": .bool(isEmulated),
            "State": .string(state),
            "Writable": .bool(state == "mounted"),
        ]
        if let directory { props["Mount Point"] = .string(directory) }
        if let uuid { props["UUID"] = .string(uuid) }
        return props
    }
}

public protocol AndroidStorageSource: Sendable {
    func volumes() -> [AndroidStorageVolume]
}
