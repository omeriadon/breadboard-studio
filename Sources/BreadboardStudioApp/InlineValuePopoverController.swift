import AppKit
import CircuitCore

/// Parses engineering / SI-unit numeric strings into base-unit `Double` values.
///
/// Examples:
/// - `"4.7k"` / `"4.7 kΩ"` / `"4k7"` → `4700`
/// - `"2R2"` → `2.2`
/// - `"1,000"` / `"10,000 Ω"` → `1000` / `10000`
/// - `"100n"` / `"100nF"` → `1e-7`
/// - `"10u"` / `"10µF"` → `1e-5`
/// - `"2.2M"` / `"2.2 MΩ"` / `"1Meg"` → `2.2e6` / `1e6`
/// - `"3.3V"` / `"3.3v"` → `3.3`
/// - `"1kHz"` → `1000`
/// - `"50%"` → `0.5`
public enum SIValueParser: Sendable {
    private static let multipliers: [Character: Double] = [
        "p": 1e-12,
        "n": 1e-9,
        "u": 1e-6,
        "µ": 1e-6,
        "μ": 1e-6,
        "m": 1e-3,
        "k": 1e3,
        "K": 1e3,
        "M": 1e6,
        "G": 1e9,
    ]

    /// Base units that may trail a number or SI prefix (longest first for clean stripping).
    private static let unitSuffixes: [String] = [
        "ohms", "ohm", "cells", "cell", "degc", "°c", "℃",
        "hz", "cm", "Ω", "\u{2126}", "ω", "v", "a", "f", "h", "w", "s", "r", "c", "k",
    ]

    /// Parses an engineering string into a base-unit `Double`.
    /// - Parameters:
    ///   - input: User-typed text such as `"4.7k"`, `"4k7"`, `"2R2"`, `"1,000"`, `"100n"`, `"3.3V"`, `"1kHz"`, `"50%"`.
    ///   - expectedUnit: Optional property unit hint (e.g. `"cm"`, `"%"`, `"°C"`, `"Ω"`).
    public static func parse(_ input: String, expectedUnit: String? = nil) -> Double? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let normalized = stripGroupingCommas(trimmed)

        // Percentage: "50%" -> 0.5
        if normalized.hasSuffix("%") {
            let numberPart = normalized.dropLast().trimmingCharacters(in: .whitespaces)
            guard !numberPart.isEmpty,
                  numberPart.allSatisfy({ "0123456789.+-eE".contains($0) }),
                  let value = Double(numberPart), value.isFinite else { return nil }
            return value / 100.0
        }

        // Shorthand European/electronics notation: e.g. "4k7" -> 4700, "2M2" -> 2.2e6, "2R2" -> 2.2
        if let shorthand = parseShorthand(normalized, expectedUnit: expectedUnit) {
            return shorthand
        }

        // Split leading numeric token from trailing prefix + unit.
        // Allow optional sign, ASCII digits, decimal point, and scientific exponent (only if followed by digits).
        let chars = Array(normalized)
        var idx = 0
        if idx < chars.count, chars[idx] == "+" || chars[idx] == "-" {
            idx += 1
        }
        var hasDigits = false
        while idx < chars.count, chars[idx].isASCII, chars[idx].isNumber {
            hasDigits = true
            idx += 1
        }
        if idx < chars.count, chars[idx] == "." {
            idx += 1
            while idx < chars.count, chars[idx].isASCII, chars[idx].isNumber {
                hasDigits = true
                idx += 1
            }
        }
        // Optional scientific exponent: e.g. "1.5e-3V"
        if hasDigits, idx < chars.count, chars[idx] == "e" || chars[idx] == "E" {
            let saved = idx
            idx += 1
            if idx < chars.count, chars[idx] == "+" || chars[idx] == "-" {
                idx += 1
            }
            var expDigits = false
            while idx < chars.count, chars[idx].isASCII, chars[idx].isNumber {
                expDigits = true
                idx += 1
            }
            if !expDigits {
                idx = saved
            }
        }

        guard hasDigits, let base = Double(String(chars[..<idx])), base.isFinite else {
            return nil
        }

        let suffix = String(chars[idx...]).trimmingCharacters(in: .whitespaces)
        if suffix.isEmpty {
            return base
        }

