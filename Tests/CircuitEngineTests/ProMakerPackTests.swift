import Foundation
import Testing
import CircuitCore
@testable import CircuitEngine

private let added: [(type: String, pins: Int)] = [
    ("opamp_tl072", 8), ("opamp_ne5532", 8), ("ota_lm13700", 16), ("dac_mcp4725", 6), ("adc_ads1115", 10),
    ("analog_mux_cd4051", 16), ("fuse_ptc", 2), ("tvs_diode_bidirectional", 2), ("varistor_mov", 2),
    ("buck_lm2596_regulator", 5), ("boost_mt3608_ic", 5), ("lipo_charger_tp4056", 6), ("load_switch_tps22919", 5),
    ("hbridge_drv8833", 11), ("stepper_driver_a4988", 13), ("stepper_motor_nema17", 4), ("solenoid", 2),
    ("temp_sensor_tmp36", 3), ("imu_mpu6050", 6), ("env_sensor_bme280", 6), ("rotary_encoder_ec11", 5),
    ("hall_effect_sensor", 3), ("current_sensor_ina219", 6), ("can_transceiver_mcp2551", 8), ("rs485_max485", 8)
]

/// One part on a bench, with supplies and resistors wired to its pins by name.
private struct Bench {
    var chip: ComponentInstance
    private(set) var components: [ComponentInstance] = []
    private var wires: [Wire] = []
    private let zero = ComponentInstance(typeID: "ground", label: "GND", position: GridPoint(x: 0, y: 40))

    init(_ type: String, _ properties: [String: PropertyValue] = [:]) {
        chip = ComponentInstance(typeID: type, label: "U1", position: GridPoint(x: 0, y: 0), properties: properties)
    }

    private mutating func add(_ type: String, _ properties: [String: PropertyValue]) -> ComponentInstance {
        let instance = ComponentInstance(
            typeID: type,
            label: "P\(components.count)",
            position: GridPoint(x: 20 * (components.count + 1), y: 20),
            properties: properties
        )
        components.append(instance)
        return instance
    }

    private mutating func connect(_ a: ComponentInstance, _ aPin: String, _ b: ComponentInstance, _ bPin: String) {
        wires.append(Wire(start: .componentPin(componentID: a.id, pinID: aPin), end: .componentPin(componentID: b.id, pinID: bPin)))
    }

    mutating func ground(_ pins: String...) {
        for pin in pins {
            connect(chip, pin, zero, "gnd")
        }
    }

    mutating func join(_ a: String, _ b: String) {
        connect(chip, a, chip, b)
    }

    @discardableResult
    mutating func supply(_ pins: [String], _ volts: Double) -> ComponentInstance {
        let source = add("dc_voltage_source", ["voltage": .double(volts), "internalResistance": .double(0.01)])
        connect(source, "neg", zero, "gnd")
        for pin in pins {
            connect(source, "pos", chip, pin)
        }
        return source
    }

    /// A resistor from a pin to ground, or between two pins.
    @discardableResult
    mutating func resistor(_ pin: String, _ ohms: Double, to other: String? = nil) -> ComponentInstance {
        let resistor = add("resistor", ["resistance": .double(ohms), "powerRating": .double(100)])
        connect(chip, pin, resistor, "a")
        if let other {
            connect(resistor, "b", chip, other)
        } else {
            connect(resistor, "b", zero, "gnd")
        }
        return resistor
    }

    var document: CircuitDocument {
        CircuitDocument(components: [chip, zero] + components, wires: wires)
    }

    func solve(_ simulator: CircuitSimulator = CircuitSimulator()) throws -> SimulationSnapshot {
        let snapshot = simulator.solveDC(document: document)
        try #require(snapshot.isConverged)
        return snapshot
    }

    func volts(_ pin: String, in snapshot: SimulationSnapshot) -> Double {
        snapshot.componentTelemetry[chip.id]?.pinVoltages[pin] ?? .nan
    }

    func volts(_ pin: String) throws -> Double {
        volts(pin, in: try solve())
    }
}

private func close(_ a: Double, _ b: Double, _ tolerance: Double = 0.02) -> Bool {
    abs(a - b) <= tolerance
}

@Suite struct ProMakerCatalogTests {
    @Test func catalogHasOneHundredAndFortyParts() {
        #expect(ComponentCatalog.shared.allDescriptors.count == 140)
        #expect(ProMakerComponentPack().descriptors.count == 25)
        #expect(added.count == 25)
    }

