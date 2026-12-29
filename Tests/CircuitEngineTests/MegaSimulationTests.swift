import Foundation
import Testing
import CircuitCore
@testable import CircuitEngine

private func part(_ type: String, _ label: String, x: Int, _ properties: [String: PropertyValue] = [:]) -> ComponentInstance {
    ComponentInstance(typeID: type, label: label, position: GridPoint(x: x, y: 0), properties: properties)
}

private func wire(_ a: ComponentInstance, _ aPin: String, _ b: ComponentInstance, _ bPin: String) -> Wire {
    Wire(start: .componentPin(componentID: a.id, pinID: aPin), end: .componentPin(componentID: b.id, pinID: bPin))
}

private func dc(_ label: String, _ volts: Double, x: Int) -> ComponentInstance {
    part("dc_voltage_source", label, x: x, ["voltage": .double(volts), "internalResistance": .double(0.001)])
}

private func resistor(_ label: String, _ ohms: Double, x: Int) -> ComponentInstance {
    part("resistor", label, x: x, ["resistance": .double(ohms)])
}

private let ground = part("ground", "GND1", x: 200)

private func solve(_ components: [ComponentInstance], _ wires: [Wire]) -> SimulationSnapshot {
    CircuitSimulator().solveDC(document: CircuitDocument(components: components, wires: wires))
}

private func volts(_ snapshot: SimulationSnapshot, _ component: ComponentInstance, _ pin: String) throws -> Double {
    try #require(snapshot.componentTelemetry[component.id]?.pinVoltages[pin])
}

@Suite struct MegaSimulationTests {
    @Test func registryHasEveryMegaModel() {
        let registry = SimulationStampRegistry()
        for descriptor in MegaComponentPack().descriptors {
            #expect(registry.model(for: descriptor.simulationModelID) != nil, "\(descriptor.typeID)")
        }
    }

    @Test(arguments: [
        ("regulator_lm7805", 9.0, 5.0),
        ("regulator_lm7805", 7.0, 5.0),
        ("regulator_lm7805", 6.0, 4.0),
        ("regulator_ams1117_33", 4.3, 3.3),
        ("regulator_ams1117_33", 12.0, 3.3)
    ])
    func regulatorsHoldTheirOutput(type: String, input: Double, output: Double) throws {
        let supply = dc("V1", input, x: 0)
        let regulator = part(type, "REG1", x: 20)
        let load = resistor("R1", 100, x: 40)
        let snapshot = solve([supply, ground, regulator, load], [
            wire(supply, "pos", regulator, "in"),
            wire(regulator, "gnd", supply, "neg"),
            wire(regulator, "out", load, "a"),
            wire(load, "b", supply, "neg"),
            wire(supply, "neg", ground, "gnd")
        ])
        #expect(snapshot.isConverged)
        #expect(abs(try volts(snapshot, regulator, "out") - output) < 0.01)

        let current = output / 100
        let reading = try #require(snapshot.componentTelemetry[regulator.id])
        #expect(abs(reading.current - current) < 1e-4)
        #expect(abs(reading.power - (input - output) * current) < 1e-3)

        // The supply carries the load current plus the quiescent current.
        let delivered = try #require(snapshot.componentTelemetry[supply.id]).current
        #expect(abs(delivered - (current + input / 2_000)) < 1e-4)
    }

    @Test func regulatorDoesNotSinkABackfedOutput() throws {
        let supply = dc("V1", 9, x: 0)
        let backfeed = dc("V2", 6, x: 20)
        let regulator = part("regulator_lm7805", "REG1", x: 40)
        let series = resistor("R1", 100, x: 60)
        let snapshot = solve([supply, backfeed, ground, regulator, series], [
            wire(supply, "pos", regulator, "in"),
            wire(regulator, "gnd", supply, "neg"),
            wire(backfeed, "pos", series, "a"),
            wire(series, "b", regulator, "out"),
            wire(backfeed, "neg", supply, "neg"),
            wire(supply, "neg", ground, "gnd")
        ])
        #expect(snapshot.isConverged)
        #expect(abs(try volts(snapshot, regulator, "out") - 6) < 0.01)
    }

    @Test(arguments: [-40.0, 0.0, 25.0, 125.0])
    func tmp36FollowsTemperature(celsius: Double) throws {
        let supply = dc("V1", 5, x: 0)
        let sensor = part("sensor_tmp36", "TMP1", x: 20, ["temperatureC": .double(celsius)])
        let snapshot = solve([supply, ground, sensor], [
            wire(supply, "pos", sensor, "vcc"),
            wire(sensor, "gnd", supply, "neg"),
            wire(supply, "neg", ground, "gnd")
        ])
        #expect(abs(try volts(snapshot, sensor, "vout") - (0.5 + 0.01 * celsius)) < 0.005)
    }

