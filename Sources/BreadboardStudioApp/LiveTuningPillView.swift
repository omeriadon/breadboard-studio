import AppKit
import CircuitCore

/// Describes a tunable parameter for the live floating tuning pill in Simulate mode.
public struct LiveTunableTarget: Equatable, Sendable {
    public let componentID: UUID
    public let typeID: String
    public let designator: String
    public let propertyKey: String
    public let propertyLabel: String
    public let symbolName: String
    public let range: ClosedRange<Double>
    public let unit: String
    public let currentValue: Double
    public let isLogarithmic: Bool
    /// An on/off stimulus, shown as two segments instead of a slider. Its value is 0 or 1.
    public var isToggle: Bool = false
    /// Multiplies the stored value for the readout, such as 0…1 light level to lux.
    public var displayScale: Double = 1

    /// True for 0…1 normalized percentage parameters (wiper, sunlight, lightLevel).
    public var isPercentageFraction: Bool {
        unit == "%" && range.upperBound <= 1.0
    }

    public func formattedReadout(_ value: Double? = nil) -> String {
        let v = value ?? currentValue
        if isPercentageFraction {
            return "\(Int((v * 100).rounded()))%"
        }
        switch unit {
        case "V", "Hz", "Ω", "A", "W":
            return EngineeringFormatter.format(v, unit: unit, precision: 2)
        case "lux":
            return String(format: "%.0f lux", v * displayScale)
        case "°C":
            return String(format: "%.0f °C", v)
        case "cm":
            return String(format: "%.0f cm", v)
        default:
            return unit.isEmpty ? String(format: "%.2g", v) : "\(String(format: "%.2g", v)) \(unit)"
        }
    }

    /// Maps a real parameter value into slider space `[0, 1]`.
    public func sliderPosition(for value: Double) -> Double {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        if isLogarithmic, range.lowerBound > 0, range.upperBound > range.lowerBound {
            let lo = log10(range.lowerBound)
            let hi = log10(range.upperBound)
            return (log10(clamped) - lo) / (hi - lo)
        }
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return (clamped - range.lowerBound) / span
    }

    /// Maps a slider position in `[0, 1]` back into a real parameter value.
    public func value(forSliderPosition position: Double) -> Double {
        let t = min(max(position, 0), 1)
        if isLogarithmic, range.lowerBound > 0, range.upperBound > range.lowerBound {
            let lo = log10(range.lowerBound)
            let hi = log10(range.upperBound)
            return pow(10.0, lo + t * (hi - lo))
        }
        return range.lowerBound + t * (range.upperBound - range.lowerBound)
    }
}

/// Resolves whether a component is live-tunable in Simulate mode and which property to sweep.
public enum LiveTunableResolver {
    /// Maps tunable component `typeID`s (including aliases) to their primary live-tunable property key.
    public static let tunablePropertyByTypeID: [String: String] = [
        "potentiometer": "wiper",
        "potentiometer_slide": "wiper",
        "slide_potentiometer": "wiper",
        "dc_voltage_source": "voltage",
        "battery_9v": "voltage",
        "battery_pack_aa": "voltage",
        "aa_battery_pack": "voltage",
        "coin_cell_3v": "voltage",
        "coin_cell": "voltage",
        "barrel_jack": "voltage",
        "function_generator": "frequency",
        "solar_cell": "sunlight",
        "solar_panel": "sunlight",
        "sensor_tmp36": "temperatureC",
        "tmp36_temp_sensor": "temperatureC",
        "thermistor_ntc": "temperature",
        "sensor_hcsr04": "distanceCm",
        "hcsr04_ultrasonic": "distanceCm",
        "photoresistor": "lightLevel",
        "photoresistor_ldr": "lightLevel",
        "sensor_pir": "motionDetected",
    ]

    @MainActor
    public static func resolve(for component: ComponentInstance, in document: CircuitDocument) -> LiveTunableTarget? {
        guard let preferredKey = tunablePropertyByTypeID[component.typeID],
              let descriptor = document.descriptor(for: component.typeID) else {
            return nil
        }

        // Look up the preferred property spec, or fall back to the first slider/numeric spec.
        let spec = descriptor.properties.first(where: { $0.key == preferredKey })
            ?? descriptor.properties.first(where: {
                switch $0.control {
                case .slider, .numeric: return true
                case .toggle, .picker, .text, .code: return false
                }
            })
        guard let spec else { return nil }

        if case .toggle = spec.control {
            let isOn = component.properties[spec.key]?.boolValue ?? spec.defaultValue.boolValue ?? false
            return LiveTunableTarget(
                componentID: component.id, typeID: component.typeID, designator: component.label,
                propertyKey: spec.key, propertyLabel: spec.label,
                symbolName: StudioTheme.symbolName(for: descriptor.symbolKind),
                range: 0...1, unit: "", currentValue: isOn ? 1 : 0, isLogarithmic: false, isToggle: true
            )
        }

        var range: ClosedRange<Double>
        var unit: String
        var displayScale = 1.0
        switch spec.control {
        case .slider(let low, let high, let u):
            range = low...max(low, high)
            unit = u
        case .numeric(let low, let high, _, let u):
            range = low...max(low, high)
            unit = u
        case .toggle, .picker, .text, .code:
            return nil
        }

        // Stimulus ranges in real-world terms.
        if spec.key == "lightLevel" {
            unit = "lux"
            displayScale = 1000
        } else if component.typeID == "thermistor_ntc" || spec.key == "temperatureC" {
            range = -20...120
        }

        let current = component.properties[spec.key]?.doubleValue
            ?? spec.defaultValue.doubleValue
            ?? range.lowerBound
        let isLog = range.lowerBound > 0 && (range.upperBound / range.lowerBound) >= 100

        return LiveTunableTarget(
            componentID: component.id,
            typeID: component.typeID,
            designator: component.label,
            propertyKey: spec.key,
            propertyLabel: spec.label,
            symbolName: StudioTheme.symbolName(for: descriptor.symbolKind),
            range: range,
            unit: unit,
            currentValue: current,
            isLogarithmic: isLog,
            displayScale: displayScale
        )
    }
}

