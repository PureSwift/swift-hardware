public struct ServiceQuery: Sendable, Hashable {
    public var className: String?
    public var name: String?
    public var bsdName: String?
    public var properties: [String: PropertyValue]

    public init(
        className: String? = nil,
        name: String? = nil,
        bsdName: String? = nil,
        properties: [String: PropertyValue] = [:]
    ) {
        self.className = className
        self.name = name
        self.bsdName = bsdName
        self.properties = properties
    }

    public static func matching(
        className: String,
        properties: [String: PropertyValue] = [:]
    ) -> ServiceQuery {
        ServiceQuery(className: className, properties: properties)
    }

    public static func matching(
        name: String,
        properties: [String: PropertyValue] = [:]
    ) -> ServiceQuery {
        ServiceQuery(name: name, properties: properties)
    }

    public static func matching(bsdName: String) -> ServiceQuery {
        ServiceQuery(bsdName: bsdName)
    }
}
