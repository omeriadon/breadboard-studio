import Foundation

public struct CircuitTemplate: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let category: String
    public let build: @Sendable () -> CircuitDocument

    public init(id: String, title: String, subtitle: String, category: String, build: @escaping @Sendable () -> CircuitDocument) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.category = category
        self.build = build
    }
}

/// Built-in starter templates and example circuits ready to open and simulate immediately.
public enum TemplateLibrary {
    public static let all: [CircuitTemplate] = [
        CircuitTemplate(
            id: "breadboard_led",
            title: "Breadboard LED & Switch",
            subtitle: "9V battery powering a Red LED through a 330Ω resistor & toggle switch on a Half-Size Breadboard.",
            category: "Starter",
            build: { makeBreadboardLED() }
        ),
        CircuitTemplate(
            id: "raspberry_pi_breadboard",
            title: "Raspberry Pi GPIO LEDs",
            subtitle: "Raspberry Pi 40-pin header driving Red (HIGH) and Blue (BLINK) LEDs on a Half-Size Breadboard.",
            category: "Boards",
            build: { makeRaspberryPiBreadboard() }
        ),
        CircuitTemplate(
            id: "rc_charging",
            title: "RC Charging & Oscilloscope",
            subtitle: "Watch a 220µF capacitor charge & discharge in real time on the Oscilloscope.",
            category: "Analog",
            build: { makeRCCharging() }
        ),
        CircuitTemplate(
            id: "voltage_divider",
            title: "Potentiometer Voltage Divider",
            subtitle: "Interactive 10kΩ potentiometer with live Voltmeter and Oscilloscope probe.",
            category: "Analog",
            build: { makeVoltageDivider() }
        ),
        CircuitTemplate(
            id: "npn_transistor_switch",
            title: "NPN Transistor LED Driver",
            subtitle: "Low-current base switch controlling a bright Green LED via a 2N2222 NPN transistor.",
            category: "Semiconductors",
            build: { makeNPNTransistorSwitch() }
        ),
        CircuitTemplate(
            id: "free_form_led",
            title: "Free-Form LED & Switch",
            subtitle: "Point-to-point 9V battery, switch, 330Ω resistor, and Red LED wired directly on the open grid — no breadboard required.",
            category: "Free-Form",
            build: { makeFreeFormLED() }
        ),
        CircuitTemplate(
            id: "blank_breadboard",
            title: "Blank Half-Size Breadboard",
            subtitle: "Clean 400-tie-point breadboard with a 5V DC supply ready for prototyping.",
            category: "Starter",
            build: { makeBlankBreadboard() }
        )
    ] + ExpansionTemplates.all

