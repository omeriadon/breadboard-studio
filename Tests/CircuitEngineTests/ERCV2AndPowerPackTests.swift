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

private func messages(_ document: CircuitDocument) -> [String] {
    CircuitLinter.lint(document: document, snapshot: CircuitSimulator().solveDC(document: document)).map(\.message)
}

private func voltage(_ snapshot: SimulationSnapshot, _ component: ComponentInstance, _ pin: String) -> Double {
    snapshot.componentTelemetry[component.id]?.pinVoltages[pin] ?? .nan
}

@Suite struct PCBDRCTests {
    private let board = PCBBoardInstance(label: "PCB1", position: .zero, size: GridSize(width: 30, height: 20))

    private func check(_ document: CircuitDocument) -> [String] {
        PCBDRCEngine.check(document: document, minClearanceMM: 0.2, minTraceWidthMM: 0.25).map(\.message)
    }

    @Test func narrowTrace() {
        let trace = PCBTrace(layer: .frontCopper, widthMM: 0.1, points: [GridPoint(x: 1, y: 1), GridPoint(x: 5, y: 1)], netName: "A")
        #expect(check(CircuitDocument(pcbBoards: [board], pcbTraces: [trace])).contains { $0.contains("below the 0.25 mm minimum") })
    }

    @Test func clearanceOnlyBetweenNetsOnOneLayer() {
        let first = PCBTrace(layer: .frontCopper, points: [GridPoint(x: 1, y: 5), GridPoint(x: 9, y: 5)], netName: "A")
        var second = PCBTrace(layer: .frontCopper, points: [GridPoint(x: 5, y: 1), GridPoint(x: 5, y: 9)], netName: "B")
        #expect(check(CircuitDocument(pcbBoards: [board], pcbTraces: [first, second])).contains { $0.contains("clearance") })
        second.layer = .backCopper
        #expect(check(CircuitDocument(pcbBoards: [board], pcbTraces: [first, second])).isEmpty)
    }

    @Test func outOfBoundsVia() {
        let document = CircuitDocument(pcbBoards: [board], pcbVias: [PCBVia(position: GridPoint(x: 40, y: 2))])
        #expect(check(document).contains { $0.contains("outside every board") })
    }

    @Test func unroutedNetClearsOnceCopperJoinsIt() {
        // One grid unit of extra margin keeps R1's first pad clear of the mounting hole.
        var roomy = board
        roomy.position = GridPoint(x: -1, y: -1)
        let first = resistor("R1", 100, x: 2)
        let second = resistor("R2", 100, x: 12)
        var document = CircuitDocument(components: [first, second], wires: [wire(first, "b", second, "a")], pcbBoards: [roomy])
        #expect(check(document).contains { $0.hasPrefix("Unrouted") })
        // Down on the front, across on the back, joined by vias.
        let from = GridPoint(x: 6, y: 1)
        let to = GridPoint(x: 12, y: 1)
        document.pcbTraces = [
            PCBTrace(layer: .frontCopper, points: [from, GridPoint(x: 6, y: 4)], netName: "N"),
            PCBTrace(layer: .backCopper, points: [GridPoint(x: 6, y: 4), GridPoint(x: 12, y: 4)], netName: "N"),
            PCBTrace(layer: .frontCopper, points: [GridPoint(x: 12, y: 4), to], netName: "N")
        ]
        #expect(check(document).contains { $0.hasPrefix("Unrouted") })
        document.pcbVias = [PCBVia(position: GridPoint(x: 6, y: 4)), PCBVia(position: GridPoint(x: 12, y: 4))]
        #expect(check(document).isEmpty)
    }
}

@Suite struct ERCV2Tests {
    @Test func chipOutputsShortedTogether() {
        let chip = part("ic_74hc04", "U1", x: 0)
        let found = messages(CircuitDocument(components: [chip], wires: [wire(chip, "1y", chip, "2y")]))
        #expect(found.contains { $0.contains("contention") })
    }

