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

/// A supply, a series part and a resistive load to ground.
private struct Series {
    var supply: ComponentInstance
    var element: ComponentInstance
    var load: ComponentInstance
    let zero = part("ground", "GND", x: 90)
    let pins: (String, String)

    init(volts: Double, element: ComponentInstance, pins: (String, String) = ("a", "b"), ohms: Double) {
        supply = part("dc_voltage_source", "V1", x: 0, ["voltage": .double(volts), "internalResistance": .double(0.001)])
        self.element = element
        self.pins = pins
        load = part("resistor", "RL", x: 60, ["resistance": .double(ohms), "powerRating": .double(1_000)])
    }

    var document: CircuitDocument {
        CircuitDocument(components: [supply, element, load, zero], wires: [
            wire(supply, "pos", element, pins.0), wire(element, pins.1, load, "a"),
            wire(load, "b", zero, "gnd"), wire(supply, "neg", zero, "gnd")
        ])
    }
}

private func resistorAcross(volts: Double, ohms: Double) -> (document: CircuitDocument, resistor: ComponentInstance) {
    let supply = part("dc_voltage_source", "V1", x: 0, ["voltage": .double(volts), "internalResistance": .double(0.001)])
    let resistor = part("resistor", "R1", x: 20, ["resistance": .double(ohms)])
    let zero = part("ground", "GND", x: 40)
    let document = CircuitDocument(components: [supply, resistor, zero], wires: [
        wire(supply, "pos", resistor, "a"), wire(resistor, "b", zero, "gnd"), wire(supply, "neg", zero, "gnd")
    ])
    return (document, resistor)
}

/// A 7805 fed with 20 V, delivering 0.4 A: 6 W into a 50 K/W package.
private struct HotRegulator {
    let supply = part("dc_voltage_source", "V1", x: 0, ["voltage": .double(20), "internalResistance": .double(0.001)])
    let regulator = part("regulator_lm7805", "U1", x: 20)
    var load = part("resistor", "RL", x: 40, ["resistance": .double(12.5), "powerRating": .double(10)])
    let zero = part("ground", "GND", x: 60)

    var document: CircuitDocument {
        CircuitDocument(components: [supply, regulator, load, zero], wires: [
            wire(supply, "pos", regulator, "in"), wire(regulator, "out", load, "a"), wire(load, "b", zero, "gnd"),
            wire(regulator, "gnd", zero, "gnd"), wire(supply, "neg", zero, "gnd")
        ])
    }
}

private let quarterWatt = ThermalProfile(thermalResistance: 200, timeConstant: 5, maximumTemperatureC: 155, maximumPower: 0.25)

@Suite struct ThermalPhysicsTests {
    @Test func firstOrderHeatingCurve() {
        var temperature = 25.0
        for _ in 0..<50 {
            temperature = ThermalPhysicsEngine.advance(temperatureC: temperature, power: 0.25, dt: 0.1, profile: quarterWatt)
        }
        // One time constant covers 1 − 1/e of the 50 K rise.
        #expect(abs(temperature - (25 + 50 * (1 - exp(-1.0)))) < 1e-9)
    }

    @Test func coolingReturnsToAmbient() {
        let cooled = ThermalPhysicsEngine.advance(temperatureC: 125, power: 0, dt: 100, profile: quarterWatt, ambientC: 40)
        #expect(abs(cooled - 40) < 1e-6)
    }

    @Test func shutdownHasHysteresis() {
        let profile = ThermalProfile(thermalResistance: 50, timeConstant: 8, maximumTemperatureC: 150, shutdownTemperatureC: 150)
        #expect(!ThermalPhysicsEngine.isShutDown(temperatureC: 149, wasShutDown: false, profile: profile))
        #expect(ThermalPhysicsEngine.isShutDown(temperatureC: 150, wasShutDown: false, profile: profile))
        #expect(ThermalPhysicsEngine.isShutDown(temperatureC: 140, wasShutDown: true, profile: profile))
        #expect(!ThermalPhysicsEngine.isShutDown(temperatureC: 130, wasShutDown: true, profile: profile))
    }

    @Test func stateThresholds() {
        func state(_ temperature: Double, _ power: Double) -> ComponentFailureState {
            ThermalPhysicsEngine.state(temperatureC: temperature, stress: ThermalStress(power: power), profile: quarterWatt)
        }
        #expect(state(25, 0.1) == .nominal)
        #expect(state(25, 0.22) == .warm)
        #expect(state(70, 0.1) == .warm)
        #expect(state(25, 0.3) == .overloaded)
        #expect(state(160, 0.1) == .overloaded)
        #expect(ComponentFailureState.nominal < .warm)
        #expect(ComponentFailureState.thermalShutdown < .blown)
    }

