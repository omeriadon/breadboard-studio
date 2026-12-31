import Foundation

/// The drawing of a designed part, in grid units measured from the top left of its body.
public struct PartArtwork: Codable, Equatable, Hashable, Sendable {
    public var shapes: [SymbolShape]
    public var pins: [SymbolPin]
    /// Property values as shown when a placed part has not overridden them, by property key.
    public var texts: [String: String]
    public var units: [String: PartUnitKind]
    public var footprintID: String

    public init(shapes: [SymbolShape], pins: [SymbolPin], texts: [String: String], units: [String: PartUnitKind], footprintID: String) {
        self.shapes = shapes
        self.pins = pins
        self.texts = texts
        self.units = units
        self.footprintID = footprintID
    }
}

extension SymbolPoint {
    func offset(dx: Double, dy: Double) -> SymbolPoint {
        SymbolPoint(x: x + dx, y: y + dy)
    }
}

extension SymbolShape {
    /// The corners of the area the shape covers.
    public var extent: [SymbolPoint] {
        switch self {
        case let .line(from, to):
            return [from, to]
        case let .rect(origin, width, height):
            return [origin, origin.offset(dx: width, dy: height)]
        case let .circle(center, radius), let .arc(center, radius, _, _):
            return [center.offset(dx: -radius, dy: -radius), center.offset(dx: radius, dy: radius)]
        case let .polyline(points):
            return points
        case let .dynamicText(position, _):
            return [position]
        }
    }

    public func translated(dx: Double, dy: Double) -> SymbolShape {
        switch self {
        case let .line(from, to):
            return .line(from: from.offset(dx: dx, dy: dy), to: to.offset(dx: dx, dy: dy))
        case let .rect(origin, width, height):
            return .rect(origin: origin.offset(dx: dx, dy: dy), width: width, height: height)
        case let .circle(center, radius):
            return .circle(center: center.offset(dx: dx, dy: dy), radius: radius)
        case let .arc(center, radius, start, end):
            return .arc(center: center.offset(dx: dx, dy: dy), radius: radius, startDegrees: start, endDegrees: end)
        case let .polyline(points):
            return .polyline(points: points.map { $0.offset(dx: dx, dy: dy) })
        case let .dynamicText(position, key):
            return .dynamicText(position: position.offset(dx: dx, dy: dy), boundKey: key)
        }
    }
}

extension CustomPartDefinition {
    /// The component type ID that placed copies of this part refer to.
    public var typeID: String {
        "custom_part_\(id.uuidString.lowercased())"
    }

    /// Turns the drawing into a component. Pin positions snap to the grid, where wires attach.
    /// The part has no simulation model: the simulator treats its pins as unconnected inside.
    public func makeDescriptor() -> ComponentDescriptor {
        let corners = shapes.flatMap(\.extent) + pins.map(\.position)
        let left = (corners.map(\.x).min() ?? 0).rounded(.down)
        let top = (corners.map(\.y).min() ?? 0).rounded(.down)
        let right = (corners.map(\.x).max() ?? 1).rounded(.up)
        let bottom = (corners.map(\.y).max() ?? 1).rounded(.up)

        let definitions = pins.map { pin in
            PinDefinition(
                id: pin.id,
                label: pin.name,
                offset: GridPoint(x: Int((pin.position.x - left).rounded()), y: Int((pin.position.y - top).rounded())),
                role: .passive
            )
        }

        let specs = properties.map { property -> PropertySpec in
            if property.unitKind == .text {
                return PropertySpec(key: property.key, label: property.label, defaultValue: .string(property.text), control: .text)
            }
            let step = property.value == 0 ? 1 : abs(property.value) / 10
            return PropertySpec(
                key: property.key,
                label: property.label,
                defaultValue: .double(property.value),
                control: .numeric(
                    min: property.minValue ?? -1e12,
                    max: property.maxValue ?? 1e12,
                    step: step,
                    unit: property.unitKind.symbol
                )
            )
        }

        var descriptor = ComponentDescriptor(
            typeID: typeID,
            displayName: name,
            shortPrefix: designatorPrefix,
            category: category,
            summary: description.isEmpty ? "Part drawn in the part designer. It does not simulate." : description,
            bodySize: GridSize(width: max(1, Int(right - left)), height: max(1, Int(bottom - top))),
            pins: definitions,
            properties: specs,
            symbolKind: .customIC,
            simulationModelID: "custom_part"
        )

        let shown = properties.filter { $0.showOnCanvas }.map(\.key)
        let bound = shapes.compactMap { shape -> String? in
            if case let .dynamicText(_, key) = shape { return key }
            return nil
        }
        // A property marked "show on canvas" with no text of its own is listed under the part.
        let listed = shown.filter { !bound.contains($0) }.enumerated().map { index, key in
            SymbolShape.dynamicText(position: SymbolPoint(x: (right - left) / 2, y: bottom - top + 0.6 + Double(index) * 0.6), boundKey: key)
        }

        descriptor.artwork = PartArtwork(
            shapes: shapes.map { $0.translated(dx: -left, dy: -top) } + listed,
            pins: pins.map { pin in
                var moved = pin
                moved.position = pin.position.offset(dx: -left, dy: -top)
                return moved
            },
            texts: Dictionary(properties.map { ($0.key, $0.formattedValue) }, uniquingKeysWith: { first, _ in first }),
            units: Dictionary(properties.map { ($0.key, $0.unitKind) }, uniquingKeysWith: { first, _ in first }),
            footprintID: defaultFootprintID
        )
        return descriptor
    }
}
