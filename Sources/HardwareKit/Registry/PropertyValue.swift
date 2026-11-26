public enum PropertyValue: Sendable, Hashable {
    case string(String)
    case int(Int64)
    case uint(UInt64)
    case bool(Bool)
    case data([UInt8])
    case array([PropertyValue])
    case dictionary([String: PropertyValue])

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var intValue: Int64? {
        switch self {
        case .int(let v): return v
        case .uint(let v): return Int64(exactly: v)
        default: return nil
        }
    }

    public var uintValue: UInt64? {
        switch self {
        case .uint(let v): return v
        case .int(let v): return UInt64(exactly: v)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var dataValue: [UInt8]? {
        if case .data(let value) = self { return value }
        return nil
    }
}