    @Test func resistorWarmsOverTime() throws {
        let circuit = resistorAcross(volts: 5, ohms: 100)
        let simulator = CircuitSimulator()
        let first = simulator.step(document: circuit.document, dt: 1)
        var last = first
        for _ in 0..<40 {
            last = simulator.step(document: circuit.document, dt: 1)
        }
        let early = try #require(first.componentTemperaturesC[circuit.resistor.id])
        let late = try #require(last.componentTemperaturesC[circuit.resistor.id])
        #expect(early > 25 && early < late)
        // 0.25 W × 200 K/W above 25 °C.
        #expect(abs(late - 75) < 0.5)
    }

    @Test func quarterWattResistorOverload() throws {
        let circuit = resistorAcross(volts: 10, ohms: 100)
        let snapshot = CircuitSimulator().solveDC(document: circuit.document)
        #expect(snapshot.componentFailureStates[circuit.resistor.id] == .overloaded)
        #expect(abs(try #require(snapshot.componentTemperaturesC[circuit.resistor.id]) - 225) < 1)
    }

    @Test func ambientTemperatureIsAnOption() throws {
        let circuit = resistorAcross(volts: 1, ohms: 1_000)
        let snapshot = CircuitSimulator(options: SimulationOptions(ambientTemperatureC: 60)).solveDC(document: circuit.document)
        #expect(abs(try #require(snapshot.componentTemperaturesC[circuit.resistor.id]) - 60.2) < 0.01)
    }

    @Test func resetCoolsEverything() throws {
        let circuit = resistorAcross(volts: 5, ohms: 100)
        let simulator = CircuitSimulator()
        for _ in 0..<20 {
            _ = simulator.step(document: circuit.document, dt: 1)
        }
        simulator.reset()
        let snapshot = simulator.step(document: circuit.document, dt: 0.001)
        #expect(try #require(snapshot.componentTemperaturesC[circuit.resistor.id]) < 25.1)
    }

    @Test func fuseSurvivesABriefSmallOverload() throws {
        let fuse = part("fuse", "F1", x: 20, ["maxCurrent": .double(0.5), "meltingI2t": .double(0.1)])
        let circuit = Series(volts: 6, element: fuse, ohms: 10)
        let simulator = CircuitSimulator()
        // 0.6 A passes 0.11 A²s a second above the rating, so it takes about 0.9 s to melt.
        let early = simulator.step(document: circuit.document, dt: 0.2)
        #expect(early.componentTelemetry[fuse.id]?.isBlown == false)
        #expect(early.componentFailureStates[fuse.id] == .overloaded)
        var last = early
        for _ in 0..<6 {
            last = simulator.step(document: circuit.document, dt: 0.2)
        }
        #expect(last.componentTelemetry[fuse.id]?.isBlown == true)
    }

    @Test func blownFuseOpensTheCircuitUntilReset() throws {
        let fuse = part("fuse", "F1", x: 20, ["maxCurrent": .double(0.1)])
        var circuit = Series(volts: 10, element: fuse, ohms: 10)
        let simulator = CircuitSimulator()
        let blown = simulator.step(document: circuit.document)
        #expect(blown.componentFailureStates[fuse.id] == .blown)
        #expect(abs(blown.componentTelemetry[circuit.load.id]?.current ?? 1) < 1e-6)
        circuit.load.properties["resistance"] = .double(10_000)
        #expect(simulator.step(document: circuit.document).componentFailureStates[fuse.id] == .blown)
        simulator.reset()
        #expect(simulator.step(document: circuit.document).componentFailureStates[fuse.id] == .nominal)
    }

    @Test(arguments: ["polyfuse_ptc", "fuse_ptc"])
    func polyfuseTripsAndRecoversAsItCools(_ type: String) {
        let fuse = part(type, "F1", x: 20, ["tripCurrent": .double(0.5), "thermalTime": .double(0.05)])
        let circuit = Series(volts: 10, element: fuse, ohms: 10)
        let simulator = CircuitSimulator()
        var snapshot = SimulationSnapshot.empty
        for _ in 0..<20 {
            snapshot = simulator.step(document: circuit.document, dt: 0.01)
        }
        #expect(snapshot.componentFailureStates[fuse.id] == .thermalShutdown)
        #expect((snapshot.componentTelemetry[circuit.load.id]?.current ?? 1) < 0.02)

        var off = circuit
        off.supply.properties["voltage"] = .double(0)
        for _ in 0..<40 {
            snapshot = simulator.step(document: off.document, dt: 0.01)
        }
        #expect(snapshot.componentFailureStates[fuse.id] == .nominal)
    }

