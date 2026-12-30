import Foundation

extension PropertyValue {
    public var json: JSONValue {
        switch self {
        case .double(let value): return .number(value)
        case .int(let value): return .int(value)
        case .bool(let value): return .bool(value)
        case .string(let value): return .string(value)
        }
    }
}

extension ComponentCatalog {
    /// The `list_catalog` answer: parts matching `query` and `category`, with their pins and properties.
    public func listing(query: String? = nil, category: String? = nil) -> JSONValue {
        var found = search(query ?? "")
        if let category, !category.isEmpty {
            found = found.filter { $0.category.rawValue.localizedCaseInsensitiveContains(category) }
        }
        return [
            "count": .int(found.count),
            "categories": .array(ComponentCategory.allCases.map { .string($0.rawValue) }),
            "components": .array(found.map(Self.describe))
        ]
    }

    private static func describe(_ part: ComponentDescriptor) -> JSONValue {
        [
            "typeID": .string(part.typeID),
            "displayName": .string(part.displayName),
            "category": .string(part.category.rawValue),
            "summary": .string(part.summary),
            "bodySize": ["width": .int(part.bodySize.width), "height": .int(part.bodySize.height)],
            "pins": .array(part.pins.map { pin in
                ["id": .string(pin.id), "label": .string(pin.label), "role": .string(pin.role.rawValue),
                 "offset": ["x": .int(pin.offset.x), "y": .int(pin.offset.y)]]
            }),
            "properties": .array(part.properties.map { property in
                var entry: [String: JSONValue] = [
                    "key": .string(property.key),
                    "label": .string(property.label),
                    "default": property.defaultValue.json
                ]
                switch property.control {
                case .numeric(let min, let max, _, let unit), .slider(let min, let max, let unit):
                    entry["min"] = .number(min)
                    entry["max"] = .number(max)
                    entry["unit"] = .string(unit)
                case .picker(let options):
                    entry["options"] = .array(options.map { .string($0) })
                case .toggle, .text, .code:
                    break
                }
                return .object(entry)
            })
        ]
    }
}