    @Test func gpioHighAgainstLow() {
        let board = part("arduino_uno_r3", "ARD1", x: 0, ["mode_d2": .string("HIGH"), "mode_d3": .string("LOW")])
        let found = messages(CircuitDocument(components: [board], wires: [wire(board, "d2", board, "d3")]))
        #expect(found.contains { $0.contains("contention") })
    }

    @Test func unpoweredChip() {
        let chip = part("ic_74hc00", "U1", x: 0)
        let load = resistor("R1", 330, x: 40)
        var document = CircuitDocument(components: [chip, load], wires: [wire(chip, "1y", load, "a")])
        #expect(messages(document).contains { $0.contains("unpowered") })
        let supply = dc("V1", 5, x: 80)
        document.components.append(supply)
        document.wires += [wire(supply, "pos", chip, "vcc"), wire(supply, "neg", chip, "gnd")]
        #expect(!messages(document).contains { $0.contains("unpowered") })
    }

    @Test func duplicateDesignators() {
        let document = CircuitDocument(components: [resistor("R1", 100, x: 0), resistor("R1", 200, x: 20)])
        #expect(messages(document).contains { $0.contains("designator") })
    }

    @Test func danglingWire() {
        let first = resistor("R1", 100, x: 0)
        let stray = Wire(start: .componentPin(componentID: first.id, pinID: "a"), end: .gridJunction(GridPoint(x: 50, y: 50)))
        #expect(messages(CircuitDocument(components: [first], wires: [stray])).contains { $0.contains("ends unconnected") })
    }

    @Test func motorWithoutFlybackDiode() {
        let transistor = part("npn_bjt", "Q1", x: 0)
        let motor = part("dc_motor", "M1", x: 20)
        var document = CircuitDocument(components: [transistor, motor], wires: [wire(transistor, "collector", motor, "neg")])
        #expect(messages(document).contains { $0.contains("flyback") })
        let diode = part("diode_1n5819", "D1", x: 40)
        document.components.append(diode)
        document.wires += [wire(diode, "anode", motor, "neg"), wire(diode, "cathode", motor, "pos")]
        #expect(!messages(document).contains { $0.contains("flyback") })
    }

    @Test func unrelatedGroundedTransistorNeedsNoFlybackDiode() {
        let battery = dc("V1", 5, x: 0)
        let motor = part("dc_motor", "M1", x: 20)
        let transistor = part("npn_bjt", "Q1", x: 40)
        let document = CircuitDocument(components: [battery, motor, transistor], wires: [
            wire(battery, "pos", motor, "pos"),
            wire(motor, "neg", battery, "neg"),
            wire(transistor, "emitter", battery, "neg")
        ])
        #expect(!messages(document).contains { $0.contains("flyback") })
    }

    @Test func builtInTemplatesRaiseNoNewFindings() {
        let added = ["contention", "unpowered", "designator", "ends unconnected", "flyback"]
        for template in TemplateLibrary.all {
            let found = messages(template.build()).filter { message in added.contains { message.contains($0) } }
            #expect(found.isEmpty, "\(template.title): \(found)")
        }
    }
}

@Suite struct PowerInterfaceSimulationTests {
    @Test func catalogAndRegistryCoverThePack() {
        let registry = SimulationStampRegistry()
        let pack = PowerInterfacePack().descriptors
        #expect(pack.count == 10)
        for descriptor in pack {
            #expect(ComponentCatalog.shared.descriptor(for: descriptor.typeID) != nil, "\(descriptor.typeID)")
            #expect(registry.model(for: descriptor.simulationModelID) != nil, "\(descriptor.typeID)")
        }
    }

