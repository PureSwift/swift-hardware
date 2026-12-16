#if canImport(DBus)
import DBus
#endif

/// Why the system didn't change something everyone who uses the computer
/// shares, such as its time.
public enum SystemChangeFailure: Error, Hashable, Sendable, CustomStringConvertible {

    /// There's no system bus, or not the service on it.
    case unavailable

    /// The user was asked for a password, and didn't give it. There's
    /// nothing to tell them.
    case cancelled

    /// The user may not change it.
    case notAllowed

    /// The service's own reason.
    case refused(String)

    public var description: String {
        switch self {
        case .unavailable: "This system has no service for it."
        case .cancelled: "It was cancelled."
        case .notAllowed: "You aren't allowed to change it."
        case let .refused(reason): reason
        }
    }
}

#if canImport(DBus)

public extension SystemChangeFailure {

    init(_ error: any Error) {
        guard let error = error as? DBusError else {
            self = (error as? SystemChangeFailure) ?? .refused("\(error)")
            return
        }
        switch error.name.rawValue {
        case "org.freedesktop.DBus.Error.ServiceUnknown", "org.freedesktop.DBus.Error.NameHasNoOwner":
            self = .unavailable
        case "org.freedesktop.PolicyKit1.Error.Cancelled":
            self = .cancelled
        case "org.freedesktop.DBus.Error.AccessDenied", "org.freedesktop.DBus.Error.AuthFailed",
             "org.freedesktop.DBus.Error.InteractiveAuthorizationRequired",
             "org.freedesktop.PolicyKit1.Error.NotAuthorized", "org.freedesktop.Accounts.Error.PermissionDenied":
            self = .notAllowed
        default:
            self = .refused(error.message.isEmpty ? error.name.rawValue : error.message)
        }
    }
}

#endif
