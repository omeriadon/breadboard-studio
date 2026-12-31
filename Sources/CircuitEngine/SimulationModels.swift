import Foundation
import CircuitCore

/// What a logic probe reads on its pin.
public enum LogicLevel: String, Sendable, Hashable {
    case low = "LOW"
    case high = "HIGH"
    case floating = "FLOAT"
    case pulse = "PULSE"
}

/// Live electrical readings for one component.
///
/// Two-terminal parts report `voltageDrop` from their first (positive/anode) pin to their second and
/// `current` flowing in that direction. Power sources report terminal voltage and delivered current.
public struct ComponentTelemetry: Sendable, Equatable {
    public var voltageDrop: Double
    public var current: Double
    public var power: Double
    public var brightness: Double
    public var rgbBrightness: (r: Double, g: Double, b: Double)
    public var segmentBrightness: [String: Double]
    public var isOvercurrent: Bool
    public var isBlown: Bool
    public var isActive: Bool
    public var motorRPM: Double
    /// Servo shaft position in degrees.
    public var servoAngle: Double
    public var pinVoltages: [String: Double]
    /// Set by logic probes only.
    public var logicLevel: LogicLevel?

    public init(
        voltageDrop: Double = 0,
        current: Double = 0,
        power: Double = 0,
        brightness: Double = 0,
        rgbBrightness: (r: Double, g: Double, b: Double) = (0, 0, 0),
        segmentBrightness: [String: Double] = [:],
        isOvercurrent: Bool = false,
        isBlown: Bool = false,
        isActive: Bool = false,
        motorRPM: Double = 0,
        servoAngle: Double = 0,
        pinVoltages: [String: Double] = [:],
        logicLevel: LogicLevel? = nil
    ) {
        self.voltageDrop = voltageDrop
        self.current = current
        self.power = power
        self.brightness = brightness
        self.rgbBrightness = rgbBrightness
        self.segmentBrightness = segmentBrightness
        self.isOvercurrent = isOvercurrent
        self.isBlown = isBlown
        self.isActive = isActive
        self.motorRPM = motorRPM
        self.servoAngle = servoAngle
        self.pinVoltages = pinVoltages
        self.logicLevel = logicLevel
    }

    public static func == (lhs: ComponentTelemetry, rhs: ComponentTelemetry) -> Bool {
        lhs.voltageDrop == rhs.voltageDrop
            && lhs.current == rhs.current
            && lhs.power == rhs.power
            && lhs.brightness == rhs.brightness
            && lhs.rgbBrightness == rhs.rgbBrightness
            && lhs.segmentBrightness == rhs.segmentBrightness
            && lhs.isOvercurrent == rhs.isOvercurrent
            && lhs.isBlown == rhs.isBlown
            && lhs.isActive == rhs.isActive
            && lhs.motorRPM == rhs.motorRPM
            && lhs.servoAngle == rhs.servoAngle
            && lhs.pinVoltages == rhs.pinVoltages
            && lhs.logicLevel == rhs.logicLevel
    }
}

/// Live readings for one wire. `current` is positive when flowing from `Wire.start` to `Wire.end`.
public struct WireTelemetry: Sendable, Equatable, Hashable {
    public var voltage: Double
    public var current: Double

    public init(voltage: Double = 0, current: Double = 0) {
        self.voltage = voltage
        self.current = current
    }
}

/// One oscilloscope time sample: probe component ID to voltage.
public struct OscilloscopeSample: Sendable, Equatable, Hashable {
    public var time: Double
    public var values: [UUID: Double]

    public init(time: Double, values: [UUID: Double]) {
        self.time = time
        self.values = values
    }
}

public enum DiagnosticSeverity: String, Hashable, Sendable {
    case info
    case warning
    case error
}

public struct SimulationDiagnostic: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var severity: DiagnosticSeverity
    public var message: String
    public var componentID: UUID?

    public init(id: UUID = UUID(), severity: DiagnosticSeverity, message: String, componentID: UUID? = nil) {
        self.id = id
        self.severity = severity
        self.message = message
        self.componentID = componentID
    }
}

public struct SimulationSnapshot: Sendable {
    public var time: Double
    public var nodeVoltages: [GridPoint: Double]
    public var componentTelemetry: [UUID: ComponentTelemetry]
    public var wireTelemetry: [UUID: WireTelemetry]
    public var oscilloscopeHistory: [OscilloscopeSample]
    public var diagnostics: [SimulationDiagnostic]
    public var totalPowerWatts: Double
    public var isConverged: Bool
    /// Signed current in amps in each wire, positive from `Wire.start` to `Wire.end`.
    public var wireCurrents: [UUID: Double] = [:]
    /// Current in amps each pin pushes into its net.
    public var pinCurrents: [UUID: [String: Double]] = [:]
    /// Instantaneous `V × I` in watts absorbed by each component. A source delivering power is negative.
    public var componentPowers: [UUID: Double] = [:]
    /// Temperature in °C of each component whose self-heating is modelled.
    public var componentTemperaturesC: [UUID: Double] = [:]
    /// Health of each component whose self-heating is modelled.
    public var componentFailureStates: [UUID: ComponentFailureState] = [:]

    public init(
        time: Double = 0,
        nodeVoltages: [GridPoint: Double] = [:],
        componentTelemetry: [UUID: ComponentTelemetry] = [:],
        wireTelemetry: [UUID: WireTelemetry] = [:],
        oscilloscopeHistory: [OscilloscopeSample] = [],
        diagnostics: [SimulationDiagnostic] = [],
        totalPowerWatts: Double = 0,
        isConverged: Bool = true,
        wireCurrents: [UUID: Double] = [:],
        componentPowers: [UUID: Double] = [:],
        componentTemperaturesC: [UUID: Double] = [:],
        componentFailureStates: [UUID: ComponentFailureState] = [:]
    ) {
        self.time = time
        self.nodeVoltages = nodeVoltages
        self.componentTelemetry = componentTelemetry
        self.wireTelemetry = wireTelemetry
        self.oscilloscopeHistory = oscilloscopeHistory
        self.diagnostics = diagnostics
        self.totalPowerWatts = totalPowerWatts
        self.isConverged = isConverged
        self.wireCurrents = wireCurrents
        self.componentPowers = componentPowers
        self.componentTemperaturesC = componentTemperaturesC
        self.componentFailureStates = componentFailureStates
    }

    public static let empty = SimulationSnapshot()
}