    public static func makeBreadboardLED() -> CircuitDocument {
        let bb = BreadboardInstance(kind: .half400, label: "BB1", position: GridPoint(x: 6, y: 4))
        let bat = ComponentInstance(
            typeID: "battery_9v",
            label: "BAT1",
            position: GridPoint(x: 1, y: 1),
            properties: ["voltage": .double(9.0), "internalResistance": .double(0.5)]
        )
        let gnd = ComponentInstance(typeID: "ground", label: "GND1", position: GridPoint(x: 0, y: 5))
        // Plugged directly into breadboard upper terminal strip!
        // Breadboard upper rows A..E start at y = bb.position.y + 4 = 8 (A=8, B=9, C=10, D=11, E=12)
        // Column 1 is x = bb.position.x + 1 = 7
        let sw = ComponentInstance(
            typeID: "switch_spst",
            label: "SW1",
            position: GridPoint(x: 11, y: 8), // pins at (11,9) = B5 and (14,9) = B8
            properties: ["closed": .bool(true)]
        )
        let res = ComponentInstance(
            typeID: "resistor",
            label: "R1",
            position: GridPoint(x: 14, y: 9), // pins at (14,10) = C8 and (18,10) = C12
            properties: ["resistance": .double(330.0), "powerRating": .double(0.25)]
        )
        let led = ComponentInstance(
            typeID: "led_red",
            label: "LED1",
            position: GridPoint(x: 18, y: 10), // pins at (18,11) = D12 and (21,11) = D15
            properties: ["color": .string("Red"), "forwardVoltage": .double(2.0), "maxCurrent": .double(0.03)]
        )
        let vm = ComponentInstance(
            typeID: "voltmeter",
            label: "VM1",
            position: GridPoint(x: 18, y: 16)
        )

        let wires: [Wire] = [
            // Battery + to Top + rail
            Wire(start: .componentPin(componentID: bat.id, pinID: "pos"), end: .breadboardHole(breadboardID: bb.id, holeID: "T+1"), color: .red, routingStyle: .orthogonal),
            // Battery - to Top - rail and Ground
            Wire(start: .componentPin(componentID: bat.id, pinID: "neg"), end: .breadboardHole(breadboardID: bb.id, holeID: "T-1"), color: .black, routingStyle: .orthogonal),
            Wire(start: .componentPin(componentID: bat.id, pinID: "neg"), end: .componentPin(componentID: gnd.id, pinID: "gnd"), color: .black, routingStyle: .orthogonal),
            // Top + rail jumper to column 5 (A5) -> feeds SW1
            Wire(start: .breadboardHole(breadboardID: bb.id, holeID: "T+5"), end: .breadboardHole(breadboardID: bb.id, holeID: "A5"), color: .red, routingStyle: .jumperCurved),
            // Column 15 (A15, LED cathode) jumper back to Top - rail
            Wire(start: .breadboardHole(breadboardID: bb.id, holeID: "A15"), end: .breadboardHole(breadboardID: bb.id, holeID: "T-15"), color: .black, routingStyle: .jumperCurved),
            // Voltmeter across LED (col 12 & col 15)
            Wire(start: .breadboardHole(breadboardID: bb.id, holeID: "E12"), end: .componentPin(componentID: vm.id, pinID: "pos"), color: .yellow, routingStyle: .orthogonal),
            Wire(start: .breadboardHole(breadboardID: bb.id, holeID: "E15"), end: .componentPin(componentID: vm.id, pinID: "neg"), color: .blue, routingStyle: .orthogonal)
        ]

        return CircuitDocument(
            title: "Breadboard LED & Switch",
            notes: "Toggle SW1 to turn LED1 on/off. Components plugged into the same breadboard column (A–E) connect automatically!",
            breadboards: [bb],
            components: [bat, gnd, sw, res, led, vm],
            wires: wires
        )
    }

    public static func makeRaspberryPiBreadboard() -> CircuitDocument {
        let rpi = ComponentInstance(
            typeID: "raspberry_pi_4",
            label: "RPI1",
            position: GridPoint(x: 1, y: 2),
            properties: [
                "powered": .bool(true),
                "mode_gpio17": .string("HIGH"),
                "mode_gpio18": .string("BLINK"),
                "mode_gpio27": .string("HIGH")
            ]
        )
        let bb = BreadboardInstance(kind: .half400, label: "BB1", position: GridPoint(x: 13, y: 4))
        let gnd = ComponentInstance(typeID: "ground", label: "GND1", position: GridPoint(x: 10, y: 23))

        // LED 1 (Red) on upper breadboard col 6 -> 10 -> 13 (driven by GPIO17 HIGH)
        let r1 = ComponentInstance(typeID: "resistor", label: "R1", position: GridPoint(x: 19, y: 8), properties: ["resistance": .double(220.0)])
        let led1 = ComponentInstance(typeID: "led_red", label: "LED1", position: GridPoint(x: 23, y: 9), properties: ["color": .string("Red"), "forwardVoltage": .double(2.0), "maxCurrent": .double(0.03)])

        // LED 2 (Blue) on lower breadboard col 6 -> 10 -> 13 (driven by GPIO18 BLINK)
        let r2 = ComponentInstance(typeID: "resistor", label: "R2", position: GridPoint(x: 19, y: 14), properties: ["resistance": .double(100.0)])
        let led2 = ComponentInstance(typeID: "led_blue", label: "LED2", position: GridPoint(x: 23, y: 15), properties: ["color": .string("Blue"), "forwardVoltage": .double(2.8), "maxCurrent": .double(0.03)])

        let scope = ComponentInstance(typeID: "oscilloscope_probe", label: "CH1", position: GridPoint(x: 18, y: 2), properties: ["channelColor": .string("Blue")])

        let wires: [Wire] = [
            // Pi GND (pin6) to Breadboard Top - rail & Ground
            Wire(start: .componentPin(componentID: rpi.id, pinID: "pin6"), end: .breadboardHole(breadboardID: bb.id, holeID: "T-2"), color: .black, routingStyle: .orthogonal),
            Wire(start: .componentPin(componentID: rpi.id, pinID: "pin39"), end: .componentPin(componentID: gnd.id, pinID: "gnd"), color: .black, routingStyle: .orthogonal),
            // Pi GPIO17 (HIGH 3.3V) to A6 (feeds R1)
            Wire(start: .componentPin(componentID: rpi.id, pinID: "gpio17"), end: .breadboardHole(breadboardID: bb.id, holeID: "A6"), color: .red, routingStyle: .orthogonal),
            // LED1 cathode (col 13) to Top - rail
            Wire(start: .breadboardHole(breadboardID: bb.id, holeID: "A13"), end: .breadboardHole(breadboardID: bb.id, holeID: "T-13"), color: .black, routingStyle: .jumperCurved),
            // Pi GPIO18 (BLINK 3.3V) to F6 (feeds R2)
            Wire(start: .componentPin(componentID: rpi.id, pinID: "gpio18"), end: .breadboardHole(breadboardID: bb.id, holeID: "F6"), color: .blue, routingStyle: .orthogonal),
            // Scope probe on GPIO18 (J6)
            Wire(start: .breadboardHole(breadboardID: bb.id, holeID: "F6"), end: .componentPin(componentID: scope.id, pinID: "probe"), color: .cyan, routingStyle: .orthogonal),
            // LED2 cathode (J13) to Bottom - rail, and Bottom - rail to Top - rail
            Wire(start: .breadboardHole(breadboardID: bb.id, holeID: "J13"), end: .breadboardHole(breadboardID: bb.id, holeID: "B-13"), color: .black, routingStyle: .jumperCurved),
            Wire(start: .breadboardHole(breadboardID: bb.id, holeID: "T-28"), end: .breadboardHole(breadboardID: bb.id, holeID: "B-28"), color: .black, routingStyle: .jumperCurved)
        ]

        return CircuitDocument(
            title: "Raspberry Pi GPIO LEDs",
            notes: "Select RPI1 to toggle any GPIO pin between HIGH (3.3V), LOW (0V), BLINK, or INPUT in real time.",
            breadboards: [bb],
            components: [rpi, gnd, r1, led1, r2, led2, scope],
            wires: wires
        )
    }

