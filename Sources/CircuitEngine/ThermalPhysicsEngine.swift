import Foundation
import CircuitCore

/// How hot, stressed or damaged a part is. Cases are listed from healthy to destroyed.
public enum ComponentFailureState: String, Codable, Sendable, Hashable, CaseIterable, Comparable {
    case nominal
    case warm
    case overloaded
    case thermalShutdown
    case blown

    private var severity: Int {
        switch self {
        case .nominal: return 0
        case .warm: return 1
        case .overloaded: return 2
        case .thermalShutdown: return 3
        case .blown: return 4
        }
    }

    public static func < (lhs: ComponentFailureState, rhs: ComponentFailureState) -> Bool {
        lhs.severity < rhs.severity
    }
}

extension ComponentFailureState {
    /// What to tell the user. `nil` while the part is working normally.
    public var warningLabel: String? {
        switch self {
        case .nominal, .warm: return nil
        case .overloaded: return "Overloaded"
        case .thermalShutdown: return "Thermal Shutdown"
        case .blown: return "Blown Fuse"
        }
    }
}

extension SimulationSnapshot {
    /// The junction or body temperature of a part, such as `72 °C`. `nil` if its heating is not modelled.
    public func temperatureLabel(for componentID: UUID) -> String? {
        componentTemperaturesC[componentID].map { "\(Int($0.rounded())) °C" }
    }

    public func failureLabel(for componentID: UUID) -> String? {
        componentFailureStates[componentID]?.warningLabel
    }
}

/// The safe operating area and thermal behaviour of one part.
public struct ThermalProfile: Codable, Sendable, Equatable {
    /// Junction (or body) to ambient thermal resistance, in K/W.
    public var thermalResistance: Double
    /// Time constant of the first order thermal network, in seconds.
    public var timeConstant: Double
    /// Highest safe temperature, in °C.
    public var maximumTemperatureC: Double
    /// Highest safe dissipation in watts.
    public var maximumPower: Double?
    /// Highest safe current in amps.
    public var maximumCurrent: Double?
    /// Highest safe voltage across the main terminals.
    public var maximumVoltage: Double?
    /// Highest safe reverse voltage.
    public var maximumReverseVoltage: Double?
    /// Temperature at which the part switches itself off.
    public var shutdownTemperatureC: Double?
    /// How far it must cool below the shutdown temperature before it restarts.
    public var shutdownHysteresisC: Double

    public init(
        thermalResistance: Double,
        timeConstant: Double,
        maximumTemperatureC: Double,
        maximumPower: Double? = nil,
        maximumCurrent: Double? = nil,
        maximumVoltage: Double? = nil,
        maximumReverseVoltage: Double? = nil,
        shutdownTemperatureC: Double? = nil,
        shutdownHysteresisC: Double = 20
    ) {
        self.thermalResistance = thermalResistance
        self.timeConstant = timeConstant
        self.maximumTemperatureC = maximumTemperatureC
        self.maximumPower = maximumPower
        self.maximumCurrent = maximumCurrent
        self.maximumVoltage = maximumVoltage
        self.maximumReverseVoltage = maximumReverseVoltage
        self.shutdownTemperatureC = shutdownTemperatureC
        self.shutdownHysteresisC = shutdownHysteresisC
    }
}

/// The electrical stress on a part at one instant.
public struct ThermalStress: Sendable, Equatable {
    public var power: Double
    public var current: Double
    public var voltage: Double
    public var reverseVoltage: Double

    public init(power: Double = 0, current: Double = 0, voltage: Double = 0, reverseVoltage: Double = 0) {
        self.power = power
        self.current = current
        self.voltage = voltage
        self.reverseVoltage = reverseVoltage
    }
}

/// First order self-heating and safe operating area checks.
public enum ThermalPhysicsEngine {
    public static let defaultAmbientC = 25.0
    private static let warmTemperatureC = 60.0

    /// The temperature the part settles at with a constant dissipation.
    public static func steadyTemperature(power: Double, profile: ThermalProfile, ambientC: Double = defaultAmbientC) -> Double {
        ambientC + max(power, 0) * profile.thermalResistance
    }

