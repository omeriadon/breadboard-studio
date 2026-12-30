import Foundation
import Testing
import CircuitCore
@testable import CircuitEngine

private func part(_ type: String, _ label: String, x: Int, y: Int = 0, _ properties: [String: PropertyValue] = [:]) -> ComponentInstance {
    ComponentInstance(typeID: type, label: label, position: GridPoint(x: x, y: y), properties: properties)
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

private func ground() -> ComponentInstance {
    part("ground", "GND1", x: 900)
}

private func label(_ name: String, on component: ComponentInstance, _ pinID: String, style: NetLabelStyle = .local) -> NetLabel {
    let pin = ComponentCatalog.shared.descriptor(for: component.typeID)!.pins.first { $0.id == pinID }!
    return NetLabel(name: name, position: component.worldPosition(for: pin), style: style)
}

private func solve(_ components: [ComponentInstance], _ wires: [Wire]) -> SimulationSnapshot {
    CircuitSimulator().solveDC(document: CircuitDocument(components: components, wires: wires))
}

private func voltage(_ snapshot: SimulationSnapshot, _ component: ComponentInstance, _ pin: String) -> Double {
    snapshot.componentTelemetry[component.id]?.pinVoltages[pin] ?? .nan
}

/// A 5 V supply feeding a 1 kΩ over 4 kΩ divider.
private struct Divider {
    let supply = dc("V1", 5, x: 0)
    let top = resistor("R1", 1_000, x: 20)
    let bottom = resistor("R2", 4_000, x: 40)
    let zero = ground()

    var document: CircuitDocument {
        CircuitDocument(
            components: [supply, top, bottom, zero],
            wires: [
                wire(supply, "pos", top, "a"), wire(top, "b", bottom, "a"),
                wire(bottom, "b", zero, "gnd"), wire(supply, "neg", zero, "gnd")
            ]
        )
    }
}

@Suite struct NetLabelSimulationTests {
    @Test func labelsJoinDistantPartsWithoutWires() {
        let supply = dc("V1", 5, x: 0)
        let load = resistor("R1", 1_000, x: 200)
        let document = CircuitDocument(
            components: [supply, load],
            netLabels: [
                label("VCC", on: supply, "pos", style: .globalPower), label("VCC", on: load, "a", style: .globalPower),
                label("GND", on: supply, "neg", style: .ground), label("GND", on: load, "b", style: .ground)
            ]
        )
        let snapshot = CircuitSimulator().solveDC(document: document)
        #expect(abs(voltage(snapshot, load, "a") - 5) < 0.001)
        #expect(abs((snapshot.componentTelemetry[load.id]?.current ?? 0) - 0.005) < 1e-6)
        let messages = CircuitLinter.lint(document: document, snapshot: snapshot).map(\.message)
        #expect(!messages.contains { $0.contains("Net label") })
        #expect(CircuitSimulator.electricalNets(document: document).contains { $0.name == "VCC" })
    }

    @Test func editingALabelRebuildsTheCachedNetlist() {
        let supply = dc("V1", 5, x: 0)
        let load = resistor("R1", 1_000, x: 200)
        let zero = ground()
        var document = CircuitDocument(
            components: [supply, load, zero],
            wires: [wire(supply, "neg", zero, "gnd"), wire(load, "b", zero, "gnd")],
            netLabels: [label("VCC", on: supply, "pos"), label("VCC", on: load, "a")]
        )
        let simulator = CircuitSimulator()
        #expect(voltage(simulator.step(document: document), load, "a") > 4.9)
        document.netLabels[1].name = "OTHER"
        #expect(voltage(simulator.step(document: document), load, "a") < 0.1)
    }

    @Test func linterFlagsSingleAndMistypedNames() {
        let first = resistor("R1", 100, x: 0)
        let second = resistor("R2", 100, x: 20)
        let document = CircuitDocument(
            components: [first, second],
            netLabels: [label("CLK", on: first, "a"), label("CLk", on: second, "a")]
        )
        let messages = CircuitLinter.lint(document: document, snapshot: .empty).map(\.message)
        #expect(messages.contains { $0.contains("“CLK” is used only once") })
        #expect(messages.contains { $0.contains("“CLK” and “CLk” are separate nets") })
    }
}

@Suite struct TelemetryTests {
    @Test func wireCurrentsObeyKirchhoffAndPowersMatchOhm() {
        let supply = dc("V1", 10, x: 0)
        let first = resistor("R1", 1_000, x: 20)
        let second = resistor("R2", 500, x: 40)
        let zero = ground()
        let feed = wire(supply, "pos", first, "a")
        let branch = wire(first, "a", second, "a")
        let returns = [wire(first, "b", zero, "gnd"), wire(second, "b", zero, "gnd"), wire(supply, "neg", zero, "gnd")]
        let snapshot = solve([supply, first, second, zero], [feed, branch] + returns)
        let currents = snapshot.wireCurrents
        #expect(abs((currents[feed.id] ?? 0) - 0.03) < 1e-5)
        #expect(abs((currents[feed.id] ?? 0) - (currents[branch.id] ?? 0) - 0.01) < 1e-6)
        #expect(abs((snapshot.componentPowers[first.id] ?? 0) - 0.1) < 1e-4)
        #expect(abs((snapshot.componentPowers[second.id] ?? 0) - 0.2) < 1e-4)
        #expect(abs(snapshot.componentPowers.values.reduce(0, +)) < 1e-4)
    }

    @Test func parallelWiresShareCurrent() {
        let supply = dc("V1", 5, x: 0)
        let load = resistor("R1", 500, x: 20)
        let zero = ground()
        let a = wire(supply, "pos", load, "a")
        let b = wire(supply, "pos", load, "a")
        let snapshot = solve([supply, load, zero], [a, b, wire(load, "b", zero, "gnd"), wire(supply, "neg", zero, "gnd")])
        #expect(abs((snapshot.wireCurrents[a.id] ?? 0) - 0.005) < 1e-6)
        #expect(abs((snapshot.wireCurrents[b.id] ?? 0) - 0.005) < 1e-6)
    }

    @Test func ledPowerIsVoltageTimesCurrent() throws {
        let supply = dc("V1", 5, x: 0)
        let limit = resistor("R1", 330, x: 20)
        let led = part("led_red", "D1", x: 40)
        let zero = ground()
        let snapshot = solve(
            [supply, limit, led, zero],
            [wire(supply, "pos", limit, "a"), wire(limit, "b", led, "anode"), wire(led, "cathode", zero, "gnd"), wire(supply, "neg", zero, "gnd")]
        )
        let reading = try #require(snapshot.componentTelemetry[led.id])
        #expect(abs((snapshot.componentPowers[led.id] ?? 0) - reading.voltageDrop * reading.current) < 1e-6)
    }
}

@Suite struct SweepTests {
    @Test func parametricSweepGivesOneCurvePerValue() {
        let divider = Divider()
        let result = CircuitAnalyzer.runParametricSweep(
            document: divider.document, componentID: divider.bottom.id, propertyKey: "resistance",
            values: [1_000, 4_000, 9_000], analysis: .dc, probe: .component(divider.bottom.id)
        )
        #expect(result.curves.count == 3)
        for (curve, expected) in zip(result.curves, [2.5, 4.0, 4.5]) {
            #expect(abs((curve.points.first?.y ?? 0) - expected) < 0.001)
        }
    }

    @Test func parametricSweepRunsTransientAndAC() {
        let source = part("function_generator", "FG1", x: 0, ["frequency": .double(100), "amplitude": .double(1)])
        let series = resistor("R1", 1_000, x: 20)
        let cap = part("capacitor_ceramic", "C1", x: 40, ["capacitance": .double(1e-6)])
        let zero = ground()
        let document = CircuitDocument(
            components: [source, series, cap, zero],
            wires: [wire(source, "pos", series, "a"), wire(series, "b", cap, "a"), wire(cap, "b", zero, "gnd"), wire(source, "neg", zero, "gnd")]
        )
        let transient = CircuitAnalyzer.runParametricSweep(
            document: document, componentID: cap.id, propertyKey: "capacitance", values: [1e-6, 1e-5],
            analysis: .transient(duration: 0.02, timeStep: 0.001), probe: .component(cap.id)
        )
        #expect(transient.curves.map(\.points.count) == [20, 20])
        let ac = CircuitAnalyzer.runParametricSweep(
            document: document, componentID: cap.id, propertyKey: "capacitance", values: [1e-6, 1e-7],
            analysis: .ac(sourceComponentID: source.id, startHz: 10, endHz: 10_000, pointsPerDecade: 5), probe: .component(cap.id)
        )
        #expect(ac.curves.count == 2)
        #expect((ac.curves[0].points.last?.y ?? 0) < (ac.curves[1].points.last?.y ?? 0) - 10)
    }

    @Test func monteCarloIsRepeatableAndBounded() throws {
        let divider = Divider()
        func run(seed: UInt64) -> MonteCarloResult? {
            CircuitAnalyzer.runMonteCarlo(document: divider.document, trials: 200, probe: .component(divider.bottom.id), seed: seed)
        }
        let result = try #require(run(seed: 7))
        #expect(result == run(seed: 7))
        #expect(result != run(seed: 8))
        // ±5 % on both resistors keeps the output between these corners.
        #expect(result.min >= 5 * 3_800 / (3_800 + 1_050) - 0.001)
        #expect(result.max <= 5 * 4_200 / (4_200 + 950) + 0.001)
        #expect(abs(result.mean - 4) < 0.03)
        #expect(result.stdDev > 0.005)
        #expect(result.percentile(5) <= result.percentile(50) && result.percentile(50) <= result.percentile(95))
    }
}

@Suite struct LogicAnalyzerTests {
    /// A trace that toggles at each listed time.
    private func trace(_ name: String, initially isHigh: Bool, toggles: [Double]) -> LogicTrace {
        var level = isHigh
        var transitions = [LogicTransition(time: 0, state: isHigh ? .high : .low)]
        for time in toggles {
            level.toggle()
            transitions.append(LogicTransition(time: time, state: level ? .rising : .falling))
        }
        return LogicTrace(name: name, transitions: transitions)
    }

    @Test func measuresAClockFromACapture() throws {
        let clock = part("clock_generator", "CLK1", x: 0, ["frequencyHz": .double(100), "dutyCycle": .double(0.25)])
        let load = resistor("R1", 10_000, x: 20)
        let zero = ground()
        let document = CircuitDocument(
            components: [clock, load, zero],
            wires: [wire(clock, "out", load, "a"), wire(load, "b", zero, "gnd"), wire(clock, "gnd", zero, "gnd")]
        )
        let capture = try #require(LogicAnalyzerEngine.capture(
            document: document,
            channels: [
                LogicChannel(name: "clk", probe: .pin(componentID: clock.id, pinID: "out")),
                LogicChannel(name: "gnd", probe: .pin(componentID: load.id, pinID: "b"))
            ],
            duration: 0.05, timeStep: 0.0001
        ))
        let clockTrace = try #require(capture.trace(named: "clk"))
        let pwm = try #require(LogicAnalyzerEngine.measurePWM(clockTrace))
        #expect(abs(pwm.frequencyHz - 100) < 1)
        #expect(abs(pwm.dutyCycle - 0.25) < 0.02)
        #expect(abs(pwm.pulseWidth - 0.0025) < 0.0002)
    }

    @Test func unconnectedPinReadsHighImpedance() throws {
        let alone = resistor("R1", 100, x: 0)
        let capture = try #require(LogicAnalyzerEngine.capture(
            document: CircuitDocument(components: [alone]),
            channels: [LogicChannel(name: "x", probe: .pin(componentID: alone.id, pinID: "a"))],
            duration: 0.002, timeStep: 0.001
        ))
        #expect(capture.traces[0].transitions.map(\.state) == [.highImpedance])
    }

    @Test func decodesUART() {
        // 0x55 then 0xA3 at 1000 baud, least significant bit first.
        var toggles: [Double] = []
        var level = true
        var time = 0.002
        for byte in [0x55, 0xA3] {
            let bits = [false] + (0..<8).map { byte & (1 << $0) != 0 } + [true]
            for bit in bits {
                if bit != level {
                    toggles.append(time)
                    level = bit
                }
                time += 0.001
            }
        }
        let frames = LogicAnalyzerEngine.decodeUART(trace("tx", initially: true, toggles: toggles), baudRate: 1_000)
        #expect(frames.map(\.byte) == [0x55, 0xA3])
        #expect(frames.allSatisfy { !$0.hasFramingError && !$0.hasParityError })
    }

    @Test func decodesSPI() {
        let byte = 0xB4
        var mosiToggles: [Double] = []
        var level = false
        var clockToggles: [Double] = []
        for index in 0..<8 {
            let start = Double(index)
            let bit = byte & (0x80 >> index) != 0
            if bit != level {
                mosiToggles.append(start + 0.1)
                level = bit
            }
            clockToggles += [start + 0.5, start + 0.9]
        }
        let words = LogicAnalyzerEngine.decodeSPI(
            clock: trace("sck", initially: false, toggles: clockToggles),
            mosi: trace("mosi", initially: false, toggles: mosiToggles)
        )
        #expect(words.map(\.mosi) == [0xB4])
    }

    @Test func decodesI2C() {
        var scl: [Double] = []
        var sda: [Double] = []
        var data = true
        var time = 1.0
        func setData(_ value: Bool, at moment: Double) {
            if value != data {
                sda.append(moment)
                data = value
            }
        }
        // Start, then address 0x50 write, data 0x3C, each acknowledged.
        setData(false, at: time)
        scl.append(time + 0.5)
        time += 1
        for byte in [0xA0, 0x3C] {
            let bits = (0..<8).map { byte & (0x80 >> $0) != 0 } + [false]
            for bit in bits {
                setData(bit, at: time)
                scl += [time + 0.25, time + 0.75]
                time += 1
            }
        }
        setData(false, at: time)
        scl.append(time + 0.25)
        setData(true, at: time + 0.5)
        let result = LogicAnalyzerEngine.decodeI2C(
            scl: trace("scl", initially: true, toggles: scl),
            sda: trace("sda", initially: true, toggles: sda)
        )
        #expect(result.count == 1)
        #expect(result.first?.address == 0x50)
        #expect(result.first?.isRead == false)
        #expect(result.first?.bytes == [0x3C])
        #expect(result.first?.acknowledgements == [true, true])
        #expect(result.first?.isStopped == true)
    }
}