    public static func makeRCCharging() -> CircuitDocument {
        let fg = ComponentInstance(
            typeID: "function_generator",
            label: "FG1",
            position: GridPoint(x: 2, y: 6),
            properties: [
                "waveform": .string("Square"),
                "amplitude": .double(2.5),
                "frequency": .double(0.5),
                "dcOffset": .double(2.5)
            ]
        )
        let gnd = ComponentInstance(typeID: "ground", label: "GND1", position: GridPoint(x: 1, y: 12))
        let r1 = ComponentInstance(typeID: "resistor", label: "R1", position: GridPoint(x: 9, y: 6), properties: ["resistance": .double(1000.0)])
        let c1 = ComponentInstance(typeID: "capacitor_electrolytic", label: "C1", position: GridPoint(x: 16, y: 6), rotation: .deg90, properties: ["capacitance": .double(0.00022)])
        let ch1 = ComponentInstance(typeID: "oscilloscope_probe", label: "CH1", position: GridPoint(x: 18, y: 4), properties: ["channelColor": .string("Blue")])
        let ch2 = ComponentInstance(typeID: "oscilloscope_probe", label: "CH2", position: GridPoint(x: 7, y: 3), properties: ["channelColor": .string("Yellow")])

        let wires: [Wire] = [
            Wire(start: .componentPin(componentID: fg.id, pinID: "pos"), end: .componentPin(componentID: r1.id, pinID: "a"), color: .red),
            Wire(start: .componentPin(componentID: r1.id, pinID: "b"), end: .componentPin(componentID: c1.id, pinID: "pos"), color: .blue),
            Wire(start: .componentPin(componentID: c1.id, pinID: "neg"), end: .componentPin(componentID: fg.id, pinID: "neg"), color: .black),
            Wire(start: .componentPin(componentID: fg.id, pinID: "neg"), end: .componentPin(componentID: gnd.id, pinID: "gnd"), color: .black),
            Wire(start: .componentPin(componentID: r1.id, pinID: "b"), end: .componentPin(componentID: ch1.id, pinID: "probe"), color: .blue),
            Wire(start: .componentPin(componentID: fg.id, pinID: "pos"), end: .componentPin(componentID: ch2.id, pinID: "probe"), color: .yellow)
        ]

        return CircuitDocument(
            title: "RC Charging & Oscilloscope",
            notes: "Open the Oscilloscope drawer at the bottom to watch the classic exponential RC charge/discharge curve (τ = R·C = 220ms).",
            components: [fg, gnd, r1, c1, ch1, ch2],
            wires: wires
        )
    }

