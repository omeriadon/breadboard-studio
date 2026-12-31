import Foundation

public extension ComponentDescriptor {
    /// The setting that identifies a part at a glance, such as "4.7 kΩ". Empty if none does.
    func valueText(for component: ComponentInstance) -> String {
        func value(_ key: String) -> PropertyValue? {
            component.properties[key] ?? properties.first { $0.key == key }?.defaultValue
        }
        func format(_ key: String, _ unit: String) -> String {
            value(key)?.doubleValue.map { EngineeringFormatter.format($0, unit: unit) } ?? ""
        }

        switch simulationModelID {
        case "resistor", "potentiometer", "buzzer", "dc_motor", "speaker": return format("resistance", "Ω")
        case "capacitor": return format("capacitance", "F")
        case "inductor": return format("inductance", "H")
        case "voltage_source": return format("voltage", "V")
        case "zener_diode": return format("zenerVoltage", "V")
        case "fuse": return format("maxCurrent", "A")
        case "thermistor": return format("nominalResistance", "Ω")
        case "lipo_pack": return value("cells")?.stringValue ?? ""
        case "led", "led_bar_graph": return value("color")?.stringValue ?? ""
        default: return ""
        }
    }
}
