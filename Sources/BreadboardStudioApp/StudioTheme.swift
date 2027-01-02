import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine
import UniformTypeIdentifiers

extension UTType {
    /// Custom file type for Breadboard Studio circuit documents (.breadboard JSON).
    public static let breadboard = UTType(exportedAs: "com.breadboardstudio.document", conformingTo: .json)
}

private func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a)
}

extension NSColor {
    /// Secondary and tertiary text. The system's own fade too far to read on the floating glass.
    static let studioSecondary = NSColor(name: nil) { $0.isDarkAqua ? NSColor(white: 1, alpha: 0.68) : NSColor(white: 0, alpha: 0.62) }
    static let studioTertiary = NSColor(name: nil) { $0.isDarkAqua ? NSColor(white: 1, alpha: 0.54) : NSColor(white: 0, alpha: 0.52) }
}

extension NSAppearance {
    var isDarkAqua: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

/// Shared layout, spacing, typography, and stroke tokens for consistent, balanced proportions across all views.
enum StudioMetrics {
    // Spacing scale
    nonisolated static let spaceXS: CGFloat = 4
    nonisolated static let spaceSM: CGFloat = 6
    nonisolated static let spaceMD: CGFloat = 8
    nonisolated static let spaceLG: CGFloat = 12
    nonisolated static let spaceXL: CGFloat = 16
    nonisolated static let spaceXXL: CGFloat = 20

    // Corner radii
    /// Every floating pane, sidebar included: concentric with the window's corners.
    nonisolated static let paneRadius: CGFloat = WindowCorners.radius - 6
    nonisolated static let panelRadius: CGFloat = 10
    nonisolated static let cardRadius: CGFloat = 8
    nonisolated static let controlRadius: CGFloat = 6

    // Standard heights & icon sizes
    nonisolated static let panelHeaderHeight: CGFloat = 44
    nonisolated static let paneHeaderHeight: CGFloat = 36
    nonisolated static let toolbarIconSize: CGFloat = 14
    nonisolated static let controlIconSize: CGFloat = 12
    nonisolated static let compactIconSize: CGFloat = 11
    nonisolated static let iconButtonWidth: CGFloat = 26
    nonisolated static let iconButtonHeight: CGFloat = 22

    // Standard insets
    nonisolated static let panelHorizontal: CGFloat = 12
    nonisolated static let panelVertical: CGFloat = 10
    nonisolated static let sectionInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
    nonisolated static let cardInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
    nonisolated static let sheetInsets = NSEdgeInsets(top: 18, left: 20, bottom: 16, right: 20)

    // Typography
    nonisolated static let panelTitleSize: CGFloat = 13
    nonisolated static let sectionHeaderSize: CGFloat = 10.5
    nonisolated static let bodySize: CGFloat = 12
    nonisolated static let compactBodySize: CGFloat = 11
    nonisolated static let captionSize: CGFloat = 10

    // Hairlines & subtle surfaces
    nonisolated static let hairlineWidth: CGFloat = 1
    @MainActor static var hairlineColor: NSColor { NSColor.separatorColor.withAlphaComponent(0.75) }
    @MainActor static var cardStrokeColor: NSColor { NSColor.separatorColor.withAlphaComponent(0.6) }
    @MainActor static var cardFillColor: NSColor { NSColor.labelColor.withAlphaComponent(0.04) }
}

@MainActor
enum StudioTheme {
    /// Xcode Blue, the app-wide accent.
    static var accent: NSColor { StudioSettings.shared.accentColor }

    /// Corner radii: panels and drawers, inner cards, controls.
    nonisolated static let panelRadius: CGFloat = StudioMetrics.panelRadius
    nonisolated static let cardRadius: CGFloat = StudioMetrics.cardRadius
    nonisolated static let controlRadius: CGFloat = StudioMetrics.controlRadius

    static let scopeBackground = rgb(0.03, 0.055, 0.095)
    static let scopeGridMinor = rgb(0.14, 0.25, 0.40, 0.45)
    static let scopeGridMajor = rgb(0.20, 0.36, 0.56, 0.68)
    static let lcdGreen = rgb(0.45, 0.98, 0.68)

    static func wireColor(_ color: WireColor) -> NSColor {
        let theme = CanvasTheme.current(
            for: NSApp.effectiveAppearance,
            override: StudioSettings.shared.canvasOverride,
            accentHex: StudioSettings.shared.accentHex
        )
        return NSColor(cgColor: theme.color(for: color)) ?? accent
    }

