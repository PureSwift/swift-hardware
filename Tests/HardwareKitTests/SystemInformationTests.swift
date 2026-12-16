import Foundation
import Testing
@testable import HardwareKit

// MARK: - Model

@Test func readsLenovosModelFromItsVersion() {
    let model = SystemInformation.model(deviceTree: nil, vendor: "LENOVO\n", productName: "82V6\n", productVersion: "IdeaPad 1 14IAU7\n")
    #expect(model == "IdeaPad 1 14IAU7")
    // A Lenovo without a version has its machine type.
    #expect(SystemInformation.model(deviceTree: nil, vendor: "LENOVO\n", productName: "82V6\n", productVersion: "None\n") == "82V6")
}

@Test func readsOtherModelsFromTheirName() {
    #expect(SystemInformation.model(deviceTree: nil, vendor: "Dell Inc.\n", productName: "OptiPlex 7020\n", productVersion: "Not Specified\n") == "OptiPlex 7020")
}

@Test func prefersTheDeviceTreesModel() {
    #expect(SystemInformation.model(deviceTree: "PowerBook6,7\0", vendor: nil, productName: nil, productVersion: nil) == "PowerBook6,7")
    #expect(SystemInformation.model(deviceTree: "Anbernic RG35XX H\0", vendor: "LENOVO", productName: "82V6", productVersion: "IdeaPad") == "Anbernic RG35XX H")
}

@Test func leavesOutFirmwarePlaceholders() {
    for placeholder in ["To be filled by O.E.M.", "System Product Name", "Default string", "Not Applicable", "None", "  \n", ""] {
        #expect(SystemInformation.model(deviceTree: nil, vendor: "ASUS", productName: placeholder + "\n", productVersion: nil) == nil)
    }
    #expect(SystemInformation.model(deviceTree: nil, vendor: nil, productName: nil, productVersion: nil) == nil)
}

// MARK: - Processor

@Test func readsAnIntelProcessor() {
    let cpuinfo = (0..<8).map { """
    processor\t: \($0)
    vendor_id\t: GenuineIntel
    model name\t: 12th Gen Intel(R) Core(TM) i3-1215U
    cpu MHz\t\t: 1200.000

    """ }.joined()
    let processor = SystemInformation.processor(cpuinfo: cpuinfo, compatible: nil)
    #expect(processor == ProcessorInformation(name: "12th Gen Intel Core i3-1215U", cores: 8))
    #expect(processor?.cores == 8)
}

@Test func readsAPowerPCProcessor() {
    let cpuinfo = """
    processor\t: 0
    cpu\t\t: 7447A, altivec supported
    clock\t\t: 1499.999998MHz

    timebase\t: 18432000
    platform\t: PowerMac
    model\t\t: PowerBook6,7
    """
    #expect(SystemInformation.processor(cpuinfo: cpuinfo, compatible: nil) == ProcessorInformation(name: "7447A", cores: 1))
}

@Test func namesAnARMProcessorByItsChip() {
    let cpuinfo = (0..<4).map { """
    processor\t: \($0)
    BogoMIPS\t: 48.00
    CPU implementer\t: 0x41

    """ }.joined()
    let processor = SystemInformation.processor(cpuinfo: cpuinfo, compatible: "anbernic,rg35xx-h\0allwinner,sun50i-h700\0")
    #expect(processor == ProcessorInformation(name: "Allwinner sun50i-h700", cores: 4))
    #expect(SystemInformation.processor(cpuinfo: cpuinfo, compatible: nil) == ProcessorInformation(name: nil, cores: 4))
    #expect(SystemInformation.processor(cpuinfo: "", compatible: nil) == nil)
}

@Test func readsMemory() {
    let meminfo = """
    MemTotal:        7986420 kB
    MemFree:         1234567 kB
    """
    #expect(SystemInformation.memory(meminfo: meminfo) == 7986420 * 1024)
    #expect(SystemInformation.memory(meminfo: "MemFree: 1 kB") == nil)
}

// MARK: - Platform expert

@Test func namesAMachineWithoutDMIByItsDeviceTree() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("tree-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let base = root.appendingPathComponent("sys/firmware/devicetree/base")
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    try Data("PowerBook6,7\0".utf8).write(to: base.appendingPathComponent("model"))
    let registry = HardwareRegistry(scanner: SysfsScanner(rootPath: root.path), monitorsChanges: false)
    registry.bootstrapIfNeeded()
    let platform = registry.matchingServices(.matching(className: "IOPlatformExpertDevice")).first
    #expect(platform?.name == "PowerBook6,7")
}