    @Test(arguments: added)
    func partIsRegisteredWithItsPinsAndModel(_ part: (type: String, pins: Int)) throws {
        let descriptor = try #require(ComponentCatalog.shared.descriptor(for: part.type))
        #expect(descriptor.pins.count == part.pins)
        #expect(Set(descriptor.pins.map(\.id)).count == part.pins)
        #expect(SimulationStampRegistry.shared.model(for: descriptor.simulationModelID) != nil)
    }
}

@Suite struct ProMakerSimulationTests {
    @Test(arguments: ["opamp_tl072", "opamp_ne5532"])
    func dualOpAmpAmplifiesAndClips(_ type: String) throws {
        var bench = Bench(type)
        bench.supply(["vcc"], 12)
        bench.ground("vee")
        bench.supply(["1pos"], 2)
        bench.resistor("1out", 2_000, to: "1neg")
        bench.resistor("1neg", 1_000)
        bench.supply(["2pos"], 6)
        bench.ground("2neg")
        let snapshot = try bench.solve()
        #expect(close(bench.volts("1out", in: snapshot), 6))
        let rail = bench.volts("2out", in: snapshot)
        #expect(rail > 10 && rail < 11)
    }

    @Test func transconductanceAmplifierScalesWithBiasCurrent() throws {
        func output(bias: Double) throws -> Double {
            var bench = Bench("ota_lm13700")
            bench.supply(["vcc"], 12)
            bench.ground("vee", "1neg")
            bench.supply(["1pos"], 0.005)
            bench.resistor("1bias", bias, to: "vcc")
            bench.resistor("1out", 10_000)
            return try bench.volts("1out")
        }
        let weak = try output(bias: 100_000)
        let strong = try output(bias: 50_000)
        #expect(weak > 0.05 && strong > 1.8 * weak)
    }

    @Test func dacOutputFollowsItsCode() throws {
        var bench = Bench("dac_mcp4725", ["code": .double(1_024)])
        bench.supply(["vcc"], 4)
        bench.ground("gnd")
        bench.resistor("vout", 100_000)
        #expect(close(try bench.volts("vout"), 1, 0.005))
    }

    @Test func adcQuantisesAndRaisesItsAlert() throws {
        var bench = Bench("adc_ads1115", ["channel": .string("A0-A1"), "threshold": .double(1)])
        bench.supply(["vcc"], 3.3)
        bench.ground("gnd")
        bench.supply(["a0"], 2.5)
        bench.supply(["a1"], 0.5)
        bench.resistor("alrt", 10_000, to: "vcc")
        let snapshot = try bench.solve()
        #expect(close(snapshot.componentTelemetry[bench.chip.id]?.voltageDrop ?? 0, 2, 0.001))
        #expect(bench.volts("alrt", in: snapshot) < 0.05)
        #expect(ADS1115Model.code(volts: 2.048, fullScale: 4.096) == 16_384)
        #expect(ADS1115Model.code(volts: 9, fullScale: 4.096) == 32_767)
        #expect(ADS1115Model.code(volts: -9, fullScale: 4.096) == -32_768)
    }

    @Test(arguments: [0, 3, 6])
    func analogMuxRoutesTheAddressedChannel(_ address: Int) throws {
        var bench = Bench("analog_mux_cd4051")
        bench.supply(["vcc"], 5)
        bench.ground("gnd", "vee", "en")
        for channel in 0..<8 {
            bench.supply(["y\(channel)"], 0.25 * Double(channel + 1))
        }
        for (bit, pin) in ["s0", "s1", "s2"].enumerated() {
            if address & (1 << bit) != 0 {
                bench.supply([pin], 5)
            } else {
                bench.ground(pin)
            }
        }
        bench.resistor("z", 1_000_000)
        #expect(close(try bench.volts("z"), 0.25 * Double(address + 1), 0.005))
    }

    @Test func bidirectionalTVSClampsBothPolarities() throws {
        for sign in [1.0, -1.0] {
            var bench = Bench("tvs_diode_bidirectional")
            bench.ground("cathode")
            let surge = bench.supply([], 20 * sign)
            var document = bench.document
            let resistor = ComponentInstance(typeID: "resistor", label: "RS", position: GridPoint(x: 200, y: 0), properties: ["resistance": .double(100), "powerRating": .double(10)])
            document.components.append(resistor)
            document.wires.append(Wire(start: .componentPin(componentID: surge.id, pinID: "pos"), end: .componentPin(componentID: resistor.id, pinID: "a")))
            document.wires.append(Wire(start: .componentPin(componentID: resistor.id, pinID: "b"), end: .componentPin(componentID: bench.chip.id, pinID: "anode")))
            let snapshot = CircuitSimulator().solveDC(document: document)
            #expect(close(bench.volts("anode", in: snapshot), 6.87 * sign, 0.1))
        }
    }

