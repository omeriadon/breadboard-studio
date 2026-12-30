import Foundation

/// Building blocks that imported SPICE netlists need and that are not parts you can place.
///
/// They resolve like catalog parts when simulating but stay out of the component library.
public enum SPICEPrimitives {
    public static let nodeTypeID = "spice_node"
    public static let controlledTypeID = "spice_controlled"
    public static let behavioralTypeID = "spice_behavioral"
    public static let sourceTypeID = "spice_source"

    /// How many node voltages one behavioral source can read.
    public static let maximumControls = 16

    public static func descriptor(for typeID: String) -> ComponentDescriptor? {
        descriptors[typeID]
    }

    private static let descriptors: [String: ComponentDescriptor] = {
        func text(_ key: String, _ value: String) -> PropertySpec {
            PropertySpec(key: key, label: key, defaultValue: .string(value), control: .text)
        }
        func number(_ key: String) -> PropertySpec {
            PropertySpec(key: key, label: key, defaultValue: .double(0), control: .numeric(min: -1e12, max: 1e12, step: 1, unit: ""))
        }
        func part(_ typeID: String, _ name: String, _ pinIDs: [String], _ properties: [PropertySpec]) -> ComponentDescriptor {
            let half = (pinIDs.count + 1) / 2
            let pins = pinIDs.enumerated().map { index, id in
                let offset = index < half ? GridPoint(x: 0, y: index) : GridPoint(x: 4, y: index - half)
                return PinDefinition(id: id, label: id, offset: offset)
            }
            return ComponentDescriptor(
                typeID: typeID,
                displayName: name,
                shortPrefix: "X",
                category: .customICs,
                summary: "Part of an imported SPICE model.",
                bodySize: GridSize(width: 4, height: half + 1),
                pins: pins,
                properties: properties,
                symbolKind: .customIC,
                simulationModelID: typeID
            )
        }
        let controls = (1...maximumControls).map { "c\($0)" }
        let all = [
            part(nodeTypeID, "SPICE Node", ["n"], []),
            part(controlledTypeID, "SPICE Controlled Source", ["p", "n", "cp", "cn"], [text("mode", "voltage"), number("gain"), number("offset")]),
            part(behavioralTypeID, "SPICE Behavioral Source", ["p", "n"] + controls, [text("mode", "voltage"), text("expression", "0")]),
            part(sourceTypeID, "SPICE Source", ["pos", "neg"], [text("mode", "voltage"), text("waveform", "dc"), text("values", "0")])
        ]
        return Dictionary(uniqueKeysWithValues: all.map { ($0.typeID, $0) })
    }()
}