@Suite struct ProElectronicsTests {
    @Test func everyPartHasAModel() {
        let registry = SimulationStampRegistry()
        let pack = ProElectronicsPack().descriptors
        #expect(pack.count == 15)
        for descriptor in pack {
            #expect(ComponentCatalog.shared.descriptor(for: descriptor.typeID) == descriptor, "\(descriptor.typeID)")
            #expect(registry.model(for: descriptor.simulationModelID) != nil, "\(descriptor.typeID)")
            #expect(Set(descriptor.pins.map(\.offset)).count == descriptor.pins.count, "\(descriptor.typeID)")
        }
    }

    @Test(arguments: [("jfet_n", 1.0), ("jfet_p", -1.0)])
    func jfetConductsAtZeroBiasAndPinchesOff(typeID: String, sign: Double) {
        let supply = dc("V1", 10 * sign, x: 0)
        let load = resistor("R1", 1_000, x: 20)
        let jfet = part(typeID, "J1", x: 40)
        let zero = ground()
        func drainCurrent(gateVolts: Double) -> Double {
            let gate = dc("VG", gateVolts, x: 60)
            let snapshot = solve(
                [supply, load, jfet, gate, zero],
                [
                    wire(supply, "pos", load, "a"), wire(load, "b", jfet, "drain"), wire(jfet, "source", zero, "gnd"),
                    wire(gate, "pos", jfet, "gate"), wire(gate, "neg", zero, "gnd"), wire(supply, "neg", zero, "gnd")
                ]
            )
            return abs(snapshot.componentTelemetry[load.id]?.current ?? .nan)
        }
        #expect(abs(drainCurrent(gateVolts: 0) - 0.0032) < 0.0004)
        #expect(drainCurrent(gateVolts: -4 * sign) < 1e-5)
    }

