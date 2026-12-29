import CircuitCore
import CircuitEngine
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// Custom file type for Breadboard Studio circuit documents (.breadboard JSON).
    public static let breadboard = UTType(exportedAs: "com.breadboardstudio.document", conformingTo: .json)
}

public enum StudioTheme {
    /// The accent chosen in Settings (Xcode Blue by default).
    public static var xcodeBlue: Color {
        UserDefaults.standard.string(forKey: "studio.accent")
            .flatMap(AccentChoice.init(rawValue:))?.color ?? Color(red: 0.0, green: 0.478, blue: 1.0)
    }

    /// Corner radii: panels and drawers, inner cards and toolbar groups, controls.
    public static let panelRadius: CGFloat = 10
    public static let cardRadius: CGFloat = 8
    public static let controlRadius: CGFloat = 6
    public static let electricCyan = Color(red: 0.10, green: 0.72, blue: 1.0)
    public static let scopeBackground = Color(red: 0.03, green: 0.055, blue: 0.095)
    public static let scopeGridMinor = Color(red: 0.14, green: 0.25, blue: 0.40).opacity(0.45)
    public static let scopeGridMajor = Color(red: 0.20, green: 0.36, blue: 0.56).opacity(0.68)

    public static func wireColor(_ wireColor: WireColor) -> Color {
        switch wireColor {
        case .red:    return Color(red: 0.92, green: 0.22, blue: 0.20)
        case .black:  return Color(red: 0.18, green: 0.20, blue: 0.24)
        case .blue:   return xcodeBlue
        case .green:  return Color(red: 0.16, green: 0.72, blue: 0.34)
        case .yellow: return Color(red: 0.96, green: 0.76, blue: 0.08)
        case .orange: return Color(red: 0.98, green: 0.50, blue: 0.10)
        case .purple: return Color(red: 0.65, green: 0.34, blue: 0.92)
        case .cyan:   return electricCyan
        case .white:  return Color(red: 0.86, green: 0.89, blue: 0.93)
        }
    }

    public static func channelColor(named name: String) -> Color {
        switch name.lowercased() {
        case "blue":   return Color(red: 0.18, green: 0.62, blue: 1.0)
        case "green":  return Color(red: 0.22, green: 0.88, blue: 0.44)
        case "yellow": return Color(red: 1.0, green: 0.84, blue: 0.16)
        case "red":    return Color(red: 1.0, green: 0.34, blue: 0.30)
        case "cyan":   return Color(red: 0.22, green: 0.88, blue: 0.98)
        default:       return xcodeBlue
        }
    }

    public static func categoryTint(_ category: ComponentCategory) -> Color {
        switch category {
        case .breadboards:    return Color(red: 0.68, green: 0.56, blue: 0.38)
        case .power:          return Color(red: 0.92, green: 0.28, blue: 0.24)
        case .passives:       return Color(red: 0.88, green: 0.52, blue: 0.14)
        case .diodesLEDs:     return Color(red: 0.95, green: 0.68, blue: 0.10)
        case .switches:       return xcodeBlue
        case .semiconductors: return Color(red: 0.56, green: 0.34, blue: 0.90)
        case .boards:         return Color(red: 0.14, green: 0.62, blue: 0.34)
        case .outputs:        return Color(red: 0.08, green: 0.68, blue: 0.82)
        case .customICs:      return Color(red: 0.32, green: 0.42, blue: 0.96)
        }
    }

