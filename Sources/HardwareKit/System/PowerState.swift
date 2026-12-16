/// How the computer trades speed for power, as power-profiles-daemon
/// describes it.
public enum PowerMode: String, CaseIterable, Hashable, Sendable, Identifiable {

    case powerSaver = "power-saver"

    case balanced

    case performance

    public var id: String { rawValue }
}

/// The computer's battery, as UPower's display device describes it: one
/// battery made of every battery the computer has.
public struct Battery: Hashable, Sendable {

    /// UPower's `State` of a device.
    public enum Charge: UInt32, Hashable, Sendable {
        case unknown = 0
        case charging
        case discharging
        case empty
        case full
        case pendingCharge
        case pendingDischarge
    }

    /// From 0 to 100.
    public var percentage: Double

    public var charge: Charge

    /// UPower's estimates, or 0 when it has none.
    public var secondsToEmpty: Int64

    public var secondsToFull: Int64

    public init(percentage: Double, charge: Charge = .unknown, secondsToEmpty: Int64 = 0, secondsToFull: Int64 = 0) {
        self.percentage = min(max(percentage, 0), 100)
        self.charge = charge
        self.secondsToEmpty = secondsToEmpty
        self.secondsToFull = secondsToFull
    }

    /// Whether the computer runs from its power adapter.
    public var isOnPowerAdapter: Bool {
        switch charge {
        case .charging, .full, .pendingCharge: true
        case .unknown, .discharging, .empty, .pendingDischarge: false
        }
    }
}

/// The computer's power: its battery, if it has one, and its power modes,
/// if power-profiles-daemon runs.
public struct PowerState: Hashable, Sendable {

    /// Nil for a computer with no battery, or without UPower.
    public var battery: Battery?

    /// The modes this computer has, from the least power to the most.
    /// Empty without the daemon.
    public var modes: [PowerMode] = []

    public var activeMode: PowerMode?

    /// Why the computer is slower than its mode says, such as
    /// `high-operating-temperature`, or empty.
    public var degraded = ""

    /// How the battery is kept from charging all the way, or `nil` for one
    /// that can't be.
    public var chargeLimit: ChargeLimit?

    /// How much the battery has worn, or `nil` if it doesn't say.
    public var batteryHealth: BatteryHealth?

    /// Whether the computer can sleep.
    public var canSleep = false

    /// Whether the power button is the desktop's: not in a virtual machine,
    /// where it's the host asking for a shutdown.
    public var hasPowerButton = true

    public init() { }

    public init(battery: Battery? = nil, modes: [PowerMode], activeMode: PowerMode? = nil, degraded: String = "") {
        self.battery = battery
        // In their own order, each once.
        self.modes = PowerMode.allCases.filter(modes.contains)
        self.activeMode = activeMode
        self.degraded = degraded
    }

    /// Whether there's a mode to choose.
    public var hasModes: Bool {
        modes.count > 1
    }
}

/// How a battery is kept from charging all the way, which has it last for
/// more years.
public struct ChargeLimit: Hashable, Sendable {

    /// UPower's path of the battery.
    public var battery: String

    public var isOn: Bool

    /// The percentages it's charged from and to, or 0 when they aren't
    /// said.
    public var start: UInt32

    public var end: UInt32

    public init(battery: String, isOn: Bool, start: UInt32 = 0, end: UInt32 = 0) {
        self.battery = battery
        self.isOn = isOn
        self.start = start
        self.end = end
    }
}

/// How much a battery has worn: one holds less the more it's been charged.
public struct BatteryHealth: Hashable, Sendable {

    /// What it holds when it's full, as a percentage of when it was new.
    public var capacity: Double

    /// How many times it's been charged, all the way or in parts that add
    /// up to it, if it counts them.
    public var cycles: Int?

    /// - Returns: `nil` for a capacity that isn't one, as of a battery that
    ///   doesn't say.
    public init?(capacity: Double, cycles: Int? = nil) {
        guard capacity > 0, capacity.isFinite else { return nil }
        self.capacity = min(capacity, 100)
        self.cycles = cycles.flatMap { $0 > 0 ? $0 : nil }
    }
}
