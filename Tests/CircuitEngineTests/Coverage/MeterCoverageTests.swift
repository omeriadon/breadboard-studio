import CircuitCore
import CircuitEngine
import Foundation
import Testing

@Suite("Coverage: multimeter readings")
struct MeterCoverageTests {
    private func part(
        _ typeID: String,
        _ label: String,
        at x: Int = 0,
        _ properties: [String: PropertyValue] = [:]
    ) -> ComponentInstance {
        ComponentInstance(
            typeID: typeID,
            label: label,
            position: GridPoint(x: x * 20, y: 0),
            properties: properties
        )
    }

    private func pin(_ part: ComponentInstance, _ id: String) -> PinEndpoint {
        .componentPin(componentID: part.id, pinID: id)
    }

    private func wire(_ a: PinEndpoint, _ b: PinEndpoint) -> Wire {
        Wire(start: a, end: b)
    }

    private func ohms(
        _ components: [ComponentInstance],
        _ wires: [Wire] = [],
        from red: PinEndpoint,
        to black: PinEndpoint
    ) -> Double? {
        MeterCircuit(document: CircuitDocument(components: components, wires: wires))
            .resistance(from: red, to: black)
    }

    @Test("Resistors in series add up")
    func series() throws {
        let first = part("resistor", "R1", at: 0, ["resistance": .double(1000)])
        let second = part("resistor", "R2", at: 1, ["resistance": .double(2200)])
        let measured = try #require(ohms(
            [first, second],
            [wire(pin(first, "b"), pin(second, "a"))],
            from: pin(first, "a"),
            to: pin(second, "b")
        ))
        #expect(abs(measured - 3200) < 1e-6)
    }

    @Test("Resistors in parallel combine by conductance")
    func parallel() throws {
        let first = part("resistor", "R1", at: 0, ["resistance": .double(600)])
        let second = part("resistor", "R2", at: 1, ["resistance": .double(300)])
        let measured = try #require(ohms(
            [first, second],
            [
                wire(pin(first, "a"), pin(second, "a")),
                wire(pin(first, "b"), pin(second, "b"))
            ],
            from: pin(first, "a"),
            to: pin(first, "b")
        ))
        #expect(abs(measured - 200) < 1e-6)
    }

    @Test("A balanced bridge reads its series-parallel value, whatever sits across the middle")
    func balancedBridge() throws {
        let values: [Double] = [100, 200, 100, 200, 5000]
        let resistors = values.enumerated().map { index, value in
            part("resistor", "R\(index + 1)", at: index, ["resistance": .double(value)])
        }
        let r1 = resistors[0]
        let r2 = resistors[1]
        let r3 = resistors[2]
        let r4 = resistors[3]
        let middle = resistors[4]
        let measured = try #require(ohms(
            resistors,
            [
                wire(pin(r1, "a"), pin(r3, "a")),
                wire(pin(r1, "b"), pin(r2, "a")),
                wire(pin(r3, "b"), pin(r4, "a")),
                wire(pin(r2, "b"), pin(r4, "b")),
                wire(pin(middle, "a"), pin(r1, "b")),
                wire(pin(middle, "b"), pin(r3, "b"))
            ],
            from: pin(r1, "a"),
            to: pin(r2, "b")
        ))
        #expect(abs(measured - 150) < 1e-6)
    }

    @Test("A potentiometer splits its total at the wiper", arguments: [0.0, 0.25, 0.5, 1.0])
    func potentiometer(position: Double) throws {
        let pot = part("potentiometer", "POT1", at: 0, [
            "resistance": .double(10_000),
            "wiper": .double(position)
        ])
        let lower = try #require(ohms([pot], from: pin(pot, "a"), to: pin(pot, "wiper")))
        let upper = try #require(ohms([pot], from: pin(pot, "wiper"), to: pin(pot, "b")))
        #expect(abs(lower - max(10_000 * position, 1e-3)) < 1e-3)
        #expect(abs(upper - max(10_000 * (1 - position), 1e-3)) < 1e-3)
    }

    @Test("A switch conducts only when closed", arguments: [true, false])
    func toggle(closed: Bool) {
        let part = part("switch_spst", "SW1", at: 0, ["closed": .bool(closed)])
        let measured = ohms([part], from: pin(part, "a"), to: pin(part, "b"))
        #expect(measured == (closed ? 0 : nil))
    }

    @Test("A changeover switch joins the common pin to the chosen side only", arguments: ["A", "B"])
    func changeover(position: String) {
        let part = part("switch_spdt", "SW1", at: 0, ["position": .string(position)])
        let toA = ohms([part], from: pin(part, "com"), to: pin(part, "a"))
        let toB = ohms([part], from: pin(part, "com"), to: pin(part, "b"))
        #expect(toA == (position == "A" ? 0 : nil))
        #expect(toB == (position == "B" ? 0 : nil))
    }

    @Test("A new DIP switch bank has only its first way closed")
    func dipDefaults() {
        let bank = part("dip_switch_4", "DIP1")
        #expect(ohms([bank], from: pin(bank, "a1"), to: pin(bank, "b1")) == 0)
        for way in 2...4 {
            #expect(ohms([bank], from: pin(bank, "a\(way)"), to: pin(bank, "b\(way)")) == nil)
        }
    }

    @Test("A blown fuse reads open")
    func fuse() {
        let good = part("fuse", "F1")
        let blown = part("fuse", "F2", at: 1, ["blown": .bool(true)])
        #expect(ohms([good], from: pin(good, "a"), to: pin(good, "b")) == 0)
        #expect(ohms([blown], from: pin(blown, "a"), to: pin(blown, "b")) == nil)
    }

    @Test("Removed parts give no reading rather than a wrong one")
    func removedPart() {
        let resistor = part("resistor", "R1")
        let gone = part("resistor", "R2", at: 1)
        #expect(ohms([resistor], from: pin(resistor, "a"), to: pin(gone, "a")) == nil)
        let reading = MeterReading(
            document: CircuitDocument(components: [resistor]),
            snapshot: .empty,
            mode: .dcVoltage,
            red: pin(resistor, "a"),
            black: pin(gone, "a"),
            isSimulating: false
        )
        #expect(reading.note == "A probed part was removed")
        #expect(reading.tag == nil)
    }

    @Test("Resistance mode words a short, a value and an open circuit")
    func resistanceWording() {
        let first = part("resistor", "R1", at: 0, ["resistance": .double(4700)])
        let second = part("resistor", "R2", at: 1)
        let document = CircuitDocument(components: [first, second])
        func reading(_ red: PinEndpoint, _ black: PinEndpoint) -> MeterReading {
            MeterReading(
                document: document,
                snapshot: .empty,
                mode: .resistance,
                red: red,
                black: black,
                isSimulating: false
            )
        }
        #expect(reading(pin(first, "a"), pin(first, "a")).value == "SHORT")
        #expect(reading(pin(first, "a"), pin(first, "b")).value == EngineeringFormatter.format(4700, unit: "Ω"))
        let open = reading(pin(first, "a"), pin(second, "a"))
        #expect(open.value == "OPEN")
        #expect(open.tag == .overload)
    }

    @Test("Voltage reads red minus black, and a floating probe says so")
    func voltageReading() {
        let resistor = part("resistor", "R1")
        let document = CircuitDocument(components: [resistor])
        var snapshot = SimulationSnapshot.empty
        snapshot.nodeVoltages = [
            document.worldPosition(for: pin(resistor, "a"))!: 5,
            document.worldPosition(for: pin(resistor, "b"))!: 1.75
        ]
        let reading = MeterReading(
            document: document,
            snapshot: snapshot,
            mode: .dcVoltage,
            red: pin(resistor, "b"),
            black: pin(resistor, "a"),
            isSimulating: true
        )
        #expect(reading.value == "-3.25 V")
        #expect(reading.note == "V(red) − V(black)")
        let floating = MeterReading(
            document: document,
            snapshot: .empty,
            mode: .dcVoltage,
            red: pin(resistor, "a"),
            black: pin(resistor, "b"),
            isSimulating: true
        )
        #expect(floating.note == "Floating node: nothing connected")
    }

    @Test("Tiny voltages read as zero, without a sign", arguments: [0.0, 0.004, -0.004])
    func nearZero(volts: Double) {
        #expect(MeterReading.format(volts: volts) == "0.00 V")
    }

    @Test("Probe descriptions name the part and pin, or say it is gone")
    func descriptions() {
        let resistor = part("resistor", "R1")
        let document = CircuitDocument(components: [resistor])
        #expect(document.probeDescription(pin(resistor, "b")) == "R1 · 2")
        #expect(document.probeDescription(.componentPin(componentID: UUID(), pinID: "a")) == "Removed part")
        #expect(document.probeDescription(.breadboardHole(breadboardID: UUID(), holeID: "A1")) == "Removed board")
        #expect(document.probeDescription(.gridJunction(GridPoint(x: 3, y: -2))) == "Junction (3, -2)")
    }
}