    /// `Tj(t + dt)`, the exact solution of the first order network for a constant dissipation.
    public static func advance(
        temperatureC: Double,
        power: Double,
        dt: Double,
        profile: ThermalProfile,
        ambientC: Double = defaultAmbientC
    ) -> Double {
        let target = steadyTemperature(power: power, profile: profile, ambientC: ambientC)
        guard profile.timeConstant > 0 else {
            return target
        }
        return target + (temperatureC - target) * exp(-max(dt, 0) / profile.timeConstant)
    }

    /// Whether a part with thermal shutdown is off, given whether it already was.
    public static func isShutDown(temperatureC: Double, wasShutDown: Bool, profile: ThermalProfile) -> Bool {
        guard let limit = profile.shutdownTemperatureC else {
            return false
        }
        return wasShutDown ? temperatureC > limit - profile.shutdownHysteresisC : temperatureC >= limit
    }

    /// The state of a part that is neither blown nor shut down.
    public static func state(temperatureC: Double, stress: ThermalStress, profile: ThermalProfile) -> ComponentFailureState {
        func exceeds(_ value: Double, _ limit: Double?, by factor: Double = 1) -> Bool {
            guard let limit else {
                return false
            }
            return value > limit * factor * (1 + 1e-9)
        }
        if exceeds(stress.power, profile.maximumPower)
            || exceeds(stress.current, profile.maximumCurrent)
            || exceeds(stress.voltage, profile.maximumVoltage)
            || exceeds(stress.reverseVoltage, profile.maximumReverseVoltage)
            || temperatureC > profile.maximumTemperatureC {
            return .overloaded
        }
        if temperatureC > warmTemperatureC || exceeds(stress.power, profile.maximumPower, by: 0.8) {
            return .warm
        }
        return .nominal
    }
}

// MARK: - Ratings

extension ThermalPhysicsEngine {
    /// The rating table. `nil` for parts whose heating is not modelled.
    static func profile(for c: StampContext) -> ThermalProfile? {
        switch c.descriptor.simulationModelID {
        case "resistor":
            let rating = max(c.double("powerRating", 0.25), 0.01)
            return ThermalProfile(thermalResistance: 50 / rating, timeConstant: 5, maximumTemperatureC: 155, maximumPower: rating)
        case "led":
            return ThermalProfile(
                thermalResistance: 300, timeConstant: 2, maximumTemperatureC: 125,
                maximumCurrent: c.double("maxCurrent", 0.03), maximumReverseVoltage: 5
            )
        case "diode", "schottky_diode":
            return ThermalProfile(
                thermalResistance: 100, timeConstant: 3, maximumTemperatureC: 150,
                maximumCurrent: 1, maximumReverseVoltage: 100
            )
        case "zener_diode":
            return ThermalProfile(thermalResistance: 100, timeConstant: 3, maximumTemperatureC: 150, maximumPower: 1)
        case "capacitor":
            guard c.component.typeID == "capacitor_electrolytic" else {
                return nil
            }
            let maximumVoltage = c.component.properties["maxVoltage"]?.doubleValue
                ?? c.component.properties["voltageRating"]?.doubleValue
                ?? c.double("maxVoltage", 25)
            return ThermalProfile(
                thermalResistance: 50, timeConstant: 10, maximumTemperatureC: 105,
                maximumVoltage: maximumVoltage, maximumReverseVoltage: 1
            )
        case "npn_bjt", "pnp_bjt":
            return ThermalProfile(
                thermalResistance: 200, timeConstant: 5, maximumTemperatureC: 150,
                maximumPower: c.double("maxPower", 0.625), maximumCurrent: c.double("maxCurrent", 0.8),
                maximumVoltage: c.double("maxVoltage", 40)
            )
        case "n_mosfet", "p_mosfet":
            return ThermalProfile(
                thermalResistance: 62, timeConstant: 8, maximumTemperatureC: 175,
                maximumPower: c.double("maxPower", 2), maximumCurrent: c.double("maxCurrent", 30),
                maximumVoltage: c.double("maxVoltage", 60)
            )
        case "regulator_lm7805":
            return regulator(thermalResistance: 50, current: 1.5, input: 35)
        case "regulator_ams1117_33":
            return regulator(thermalResistance: 90, current: 1, input: 15)
        case "regulator_lm317":
            return regulator(thermalResistance: 50, current: 1.5, input: 40)
        case "fuse":
            return ThermalProfile(thermalResistance: 50, timeConstant: 1, maximumTemperatureC: 200, maximumCurrent: c.double("maxCurrent", 0.5))
        case "polyfuse", "fuse_ptc":
            return ThermalProfile(thermalResistance: 40, timeConstant: 1, maximumTemperatureC: 125, maximumCurrent: c.double("tripCurrent", 1))
        default:
            return nil
        }
    }