    @Test func currentSourceDrivesItsValueUntilCompliance() {
        let source = part("current_source", "I1", x: 0, ["current": .double(0.01), "compliance": .double(12)])
        let zero = ground()
        func output(ohms: Double) -> Double {
            let load = resistor("R1", ohms, x: 20)
            let snapshot = solve(
                [source, load, zero],
                [wire(source, "pos", load, "a"), wire(load, "b", zero, "gnd"), wire(source, "neg", zero, "gnd")]
            )
            return voltage(snapshot, load, "a")
        }
        #expect(abs(output(ohms: 470) - 4.7) < 0.001)
        #expect(abs(output(ohms: 100_000) - 12) < 0.01)
    }

    @Test func tl431HoldsItsReference() {
        let supply = dc("V1", 9, x: 0)
        let feed = resistor("R1", 470, x: 20)
        let reference = part("reference_tl431", "U1", x: 40)
        let zero = ground()
        let snapshot = solve(
            [supply, feed, reference, zero],
            [
                wire(supply, "pos", feed, "a"), wire(feed, "b", reference, "cathode"), wire(reference, "cathode", reference, "ref"),
                wire(reference, "anode", zero, "gnd"), wire(supply, "neg", zero, "gnd")
            ]
        )
        #expect(abs(voltage(snapshot, reference, "cathode") - 2.5) < 0.02)
    }