    static func channelColor(named name: String) -> NSColor {
        switch name.lowercased() {
        case "blue":   return rgb(0.18, 0.62, 1.0)
        case "green":  return rgb(0.22, 0.88, 0.44)
        case "yellow": return rgb(1.0, 0.84, 0.16)
        case "red":    return rgb(1.0, 0.34, 0.30)
        case "cyan":   return rgb(0.22, 0.88, 0.98)
        default:       return accent
        }
    }

    static func categoryTint(_ category: ComponentCategory) -> NSColor {
        switch category {
        case .breadboards:    return rgb(0.68, 0.56, 0.38)
        case .power:          return rgb(0.92, 0.28, 0.24)
        case .passives:       return rgb(0.88, 0.52, 0.14)
        case .diodesLEDs:     return rgb(0.95, 0.68, 0.10)
        case .switches:       return accent
        case .semiconductors: return rgb(0.56, 0.34, 0.90)
        case .boards:         return rgb(0.14, 0.62, 0.34)
        case .outputs:        return rgb(0.08, 0.68, 0.82)
        case .customICs:      return rgb(0.32, 0.42, 0.96)
        }
    }

    static func tint(for descriptor: ComponentDescriptor) -> NSColor {
        if descriptor.typeID.hasPrefix("led_") {
            return ledColor(named: descriptor.typeID.replacingOccurrences(of: "led_", with: ""))
        }
        return categoryTint(descriptor.category)
    }

    /// The SF Symbol name for a part, or a `custom:` name for the bundled SF Builder symbols.
    static func symbolName(for kind: SymbolKind) -> String {
        switch kind {
        case .resistor, .potentiometer: return custom("resistor")
        case .capacitorElectrolytic, .capacitorCeramic: return custom("capacitor")
        case .diode, .zenerDiode:    return custom("diode")
        case .npnTransistor, .pnpTransistor, .nMosfet, .pMosfet: return custom("transistor")
        case .inductor:              return custom("inductor")
        case .ground:                return custom("ground")
        case .timer555, .ic74HC00, .ic74HC04, .ic74HC08, .ic74HC32, .ic74HC86, .ic74HC02,
             .ic74HC74, .ic74HC595, .ic74HC161, .ic74HC138, .cd4511, .l293d, .pc817, .customIC:
            return custom("dip_ic")
        case .voltageSource:         return "bolt.fill"
        case .battery9V:             return "battery.100percent.bolt"
        case .batteryPackAA:         return "bolt.batteryblock.fill"
        case .coinCell:              return "circle.circle.fill"
        case .usbPower:              return "cable.connector"
        case .functionGenerator:     return "waveform.path.ecg"
        case .fuse:                  return "flame.fill"
        case .led:                   return "lightbulb.led.fill"
        case .rgbLed:                return "sparkle"
        case .sevenSegment:          return "8.square.fill"
        case .switchSPST:            return "switch.2"
        case .pushbutton:            return "button.programmable"
        case .switchSPDT:            return "arrow.triangle.branch"
        case .dipSwitch4:            return "slider.vertical.3"
        case .opAmp:                 return "triangle.fill"
        case .raspberryPiHeader:     return "memorychip.fill"
        case .raspberryPiPico:       return "memorychip"
        case .buzzer:                return "speaker.wave.2.fill"
        case .dcMotor:               return "fan.fill"
        case .voltmeter:             return "gauge.with.dots.needle.67percent"
        case .ammeter:               return "gauge.with.dots.needle.33percent"
        case .oscilloscopeProbe:     return "waveform.path"
        case .arduinoUno:            return "memorychip.fill"
        case .esp32DevKit:           return "wifi"
        case .photoresistor:         return "sun.max.fill"
        case .thermistor:            return "thermometer.medium"
        case .relaySPDT:             return "arrow.left.arrow.right"
        case .servoMotor:            return "gearshape.fill"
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
        case .levelShifter:         return "arrow.up.arrow.down.square"
        case .crystal:              return "metronome"
        case .lcd1602:              return "textformat"
        case .logicProbe:           return "waveform.path"
        case .clockGenerator:       return "clock.fill"
        case .cd4017:               return "cpu"
        case .ic74HC14:             return "cpu"
        case .lm358:                return "cpu"
        case .lm339:                return "cpu"
        case .lm386:                return "speaker.wave.2.fill"
        case .bridgeRectifier:      return "diamond"
        case .transformer:          return "bolt.horizontal.fill"
        case .solidStateRelay:      return "switch.2"
        case .quadSevenSegment:     return "textformat.123"
        case .electretMicrophone:   return "mic.fill"
        case .lm317:                return "bolt.square.fill"
        case .schottkyDiode:        return custom("diode")
        case .tl431:                return "bolt.badge.checkmark"
        case .acs712:               return "bolt.horizontal.circle.fill"
        case .ic74HC4051, .ic74HC165, .eeprom24LC256: return custom("dip_ic")
        case .irLED:                return "lightbulb.led.fill"
        case .irPhotodiode:         return "sensor.fill"
        case .ds3231:               return "clock.fill"
        }
    }