/// Falstad / EveryCircuit-inspired floating glass pill shown in Simulate mode when a single
/// tunable component is selected, allowing real-time value sweeps without leaving the canvas.
@MainActor
final class LiveTuningPillView: NSView {
    static let height: CGFloat = 36

    private var viewModel: StudioViewModel
    private var currentTarget: LiveTunableTarget?

    private let iconView = NSImageView()
    private let designatorLabel = UI.label("", size: 11.5, weight: .bold, color: .labelColor, mono: true)
    private let propertyLabel = UI.label("", size: 11, weight: .medium, color: .secondaryLabelColor)
    private let slider = ActionSlider(value: 0.5, range: 0...1) { _ in }
    private let readoutLabel = UI.label("", size: 11.5, weight: .semibold, color: .labelColor, mono: true)
    private let stimulus = NSSegmentedControl(
        labels: ["Idle", "Triggered"], trackingMode: .selectOne, target: nil, action: nil)
    private var sliderGroup: [NSView] = []

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(frame: .zero)

        iconView.imageScaling = .scaleProportionallyDown
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),
        ])

        designatorLabel.setContentHuggingPriority(.required, for: .horizontal)
        propertyLabel.setContentHuggingPriority(.required, for: .horizontal)

        slider.isContinuous = true
        slider.controlSize = .small
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 176).isActive = true
        slider.onBegin = { [weak self] in
            self?.viewModel.beginUndoGroup()
        }
        slider.onChange = { [weak self] position in
            self?.handleSliderChange(position)
        }

        readoutLabel.alignment = .right
        readoutLabel.translatesAutoresizingMaskIntoConstraints = false
        readoutLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
        readoutLabel.setContentHuggingPriority(.required, for: .horizontal)

        stimulus.controlSize = .small
        stimulus.target = self
        stimulus.action = #selector(stimulusChanged)
        stimulus.isHidden = true
        let trailing = divider()
        sliderGroup = [slider, trailing, readoutLabel]

        let row = UI.stack(
            [iconView, designatorLabel, propertyLabel, divider(), slider, stimulus, trailing, readoutLabel],
            spacing: 8,
            insets: NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        )
        row.setHuggingPriority(.required, for: .horizontal)
        row.heightAnchor.constraint(equalToConstant: Self.height).isActive = true

        UI.pin(StudioTheme.glass(row, radius: 18, interactive: false), to: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func bind(_ viewModel: StudioViewModel) {
        self.viewModel = viewModel
        currentTarget = nil
        update()
    }

    /// Updates the pill from the active view model. Returns `true` if the pill should be visible.
    @discardableResult
    func update() -> Bool {
        guard viewModel.isSimulating,
              let selected = viewModel.singleSelectedComponent,
              let target = LiveTunableResolver.resolve(for: selected, in: viewModel.document) else {
            currentTarget = nil
            return false
        }

        let targetChanged = currentTarget?.componentID != target.componentID
            || currentTarget?.propertyKey != target.propertyKey
            || currentTarget?.designator != target.designator
        currentTarget = target

        if targetChanged {
            iconView.image = StudioTheme.symbol(target.symbolName, size: 12, weight: .medium, description: target.designator)
            iconView.contentTintColor = StudioTheme.accent
            designatorLabel.stringValue = target.designator
            propertyLabel.stringValue = target.propertyLabel
            slider.setAccessibilityLabel("\(target.designator) \(target.propertyLabel)")
            stimulus.setAccessibilityLabel("\(target.designator) \(target.propertyLabel)")
            sliderGroup.forEach { $0.isHidden = target.isToggle }
            stimulus.isHidden = !target.isToggle
        }
        if target.isToggle {
            stimulus.selectedSegment = target.currentValue > 0.5 ? 1 : 0
            return true
        }

        if !slider.isTracking {
            slider.doubleValue = target.sliderPosition(for: target.currentValue)
        }
        readoutLabel.stringValue = target.formattedReadout(target.currentValue)
        return true
    }

    private func handleSliderChange(_ position: Double) {
        guard let target = currentTarget else { return }
        let newValue = target.value(forSliderPosition: position)
        readoutLabel.stringValue = target.formattedReadout(newValue)
        viewModel.updateComponentProperty(
            componentID: target.componentID,
            key: target.propertyKey,
            value: .double(newValue),
            recordUndo: false
        )
    }

    @objc private func stimulusChanged() {
        guard let target = currentTarget else { return }
        viewModel.updateComponentProperty(
            componentID: target.componentID,
            key: target.propertyKey,
            value: .bool(stimulus.selectedSegment == 1)
        )
    }

    private func divider() -> NSView {
        let line = NSBox()
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = StudioMetrics.hairlineColor
        line.translatesAutoresizingMaskIntoConstraints = false
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: 16).isActive = true
        return line
    }
}
