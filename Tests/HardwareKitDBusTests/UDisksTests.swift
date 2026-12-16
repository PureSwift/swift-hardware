#if os(Linux) || os(macOS)

import DBus
import Foundation
import Testing
@testable import HardwareKitDBus

/// UDisks' objects as `GetManagedObjects` answers them.
enum UDisksObjects {

    static func variant(_ value: DBusMessageArgument) -> DBusMessageArgument {
        .variant(DBusMessageArgument.Variant(value))
    }

    static func bytes(_ text: String) -> DBusMessageArgument {
        .array(DBusMessageArgument.Array(type: .byte, (Array(text.utf8) + [0]).map { .byte($0) })!)
    }

    static func properties(_ values: [String: DBusMessageArgument]) -> DBusMessageArgument {
        let entries = values.sorted { $0.key < $1.key }.map {
            DBusMessageArgument.Dictionary.Entry(key: .string($0.key), value: variant($0.value))
        }
        return .dictionary(DBusMessageArgument.Dictionary(keyType: .string, valueType: .variant, entries)!)
    }

    static let propertiesType = DBusSignature.ValueType.dictionary(DBusSignature.DictionaryType(key: .string, value: .variant)!)

    static let interfacesType = DBusSignature.ValueType.dictionary(DBusSignature.DictionaryType(key: .string, value: propertiesType)!)

    static func object(_ interfaces: [String: [String: DBusMessageArgument]]) -> DBusMessageArgument {
        let entries = interfaces.sorted { $0.key < $1.key }.map {
            DBusMessageArgument.Dictionary.Entry(key: .string($0.key), value: properties($0.value))
        }
        return .dictionary(DBusMessageArgument.Dictionary(keyType: .string, valueType: propertiesType, entries)!)
    }

    static func managedObjects(_ objects: [String: [String: [String: DBusMessageArgument]]]) -> DBusMessageArgument {
        let entries = objects.sorted { $0.key < $1.key }.map {
            DBusMessageArgument.Dictionary.Entry(key: .objectPath(DBusObjectPath(rawValue: $0.key)!), value: object($0.value))
        }
        return .dictionary(DBusMessageArgument.Dictionary(keyType: .objectPath, valueType: interfacesType, entries)!)
    }

    static func mountPoints(_ points: [String]) -> DBusMessageArgument {
        .array(DBusMessageArgument.Array(type: .array(.byte), points.map(bytes))!)
    }

    static let block = "org.freedesktop.UDisks2.Block"
    static let filesystem = "org.freedesktop.UDisks2.Filesystem"
    static let drive = "org.freedesktop.UDisks2.Drive"
    static let loop = "org.freedesktop.UDisks2.Loop"
    static let root = "/org/freedesktop/UDisks2/block_devices/"

    static func blockProperties(_ device: String, label: String = "", type: String = "ext4", usage: String = "filesystem", drive: String = "/", system: Bool = false, ignore: Bool = false, size: UInt64 = 0) -> [String: DBusMessageArgument] {
        [
            "Device": bytes(device), "PreferredDevice": bytes(device), "IdLabel": .string(label), "IdType": .string(type),
            "IdUsage": .string(usage), "Drive": .objectPath(DBusObjectPath(rawValue: drive)!), "HintSystem": .boolean(system),
            "HintIgnore": .boolean(ignore), "HintName": .string(""), "Size": .uint64(size),
        ]
    }