    @Test func regulatorShutsDownAtOneHundredAndFifty() throws {
        let circuit = HotRegulator()
        let simulator = CircuitSimulator()
        var snapshot = simulator.step(document: circuit.document, dt: 0.5)
        #expect(snapshot.componentFailureStates[circuit.regulator.id] != .thermalShutdown)
        var hottest = 0.0
        var didShutDown = false
        for _ in 0..<60 where !didShutDown {
            snapshot = simulator.step(document: circuit.document, dt: 0.5)
            hottest = max(hottest, snapshot.componentTemperaturesC[circuit.regulator.id] ?? 0)
            didShutDown = snapshot.componentFailureStates[circuit.regulator.id] == .thermalShutdown
        }
        #expect(didShutDown)
        #expect(hottest >= 150 && hottest < 165)
        #expect(snapshot.diagnostics.contains { $0.message.contains("shut down") })
        // The next step has the output open.
        snapshot = simulator.step(document: circuit.document, dt: 0.1)
        #expect((snapshot.componentTelemetry[circuit.load.id]?.current ?? 1) < 1e-4)
    }

    @Test func regulatorRestartsAfterCooling() {
        let circuit = HotRegulator()
        let simulator = CircuitSimulator()
        var wasOff = false
        var restarted = false
        for _ in 0..<200 where !restarted {
            let snapshot = simulator.step(document: circuit.document, dt: 0.5)
            let isOff = snapshot.componentFailureStates[circuit.regulator.id] == .thermalShutdown
            restarted = wasOff && !isOff
            wasOff = wasOff || isOff
        }
        #expect(wasOff && restarted)
    }

    @Test func dcOperatingPointReportsAShutdownWithoutChangingTheCircuit() {
        let circuit = HotRegulator()
        let snapshot = CircuitSimulator().solveDC(document: circuit.document)
        #expect(snapshot.componentFailureStates[circuit.regulator.id] == .thermalShutdown)
        #expect(abs((snapshot.componentTelemetry[circuit.load.id]?.current ?? 0) - 0.4) < 0.01)
    }

    @Test func overdrivenLEDAndReversedElectrolytic() {
        let led = part("led_red", "D1", x: 20)
        let bright = Series(volts: 9, element: led, pins: ("anode", "cathode"), ohms: 10)
        #expect(CircuitSimulator().solveDC(document: bright.document).componentFailureStates[led.id] == .overloaded)

        let capacitor = part("capacitor_electrolytic", "C1", x: 20)
        let reversed = Series(volts: 9, element: capacitor, pins: ("neg", "pos"), ohms: 1_000)
        #expect(CircuitSimulator().solveDC(document: reversed.document).componentFailureStates[capacitor.id] == .overloaded)
    }

    @Test func transistorSafeOperatingArea() {
        let transistor = part("npn_bjt", "Q1", x: 20)
        let supply = part("dc_voltage_source", "V1", x: 0, ["voltage": .double(60)])
        let zero = part("ground", "GND", x: 60)
        let document = CircuitDocument(components: [supply, transistor, zero], wires: [
            wire(supply, "pos", transistor, "collector"), wire(transistor, "emitter", zero, "gnd"),
            wire(transistor, "base", zero, "gnd"), wire(supply, "neg", zero, "gnd")
        ])
        // Off, but with more than its 40 V across it.
        #expect(CircuitSimulator().solveDC(document: document).componentFailureStates[transistor.id] == .overloaded)
    }

    @Test func telemetryTypesAreCodable() throws {
        let states: [UUID: ComponentFailureState] = [UUID(): .blown, UUID(): .warm]
        let data = try JSONEncoder().encode(states)
        #expect(try JSONDecoder().decode([UUID: ComponentFailureState].self, from: data) == states)
        let profile = try JSONDecoder().decode(ThermalProfile.self, from: JSONEncoder().encode(quarterWatt))
        #expect(profile == quarterWatt)
    }
}

@Suite struct ThermalReadoutTests {
    @Test func labelsOnlyWhatASnapshotKnows() {
        let hot = UUID()
        var snapshot = SimulationSnapshot.empty
        snapshot.componentTemperaturesC = [hot: 151.6]
        snapshot.componentFailureStates = [hot: .thermalShutdown]
        #expect(snapshot.temperatureLabel(for: hot) == "152 °C")
        #expect(snapshot.failureLabel(for: hot) == "Thermal Shutdown")
        #expect(snapshot.temperatureLabel(for: UUID()) == nil)
        #expect(ComponentFailureState.allCases.map(\.warningLabel) == [nil, nil, "Overloaded", "Thermal Shutdown", "Blown Fuse"])
    }
}