    @Test func darlingtonHasVeryHighGain() {
        let supply = dc("V1", 12, x: 0)
        let load = resistor("R1", 100, x: 20)
        let bias = resistor("R2", 100_000, x: 40)
        let transistor = part("darlington_npn", "Q1", x: 60)
        let zero = ground()
        let snapshot = solve(
            [supply, load, bias, transistor, zero],
            [
                wire(supply, "pos", load, "a"), wire(load, "b", transistor, "collector"), wire(supply, "pos", bias, "a"),
                wire(bias, "b", transistor, "base"), wire(transistor, "emitter", zero, "gnd"), wire(supply, "neg", zero, "gnd")
            ]
        )
        let base = abs(snapshot.componentTelemetry[bias.id]?.current ?? 0)
        let collector = abs(snapshot.componentTelemetry[load.id]?.current ?? 0)
        #expect(collector / base > 500)
        #expect(voltage(snapshot, transistor, "base") > 1.1)
        #expect(voltage(snapshot, transistor, "collector") > 0.4)
    }

    @Test(arguments: ["scr_thyristor", "triac_bt136"])
    func thyristorLatchesAfterTheGatePulse(typeID: String) {
        let isTriac = typeID == "triac_bt136"
        let high = isTriac ? "mt2" : "anode"
        let low = isTriac ? "mt1" : "cathode"
        let supply = dc("V1", 12, x: 0)
        let load = resistor("R1", 100, x: 20)
        let device = part(typeID, "T1", x: 40)
        var gate = dc("VG", 0, x: 60)
        let limit = resistor("R2", 100, x: 80)
        let zero = ground()
        let simulator = CircuitSimulator()
        func current(gateVolts: Double) -> Double {
            gate.properties["voltage"] = .double(gateVolts)
            let document = CircuitDocument(
                components: [supply, load, device, gate, limit, zero],
                wires: [
                    wire(supply, "pos", load, "a"), wire(load, "b", device, high), wire(device, low, zero, "gnd"),
                    wire(gate, "pos", limit, "a"), wire(limit, "b", device, "gate"), wire(gate, "neg", zero, "gnd"),
                    wire(supply, "neg", zero, "gnd")
                ]
            )
            var snapshot = SimulationSnapshot.empty
            for _ in 0..<3 {
                snapshot = simulator.step(document: document, dt: 0.001)
            }
            return snapshot.componentTelemetry[load.id]?.current ?? .nan
        }
        #expect(current(gateVolts: 0) < 1e-5)
        #expect(current(gateVolts: 3) > 0.1)
        #expect(current(gateVolts: 0) > 0.1)
    }