    /// A machine with a root partition, a USB stick (mounted), a disk
    /// image (not mounted), swap, and a partition UDisks says to ignore.
    static var machine: DBusMessageArgument {
        managedObjects([
            root + "vda2": [
                block: blockProperties("/dev/vda2", label: "root", drive: "/org/freedesktop/UDisks2/drives/disk", system: true),
                filesystem: ["MountPoints": mountPoints(["/"])],
            ],
            root + "sdb1": [
                block: blockProperties("/dev/sdb1", label: "STICK", type: "vfat", drive: "/org/freedesktop/UDisks2/drives/stick", system: false, size: 8_000_000_000),
                filesystem: ["MountPoints": mountPoints(["/media/someone/STICK"])],
            ],
            root + "loop0": [
                block: blockProperties("/dev/loop0", drive: "/", system: true, size: 16_777_216),
                filesystem: ["MountPoints": mountPoints([])],
                loop: ["BackingFile": bytes("/var/tmp/Pictures.img")],
            ],
            root + "vda3": [
                block: blockProperties("/dev/vda3", type: "swap", usage: "other", system: true),
            ],
            root + "vda4": [
                block: blockProperties("/dev/vda4", label: "hidden", system: false, ignore: true),
                filesystem: ["MountPoints": mountPoints([])],
            ],
            "/org/freedesktop/UDisks2/drives/disk": [
                drive: ["Vendor": .string("Virtio"), "Model": .string("Disk"), "Removable": .boolean(false), "MediaRemovable": .boolean(false), "Ejectable": .boolean(false), "CanPowerOff": .boolean(false)],
            ],
            "/org/freedesktop/UDisks2/drives/stick": [
                drive: ["Vendor": .string("Kingston"), "Model": .string("DataTraveler"), "Removable": .boolean(true), "MediaRemovable": .boolean(false), "Ejectable": .boolean(false), "CanPowerOff": .boolean(true)],
            ],
        ])
    }
}

@Suite("UDisks2 volumes")
struct UDisksVolumeTests {

    let volumes = UDisksClient.volumes(managedObjects: UDisksObjects.machine)

    @Test func blockDevicesWithFileSystemsAreVolumes() {
        #expect(volumes.map(\.device).sorted() == ["/dev/loop0", "/dev/sdb1", "/dev/vda2", "/dev/vda4"])
    }

    @Test func aVolumeKnowsItsDriveAndWhereItIsMounted() throws {
        let stick = try #require(volumes.first { $0.device == "/dev/sdb1" })
        #expect(stick.label == "STICK")
        #expect(stick.fileSystem == "vfat")
        #expect(stick.mountPoints == ["/media/someone/STICK"])
        #expect(stick.drive?.model == "DataTraveler")
        #expect(stick.drive?.canPowerOff == true)
        #expect(stick.isRemovable)
    }

    @Test func aDiskImageKnowsItsFile() throws {
        let image = try #require(volumes.first { $0.device == "/dev/loop0" })
        #expect(image.isLoop)
        #expect(image.backingFile == "/var/tmp/Pictures.img")
        #expect(!image.isMounted)
    }
}

// The bus is the session's, so this runs under one of its own.
@Suite(.serialized, .enabled(
    if: ProcessInfo.processInfo.environment["HARDWAREKIT_DBUS_TEST_BUS"] == "1",
    "Run under a private dbus-run-session with HARDWAREKIT_DBUS_TEST_BUS=1"
))
struct UDisksClientTests {