        // If the suffix exactly matches the expected unit (e.g., "cm", "°C", "cells", "V"), scale is 1.
        if let expectedUnit, !expectedUnit.isEmpty,
           suffix.caseInsensitiveCompare(expectedUnit) == .orderedSame {
            return base
        }

        // Special-case "cm" so "50cm" doesn't get misread.
        if suffix.lowercased() == "cm" {
            return base
        }

        // Special-case temperature units like "°C", "C", "K" when expected unit is temperature.
        if let expectedUnit, (expectedUnit == "°C" || expectedUnit == "K"),
           ["°c", "℃", "c", "k"].contains(suffix.lowercased()) {
            return base
        }

        // "meg" in any case means mega (1e6), matched before single-letter "M"/"m".
        if suffix.lowercased().hasPrefix("meg") {
            let rest = String(suffix.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty || isRecognizedUnit(rest, expectedUnit: expectedUnit) {
                let result = scaled(base, by: 1e6)
                return result.isFinite ? result : nil
            }
        }

        // Check if the suffix starts with an SI prefix character.
        if let first = suffix.first, let multiplier = multipliers[first] {
            let rest = String(suffix.dropFirst()).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty || isRecognizedUnit(rest, expectedUnit: expectedUnit) {
                let result = scaled(base, by: multiplier)
                return result.isFinite ? result : nil
            }
        }

        // Otherwise, check if the entire suffix is a plain base unit (e.g. "V", "Hz", "Ω", "ohms", "F").
        if isRecognizedUnit(suffix, expectedUnit: expectedUnit) {
            return base
        }

        return nil
    }

    /// Removes thousands-grouping commas from a leading numeric token (e.g. `"1,000"`, `"10,000 Ω"`, `"-1,234.5 V"`).
    /// Leaves malformed comma placement (such as `"1,00"` or `"1,0000"`) untouched so parsing rejects it.
    private static func stripGroupingCommas(_ text: String) -> String {
        guard text.contains(","),
              let match = text.prefixMatch(of: /[+\-]?\d{1,3}(,\d{3})+(\.\d+)?/) else {
            return text
        }
        let nextIndex = match.range.upperBound
        if nextIndex < text.endIndex {
            let next = text[nextIndex]
            if next.isNumber || next == "," {
                return text
            }
        }
        let stripped = String(text[match.range]).filter { $0 != "," }
        return stripped + String(text[nextIndex...])
    }

    /// Dividing by a power of ten avoids binary rounding error when scaling by negative powers.
    private static func scaled(_ value: Double, by multiplier: Double) -> Double {
        multiplier < 1 ? value / (1.0 / multiplier).rounded() : value * multiplier
    }

    private static func isRecognizedUnit(_ text: String, expectedUnit: String?) -> Bool {
        let lower = text.lowercased()
        if let expectedUnit, !expectedUnit.isEmpty,
           text.caseInsensitiveCompare(expectedUnit) == .orderedSame {
            return true
        }
        return unitSuffixes.contains(lower) || unitSuffixes.contains(text)
    }

    /// Parses compact electronics notation such as `4k7` (4700), `2M2` (2.2e6), `2R2` (2.2), `1u5` (1.5e-6).
    private static func parseShorthand(_ input: String, expectedUnit: String?) -> Double? {
        let chars = Array(input)
        var sign = 1.0
        var start = 0
        if chars.first == "-" { sign = -1.0; start = 1 }
        else if chars.first == "+" { start = 1 }

        var intDigits = ""
        var i = start
        while i < chars.count, chars[i].isASCII, chars[i].isNumber {
            intDigits.append(chars[i])
            i += 1
        }
        guard !intDigits.isEmpty, i < chars.count else { return nil }

        let sep = chars[i]
        let multiplier: Double
        if sep == "R" || sep == "r" {
            multiplier = 1.0
        } else if let m = multipliers[sep] {
            multiplier = m
        } else {
            return nil
        }

        i += 1
        var fracDigits = ""
        while i < chars.count, chars[i].isASCII, chars[i].isNumber {
            fracDigits.append(chars[i])
            i += 1
        }
        guard !fracDigits.isEmpty else { return nil }
        if i < chars.count {
            let trailing = String(chars[i...]).trimmingCharacters(in: .whitespaces)
            guard trailing.isEmpty || isRecognizedUnit(trailing, expectedUnit: expectedUnit) else {
                return nil
            }
        }
        guard let numeric = Double("\(intDigits).\(fracDigits)"), numeric.isFinite else { return nil }
        let result = scaled(sign * numeric, by: multiplier)
        return result.isFinite ? result : nil
    }
}