    static let breadboardSymbol = custom("breadboard")
    static let multimeterSymbol = custom("multimeter")
    static let oscilloscopeSymbol = custom("oscilloscope")

    static func categorySymbol(_ category: ComponentCategory) -> String {
        switch category {
        case .breadboards: return breadboardSymbol
        case .customICs:   return custom("dip_ic")
        default:           return category.systemImage
        }
    }

    private static let customPrefix = SFGiantIconBridge.customPrefix
    private static func custom(_ name: String) -> String { customPrefix + name }

    /// A bundled SF Builder symbol as a square template image.
    static func customSymbol(_ name: String, pointSize: CGFloat = 15) -> NSImage? {
        SFGiantIconBridge.customSymbol(name, pointSize: pointSize)
    }

    static func ledColor(named name: String) -> NSColor {
        switch name.lowercased() {
        case "red":    return rgb(1.0, 0.24, 0.22)
        case "green":  return rgb(0.20, 0.86, 0.36)
        case "blue":   return rgb(0.14, 0.56, 1.0)
        case "yellow": return rgb(1.0, 0.84, 0.16)
        case "white":  return rgb(0.94, 0.96, 1.0)
        default:       return accent
        }
    }

    static func diagnosticColor(_ severity: DiagnosticSeverity) -> NSColor {
        switch severity {
        case .info:    return accent
        case .warning: return rgb(0.98, 0.62, 0.08)
        case .error:   return rgb(0.98, 0.26, 0.24)
        }
    }

    static func diagnosticSymbol(_ severity: DiagnosticSeverity) -> String {
        switch severity {
        case .info:    return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error:   return "xmark.octagon.fill"
        }
    }

    // MARK: - Factories

    static func symbol(
        _ name: String,
        size: CGFloat = 12,
        weight: NSFont.Weight = .medium,
        renderingMode: SFGiantRenderingMode = .monochrome,
        description: String? = nil
    ) -> NSImage {
        SFGiantIconBridge.image(
            named: name,
            pointSize: size,
            weight: weight,
            renderingMode: renderingMode,
            description: description
        )
    }

    /// A round, non-template color chip for menus and toolbar items.
    static func swatch(_ color: WireColor, diameter: CGFloat = 12) -> NSImage {
        let fill = wireColor(color)
        let image = NSImage(size: NSSize(width: diameter, height: diameter), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
            fill.setFill()
            circle.fill()
            NSColor.separatorColor.setStroke()
            circle.stroke()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = color.rawValue
        return image
    }

    /// A floating surface wrapping `content`: Liquid Glass on macOS 26 and later,
    /// an ultra-thin material before that.
    static func glass(_ content: NSView, radius: CGFloat = StudioMetrics.paneRadius, interactive: Bool = true) -> any GlassSurface {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = radius
            glass.style = .regular
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = interactive
            }
            glass.contentView = content
            return glass
        }
        let surface = MaterialSurfaceView(radius: radius)
        surface.contentView = content
        return surface
    }
}

/// What the studio needs from a floating surface, whichever material draws it.
@MainActor
protocol GlassSurface: NSView {
    var contentView: NSView? { get set }
    var cornerRadius: CGFloat { get set }
}

@available(macOS 26.0, *)
extension NSGlassEffectView: GlassSurface {}

/// The pre-Liquid Glass surface: ultra-thin material, rounded, with a hairline edge.
final class MaterialSurfaceView: NSVisualEffectView, GlassSurface {
    var cornerRadius: CGFloat {
        didSet { applyCornerRadius() }
    }

    var contentView: NSView? {
        didSet {
            guard contentView !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let contentView { UI.pin(contentView, to: self) }
        }
    }

    init(radius: CGFloat) {
        cornerRadius = radius
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        applyCornerRadius()
        applyBorderColor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBorderColor()
    }

    private func applyBorderColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    private func applyCornerRadius() {
        layer?.cornerRadius = cornerRadius
        // The material effect is not reliably clipped by the layer's corners, so it needs a mask too.
        let radius = cornerRadius
        let side = radius * 2 + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        maskImage = mask
    }
}
