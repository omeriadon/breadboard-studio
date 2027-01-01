import Foundation

/// Which grid lines the moving parts share with parts that are standing still.
public enum PartAlignment {
    public struct Line: Hashable, Sendable {
        public let isVertical: Bool
        public let coordinate: Int

        public init(isVertical: Bool, coordinate: Int) {
            self.isVertical = isVertical
            self.coordinate = coordinate
        }
    }

    /// Lines on which a pin of a moving part sits level with a pin of another part.
    public static func lines(
        moving: Set<UUID>,
        in document: CircuitDocument,
        catalog: ComponentCatalog = .shared
    ) -> Set<Line> {
        var movingPins: [GridPoint] = []
        var stillPins: [GridPoint] = []
        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID, catalog: catalog) else { continue }
            let pins = descriptor.pins.map { component.worldPosition(for: $0) }
            if moving.contains(component.id) {
                movingPins += pins
            } else {
                stillPins += pins
            }
        }
        let stillColumns = Set(stillPins.map(\.x))
        let stillRows = Set(stillPins.map(\.y))
        var lines: Set<Line> = []
        for pin in movingPins {
            if stillColumns.contains(pin.x) { lines.insert(Line(isVertical: true, coordinate: pin.x)) }
            if stillRows.contains(pin.y) { lines.insert(Line(isVertical: false, coordinate: pin.y)) }
        }
        return lines
    }
}
