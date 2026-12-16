/// A file system UDisks2 knows of, mounted or not: a partition of a disk, a
/// memory card, a disk image set up as a loop device.
public struct UDisksVolume: Identifiable, Hashable, Sendable {

    /// The block device's object, such as
    /// `/org/freedesktop/UDisks2/block_devices/sdb1`.
    public var objectPath: String

    /// The device, such as `/dev/sdb1`.
    public var device: String

    /// The name the file system was given, if any.
    public var label: String

    /// The kind of file system, such as `vfat` or `ext4`.
    public var fileSystem: String

    /// Its size in bytes.
    public var size: UInt64

    /// Where it's mounted, if it is.
    public var mountPoints: [String]

    /// The drive it's on; `nil` for one with none, such as a loop device.
    public var drive: Drive?

    /// The disk image behind a loop device.
    public var backingFile: String?

    /// Whether UDisks marks it as the system's own.
    public var isSystem: Bool

    /// Whether UDisks asks that it not be shown at all.
    public var isIgnored: Bool

    /// Whether UDisks asks that it be mounted as it's put in.
    public var isAutomatic: Bool

    /// A name UDisks suggests showing.
    public var hintName: String

    public var id: String { objectPath }

    /// A drive a volume is on.
    public struct Drive: Hashable, Sendable {

        public var objectPath: String
        public var vendor: String
        public var model: String

        /// Whether its media can be taken out, as a card reader's can.
        public var isRemovable: Bool

        /// Whether it can eject its media.
        public var isEjectable: Bool

        /// Whether it can be powered off before unplugging.
        public var canPowerOff: Bool

        public init(
            objectPath: String,
            vendor: String = "",
            model: String = "",
            isRemovable: Bool = false,
            isEjectable: Bool = false,
            canPowerOff: Bool = false
        ) {
            self.objectPath = objectPath
            self.vendor = vendor
            self.model = model
            self.isRemovable = isRemovable
            self.isEjectable = isEjectable
            self.canPowerOff = canPowerOff
        }
    }

    public init(
        objectPath: String,
        device: String,
        label: String = "",
        fileSystem: String = "",
        size: UInt64 = 0,
        mountPoints: [String] = [],
        drive: Drive? = nil,
        backingFile: String? = nil,
        isSystem: Bool = false,
        isIgnored: Bool = false,
        isAutomatic: Bool = false,
        hintName: String = ""
    ) {
        self.objectPath = objectPath
        self.device = device
        self.label = label
        self.fileSystem = fileSystem
        self.size = size
        self.mountPoints = mountPoints
        self.drive = drive
        self.backingFile = backingFile
        self.isSystem = isSystem
        self.isIgnored = isIgnored
        self.isAutomatic = isAutomatic
        self.hintName = hintName
    }

    public var isMounted: Bool {
        !mountPoints.isEmpty
    }

    /// Whether it's a loop device: a disk image.
    public var isLoop: Bool {
        backingFile != nil
    }

    /// Whether it can be taken away: its drive's media comes out, the drive
    /// powers off, or it's a disk image to detach.
    public var isRemovable: Bool {
        isLoop || drive.map { $0.isRemovable || $0.isEjectable || $0.canPowerOff } ?? false
    }
}

/// Why UDisks didn't do what was asked. Programs word these for people.
public enum UDisksError: Error, Hashable, Sendable {

    /// Polkit said no: there's no agent to ask for a password, or the user
    /// may not.
    case notAuthorized

    /// Files on the volume are open.
    case busy

    /// UDisks isn't running, or there's no system bus.
    case unavailable

    case failed(String)
}