    public static func symbolName(for kind: SymbolKind) -> String {
        switch kind {
        case .voltageSource:         return "bolt.fill"
        case .battery9V:             return "battery.100percent.bolt"
        case .batteryPackAA:         return "bolt.batteryblock.fill"
        case .coinCell:              return "circle.circle.fill"
        case .usbPower:              return "cable.connector"
        case .ground:                return "arrow.down.to.line.compact"
        case .functionGenerator:     return "waveform.path.ecg"
        case .resistor:              return "line.horizontal.3.decrease"
        case .potentiometer:         return "dial.medium.fill"
        case .capacitorElectrolytic: return "pause.rectangle.fill"
        case .capacitorCeramic:      return "pause"
        case .inductor:              return "waveform"
        case .fuse:                  return "flame.fill"
        case .diode:                 return "arrowtriangle.right.fill"
        case .zenerDiode:            return "arrowtriangle.right.square.fill"
        case .led:                   return "lightbulb.led.fill"
        case .rgbLed:                return "sparkle"
        case .sevenSegment:          return "8.square.fill"
        case .switchSPST:            return "switch.2"
        case .pushbutton:            return "button.programmable"
        case .switchSPDT:            return "arrow.triangle.branch"
        case .dipSwitch4:            return "slider.vertical.3"
        case .npnTransistor:         return "cpu"
        case .pnpTransistor:         return "cpu.fill"
        case .nMosfet:               return "square.stack.3d.up.fill"
        case .opAmp:                 return "triangle.fill"
        case .timer555:              return "timer"
        case .raspberryPiHeader:     return "memorychip.fill"
        case .raspberryPiPico:       return "memorychip"
        case .buzzer:                return "speaker.wave.2.fill"
        case .dcMotor:               return "fan.fill"
        case .voltmeter:             return "gauge.with.dots.needle.67percent"
        case .ammeter:               return "gauge.with.dots.needle.33percent"
        case .oscilloscopeProbe:     return "waveform.path"
        case .customIC:              return "shippingbox.fill"
        case .arduinoUno:            return "memorychip.fill"
        case .esp32DevKit:           return "wifi"
        case .photoresistor:         return "sun.max.fill"
        case .thermistor:            return "thermometer.medium"
        case .relaySPDT:             return "arrow.left.arrow.right"
        case .servoMotor:            return "gearshape.fill"
        case .ic74HC00:              return "cpu"
        case .ic74HC04:              return "cpu"
        case .lm7805:               return "bolt.square.fill"
        case .ams1117:              return "bolt.square"
        case .lipoPack:             return "battery.100percent"
        case .solarCell:            return "sun.max.fill"
        case .barrelJack:           return "powerplug.fill"
        case .slidePotentiometer:   return "slider.horizontal.3"
        case .rotaryEncoder:        return "dial.low.fill"
        case .joystick:             return "gamecontroller.fill"
        case .pirSensor:            return "figure.walk.motion"
        case .ultrasonicSensor:     return "wave.3.right"
        case .tmp36:                return "thermometer.medium"
        case .hallSensor:           return "dot.scope"
        case .ledBarGraph:          return "chart.bar.fill"
        case .neoPixelStrip:        return "lightspectrum.horizontal"
        case .oledDisplay:          return "display"
        case .stepperMotor:         return "gearshape.2.fill"
        case .speaker:              return "speaker.wave.3.fill"
        case .l293d:                return "arrow.left.arrow.right.square"
        case .pc817:                return "light.beacon.max"
        case .levelShifter:         return "arrow.up.arrow.down.square"
        case .crystal:              return "metronome"
        }
    }

    public static func ledDisplayColor(for name: String) -> Color {
        switch name.lowercased() {
        case "red":    return Color(red: 1.0, green: 0.24, blue: 0.22)
        case "green":  return Color(red: 0.20, green: 0.86, blue: 0.36)
        case "blue":   return Color(red: 0.14, green: 0.56, blue: 1.0)
        case "yellow": return Color(red: 1.0, green: 0.84, blue: 0.16)
        case "white":  return Color(red: 0.94, green: 0.96, blue: 1.0)
        default:       return xcodeBlue
        }
    }

    public static func diagnosticColor(_ severity: DiagnosticSeverity) -> Color {
        switch severity {
        case .info:    return xcodeBlue
        case .warning: return Color(red: 0.98, green: 0.62, blue: 0.08)
        case .error:   return Color(red: 0.98, green: 0.26, blue: 0.24)
        }
    }

    public static func diagnosticSymbol(_ severity: DiagnosticSeverity) -> String {
        switch severity {
        case .info:    return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error:   return "xmark.octagon.fill"
        }
    }
}

extension View {
    /// Floating Liquid Glass panel that also keeps clicks from falling through to the canvas.
    func glassPanel() -> some View {
        let shape = RoundedRectangle(cornerRadius: StudioTheme.panelRadius, style: .continuous)
        return clipShape(shape)
            .contentShape(shape)
            .onTapGesture {}
            .glassEffect(.regular, in: shape)
    }
}