    @Test(arguments: [false, true])
    func suppressorClampsASurge(isBidirectional: Bool) {
        let surge = dc("V1", isBidirectional ? -24 : 24, x: 0)
        let series = resistor("R1", 100, x: 20)
        let diode = part("tvs_diode", "D1", x: 40, ["bidirectional": .bool(isBidirectional)])
        let zero = ground()
        let snapshot = solve(
            [surge, series, diode, zero],
            [wire(surge, "pos", series, "a"), wire(series, "b", diode, "cathode"), wire(diode, "anode", zero, "gnd"), wire(surge, "neg", zero, "gnd")]
        )
        #expect(abs(abs(voltage(snapshot, diode, "cathode")) - 6.9) < 0.15)
    }

    @Test func varactorCapacitanceFallsWithReverseBias() {
        let supply = dc("V1", 0, x: 0)
        let series = resistor("R1", 10_000, x: 20)
        let diode = part("varactor_diode", "D1", x: 40)
        let zero = ground()
        let document = CircuitDocument(
            components: [supply, series, diode, zero],
            wires: [wire(supply, "pos", series, "a"), wire(series, "b", diode, "cathode"), wire(diode, "anode", zero, "gnd"), wire(supply, "neg", zero, "gnd")]
        )
        let curves = CircuitAnalyzer.runParametricSweep(
            document: document, componentID: supply.id, propertyKey: "voltage", values: [0, 8],
            analysis: .ac(sourceComponentID: supply.id, startHz: 100_000, endHz: 1_000_000, pointsPerDecade: 2),
            probe: .component(diode.id)
        ).curves
        #expect((curves[1].points.first?.y ?? 0) > (curves[0].points.first?.y ?? 0) + 3)
    }