/// Describes the single primary numeric property of a component for `E` quick-edit.
public struct PrimaryEditableProperty: Sendable {
    public let componentID: UUID
    public let componentLabel: String
    public let componentName: String
    public let spec: PropertySpec
    public let currentValue: Double
    public let range: ClosedRange<Double>
    public let unit: String
    public let isInt: Bool

    /// True for 0…1 normalized percentage sliders like potentiometer wiper or light level.
    public var isPercentageFraction: Bool {
        unit == "%" && range.upperBound <= 1.0
    }

    public func formattedValue(_ value: Double? = nil) -> String {
        let v = value ?? currentValue
        if isPercentageFraction {
            return "\(Int((v * 100).rounded()))%"
        }
        if isInt {
            let n = Int(v.rounded())
            return unit.isEmpty ? "\(n)" : "\(n) \(unit)"
        }
        if ["Ω", "F", "H", "Hz", "V", "A", "W", "s"].contains(unit) {
            return EngineeringFormatter.format(v, unit: unit)
        }
        let num = String(format: "%g", v)
        return unit.isEmpty ? num : "\(num) \(unit)"
    }

    public func clampedPropertyValue(from parsed: Double) -> PropertyValue {
        let clamped = min(max(parsed, range.lowerBound), range.upperBound)
        return isInt ? .int(Int(clamped.rounded())) : .double(clamped)
    }
}

extension StudioViewModel {
    private static let primaryPropertyPriority: [String] = [
        "resistance", "capacitance", "inductance",
        "voltage", "frequency", "amplitude",
        "wiper", "lightLevel", "temperatureC", "temperature", "distanceCm", "sunlight",
        "forwardVoltage", "beta", "position",
    ]

    /// The primary numeric/slider property for the single selected component, if any.
    public var primaryEditableProperty: PrimaryEditableProperty? {
        guard let component = singleSelectedComponent,
              let descriptor = document.descriptor(for: component.typeID) else {
            return nil
        }
        return Self.resolvePrimaryEditableProperty(component: component, descriptor: descriptor)
    }

    public static func resolvePrimaryEditableProperty(
        component: ComponentInstance,
        descriptor: ComponentDescriptor
    ) -> PrimaryEditableProperty? {
        func numericRangeAndUnit(_ spec: PropertySpec) -> (ClosedRange<Double>, String)? {
            switch spec.control {
            case .numeric(let low, let high, _, let unit):
                return (low...max(low, high), unit)
            case .slider(let low, let high, let unit):
                return (low...max(low, high), unit)
            case .toggle, .picker, .text, .code:
                return nil
            }
        }

        let numericSpecs = descriptor.properties.compactMap { spec -> (PropertySpec, ClosedRange<Double>, String)? in
            guard let (range, unit) = numericRangeAndUnit(spec) else { return nil }
            return (spec, range, unit)
        }
        guard !numericSpecs.isEmpty else { return nil }

        let chosen: (PropertySpec, ClosedRange<Double>, String)
        if let preferred = primaryPropertyPriority.lazy.compactMap({ key in
            numericSpecs.first(where: { $0.0.key == key })
        }).first {
            chosen = preferred
        } else {
            chosen = numericSpecs[0]
        }

        let (spec, range, unit) = chosen
        let current = component.properties[spec.key]?.doubleValue
            ?? spec.defaultValue.doubleValue
            ?? range.lowerBound
        let isInt: Bool
        if case .int = spec.defaultValue { isInt = true } else { isInt = false }

        return PrimaryEditableProperty(
            componentID: component.id,
            componentLabel: component.label,
            componentName: descriptor.displayName,
            spec: spec,
            currentValue: current,
            range: range,
            unit: unit,
            isInt: isInt
        )
    }
}

/// Compact floating popover triggered by `E` to edit the selected component's primary value
/// with SI-unit shorthand (e.g. `4.7k`, `100n`, `3.3V`, `50%`).
@MainActor
final class InlineValuePopoverController: NSObject, NSPopoverDelegate, NSTextFieldDelegate {
    private let popover = NSPopover()
    private weak var viewModel: StudioViewModel?
    private weak var restoreResponder: NSResponder?
    private var target: PrimaryEditableProperty?