    public static func makeVoltageDivider() -> CircuitDocument {
        let v1 = ComponentInstance(typeID: "dc_voltage_source", label: "V1", position: GridPoint(x: 3, y: 6), properties: ["voltage": .double(10.0)])
        let gnd = ComponentInstance(typeID: "ground", label: "GND1", position: GridPoint(x: 2, y: 12))
        let pot = ComponentInstance(typeID: "potentiometer", label: "POT1", position: GridPoint(x: 11, y: 6), properties: ["resistance": .double(10_000.0), "wiper": .double(0.5)])
        let vm = ComponentInstance(typeID: "voltmeter", label: "VM1", position: GridPoint(x: 18, y: 5))

        let wires: [Wire] = [
            Wire(start: .componentPin(componentID: v1.id, pinID: "pos"), end: .componentPin(componentID: pot.id, pinID: "a"), color: .red),
            Wire(start: .componentPin(componentID: pot.id, pinID: "b"), end: .componentPin(componentID: v1.id, pinID: "neg"), color: .black),
            Wire(start: .componentPin(componentID: v1.id, pinID: "neg"), end: .componentPin(componentID: gnd.id, pinID: "gnd"), color: .black),
            Wire(start: .componentPin(componentID: pot.id, pinID: "wiper"), end: .componentPin(componentID: vm.id, pinID: "pos"), color: .blue),
            Wire(start: .componentPin(componentID: v1.id, pinID: "neg"), end: .componentPin(componentID: vm.id, pinID: "neg"), color: .black)
        ]

        return CircuitDocument(
            title: "Potentiometer Voltage Divider",
            notes: "Select POT1 and slide the wiper to sweep output voltage from 0V to 10V.",
            components: [v1, gnd, pot, vm],
            wires: wires
        )
    }

    public static func makeNPNTransistorSwitch() -> CircuitDocument {
        let v1 = ComponentInstance(typeID: "dc_voltage_source", label: "V1", position: GridPoint(x: 2, y: 8), properties: ["voltage": .double(9.0)])
        let gnd = ComponentInstance(typeID: "ground", label: "GND1", position: GridPoint(x: 1, y: 14))
        let sw = ComponentInstance(typeID: "switch_spst", label: "SW1", position: GridPoint(x: 8, y: 8), properties: ["closed": .bool(true)])
        let rb = ComponentInstance(typeID: "resistor", label: "Rb", position: GridPoint(x: 13, y: 8), properties: ["resistance": .double(10_000.0)])
        let q1 = ComponentInstance(typeID: "npn_bjt", label: "Q1", position: GridPoint(x: 19, y: 8), properties: ["beta": .double(100.0)])
        let rc = ComponentInstance(typeID: "resistor", label: "Rc", position: GridPoint(x: 19, y: 2), properties: ["resistance": .double(330.0)])
        let led = ComponentInstance(typeID: "led_green", label: "LED1", position: GridPoint(x: 24, y: 4), rotation: .deg90, properties: ["color": .string("Green"), "forwardVoltage": .double(2.2), "maxCurrent": .double(0.03)])

        let wires: [Wire] = [
            Wire(start: .componentPin(componentID: v1.id, pinID: "pos"), end: .componentPin(componentID: sw.id, pinID: "a"), color: .red),
            Wire(start: .componentPin(componentID: v1.id, pinID: "pos"), end: .componentPin(componentID: rc.id, pinID: "a"), color: .red),
            Wire(start: .componentPin(componentID: sw.id, pinID: "b"), end: .componentPin(componentID: rb.id, pinID: "a"), color: .orange),
            Wire(start: .componentPin(componentID: rb.id, pinID: "b"), end: .componentPin(componentID: q1.id, pinID: "base"), color: .orange),
            Wire(start: .componentPin(componentID: rc.id, pinID: "b"), end: .componentPin(componentID: led.id, pinID: "anode"), color: .green),
            Wire(start: .componentPin(componentID: led.id, pinID: "cathode"), end: .componentPin(componentID: q1.id, pinID: "collector"), color: .green),
            Wire(start: .componentPin(componentID: q1.id, pinID: "emitter"), end: .componentPin(componentID: v1.id, pinID: "neg"), color: .black),
            Wire(start: .componentPin(componentID: v1.id, pinID: "neg"), end: .componentPin(componentID: gnd.id, pinID: "gnd"), color: .black)
        ]

        return CircuitDocument(
            title: "NPN Transistor LED Driver",
            notes: "Toggle SW1 to switch tiny base current (~0.8mA) and drive ~20mA through LED1.",
            components: [v1, gnd, sw, rb, q1, rc, led],
            wires: wires
        )
    }