    @Test(arguments: [(1_000.0, 51.0), (50_000.0, 2.0)])
    func instrumentationAmplifierGainFollowsItsResistor(ohms: Double, gain: Double) {
        let positive = dc("V+", 12, x: 0)
        let negative = dc("V-", 12, x: 20)
        let signal = dc("SIG", 0.1, x: 40)
        let gainResistor = resistor("RG", ohms, x: 60)
        let amplifier = part("ic_ina128", "U1", x: 80)
        let zero = ground()
        let snapshot = solve(
            [positive, negative, signal, gainResistor, amplifier, zero],
            [
                wire(positive, "pos", amplifier, "vcc"), wire(positive, "neg", zero, "gnd"),
                wire(negative, "neg", amplifier, "vee"), wire(negative, "pos", zero, "gnd"),
                wire(signal, "pos", amplifier, "inPos"), wire(signal, "neg", zero, "gnd"),
                wire(amplifier, "inNeg", zero, "gnd"), wire(amplifier, "ref", zero, "gnd"),
                wire(amplifier, "rg1", gainResistor, "a"), wire(gainResistor, "b", amplifier, "rg2")
            ]
        )
        #expect(abs(voltage(snapshot, amplifier, "out") - 0.1 * gain) < 0.02)
    }

    @Test(arguments: [("buck_lm2596", 12.0, 5.0), ("boost_mt3608", 5.0, 12.0)])
    func converterHoldsOutputAndBalancesPower(typeID: String, input: Double, output: Double) {
        let supply = dc("V1", input, x: 0)
        let converter = part(typeID, "U1", x: 20, ["outputVoltage": .double(output)])
        let load = resistor("R1", output / 0.1, x: 40)
        let zero = ground()
        let snapshot = solve(
            [supply, converter, load, zero],
            [
                wire(supply, "pos", converter, "in"), wire(converter, "out", load, "a"), wire(load, "b", zero, "gnd"),
                wire(converter, "gnd", zero, "gnd"), wire(supply, "neg", zero, "gnd")
            ]
        )
        #expect(abs(voltage(snapshot, converter, "out") - output) < 0.05)
        let drawn = snapshot.componentTelemetry[supply.id]?.current ?? 0
        let efficiency = typeID == "buck_lm2596" ? 0.85 : 0.9
        #expect(abs(drawn - output * 0.1 / (efficiency * input)) < 0.005)
    }

    @Test func polyfuseTripsOnOverload() {
        let supply = dc("V1", 5, x: 0)
        let fuse = part("polyfuse_ptc", "F1", x: 20, ["tripCurrent": .double(0.5), "thermalTime": .double(0.01)])
        var load = resistor("R1", 100, x: 40)
        let zero = ground()
        let simulator = CircuitSimulator()
        func current(ohms: Double) -> Double {
            load.properties["resistance"] = .double(ohms)
            let document = CircuitDocument(
                components: [supply, fuse, load, zero],
                wires: [wire(supply, "pos", fuse, "a"), wire(fuse, "b", load, "a"), wire(load, "b", zero, "gnd"), wire(supply, "neg", zero, "gnd")]
            )
            var snapshot = SimulationSnapshot.empty
            for _ in 0..<20 {
                snapshot = simulator.step(document: document, dt: 0.005)
            }
            return snapshot.componentTelemetry[load.id]?.current ?? .nan
        }
        #expect(current(ohms: 100) > 0.049)
        #expect(current(ohms: 2) < 0.01)
    }