    private static func regulator(thermalResistance: Double, current: Double, input: Double) -> ThermalProfile {
        ThermalProfile(
            thermalResistance: thermalResistance, timeConstant: 8, maximumTemperatureC: 150,
            maximumCurrent: current, maximumVoltage: input, shutdownTemperatureC: 150
        )
    }

    /// The stress on a part in its last solution.
    static func stress(for c: StampContext) -> ThermalStress {
        // What the part takes from its nets, which for a passive or semiconductor all turns to heat.
        var absorbed = 0.0
        for pin in c.descriptor.pins {
            absorbed += c.pinCurrent(pin.id) * c.voltage(pin.id)
        }
        var stress = ThermalStress(power: max(absorbed, 0))
        func set(_ current: Double, _ voltage: Double) {
            stress.current = abs(current)
            stress.voltage = max(voltage, 0)
            stress.reverseVoltage = max(-voltage, 0)
        }
        switch c.descriptor.simulationModelID {
        case "led", "diode", "schottky_diode", "zener_diode":
            set(c.pinCurrent("anode"), c.voltage("anode", "cathode"))
        case "capacitor":
            set(c.pinCurrent("pos"), c.voltage("pos", "neg"))
            // Energy stored in the capacitor is not lost as heat; only the series resistance is.
            stress.power = stress.current * stress.current * 0.1
        case "npn_bjt":
            set(c.pinCurrent("collector"), c.voltage("collector", "emitter"))
            stress.reverseVoltage = 0
        case "pnp_bjt":
            set(c.pinCurrent("collector"), c.voltage("emitter", "collector"))
            stress.reverseVoltage = 0
        case "n_mosfet":
            set(c.pinCurrent("drain"), c.voltage("drain", "source"))
            stress.reverseVoltage = 0
        case "p_mosfet":
            set(c.pinCurrent("drain"), c.voltage("source", "drain"))
            stress.reverseVoltage = 0
        case "regulator_lm7805", "regulator_ams1117_33":
            set(c.pinCurrent("out"), c.voltage("in", "gnd"))
        case "regulator_lm317":
            set(c.pinCurrent("out"), c.voltage("in", "out"))
        case "fuse", "polyfuse", "fuse_ptc":
            set(c.pinCurrent("a"), c.voltage("a", "b"))
            stress.voltage = 0
            stress.reverseVoltage = 0
        default:
            break
        }
        return stress
    }

    /// The state to show for a part, including blown fuses and regulators that have shut down.
    static func failureState(of c: StampContext, temperatureC: Double, profile: ThermalProfile) -> ComponentFailureState {
        switch c.descriptor.simulationModelID {
        case "fuse":
            if c.bool("blown", false) || c.state["tripped"] == 1 {
                return .blown
            }
        case "polyfuse", "fuse_ptc":
            if c.state["q"] == 1 {
                return .thermalShutdown
            }
        default:
            if c.state["tsd"] == 1 || (c.isDC && isShutDown(temperatureC: temperatureC, wasShutDown: false, profile: profile)) {
                return .thermalShutdown
            }
        }
        return state(temperatureC: temperatureC, stress: stress(for: c), profile: profile)
    }
}