    @Test(arguments: [(0.0, 0.0), (0.25, 0.8), (0.5, 0.5), (1.0, 0.0)])
    func joystickDividersFollowBothAxes(x: Double, y: Double) throws {
        let supply = dc("V1", 5, x: 0)
        let stick = part("joystick_2axis", "JOY1", x: 20, ["xAxis": .double(x), "yAxis": .double(y)])
        let snapshot = solve([supply, ground, stick], [
            wire(supply, "pos", stick, "vcc"),
            wire(stick, "gnd", supply, "neg"),
            wire(supply, "neg", ground, "gnd")
        ])
        #expect(abs(try volts(snapshot, stick, "vrx") - 5 * x) < 0.01)
        #expect(abs(try volts(snapshot, stick, "vry") - 5 * y) < 0.01)
    }

    @Test(arguments: [0.0, 0.25, 0.5, 1.0])
    func solarPanelScalesWithSunlight(sunlight: Double) throws {
        let panel = part("solar_cell", "PV1", x: 0, ["sunlight": .double(sunlight)])
        let load = resistor("R1", 1e6, x: 20)
        let snapshot = solve([panel, ground, load], [
            wire(panel, "pos", load, "a"),
            wire(load, "b", panel, "neg"),
            wire(panel, "neg", ground, "gnd")
        ])
        #expect(abs(try volts(snapshot, panel, "pos") - 6 * sunlight) < 0.02)
    }

    @Test(arguments: [(false, 5.0), (true, 0.0)])
    func optocouplerIsolatesAndSwitches(ledOn: Bool, output: Double) throws {
        let drive = dc("V1", 5, x: 0)
        let supply = dc("V2", 5, x: 20)
        let coupler = part("optocoupler_pc817", "OC1", x: 40)
        let ledResistor = resistor("R1", 330, x: 60)
        let pullUp = resistor("R2", 10_000, x: 80)
        let isolatedGround = part("ground", "GND2", x: 220)
        // The LED side shares no wire with the output side or its ground.
        let snapshot = solve([drive, supply, coupler, ledResistor, pullUp, isolatedGround], [
            wire(drive, "pos", ledResistor, "a"),
            wire(ledResistor, "b", coupler, ledOn ? "anode" : "cathode"),
            wire(coupler, "cathode", drive, "neg"),
            wire(supply, "pos", pullUp, "a"),
            wire(pullUp, "b", coupler, "collector"),
            wire(coupler, "emitter", supply, "neg"),
            wire(supply, "neg", isolatedGround, "gnd")
        ])
        #expect(snapshot.isConverged)
        let drop = try volts(snapshot, coupler, "collector") - volts(snapshot, coupler, "emitter")
        #expect(ledOn ? drop < 0.3 : abs(drop - output) < 0.01)
    }

    @Test(arguments: [(true, false, 6.4), (false, true, -6.4), (false, false, 0.0)])
    func hBridgeSetsMotorPolarity(in1: Bool, in2: Bool, across: Double) throws {
        let logic = dc("V1", 5, x: 0)
        let power = dc("V2", 9, x: 20)
        let driver = part("ic_l293d", "U1", x: 40)
        let motor = part("dc_motor", "M1", x: 60, ["resistance": .double(100)])
        let snapshot = solve([logic, power, ground, driver, motor], [
            wire(logic, "pos", driver, "vcc1"),
            wire(logic, "pos", driver, "en1"),
            wire(power, "pos", driver, "vcc2"),
            wire(logic, "neg", power, "neg"),
            wire(power, "neg", driver, "gnd3"),
            wire(logic, "neg", ground, "gnd"),
            wire(driver, "in1", logic, in1 ? "pos" : "neg"),
            wire(driver, "in2", logic, in2 ? "pos" : "neg"),
            wire(driver, "out1", motor, "pos"),
            wire(driver, "out2", motor, "neg")
        ])
        #expect(snapshot.isConverged)
        let difference = try volts(snapshot, driver, "out1") - volts(snapshot, driver, "out2")
        #expect(abs(difference - across) < 0.2)
    }