    public static func makeFreeFormLED() -> CircuitDocument {
        let bat = ComponentInstance(
            typeID: "battery_9v",
            label: "BAT1",
            position: GridPoint(x: 2, y: 6), // pos=(6,7), neg=(2,7)
            properties: ["voltage": .double(9.0), "internalResistance": .double(0.5)]
        )
        let sw = ComponentInstance(
            typeID: "switch_spst",
            label: "SW1",
            position: GridPoint(x: 8, y: 6), // a=(8,7), b=(11,7)
            properties: ["closed": .bool(true)]
        )
        let res = ComponentInstance(
            typeID: "resistor",
            label: "R1",
            position: GridPoint(x: 13, y: 6), // a=(13,7), b=(17,7)
            properties: ["resistance": .double(330.0), "powerRating": .double(0.25)]
        )
        let led = ComponentInstance(
            typeID: "led_red",
            label: "LED1",
            position: GridPoint(x: 19, y: 6), // anode=(19,7), cathode=(22,7)
            properties: ["color": .string("Red"), "forwardVoltage": .double(2.0), "maxCurrent": .double(0.03)]
        )
        let gnd = ComponentInstance(
            typeID: "ground",
            label: "GND1",
            position: GridPoint(x: 1, y: 11) // gnd=(2,11)
        )

        let wires: [Wire] = [
            Wire(start: .componentPin(componentID: bat.id, pinID: "pos"), end: .componentPin(componentID: sw.id, pinID: "a"), color: .red, routingStyle: .orthogonal),
            Wire(start: .componentPin(componentID: sw.id, pinID: "b"), end: .componentPin(componentID: res.id, pinID: "a"), color: .orange, routingStyle: .orthogonal),
            Wire(start: .componentPin(componentID: res.id, pinID: "b"), end: .componentPin(componentID: led.id, pinID: "anode"), color: .yellow, routingStyle: .orthogonal),
            Wire(
                start: .componentPin(componentID: led.id, pinID: "cathode"),
                end: .componentPin(componentID: gnd.id, pinID: "gnd"),
                color: .black,
                routingStyle: .orthogonal,
                waypoints: [GridPoint(x: 24, y: 7), GridPoint(x: 24, y: 11)]
            ),
            Wire(start: .componentPin(componentID: gnd.id, pinID: "gnd"), end: .componentPin(componentID: bat.id, pinID: "neg"), color: .black, routingStyle: .orthogonal)
        ]

        return CircuitDocument(
            title: "Free-Form LED & Switch",
            notes: "Point-to-point circuit wired directly on the open grid — no breadboard required. Toggle SW1 to turn LED1 on or off.",
            breadboards: [],
            components: [bat, sw, res, led, gnd],
            wires: wires
        )
    }

    public static func makeBlankFreeForm() -> CircuitDocument {
        CircuitDocument(
            title: "Untitled Circuit",
            notes: "Drag components from the left sidebar onto the open grid and wire them directly — no breadboard required.",
            breadboards: []
        )
    }

    public static func makeBlankBreadboard() -> CircuitDocument {
        let bb = BreadboardInstance(kind: .half400, label: "BB1", position: GridPoint(x: 6, y: 4))
        let v1 = ComponentInstance(typeID: "dc_voltage_source", label: "V1", position: GridPoint(x: 1, y: 2), properties: ["voltage": .double(5.0)])
        let gnd = ComponentInstance(typeID: "ground", label: "GND1", position: GridPoint(x: 0, y: 6))
        let wires: [Wire] = [
            Wire(start: .componentPin(componentID: v1.id, pinID: "pos"), end: .breadboardHole(breadboardID: bb.id, holeID: "T+1"), color: .red),
            Wire(start: .componentPin(componentID: v1.id, pinID: "neg"), end: .breadboardHole(breadboardID: bb.id, holeID: "T-1"), color: .black),
            Wire(start: .componentPin(componentID: v1.id, pinID: "neg"), end: .componentPin(componentID: gnd.id, pinID: "gnd"), color: .black)
        ]
        return CircuitDocument(
            title: "Blank Half-Size Breadboard",
            notes: "Drag components from the left sidebar onto the breadboard to start building!",
            breadboards: [bb],
            components: [v1, gnd],
            wires: wires
        )
    }
}