    @Test(arguments: [(240.0, 720.0, 5.0), (240.0, 1680.0, 10.0), (240.0, 5000.0, 10.3)])
    func lm317Regulates(upper: Double, lower: Double, expected: Double) {
        let supply = dc("V1", 12, x: 0)
        let regulator = part("regulator_lm317", "U1", x: 20)
        let r1 = resistor("R1", upper, x: 40)
        let r2 = resistor("R2", lower, x: 60)
        let zero = ground()
        let document = CircuitDocument(
            components: [supply, regulator, r1, r2, zero],
            wires: [
                wire(supply, "pos", regulator, "in"), wire(supply, "neg", zero, "gnd"),
                wire(regulator, "out", r1, "a"), wire(r1, "b", regulator, "adj"),
                wire(regulator, "adj", r2, "a"), wire(r2, "b", zero, "gnd")
            ]
        )
        // The last case asks for more than the input allows, so it sits at dropout.
        #expect(abs(voltage(CircuitSimulator().solveDC(document: document), regulator, "out") - expected) < 0.05)
    }

    @Test func schottkyDropsAboutAThirdOfAVolt() {
        let supply = dc("V1", 5, x: 0)
        let diode = part("diode_1n5819", "D1", x: 20)
        let load = resistor("R1", 235, x: 40)
        let zero = ground()
        let document = CircuitDocument(
            components: [supply, diode, load, zero],
            wires: [
                wire(supply, "pos", diode, "anode"), wire(diode, "cathode", load, "a"),
                wire(load, "b", zero, "gnd"), wire(supply, "neg", zero, "gnd")
            ]
        )
        let snapshot = CircuitSimulator().solveDC(document: document)
        #expect(abs((snapshot.componentTelemetry[diode.id]?.voltageDrop ?? 0) - 0.3) < 0.03)
    }

    @Test func tl431HoldsItsReference() {
        let supply = dc("V1", 12, x: 0)
        let feed = resistor("R1", 1000, x: 20)
        let reference = part("reference_tl431", "U1", x: 40)
        let zero = ground()
        let document = CircuitDocument(
            components: [supply, feed, reference, zero],
            wires: [
                wire(supply, "pos", feed, "a"), wire(feed, "b", reference, "cathode"),
                wire(reference, "cathode", reference, "ref"), wire(reference, "anode", zero, "gnd"),
                wire(supply, "neg", zero, "gnd")
            ]
        )
        #expect(abs(voltage(CircuitSimulator().solveDC(document: document), reference, "cathode") - 2.495) < 0.02)
    }

    @Test(arguments: [(12.0, 12.0), (5.0, 2.0), (5.0, -2.0)])
    func acs712ReportsCurrent(volts: Double, amps: Double) {
        let logic = dc("VCC", 5, x: 0)
        let load = dc("V1", volts * (amps < 0 ? -1 : 1), x: 20)
        let sensor = part("sensor_acs712", "IS1", x: 40)
        let series = resistor("R1", volts / abs(amps) - 0.0012 - 0.001, x: 60)
        let zero = ground()
        let document = CircuitDocument(
            components: [logic, load, sensor, series, zero],
            wires: [
                wire(logic, "pos", sensor, "vcc"), wire(logic, "neg", zero, "gnd"), wire(sensor, "gnd", zero, "gnd"),
                wire(load, "pos", sensor, "ipPos"), wire(sensor, "ipNeg", series, "a"),
                wire(series, "b", load, "neg"), wire(load, "neg", zero, "gnd")
            ]
        )
        let expected = min(max(2.5 + 0.185 * amps, 0), 5)
        #expect(abs(voltage(CircuitSimulator().solveDC(document: document), sensor, "out") - expected) < 0.01)
    }