    private let field = NSTextField()
    private let previewLabel = UI.label("", size: 10.5, weight: .medium, color: .studioSecondary, mono: true)

    var isShown: Bool { popover.isShown }

    override init() {
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    func present(
        for target: PrimaryEditableProperty,
        viewModel: StudioViewModel,
        relativeTo rect: NSRect,
        of positioningView: NSView,
        restoreResponder: NSResponder?
    ) {
        if popover.isShown {
            popover.performClose(nil)
        }
        self.viewModel = viewModel
        self.target = target
        self.restoreResponder = restoreResponder

        let badge = UI.label(target.componentLabel, size: 10.5, weight: .bold, color: .white, mono: true)
        let badgeBox = BoxView(fill: StudioTheme.accent, radius: 4)
        UI.pin(badge, to: badgeBox, insets: NSEdgeInsets(top: 1, left: 5, bottom: 1, right: 5))

        let propTitle = UI.label(target.spec.label, size: 11.5, weight: .semibold, color: .labelColor)
        let shortcutHint = UI.label("⏎ Apply · ⎋ Cancel", size: 9.5, color: .studioTertiary)
        let header = UI.stack([badgeBox, propTitle, UI.spacer(), shortcutHint], spacing: 6)

        field.stringValue = target.formattedValue()
        field.placeholderString = target.spec.label
        field.font = .monospacedSystemFont(ofSize: 14, weight: .medium)
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.focusRingType = .exterior
        field.delegate = self
        field.setAccessibilityLabel("Edit \(target.componentLabel) \(target.spec.label)")

        let content = FlippedView()
        let column = UI.column([header, field, previewLabel], spacing: 6,
                               insets: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
        UI.pin(column, to: content)
        content.frame = NSRect(x: 0, y: 0, width: 256, height: 84)

        let vc = NSViewController()
        vc.view = content
        popover.contentViewController = vc
        popover.contentSize = content.frame.size

        updatePreview()
        popover.show(relativeTo: rect, of: positioningView, preferredEdge: .maxY)

        // Focus and select all text so typing replaces the current value immediately.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.field.window else { return }
            window.makeFirstResponder(self.field)
            self.field.currentEditor()?.selectAll(nil)
        }
    }

    func dismiss() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    private func updatePreview() {
        guard let target else { return }
        let raw = field.stringValue
        if let parsed = SIValueParser.parse(raw, expectedUnit: target.unit) {
            let clamped = min(max(parsed, target.range.lowerBound), target.range.upperBound)
            let formatted = target.formattedValue(clamped)
            let clampedNote = abs(clamped - parsed) > 1e-12 ? " (clamped)" : ""
            previewLabel.stringValue = "→ \(formatted)\(clampedNote)"
            previewLabel.textColor = .studioSecondary
        } else {
            previewLabel.stringValue = "Enter a number or SI value (e.g. 4.7k, 100n, 3.3V)"
            previewLabel.textColor = .systemRed
        }
    }

    private func commitAndClose() {
        guard let target, let viewModel else {
            dismiss()
            return
        }
        guard let parsed = SIValueParser.parse(field.stringValue, expectedUnit: target.unit) else {
            NSSound.beep()
            return
        }
        let propValue = target.clampedPropertyValue(from: parsed)
        viewModel.updateComponentProperty(
            componentID: target.componentID,
            key: target.spec.key,
            value: propValue,
            recordUndo: true
        )
        let appliedText = target.formattedValue(propValue.doubleValue)
        viewModel.showToast("\(target.componentLabel) \(target.spec.label) → \(appliedText)")
        dismiss()
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidChange(_ notification: Notification) {
        updatePreview()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            commitAndClose()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            dismiss()
            return true
        default:
            return false
        }
    }

    // MARK: - NSPopoverDelegate

    func popoverDidClose(_ notification: Notification) {
        let responder = restoreResponder
        restoreResponder = nil
        target = nil
        DispatchQueue.main.async {
            if let view = responder as? NSView, let window = view.window {
                window.makeFirstResponder(view)
            }
        }
    }
}
