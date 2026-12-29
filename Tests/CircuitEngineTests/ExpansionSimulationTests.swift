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

private let supply = part("dc_voltage_source", "V1", x: 0, ["voltage": .double(5), "internalResistance": .double(0.001)])
private let ground = part("ground", "GND1", x: 20)

private func solve(_ components: [ComponentInstance], _ wires: [Wire]) -> SimulationSnapshot {
    CircuitSimulator().solveDC(document: CircuitDocument(components: components, wires: wires))
}

@Suite struct ExpansionSimulationTests {
    @Test func registryHasEveryExpansionModel() {
        let registry = SimulationStampRegistry()
        for descriptor in ExpansionBoardsSensorsPack().descriptors {
            #expect(registry.model(for: descriptor.simulationModelID) != nil, "\(descriptor.typeID)")
        }
    }

    @Test(arguments: [(0.0, 100_000.0), (100.0, 500.0)])
    func photoresistorFollowsLight(level: Double, ohms: Double) throws {
        let ldr = part("photoresistor", "LDR1", x: 40, ["lightLevel": .double(level)])
        let snapshot = solve([supply, ground, ldr], [
            wire(supply, "pos", ldr, "a"),
            wire(ldr, "b", supply, "neg"),
            wire(supply, "neg", ground, "gnd")
        ])
        let current = try #require(snapshot.componentTelemetry[ldr.id]).current
        #expect(abs(current - 5 / ohms) < 1e-6)
    }

    @Test func thermistorConductsMoreWhenHot() throws {
        func current(_ celsius: Double) throws -> Double {
            let sensor = part("thermistor_ntc", "TH1", x: 40, ["temperature": .double(celsius)])
            let snapshot = solve([supply, ground, sensor], [
                wire(supply, "pos", sensor, "a"),
                wire(sensor, "b", supply, "neg"),
                wire(supply, "neg", ground, "gnd")
            ])
            return try #require(snapshot.componentTelemetry[sensor.id]).current
        }
        #expect(abs(try current(25) - 0.0005) < 1e-6)
        #expect(try current(80) > current(0))
    }

    @Test(arguments: [(2.5, false), (5.0, true)])
    func relaySwitchesAboveThreeVolts(volts: Double, energized: Bool) throws {
        let drive = part("dc_voltage_source", "V2", x: 0, ["voltage": .double(volts), "internalResistance": .double(0.001)])
        let relay = part("relay_spdt", "K1", x: 40)
        let load = part("resistor", "R1", x: 60, ["resistance": .double(1_000)])
        let meterSupply = part("dc_voltage_source", "V3", x: 80, ["voltage": .double(5), "internalResistance": .double(0.001)])
        let snapshot = solve([drive, meterSupply, ground, relay, load], [
            wire(drive, "pos", relay, "coil1"),
            wire(relay, "coil2", drive, "neg"),
            wire(meterSupply, "pos", relay, "com"),
            wire(relay, "no", load, "a"),
            wire(load, "b", meterSupply, "neg"),
            wire(drive, "neg", ground, "gnd"),
            wire(meterSupply, "neg", ground, "gnd")
        ])
        let loadCurrent = try #require(snapshot.componentTelemetry[load.id]).current
        #expect(snapshot.componentTelemetry[relay.id]?.isActive == energized)
        #expect(energized ? abs(loadCurrent - 0.005) < 1e-5 : abs(loadCurrent) < 1e-6)
    }

    @Test(arguments: [("ground", 0.0), ("supply", 180.0)])
    func servoAngleFollowsSignalLevel(signal: String, angle: Double) throws {
        let servo = part("servo_motor", "SRV1", x: 40)
        let snapshot = solve([supply, ground, servo], [
            wire(supply, "pos", servo, "vcc"),
            wire(servo, "gnd", supply, "neg"),
            wire(supply, "neg", ground, "gnd"),
            signal == "supply" ? wire(supply, "pos", servo, "signal") : wire(supply, "neg", servo, "signal")
        ])
        let reading = try #require(snapshot.componentTelemetry[servo.id])
        #expect(abs(reading.servoAngle - angle) < 0.5)
    }

    @Test(arguments: [(false, false, true), (false, true, true), (true, false, true), (true, true, false)])
    func nandTruthTable(a: Bool, b: Bool, out: Bool) throws {
        let gate = part("ic_74hc00", "U1", x: 40)
        let snapshot = solve([supply, ground, gate], [
            wire(supply, "pos", gate, "vcc"),
            wire(gate, "gnd", supply, "neg"),
            wire(supply, "neg", ground, "gnd"),
            wire(gate, "1a", supply, a ? "pos" : "neg"),
            wire(gate, "1b", supply, b ? "pos" : "neg")
        ])
        let voltage = try #require(snapshot.componentTelemetry[gate.id]?.pinVoltages["1y"])
        #expect(snapshot.isConverged)
        #expect(abs(voltage - (out ? 5 : 0)) < 0.01)
    }

    @Test func crossCoupledNandsSettle() throws {
        let gate = part("ic_74hc00", "U1", x: 40)
        let snapshot = solve([supply, ground, gate], [
            wire(supply, "pos", gate, "vcc"),
            wire(gate, "gnd", supply, "neg"),
            wire(supply, "neg", ground, "gnd"),
            wire(gate, "1a", supply, "pos"),
            wire(gate, "2b", supply, "pos"),
            wire(gate, "1y", gate, "2a"),
            wire(gate, "2y", gate, "1b")
        ])
        let q = try #require(snapshot.componentTelemetry[gate.id]?.pinVoltages["1y"])
        let notQ = try #require(snapshot.componentTelemetry[gate.id]?.pinVoltages["2y"])
        #expect(snapshot.isConverged)
        #expect(abs(q - notQ) > 4)
    }

    @Test(arguments: [("gnd", 5.0), ("vcc", 0.0)])
    func inverterInverts(input: String, output: Double) throws {
        let inverter = part("ic_74hc04", "U1", x: 40)
        let snapshot = solve([supply, ground, inverter], [
            wire(supply, "pos", inverter, "vcc"),
            wire(inverter, "gnd", supply, "neg"),
            wire(supply, "neg", ground, "gnd"),
            wire(inverter, "6a", inverter, input)
        ])
        let voltage = try #require(snapshot.componentTelemetry[inverter.id]?.pinVoltages["6y"])
        #expect(abs(voltage - output) < 0.01)
    }

    @Test(arguments: [("arduino_uno_r3", "d7", 5.0), ("esp32_devkit", "gpio4", 3.3)])
    func boardDrivesLogicHigh(type: String, pin: String, volts: Double) throws {
        let board = part(type, "B1", x: 40, ["mode_\(pin)": .string("HIGH")])
        let load = part("resistor", "R1", x: 80, ["resistance": .double(10_000)])
        let ground = try #require(ComponentCatalog.shared.descriptor(for: type)?.pins.first { $0.role == .ground })
        let snapshot = solve([board, load], [
            wire(board, pin, load, "a"),
            wire(load, "b", board, ground.id)
        ])
        let drop = try #require(snapshot.componentTelemetry[load.id]).voltageDrop
        #expect(abs(drop - volts) < 0.05)
    }
}