    @Test func varistorIsOpenBelowItsClampVoltage() throws {
        var bench = Bench("varistor_mov")
        let source = bench.supply(["anode"], 12)
        bench.ground("cathode")
        let quiet = try bench.solve()
        #expect(abs(quiet.componentTelemetry[source.id]?.current ?? 1) < 1e-6)
    }

    @Test(arguments: [(1_000.0, 3_300.0, 5.289), (1_000.0, 1_000.0, 2.46)])
    func buckRegulatorHoldsFeedbackAtTheReference(_ lower: Double, _ upper: Double, _ expected: Double) throws {
        var bench = Bench("buck_lm2596_regulator")
        bench.supply(["in"], 12)
        bench.ground("gnd")
        bench.resistor("out", upper, to: "fb")
        bench.resistor("fb", lower)
        bench.resistor("out", 100)
        #expect(close(try bench.volts("out"), expected, 0.05))
    }

    @Test func boostRegulatorStepsUpAndDrawsMoreCurrent() throws {
        var bench = Bench("boost_mt3608_ic")
        let source = bench.supply(["in"], 3.7)
        bench.ground("gnd")
        bench.resistor("out", 19_000, to: "fb")
        bench.resistor("fb", 1_000)
        bench.resistor("out", 120)
        let snapshot = try bench.solve()
        #expect(close(bench.volts("out", in: snapshot), 12, 0.3))
        // 1.2 W out at 85 % efficiency is about 0.38 A from 3.7 V.
        #expect(close(snapshot.componentTelemetry[source.id]?.current ?? 0, 0.385, 0.03))
    }

    @Test func buckRegulatorTurnsOffWithEnableLow() throws {
        var bench = Bench("buck_lm2596_regulator")
        bench.supply(["in"], 12)
        bench.ground("gnd", "en", "fb")
        bench.resistor("out", 100)
        #expect(try bench.volts("out") < 0.01)
    }

    @Test func chargerDeliversTheProgrammedCurrent() throws {
        var bench = Bench("lipo_charger_tp4056")
        bench.supply(["in"], 5)
        bench.ground("gnd")
        bench.resistor("prog", 2_400)
        bench.resistor("chrg", 1_000, to: "in")
        bench.resistor("stdby", 1_000, to: "in")
        // A cell at 3.7 V.
        let cell = bench.supply(["bat"], 3.7)
        let snapshot = try bench.solve()
        #expect(close(snapshot.componentTelemetry[cell.id]?.current ?? 0, -0.5, 0.01))
        #expect(bench.volts("chrg", in: snapshot) < 1)
        #expect(bench.volts("stdby", in: snapshot) > 4)
    }

    @Test func chargerHoldsFourPointTwoVolts() throws {
        var bench = Bench("lipo_charger_tp4056")
        bench.supply(["in"], 5)
        bench.ground("gnd")
        bench.resistor("prog", 1_200)
        bench.resistor("bat", 1_000)
        #expect(close(try bench.volts("bat"), 4.2, 0.05))
    }

    @Test(arguments: [(3.3, 4.996), (0.0, 0.0)])
    func loadSwitchFollowsItsEnablePin(_ enable: Double, _ expected: Double) throws {
        var bench = Bench("load_switch_tps22919")
        bench.supply(["in"], 5)
        bench.ground("gnd")
        bench.supply(["on"], enable)
        bench.join("qod", "out")
        bench.resistor("out", 100)
        #expect(close(try bench.volts("out"), expected, 0.01))
    }

    @Test(arguments: [(3.3, 0.0, 1.0), (0.0, 3.3, -1.0), (3.3, 3.3, 0.0)])
    func hBridgeSetsPolarity(_ in1: Double, _ in2: Double, _ sign: Double) throws {
        var bench = Bench("hbridge_drv8833")
        bench.supply(["vm"], 9)
        bench.ground("gnd")
        bench.supply(["ain1"], in1)
        bench.supply(["ain2"], in2)
        bench.resistor("aout1", 100, to: "aout2")
        let snapshot = try bench.solve()
        let across = bench.volts("aout1", in: snapshot) - bench.volts("aout2", in: snapshot)
        #expect(close(across, 9 * sign, 0.1))
    }

