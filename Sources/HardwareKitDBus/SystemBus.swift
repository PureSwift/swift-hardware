#if canImport(DBus)

import DBus

/// The system services HardwareKit asks.
enum SystemBus {

    static let batteryName = DBusBusName(rawValue: "org.freedesktop.UPower")!

    /// UPower's display device: every battery the computer has, as one.
    static let batteryPath = DBusObjectPath(rawValue: "/org/freedesktop/UPower/devices/DisplayDevice")!

    /// UPower itself, which lists the batteries.
    static let powerPath = DBusObjectPath(rawValue: "/org/freedesktop/UPower")!

    static let powerInterface = DBusInterface(rawValue: "org.freedesktop.UPower")!

    static let batteryInterface = DBusInterface(rawValue: "org.freedesktop.UPower.Device")!

    static let powerProfilesName = DBusBusName(rawValue: "net.hadess.PowerProfiles")!

    static let powerProfilesPath = DBusObjectPath(rawValue: "/net/hadess/PowerProfiles")!

    static let powerProfilesInterface = DBusInterface(rawValue: "net.hadess.PowerProfiles")!

    static let loginName = DBusBusName(rawValue: "org.freedesktop.login1")!

    static let loginPath = DBusObjectPath(rawValue: "/org/freedesktop/login1")!

    static let loginInterface = DBusInterface(rawValue: "org.freedesktop.login1.Manager")!

    /// The session Settings is in, or the user's that's in front.
    static let loginSessionPath = DBusObjectPath(rawValue: "/org/freedesktop/login1/session/auto")!

    static let loginSessionInterface = DBusInterface(rawValue: "org.freedesktop.login1.Session")!

    static let timedateName = DBusBusName(rawValue: "org.freedesktop.timedate1")!

    static let timedatePath = DBusObjectPath(rawValue: "/org/freedesktop/timedate1")!

    static let timedateInterface = DBusInterface(rawValue: "org.freedesktop.timedate1")!

    static let hostnameName = DBusBusName(rawValue: "org.freedesktop.hostname1")!

    static let hostnamePath = DBusObjectPath(rawValue: "/org/freedesktop/hostname1")!

    static let hostnameInterface = DBusInterface(rawValue: "org.freedesktop.hostname1")!
}

/// What the system bus's clients share.
enum SystemBusConnection {

    /// Connects to the system bus, or to the bus at `address`.
    static func connect(address: String?) async throws -> DBusConnection {
        do {
            if let address {
                return try await DBusConnection.connect(to: address)
            }
            return try await DBusConnection.connect(to: .system)
        } catch {
            throw SystemChangeFailure.unavailable
        }
    }

    /// Something each time a signal matching any of the rules is heard:
    /// when to read a service again.
    static func changes(on connection: DBusConnection, matching rules: [DBusMatchRule]) async -> AsyncStream<Void> {
        var streams: [AsyncStream<DBusMessage>] = []
        for rule in rules {
            if let stream = try? await connection.signals(matching: rule) {
                streams.append(stream)
            }
        }
        let heard = streams
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let tasks = heard.map { stream in
                Task {
                    for await _ in stream {
                        continuation.yield()
                    }
                }
            }
            continuation.onTermination = { _ in tasks.forEach { $0.cancel() } }
        }
    }

    /// Signals from under a path. A service's signals are told by where
    /// they come from, not by its name: a message says its sender's unique
    /// name, which a rule naming the service wouldn't match.
    static func under(_ path: DBusObjectPath) -> DBusMatchRule {
        DBusMatchRule(type: .signal, pathNamespace: path)
    }

    static func paths(_ argument: DBusMessageArgument?) -> [DBusObjectPath] {
        guard case let .array(array)? = argument else { return [] }
        return array.compactMap { element in
            guard case let .objectPath(path) = element else { return nil }
            return path
        }
    }
}

extension DBusConnection {

    /// Calls a method that may first ask the user for a password, which the
    /// desktop does in a dialog of its own. So it waits as long as someone
    /// takes to type one.
    @discardableResult
    func callAsking(
        destination: DBusBusName,
        path: DBusObjectPath,
        interface: DBusInterface,
        method: String,
        arguments: [DBusMessageArgument] = []
    ) async throws -> [DBusMessageArgument] {
        let message = DBusMessage(
            type: .methodCall,
            flags: .allowInteractiveAuthorization,
            path: path,
            interface: interface,
            member: DBusMember(rawValue: method)!,
            destination: destination,
            arguments: arguments
        )
        do {
            return try await send(message, timeout: .seconds(300)).arguments
        } catch {
            throw SystemChangeFailure(error)
        }
    }
}

#endif
