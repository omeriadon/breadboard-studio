import Foundation

/// Schematic arrangements of chips and boards: supplies and inputs down the left, outputs down
/// the right, instead of the order the legs have on the package. Only the schematic view uses them.
public enum SchematicSymbols {
    static let prefix = "schematic:"

    public static func baseTypeID(_ typeID: String) -> String {
        typeID.hasPrefix(prefix) ? String(typeID.dropFirst(prefix.count)) : typeID
    }

    /// The ID the schematic draws `descriptor` under: rearranged if it is a chip that gains from it.
    public static func typeID(for descriptor: ComponentDescriptor) -> String {
        rearranges(descriptor) ? prefix + descriptor.typeID : descriptor.typeID
    }

    private static func rearranges(_ descriptor: ComponentDescriptor) -> Bool {
        guard descriptor.artwork == nil, descriptor.pins.count >= 6 else { return false }
        // A board's header pins sit inside its outline, where no wire could reach them.
        if descriptor.category == .boards { return true }
        return descriptor.category == .semiconductors
            && descriptor.pins.contains { $0.role == .input } && descriptor.pins.contains { $0.role == .output }
    }

    static func descriptor(_ base: ComponentDescriptor) -> ComponentDescriptor {
        let isBoard = base.category == .boards
        let top = base.pins.filter { $0.role == .powerPositive }
        let bottom = base.pins.filter { $0.role == .ground }
        let middle = isBoard ? [] : base.pins.filter { ![.powerPositive, .ground, .output].contains($0.role) }
        // Outputs read in order of their names: Q0, Q1, Q2.
        let outputs = base.pins.filter { isBoard ? ![.powerPositive, .ground].contains($0.role) : $0.role == .output }
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        // A wide set of outputs is spread out, so what hangs on each one lines up with it.
        let spacing = isBoard ? 1 : outputs.count >= 4 ? 3 : 2

        let width = isBoard ? 7 : 6
        var pins: [PinDefinition] = []
        var row = 1
        func addLeft(_ group: [PinDefinition]) {
            guard !group.isEmpty else { return }
            if row > 1 { row += 1 }
            for var pin in group {
                pin.offset = GridPoint(x: 0, y: row)
                pins.append(pin)
                row += 1
            }
        }
        addLeft(top)
        addLeft(middle)
        addLeft(bottom)
        var height = row
        for (index, var pin) in outputs.enumerated() {
            pin.offset = GridPoint(x: width, y: 1 + index * spacing)
            pins.append(pin)
            height = max(height, pin.offset.y + 1)
        }

        var result = base
        result.typeID = prefix + base.typeID
        result.bodySize = GridSize(width: width, height: height)
        result.pins = pins
        // Boards share the plain two-column drawing.
        if isBoard { result.symbolKind = .raspberryPiPico }
        return result
    }
}
