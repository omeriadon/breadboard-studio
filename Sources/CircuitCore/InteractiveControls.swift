import Foundation

extension ComponentInstance {
    /// The property a click or tap on this part changes, and its new value.
    /// `pinID` picks the DIP rocker or board pin. `nil` when the part has nothing to toggle.
    public func interactiveToggle(
        pinID: String?,
        descriptor: ComponentDescriptor?
    ) -> (key: String, value: PropertyValue)? {
        func flip(_ key: String, _ fallback: Bool) -> (key: String, value: PropertyValue) {
            (key, .bool(!boolProperty(key, default: fallback)))
        }
        switch typeID {
        case "switch_spst": return flip("closed", true)
        case "pushbutton": return flip("closed", false)
        case "sensor_pir": return flip("motionDetected", false)
        case "sensor_hall": return flip("magnetPresent", false)
        case "joystick_2axis": return flip("pressed", false)
        case "rotary_encoder": return ("position", .int(intProperty("position", default: 0) + 1))
        case "switch_spdt":
            return ("position", .string(stringProperty("position", default: "A") == "A" ? "B" : "A"))
        case "dip_switch_4":
            let key = pinID.flatMap { ["sw1", "sw2", "sw3", "sw4"].contains($0) ? $0 : nil } ?? "sw1"
            return flip(key, key == "sw1")
        case "fuse": return ("blown", .bool(false))
        case "raspberry_pi_4", "raspberry_pi_pico", "arduino_uno_r3", "esp32_devkit":
            guard let pinID else { return nil }
            let key = pinID.hasPrefix("mode_") ? pinID : "mode_\(pinID)"
            let current = stringProperty(key, default: descriptor?.defaultPropertyMap[key]?.stringValue ?? "LOW")
            let order = ["LOW", "HIGH", "BLINK", "INPUT"]
            return (key, .string(order[((order.firstIndex(of: current) ?? 0) + 1) % order.count]))
        default:
            return nil
        }
    }
}