    @Test func barGraphLightsOnlyDrivenSegments() throws {
        let supply = dc("V1", 5, x: 0)
        let bar = part("led_bar_graph", "BAR1", x: 20)
        let first = resistor("R1", 330, x: 40)
        let seventh = resistor("R2", 330, x: 60)
        let snapshot = solve([supply, ground, bar, first, seventh], [
            wire(supply, "pos", first, "a"),
            wire(first, "b", bar, "a1"),
            wire(bar, "k1", supply, "neg"),
            wire(supply, "pos", seventh, "a"),
            wire(seventh, "b", bar, "a7"),
            wire(bar, "k7", supply, "neg"),
            wire(supply, "neg", ground, "gnd")
        ])
        let segments = try #require(snapshot.componentTelemetry[bar.id]).segmentBrightness
        for index in 1...10 {
            let brightness = segments["\(index)"] ?? 0
            #expect(index == 1 || index == 7 ? brightness > 0.3 : brightness < 0.01, "segment \(index)")
        }
    }

    @Test(arguments: [("lv1", "hv1", 0.0, 0.0), ("lv1", "hv1", 3.3, 5.0), ("hv2", "lv2", 0.0, 0.0), ("hv2", "lv2", 5.0, 3.3)])
    func levelShifterTranslatesBothWays(input: String, output: String, drive: Double, expected: Double) throws {
        let low = dc("V1", 3.3, x: 0)
        let high = dc("V2", 5, x: 20)
        let signal = dc("V3", drive, x: 40)
        let shifter = part("level_shifter_4ch", "LS1", x: 60)
        let snapshot = solve([low, high, signal, ground, shifter], [
            wire(low, "pos", shifter, "lv"),
            wire(high, "pos", shifter, "hv"),
            wire(low, "neg", shifter, "gnd1"),
            wire(high, "neg", shifter, "gnd2"),
            wire(signal, "neg", low, "neg"),
            wire(high, "neg", low, "neg"),
            wire(signal, "pos", shifter, input),
            wire(low, "neg", ground, "gnd")
        ])
        #expect(snapshot.isConverged)
        #expect(abs(try volts(snapshot, shifter, output) - expected) < 0.1)
    }

    @Test(arguments: [(1, 0.0, 5.0), (2, 0.0, 0.0), (3, 5.0, 0.0), (4, 5.0, 5.0)])
    func encoderStepsThroughQuadrature(step: Int, clk: Double, dt: Double) throws {
        let supply = dc("V1", 5, x: 0)
        let encoder = part("rotary_encoder", "ENC1", x: 20, ["position": .int(step)])
        let snapshot = solve([supply, ground, encoder], [
            wire(supply, "pos", encoder, "vcc"),
            wire(encoder, "gnd", supply, "neg"),
            wire(supply, "neg", ground, "gnd")
        ])
        #expect(abs(try volts(snapshot, encoder, "clk") - clk) < 0.01)
        #expect(abs(try volts(snapshot, encoder, "dt") - dt) < 0.01)
    }

    @Test(arguments: [(false, 0.0), (true, 3.3)])
    func motionSensorDrivesItsOutput(motion: Bool, output: Double) throws {
        let supply = dc("V1", 5, x: 0)
        let sensor = part("sensor_pir", "PIR1", x: 20, ["motionDetected": .bool(motion)])
        let snapshot = solve([supply, ground, sensor], [
            wire(supply, "pos", sensor, "vcc"),
            wire(sensor, "gnd", supply, "neg"),
            wire(supply, "neg", ground, "gnd")
        ])
        #expect(abs(try volts(snapshot, sensor, "out") - output) < 0.01)
    }

    @Test func stepperReportsTheEnergizedCoil() throws {
        let supply = dc("V1", 5, x: 0)
        let motor = part("stepper_28byj48", "STP1", x: 20)
        let snapshot = solve([supply, ground, motor], [
            wire(supply, "pos", motor, "com"),
            wire(motor, "in2", supply, "neg"),
            wire(supply, "neg", ground, "gnd")
        ])
        let reading = try #require(snapshot.componentTelemetry[motor.id])
        #expect(reading.isActive)
        #expect(abs(reading.servoAngle - 90) < 0.5)
    }

    @Test func speakerSoundsOnlyWithAChangingSignal() throws {
        func isSounding(_ source: ComponentInstance) throws -> Bool {
            let speaker = part("speaker_8ohm", "SPK1", x: 20)
            let document = CircuitDocument(components: [source, ground, speaker], wires: [
                wire(source, "pos", speaker, "pos"),
                wire(speaker, "neg", source, "neg"),
                wire(source, "neg", ground, "gnd")
            ])
            let simulator = CircuitSimulator()
            var snapshot = SimulationSnapshot.empty
            for _ in 0..<30 {
                snapshot = simulator.step(document: document)
            }
            return try #require(snapshot.componentTelemetry[speaker.id]).isActive
        }
        #expect(try isSounding(part("function_generator", "FG1", x: 0, ["frequency": .double(5)])))
        #expect(try !isSounding(dc("V1", 1, x: 0)))
    }
}