    @Test(arguments: 0..<8)
    func multiplexerSelectsAChannel(channel: Int) {
        let supply = dc("VCC", 5, x: 0)
        let signal = dc("SIG", 3, x: 20)
        let mux = part("ic_74hc4051", "U1", x: 40)
        let zero = ground()
        var components = [supply, signal, mux, zero]
        var wires = [
            wire(supply, "pos", mux, "vcc"), wire(supply, "neg", mux, "gnd"), wire(supply, "neg", zero, "gnd"),
            wire(signal, "pos", mux, "z"), wire(signal, "neg", zero, "gnd"), wire(mux, "en", zero, "gnd")
        ]
        for bit in 0..<3 {
            wires.append(wire(channel & (1 << bit) != 0 ? supply : zero, channel & (1 << bit) != 0 ? "pos" : "gnd", mux, "s\(bit)"))
        }
        var loads: [ComponentInstance] = []
        for index in 0..<8 {
            let load = resistor("R\(index)", 10_000, x: 100 + index * 10)
            loads.append(load)
            wires += [wire(mux, "y\(index)", load, "a"), wire(load, "b", zero, "gnd")]
        }
        components += loads
        let snapshot = CircuitSimulator().solveDC(document: CircuitDocument(components: components, wires: wires))
        for (index, load) in loads.enumerated() {
            #expect((voltage(snapshot, load, "a") > 2.9) == (index == channel), "Y\(index)")
        }
    }

    @Test func shiftRegisterLoadsAndShifts() {
        var bench = Bench(type: "ic_74hc165", inputs: ["shld", "clk", "inh", "ser", "a", "b", "c", "d", "e", "f", "g", "h"])
        let pattern = 0b1011_0010
        for (bit, pin) in ["a", "b", "c", "d", "e", "f", "g", "h"].enumerated() {
            bench.set(pin, pattern & (1 << bit) != 0)
        }
        bench.set("shld", false)
        bench.step()
        bench.set("shld", true)
        var read = 0
        for _ in 0..<8 {
            bench.step()
            read = read << 1 | (bench.voltage("qh") > 2.5 ? 1 : 0)
            bench.set("clk", true)
            bench.step()
            bench.set("clk", false)
            bench.step()
        }
        #expect(read == pattern)
    }

    @Test func infraredReachesANearbyReceiverOnly() {
        let supply = dc("V1", 5, x: 0)
        let emitter = part("led_ir", "D1", x: 100)
        let limit = resistor("R1", 190, x: 30)
        let zero = ground()
        func output(receiverAt x: Int) -> Double {
            let receiver = part("photodiode_ir", "PD1", x: x)
            let pull = resistor("R2", 10_000, x: 60)
            let document = CircuitDocument(
                components: [supply, emitter, limit, receiver, pull, zero],
                wires: [
                    wire(supply, "pos", limit, "a"), wire(limit, "b", emitter, "anode"), wire(emitter, "cathode", zero, "gnd"),
                    wire(supply, "pos", pull, "a"), wire(pull, "b", receiver, "cathode"), wire(receiver, "anode", zero, "gnd"),
                    wire(supply, "neg", zero, "gnd")
                ]
            )
            return voltage(CircuitSimulator().solveDC(document: document), receiver, "cathode")
        }
        #expect(output(receiverAt: 106) < 1)
        #expect(output(receiverAt: 700) > 4.5)
    }

    @Test func eepromReturnsWhatWasWritten() {
        let bus = I2CBench(type: "ic_24lc256")
        bus.start()
        #expect(bus.send(0xA0))
        #expect(bus.send(0x01))
        #expect(bus.send(0x23))
        #expect(bus.send(0x5A))
        #expect(bus.send(0xC3))
        bus.stop()
        bus.start()
        #expect(bus.send(0xA0))
        #expect(bus.send(0x01))
        #expect(bus.send(0x23))
        bus.start()
        #expect(bus.send(0xA1))
        #expect(bus.receive(acknowledge: true) == 0x5A)
        #expect(bus.receive(acknowledge: false) == 0xC3)
        bus.stop()
        bus.start()
        #expect(!bus.send(0xA2))
    }

    @Test func clockReportsItsStartTime() {
        let bus = I2CBench(type: "ic_ds3231")
        bus.start()
        #expect(bus.send(0xD0))
        #expect(bus.send(0x01))
        bus.start()
        #expect(bus.send(0xD1))
        #expect(bus.receive(acknowledge: true) == 0x00)
        #expect(bus.receive(acknowledge: false) == 0x12)
    }
}

