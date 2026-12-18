import Foundation

/// A processor's name, where Linux has one, and how many there are.
public struct ProcessorInformation: Hashable, Sendable {

    public var name: String?

    public var cores: Int

    public init(name: String?, cores: Int) {
        self.name = name
        self.cores = cores
    }
}

/// What the computer is, as Linux tells it: its model, processor and memory.
public struct SystemInformation: Hashable, Sendable {

    /// The hardware's model, as people write it.
    public var model: String?

    public var processor: ProcessorInformation?

    /// The memory the kernel has, in bytes.
    public var memory: UInt64?

    public init(model: String? = nil, processor: ProcessorInformation? = nil, memory: UInt64? = nil) {
        self.model = model
        self.processor = processor
        self.memory = memory
    }

    /// The computer as it is, read from the files Linux keeps under `root`.
    public static func read(root: URL = URL(fileURLWithPath: "/")) -> SystemInformation {
        func text(_ path: String) -> String? {
            guard let data = try? Data(contentsOf: root.appendingPathComponent(path)) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
        var model = model(
            deviceTree: text("sys/firmware/devicetree/base/model"),
            vendor: text("sys/class/dmi/id/sys_vendor"),
            productName: text("sys/class/dmi/id/product_name"),
            productVersion: text("sys/class/dmi/id/product_version")
        )
        #if os(Android)
        // An app cannot read the device tree or DMI: the platform entry carries `android.os.Build`.
        if model == nil, root.path == "/" {
            let platform = HardwareRegistry.shared.matchingServices(.matching(className: "IOPlatformExpertDevice")).first
            let manufacturer = platform?.property(forKey: "manufacturer")?.dataValue.map { String(decoding: $0.dropLast(), as: UTF8.self) }
            model = [manufacturer, platform?.name].compactMap { $0 }.joined(separator: " ").nilIfEmpty
        }
        #endif
        return SystemInformation(
            model: model,
            processor: processor(
                cpuinfo: text("proc/cpuinfo") ?? "",
                compatible: text("sys/firmware/devicetree/base/compatible")
            ),
            memory: memory(meminfo: text("proc/meminfo") ?? "")
        )
    }

    // MARK: Model

    /// The model from the device tree or, without one, the firmware's
    /// DMI. Lenovo keeps its machine type in the product name ("82V6") and
    /// the model in the version ("IdeaPad 1 14IAU7").
    public static func model(deviceTree: String?, vendor: String?, productName: String?, productVersion: String?) -> String? {
        if let model = deviceTree.flatMap(field) {
            return model
        }
        if vendor.flatMap(field)?.uppercased() == "LENOVO", let version = productVersion.flatMap(dmiField) {
            return version
        }
        return productName.flatMap(dmiField)
    }

    /// A file's first line, without NULs and blanks.
    static func field(_ text: String) -> String? {
        let line = text.split(whereSeparator: { $0 == "\n" || $0 == "\0" }).first.map(String.init) ?? ""
        let value = line.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    /// What firmware leaves in DMI's fields when it has nothing to say.
    static let placeholders: Set<String> = [
        "to-be-filled-by-o-e-m", "system-product-name", "system-version", "default-string",
        "not-applicable", "none", "not-specified", "o-e-m", "unknown",
    ]

    /// A DMI field, unless it's a placeholder.
    static func dmiField(_ text: String) -> String? {
        guard let value = field(text) else { return nil }
        return placeholders.contains(slug(value)) ? nil : value
    }

    /// Lowercase letters and digits, the rest single hyphens.
    static func slug(_ text: String) -> String {
        var result = ""
        for scalar in text.lowercased().unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else if !result.isEmpty, !result.hasSuffix("-") {
                result.append("-")
            }
        }
        while result.hasSuffix("-") {
            result.removeLast()
        }
        return result
    }

    // MARK: Processor

    /// The processor from `/proc/cpuinfo`: x86's model name, PowerPC's cpu,
    /// or older ARM's Hardware; or, as arm64 names none, the system on a
    /// chip the device tree is compatible with.
    public static func processor(cpuinfo: String, compatible: String?) -> ProcessorInformation? {
        var fields: [String: String] = [:]
        var cores = 0
        for line in cpuinfo.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key == "processor", Int(value) != nil {
                cores += 1
            }
            if fields[key] == nil, !value.isEmpty {
                fields[key] = value
            }
        }
        var name = fields["model name"] ?? fields["cpu"] ?? fields["Hardware"]
        if name == nil, let compatible {
            name = chip(compatible)
        }
        guard name != nil || cores > 0 else { return nil }
        return ProcessorInformation(name: name.map(tidy), cores: cores)
    }

    /// The last thing a device tree is compatible with, its system on a
    /// chip: "allwinner,sun50i-h700" is "Allwinner sun50i-h700".
    static func chip(_ compatible: String) -> String? {
        guard let last = compatible.split(separator: "\0").last(where: { !$0.isEmpty }) else { return nil }
        let parts = last.split(separator: ",", maxSplits: 1)
        guard parts.count == 2 else { return String(last) }
        return parts[0].prefix(1).uppercased() + parts[0].dropFirst() + " " + parts[1]
    }

    /// A processor's name without trademark signs, PowerPC's notes after a
    /// comma, or doubled spaces.
    static func tidy(_ name: String) -> String {
        var name = name
        for mark in ["(R)", "(r)", "(TM)", "(tm)", "®", "™"] {
            name = name.replacingOccurrences(of: mark, with: "")
        }
        if let comma = name.firstIndex(of: ",") {
            name = String(name[..<comma])
        }
        return name.split(separator: " ").joined(separator: " ")
    }

    // MARK: Memory

    /// MemTotal, in bytes.
    public static func memory(meminfo: String) -> UInt64? {
        for line in meminfo.split(separator: "\n") where line.hasPrefix("MemTotal:") {
            let fields = line.split(separator: " ")
            guard fields.count >= 2, let kilobytes = UInt64(fields[1]) else { return nil }
            return kilobytes * 1024
        }
        return nil
    }
}

#if os(Android)
private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
#endif