    /// A fake UDisks2 serving the machine, whose methods record what they
    /// were asked and refuse what polkit would.
    func withUDisks(_ body: (UDisksClient, Calls) async throws -> Void) async throws {
        let service = try await DBusConnection.connect(to: .session)
        let calls = Calls()
        let manager = DBusInterfaceImplementation(
            name: DBusInterface(rawValue: "org.freedesktop.DBus.ObjectManager")!,
            methods: [
                .init(name: DBusMember(rawValue: "GetManagedObjects")!, outputSignature: DBusSignature(rawValue: "a{oa{sa{sv}}}")!) { _ in
                    [UDisksObjects.machine]
                }
            ]
        )
        await service.export(DBusExportedObject([manager]), at: UDisksClient.rootPath)
        func record(_ interface: String, _ method: String, at path: String, reply: @escaping @Sendable () throws -> [DBusMessageArgument] = { [] }) -> DBusInterfaceImplementation.Method {
            .init(name: DBusMember(rawValue: method)!, inputSignature: DBusSignature(rawValue: "a{sv}")!) { _ in
                await calls.add("\(method) \(path)")
                return try reply()
            }
        }
        let stick = UDisksObjects.root + "sdb1", image = UDisksObjects.root + "loop0", system = UDisksObjects.root + "vda2"
        await service.export(DBusExportedObject([
            DBusInterfaceImplementation(name: UDisksClient.filesystemInterface, methods: [
                record("fs", "Unmount", at: stick),
                record("fs", "Mount", at: stick) { [.string("/media/someone/STICK")] },
            ])
        ]), at: DBusObjectPath(rawValue: stick)!)
        await service.export(DBusExportedObject([
            DBusInterfaceImplementation(name: UDisksClient.filesystemInterface, methods: [
                record("fs", "Mount", at: image) { [.string("/media/someone/Pictures")] },
                record("fs", "Unmount", at: image),
            ]),
            DBusInterfaceImplementation(name: UDisksClient.loopInterface, methods: [record("loop", "Delete", at: image)]),
        ]), at: DBusObjectPath(rawValue: image)!)
        await service.export(DBusExportedObject([
            DBusInterfaceImplementation(name: UDisksClient.filesystemInterface, methods: [
                record("fs", "Unmount", at: system) {
                    throw DBusError(name: DBusError.Name(rawValue: "org.freedesktop.UDisks2.Error.NotAuthorizedCanObtain")!, message: "Not authorized to perform operation")
                },
                record("fs", "Mount", at: system) {
                    throw DBusError(name: DBusError.Name(rawValue: "org.freedesktop.UDisks2.Error.DeviceBusy")!, message: "Target is busy")
                },
            ])
        ]), at: DBusObjectPath(rawValue: system)!)
        await service.export(DBusExportedObject([
            DBusInterfaceImplementation(name: UDisksClient.driveInterface, methods: [record("drive", "PowerOff", at: "stick")])
        ]), at: DBusObjectPath(rawValue: "/org/freedesktop/UDisks2/drives/stick")!)
        _ = try await service.requestName(UDisksClient.busName)

        let client = UDisksClient(connection: try await DBusConnection.connect(to: .session))
        try await body(client, calls)
        await client.connection.close()
        await service.close()
    }

    @Test func listsTheVolumes() async throws {
        try await withUDisks { client, _ in
            let volumes = try await client.volumes()
            #expect(volumes.count == 4)
        }
    }

    @Test func mountsAndSaysWhere() async throws {
        try await withUDisks { client, calls in
            let image = try #require(try await client.volumes().first { $0.isLoop })
            let path = try await client.mount(image)
            #expect(path == "/media/someone/Pictures")
            #expect(await calls.list == ["Mount " + UDisksObjects.root + "loop0"])
        }
    }

    @Test func ejectingAStickUnmountsItThenPowersItsDriveOff() async throws {
        try await withUDisks { client, calls in
            let stick = try #require(try await client.volumes().first { $0.device == "/dev/sdb1" })
            try await client.eject(stick)
            #expect(await calls.list == ["Unmount " + UDisksObjects.root + "sdb1", "PowerOff stick"])
        }
    }

    @Test func ejectingADiskImageDetachesIt() async throws {
        try await withUDisks { client, calls in
            let image = try #require(try await client.volumes().first { $0.isLoop })
            try await client.eject(image)
            #expect(await calls.list == ["Delete " + UDisksObjects.root + "loop0"])
        }
    }

    @Test func refusalsAreTyped() async throws {
        try await withUDisks { client, _ in
            let root = try #require(try await client.volumes().first { $0.device == "/dev/vda2" })
            await #expect(throws: UDisksError.notAuthorized) {
                try await client.unmount(root)
            }
            await #expect(throws: UDisksError.busy) {
                try await client.mount(root)
            }
        }
    }

    @Test func noUDisksIsUnavailable() async throws {
        let client = UDisksClient(connection: try await DBusConnection.connect(to: .session))
        await #expect(throws: UDisksError.unavailable) {
            _ = try await client.volumes()
        }
        await client.connection.close()
    }
}

/// The methods the fake UDisks was called with, in order.
actor Calls {

    private(set) var list: [String] = []

    func add(_ call: String) {
        list.append(call)
    }
}

#endif