    @Test func stepperDriverAdvancesOnRisingEdges() throws {
        var bench = Bench("stepper_driver_a4988")
        bench.supply(["vm"], 12)
        bench.ground("gnd")
        bench.supply(["dir"], 5)
        let clock = bench.supply(["step"], 0)
        bench.resistor("a1", 100, to: "a2")
        bench.resistor("b1", 100, to: "b2")
        var document = bench.document
        let index = try #require(document.components.firstIndex { $0.id == clock.id })
        let simulator = CircuitSimulator()
        var angles: [Double] = []
        var polarity: [[Bool]] = []
        // The first solution only reads the pins, so start with STEP low.
        _ = simulator.step(document: document, dt: 1e-3)
        for _ in 0..<4 {
            for level in [5.0, 0.0] {
                document.components[index].properties["voltage"] = .double(level)
                let snapshot = simulator.step(document: document, dt: 1e-3)
                if level == 0 {
                    angles.append(snapshot.componentTelemetry[bench.chip.id]?.servoAngle ?? -1)
                    polarity.append([bench.volts("a1", in: snapshot) > bench.volts("a2", in: snapshot), bench.volts("b1", in: snapshot) > bench.volts("b2", in: snapshot)])
                }
            }
        }
        #expect(angles.map { Int($0.rounded()) } == [135, 225, 315, 45])
        #expect(polarity == [[false, true], [false, false], [true, false], [true, true]])
    }

    @Test func microstepSelection() {
        #expect(A4988Model.divisions(ms1: false, ms2: false, ms3: false) == 1)
        #expect(A4988Model.divisions(ms1: true, ms2: true, ms3: true) == 16)
    }

    @Test func stepperMotorRotorFollowsItsCoils() throws {
        var bench = Bench("stepper_motor_nema17")
        let a = bench.supply(["a1"], 5)
        let b = bench.supply(["b1"], 0)
        bench.ground("a2", "b2")
        var document = bench.document
        let simulator = CircuitSimulator()
        func angle(_ va: Double, _ vb: Double) -> Double {
            for index in document.components.indices {
                if document.components[index].id == a.id {
                    document.components[index].properties["voltage"] = .double(va)
                } else if document.components[index].id == b.id {
                    document.components[index].properties["voltage"] = .double(vb)
                }
            }
            var snapshot = SimulationSnapshot.empty
            for _ in 0..<20 {
                snapshot = simulator.step(document: document, dt: 1e-3)
            }
            return snapshot.componentTelemetry[bench.chip.id]?.servoAngle ?? -1
        }
        let start = angle(5, 0)
        let next = angle(0, 5)
        // One full step is 1.8°.
        #expect(close(next - start, 1.8, 0.05))
    }

    @Test func solenoidPullsInAndKicksBack() throws {
        var bench = Bench("solenoid")
        let source = bench.supply(["a"], 12)
        bench.ground("b")
        bench.resistor("a", 1_000, to: "b")
        var document = bench.document
        let simulator = CircuitSimulator()
        var snapshot = SimulationSnapshot.empty
        for _ in 0..<50 {
            snapshot = simulator.step(document: document, dt: 1e-3)
        }
        #expect(snapshot.componentTelemetry[bench.chip.id]?.isActive == true)
        // Disconnect the supply: the coil current carries on through the resistor and reverses the voltage.
        document.wires.removeAll { wire in
            wire.start == .componentPin(componentID: source.id, pinID: "pos")
        }
        snapshot = simulator.step(document: document, dt: 1e-6)
        #expect(bench.volts("a", in: snapshot) < -100)
    }

    @Test(arguments: [(25.0, 0.75), (0.0, 0.5), (100.0, 1.5)])
    func temperatureSensorOutput(_ celsius: Double, _ expected: Double) throws {
        var bench = Bench("temp_sensor_tmp36", ["temperatureC": .double(celsius)])
        bench.supply(["vcc"], 5)
        bench.ground("gnd")
        bench.resistor("vout", 100_000)
        #expect(close(try bench.volts("vout"), expected, 0.002))
    }

    @Test(arguments: [(0.0, false), (2.0, true)])
    func motionSensorInterrupt(_ x: Double, _ moving: Bool) throws {
        var bench = Bench("imu_mpu6050", ["accelX": .double(x)])
        bench.supply(["vcc"], 3.3)
        bench.ground("gnd")
        bench.resistor("int", 10_000)
        #expect((try bench.volts("int") > 3) == moving)
    }