/// A powered chip whose named inputs are each driven by their own 0 V or 5 V source.
private struct Bench {
    var chip: ComponentInstance
    var sources: [String: ComponentInstance] = [:]
    var wires: [Wire]
    let supply = dc("VCC", 5, x: 100)
    let zero = ground()
    private let simulator = CircuitSimulator()
    private var snapshot = SimulationSnapshot.empty

    init(type: String, inputs: [String]) {
        chip = part(type, "U1", x: 0)
        wires = [wire(supply, "pos", chip, "vcc"), wire(supply, "neg", chip, "gnd"), wire(supply, "neg", zero, "gnd")]
        for (index, pin) in inputs.enumerated() {
            let source = dc(pin, 0, x: 200 + index * 10)
            sources[pin] = source
            wires += [wire(source, "pos", chip, pin), wire(source, "neg", supply, "neg")]
        }
    }

    mutating func set(_ pin: String, _ isHigh: Bool) {
        sources[pin]?.properties["voltage"] = .double(isHigh ? 5 : 0)
    }

    mutating func step() {
        let document = CircuitDocument(components: [chip, supply, zero] + Array(sources.values), wires: wires)
        snapshot = simulator.step(document: document, dt: 0.001)
    }

    func voltage(_ pin: String) -> Double {
        snapshot.componentTelemetry[chip.id]?.pinVoltages[pin] ?? 0
    }
}

/// An I²C master that bit-bangs SCL and SDA, with SDA behind a pull-up sized resistor.
private final class I2CBench {
    private var chip: ComponentInstance
    private var scl = dc("SCL", 5, x: 200)
    private var sda = dc("SDA", 5, x: 220)
    private let supply = dc("VCC", 5, x: 100)
    private let pull = resistor("R1", 4_700, x: 240)
    private let zero = ground()
    private let simulator = CircuitSimulator()
    private var snapshot = SimulationSnapshot.empty

    init(type: String) {
        chip = part(type, "U1", x: 0)
        step()
    }

    private func step() {
        let groundPin = chip.typeID == "ic_24lc256" ? "vss" : "gnd"
        let document = CircuitDocument(
            components: [chip, supply, scl, sda, pull, zero],
            wires: [
                wire(supply, "pos", chip, "vcc"), wire(supply, "neg", chip, groundPin), wire(supply, "neg", zero, "gnd"),
                wire(scl, "pos", chip, "scl"), wire(scl, "neg", zero, "gnd"),
                wire(sda, "pos", pull, "a"), wire(pull, "b", chip, "sda"), wire(sda, "neg", zero, "gnd")
            ]
        )
        snapshot = simulator.step(document: document, dt: 0.0001)
    }

    private func clock(_ isHigh: Bool) {
        scl.properties["voltage"] = .double(isHigh ? 5 : 0)
        step()
    }

    private func data(_ isHigh: Bool) {
        sda.properties["voltage"] = .double(isHigh ? 5 : 0)
        step()
    }

    private var line: Bool {
        (snapshot.componentTelemetry[chip.id]?.pinVoltages["sda"] ?? 0) > 2.5
    }

    func start() {
        data(true)
        clock(true)
        data(false)
        clock(false)
    }

    func stop() {
        data(false)
        clock(true)
        data(true)
    }

    /// Returns whether the slave acknowledged.
    func send(_ byte: Int) -> Bool {
        for bit in 0..<8 {
            data(byte & (0x80 >> bit) != 0)
            clock(true)
            clock(false)
        }
        data(true)
        clock(true)
        let acknowledged = !line
        clock(false)
        return acknowledged
    }

    func receive(acknowledge: Bool) -> Int {
        data(true)
        var byte = 0
        for _ in 0..<8 {
            clock(true)
            byte = byte << 1 | (line ? 1 : 0)
            clock(false)
        }
        data(!acknowledge)
        clock(true)
        clock(false)
        data(true)
        return byte
    }
}