    @Test(arguments: 0..<8)
    func cd4051AndDecoderSelectOneLine(selected: Int) {
        let supply = dc("VCC", 5, x: 0)
        let signal = dc("SIG", 3, x: 20)
        let mux = part("ic_cd4051", "U1", x: 40)
        let decoder = part("ic_74hc138", "U2", x: 60)
        let zero = ground()
        var components = [supply, signal, mux, decoder, zero]
        var wires = [
            wire(supply, "pos", mux, "vcc"), wire(supply, "neg", mux, "gnd"), wire(supply, "pos", decoder, "vcc"),
            wire(supply, "neg", decoder, "gnd"), wire(supply, "neg", zero, "gnd"), wire(signal, "pos", mux, "z"),
            wire(signal, "neg", zero, "gnd"), wire(mux, "en", zero, "gnd"), wire(decoder, "e1", zero, "gnd"),
            wire(decoder, "e2", zero, "gnd"), wire(decoder, "e3", supply, "pos")
        ]
        for bit in 0..<3 {
            let isSet = selected & (1 << bit) != 0
            wires.append(wire(isSet ? supply : zero, isSet ? "pos" : "gnd", mux, "s\(bit)"))
            wires.append(wire(isSet ? supply : zero, isSet ? "pos" : "gnd", decoder, "a\(bit)"))
        }
        var loads: [ComponentInstance] = []
        for index in 0..<8 {
            let load = resistor("R\(index)", 10_000, x: 100 + index * 10)
            loads.append(load)
            wires += [wire(mux, "y\(index)", load, "a"), wire(load, "b", zero, "gnd")]
        }
        components += loads
        let snapshot = solve(components, wires)
        for index in 0..<8 {
            #expect((voltage(snapshot, loads[index], "a") > 2.9) == (index == selected))
            #expect((voltage(snapshot, decoder, "y\(index)") < 0.5) == (index == selected))
        }
    }

    @Test func dacOutputFollowsItsCode() {
        let supply = dc("VCC", 5, x: 0)
        let reference = dc("VREF", 4, x: 20)
        let dac = part("ic_dac8", "U1", x: 40)
        let zero = ground()
        let code = 0b1010_0000
        var wires = [
            wire(supply, "pos", dac, "vcc"), wire(supply, "neg", zero, "gnd"), wire(dac, "gnd", zero, "gnd"),
            wire(reference, "pos", dac, "vref"), wire(reference, "neg", zero, "gnd")
        ]
        for bit in 0..<8 {
            wires.append(code & (1 << bit) != 0 ? wire(supply, "pos", dac, "d\(bit)") : wire(zero, "gnd", dac, "d\(bit)"))
        }
        let snapshot = solve([supply, reference, dac, zero], wires)
        #expect(abs(voltage(snapshot, dac, "out") - 4 * Double(code) / 256) < 0.01)
    }

    @Test(arguments: ["ic_74hc74", "ic_74hc73"])
    func flipFlopClocksItsData(typeID: String) {
        let isJK = typeID == "ic_74hc73"
        let supply = dc("VCC", 5, x: 0)
        let chip = part(typeID, "U1", x: 40)
        var data = dc("D", 5, x: 60)
        var clock = dc("CLK", 0, x: 80)
        let zero = ground()
        let simulator = CircuitSimulator()
        func output(clockVolts: Double) -> Double {
            clock.properties["voltage"] = .double(clockVolts)
            var wires = [
                wire(supply, "pos", chip, "vcc"), wire(supply, "neg", chip, "gnd"), wire(supply, "neg", zero, "gnd"),
                wire(data, "neg", zero, "gnd"), wire(clock, "neg", zero, "gnd"), wire(clock, "pos", chip, "1clk")
            ]
            wires += isJK
                ? [wire(data, "pos", chip, "1j"), wire(chip, "1k", zero, "gnd")]
                : [wire(data, "pos", chip, "1d")]
            let document = CircuitDocument(components: [supply, chip, data, clock, zero], wires: wires)
            let snapshot = simulator.step(document: document, dt: 0.001)
            return voltage(snapshot, chip, "1q")
        }
        #expect(output(clockVolts: 0) < 1)
        // The D type acts on the rising edge and the JK on the falling one.
        #expect((output(clockVolts: 5) > 4) == !isJK)
        #expect(output(clockVolts: 0) > 4)
        data.properties["voltage"] = .double(0)
        #expect(output(clockVolts: 0) > 4)
    }
}
