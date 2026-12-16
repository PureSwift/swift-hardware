import Foundation
import Testing
@testable import HardwareKit

@Suite("USB mass-storage volumes")
struct MassStorageVolumeTests {
    /// A sysfs and mountinfo tree in a temporary directory.
    private struct Tree {
        let root: String

        init() throws {
            root = FileManager.default.temporaryDirectory.path + "/hwvol-" + UUID().uuidString
            try FileManager.default.createDirectory(atPath: root + "/sys/class/block", withIntermediateDirectories: true)
        }

        func remove() {
            try? FileManager.default.removeItem(atPath: root)
        }

        func write(_ path: String, _ contents: String) throws {
            let url = URL(fileURLWithPath: root + "/" + path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (contents + "\n").write(to: url, atomically: false, encoding: .utf8)
        }

        /// A disk at `device`, with its link in `/sys/class/block`.
        func disk(_ name: String, at device: String, dev: String, sectors: Int) throws {
            let directory = "\(device)/block/\(name)"
            try write("\(directory)/dev", dev)
            try write("\(directory)/size", "\(sectors)")
            try write("\(directory)/removable", "1")
            try link(name, to: directory)
        }

        func partition(_ number: Int, of disk: String, at device: String, dev: String, sectors: Int) throws {
            let name = "\(disk)\(number)"
            let directory = "\(device)/block/\(disk)/\(name)"
            try write("\(directory)/partition", "\(number)")
            try write("\(directory)/dev", dev)
            try write("\(directory)/size", "\(sectors)")
            try link(name, to: directory)
        }

        private func link(_ name: String, to directory: String) throws {
            try FileManager.default.createSymbolicLink(
                atPath: "\(root)/sys/class/block/\(name)", withDestinationPath: "\(root)/\(directory)")
        }

        func usb(_ path: String, vendor: String, product: String, serial: String) throws {
            try write("\(path)/idVendor", vendor)
            try write("\(path)/idProduct", product)
            try write("\(path)/serial", serial)
        }
    }

    @Test("an iPod's partition has its USB identity and mount")
    func iPod() throws {
        let tree = try Tree()
        defer { tree.remove() }
        let usb = "sys/devices/usb3/3-8"
        let scsi = "\(usb)/3-8:1.0/host7/7:0:0:0"
        try tree.usb(usb, vendor: "05ac", product: "1262", serial: "000A27001234ABCD")
        try tree.disk("sdd", at: scsi, dev: "8:48", sectors: 15_531_528)
        try tree.write("\(scsi)/block/sdd/device/vendor", "Apple   ")
        try tree.write("\(scsi)/block/sdd/device/model", "iPod            ")
        try tree.write("\(scsi)/block/sdd/device/rev", "1.62")
        try tree.write("\(usb)/manufacturer", "Apple Inc.")
        try tree.write("\(usb)/product", "iPod")
        try tree.partition(1, of: "sdd", at: scsi, dev: "8:49", sectors: 15_531_016)
        try tree.write("proc/self/mountinfo", """
            22 1 8:2 / / rw,relatime shared:1 - ext4 /dev/sda2 rw
            90 22 8:49 / /media/SOMEONE'S\\040IPOD ro,nosuid shared:5 - vfat /dev/sdd1 rw,errors=remount-ro
            """)

        let volumes = MassStorageVolume.all(rootPath: tree.root)
        let volume = try #require(volumes.first)
        #expect(volumes.count == 1)
        #expect(volume.devicePath == "/dev/sdd1")
        #expect(volume.diskPath == "/dev/sdd")
        #expect(volume.partition == 1)
        #expect(volume.diskIndex == 3)
        #expect(volume.size == 15_531_016 * 512)
        #expect(volume.diskSize == 15_531_528 * 512)
        #expect(volume.isRemovable)
        #expect(volume.usbVendorID == 0x05AC)
        #expect(volume.usbProductID == 0x1262)
        #expect(volume.usbSerialNumber == "000A27001234ABCD")
        #expect(volume.vendor == "Apple")
        #expect(volume.model == "iPod")
        #expect(volume.revision == "1.62")
        #expect(volume.usbManufacturer == "Apple Inc.")
        #expect(volume.usbProduct == "iPod")
        #expect(volume.isIPod)
        #expect(volume.mountPoint == "/media/SOMEONE'S IPOD")
        #expect(volume.fileSystem == "vfat")
        #expect(volume.isReadOnly)
    }

    @Test("internal disks and empty card slots are left out")
    func otherDisks() throws {
        let tree = try Tree()
        defer { tree.remove() }
        try tree.disk("sda", at: "sys/devices/ata1/host0", dev: "8:0", sectors: 1000)
        let reader = "sys/devices/usb1/1-2"
        try tree.usb(reader, vendor: "0bda", product: "0316", serial: "1")
        try tree.disk("sdb", at: "\(reader)/host1", dev: "8:16", sectors: 0)
        try tree.disk("sdaa", at: "\(reader)/host2", dev: "65:160", sectors: 2048)

        let volumes = MassStorageVolume.all(rootPath: tree.root)
        let volume = try #require(volumes.first)
        #expect(volumes.count == 1)
        #expect(volume.devicePath == "/dev/sdaa")
        #expect(volume.partition == nil)
        #expect(volume.diskIndex == 26)
        #expect(volume.mountPoint == nil)
        #expect(volume.fileSystem == nil)
        #expect(!volume.isIPod)
    }

    @Test("a machine without sysfs has none")
    func noSysfs() {
        #expect(MassStorageVolume.all(rootPath: "/nonexistent").isEmpty)
    }
}