    @Test func environmentSensorDrawsSupplyCurrent() throws {
        var bench = Bench("env_sensor_bme280")
        bench.supply(["vcc"], 3.3)
        bench.ground("gnd")
        let snapshot = try bench.solve()
        #expect(snapshot.componentTelemetry[bench.chip.id]?.isActive == true)
        #expect(close(snapshot.componentTelemetry[bench.chip.id]?.current ?? 0, 0.00066, 0.0001))
    }

    @Test func encoderQuadratureSequence() throws {
        var bench = Bench("rotary_encoder_ec11")
        bench.ground("c")
        bench.supply([], 0)
        let supply = bench.supply([], 5)
        var document = bench.document
        for (index, pin) in ["a", "b"].enumerated() {
            let pull = ComponentInstance(typeID: "resistor", label: "PU\(index)", position: GridPoint(x: 300 + 20 * index, y: 0), properties: ["resistance": .double(10_000)])
            document.components.append(pull)
            document.wires.append(Wire(start: .componentPin(componentID: supply.id, pinID: "pos"), end: .componentPin(componentID: pull.id, pinID: "a")))
            document.wires.append(Wire(start: .componentPin(componentID: pull.id, pinID: "b"), end: .componentPin(componentID: bench.chip.id, pinID: pin)))
        }
        let chip = try #require(document.components.firstIndex { $0.id == bench.chip.id })
        let levels = (0..<5).map { step in
            document.components[chip].properties["position"] = .int(step)
            let snapshot = CircuitSimulator().solveDC(document: document)
            return [bench.volts("a", in: snapshot) > 2.5, bench.volts("b", in: snapshot) > 2.5]
        }
        #expect(levels == [[true, true], [false, true], [false, false], [true, false], [true, true]])
    }

    @Test func turningEncoderAdvancesWithTime() {
        #expect(EC11Model.contacts(quarterStep: -1) == (false, true))
        #expect(EC11Model.contacts(quarterStep: 2) == (true, true))
    }

    @Test(arguments: [(true, 0.0), (false, 5.0)])
    func hallSwitchPullsLowNearAMagnet(_ magnet: Bool, _ expected: Double) throws {
        var bench = Bench("hall_effect_sensor", ["magnetPresent": .bool(magnet)])
        bench.supply(["vcc"], 5)
        bench.ground("gnd")
        bench.resistor("out", 1_000_000, to: "vcc")
        #expect(close(try bench.volts("out"), expected, 0.1))
    }

    @Test func currentMonitorReadsTheShunt() throws {
        var bench = Bench("current_sensor_ina219")
        bench.supply(["vcc"], 3.3)
        bench.ground("gnd")
        bench.supply(["vinp"], 5)
        bench.resistor("vinm", 9.9)
        let reading = try #require(try bench.solve().componentTelemetry[bench.chip.id])
        #expect(close(reading.current, 0.5, 0.001))
        #expect(close(reading.voltageDrop, 0.05, 0.001))
        #expect(close(reading.power, 2.475, 0.01))
    }

    @Test(arguments: [(0.0, true), (5.0, false)])
    func canTransceiverDrivesTheBus(_ txd: Double, _ dominant: Bool) throws {
        var bench = Bench("can_transceiver_mcp2551")
        bench.supply(["vcc"], 5)
        bench.ground("gnd")
        bench.supply(["txd"], txd)
        bench.resistor("canh", 60, to: "canl")
        let snapshot = try bench.solve()
        let difference = bench.volts("canh", in: snapshot) - bench.volts("canl", in: snapshot)
        #expect((difference > 1.2) == dominant)
        #expect((bench.volts("rxd", in: snapshot) < 1) == dominant)
    }

    @Test(arguments: [0.0, 5.0])
    func rs485DriverAndReceiverAgree(_ di: Double) throws {
        var bench = Bench("rs485_max485")
        bench.supply(["vcc", "de"], 5)
        bench.ground("gnd", "re")
        bench.supply(["di"], di)
        bench.resistor("a", 120, to: "b")
        let snapshot = try bench.solve()
        let difference = bench.volts("a", in: snapshot) - bench.volts("b", in: snapshot)
        #expect(di > 2 ? difference > 1.5 : difference < -1.5)
        #expect(close(bench.volts("ro", in: snapshot), di, 0.2))
    }
}
