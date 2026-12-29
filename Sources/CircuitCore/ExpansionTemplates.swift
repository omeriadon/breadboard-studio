import Foundation

/// Starters for the regulator, logic, sensor, motor driver and filter parts.
public enum ExpansionTemplates {
    public static let all: [CircuitTemplate] = [
        CircuitTemplate(
            id: "regulated_5v_supply",
            title: "5V Regulated Power Supply",
            subtitle: "A 9V battery, an LM7805, smoothing capacitors and an LED load.",
            category: "Power",
            build: { makeRegulatedSupply() }
        ),
        CircuitTemplate(
            id: "shift_register_clock",
            title: "74HC595 Shift Register & Clock",
            subtitle: "Two clock generators walk bits across an LED bar graph.",
            category: "Digital",
            build: { makeShiftRegister() }
        ),
        CircuitTemplate(
            id: "tmp36_voltmeter",
            title: "TMP36 Temperature Sensor",
            subtitle: "Read the sensor's output on a voltmeter and change the temperature.",
            category: "Sensors",
            build: { makeTemperatureSensor() }
        ),
        CircuitTemplate(
            id: "l293d_h_bridge",
            title: "L293D Motor H-Bridge",
            subtitle: "Two slide switches drive a DC motor forwards, backwards or to a stop.",
            category: "Motors",
            build: { makeHBridge() }
        ),
        CircuitTemplate(
            id: "rc_low_pass",
            title: "RC Low-Pass Filter",
            subtitle: "1 kΩ and 1 µF with a 159 Hz corner, ready for a Bode sweep.",
            category: "Analog",
            build: { makeLowPassFilter() }
        )
    ]

    // MARK: - Helpers

    private static func part(
        _ typeID: String,
        _ label: String,
        _ x: Int,
        _ y: Int,
        _ properties: [String: PropertyValue] = [:]
    ) -> ComponentInstance {
        ComponentInstance(typeID: typeID, label: label, position: GridPoint(x: x, y: y), properties: properties)
    }

    private static func wire(
        _ from: ComponentInstance,
        _ fromPin: String,
        _ to: ComponentInstance,
        _ toPin: String,
        _ color: WireColor = .green
    ) -> Wire {
        Wire(
            start: .componentPin(componentID: from.id, pinID: fromPin),
            end: .componentPin(componentID: to.id, pinID: toPin),
            color: color
        )
    }

    // MARK: - Templates

    public static func makeRegulatedSupply() -> CircuitDocument {
        let battery = part("battery_9v", "BAT1", 0, 2)
        let regulator = part("regulator_lm7805", "REG1", 10, 2)
        let input = part("capacitor_electrolytic", "C1", 10, 10, ["capacitance": .double(0.000_1)])
        let output = part("capacitor_electrolytic", "C2", 20, 10, ["capacitance": .double(0.000_01)])
        let resistor = part("resistor", "R1", 22, 2, ["resistance": .double(330)])
        let led = part("led_red", "LED1", 32, 2, ["color": .string("Red"), "forwardVoltage": .double(2), "maxCurrent": .double(0.03)])
        let ground = part("ground", "GND1", 0, 16)

        return CircuitDocument(
            title: "5V Regulated Power Supply",
            notes: "The LM7805 holds 5 V while the battery stays above 7 V. C1 and C2 smooth its input and output.",
            components: [battery, regulator, input, output, resistor, led, ground],
            wires: [
                wire(battery, "pos", regulator, "in", .red),
                wire(battery, "neg", regulator, "gnd", .black),
                wire(input, "pos", regulator, "in", .red),
                wire(input, "neg", regulator, "gnd", .black),
                wire(output, "pos", regulator, "out", .orange),
                wire(output, "neg", regulator, "gnd", .black),
                wire(regulator, "out", resistor, "a", .orange),
                wire(resistor, "b", led, "anode"),
                wire(led, "cathode", regulator, "gnd", .black),
                wire(battery, "neg", ground, "gnd", .black)
            ]
        )
    }

    public static func makeShiftRegister() -> CircuitDocument {
        let supply = part("dc_voltage_source", "V1", 0, 0, ["voltage": .double(5)])
        let shiftClock = part("clock_generator", "CLK1", 0, 8, ["frequencyHz": .double(4)])
        let data = part("clock_generator", "CLK2", 0, 16, ["frequencyHz": .double(0.5)])
        let register = part("ic_74hc595", "U1", 12, 4)
        let bar = part("led_bar_graph", "BAR1", 34, 6)
        let ground = part("ground", "GND1", 0, 24)
        let resistors = (0..<8).map { index in
            part("resistor", "R\(index + 1)", 22, index * 3, ["resistance": .double(330)])
        }

        var wires = [
            wire(supply, "pos", register, "vcc", .red),
            wire(supply, "pos", register, "srclr", .red),
            wire(supply, "neg", register, "gnd", .black),
            wire(supply, "neg", register, "oe", .black),
            wire(supply, "neg", ground, "gnd", .black),
            wire(shiftClock, "gnd", supply, "neg", .black),
            wire(data, "gnd", supply, "neg", .black),
            wire(shiftClock, "out", register, "srclk", .yellow),
            wire(shiftClock, "out", register, "rclk", .yellow),
            wire(data, "out", register, "ser", .blue)
        ]
        for (index, resistor) in resistors.enumerated() {
            wires.append(wire(register, "q\(index)", resistor, "a"))
            wires.append(wire(resistor, "b", bar, "a\(index + 1)"))
            wires.append(wire(bar, "k\(index + 1)", supply, "neg", .black))
        }

        return CircuitDocument(
            title: "74HC595 Shift Register & Clock",
            notes: "CLK1 shifts and latches; CLK2 supplies the data bit. The outputs lag one clock behind the shift register.",
            components: [supply, shiftClock, data, register, bar, ground] + resistors,
            wires: wires
        )
    }

    public static func makeTemperatureSensor() -> CircuitDocument {
        let supply = part("dc_voltage_source", "V1", 0, 2, ["voltage": .double(5)])
        let sensor = part("sensor_tmp36", "TMP1", 10, 2)
        let meter = part("voltmeter", "VM1", 20, 2)
        let ground = part("ground", "GND1", 0, 10)

        return CircuitDocument(
            title: "TMP36 Temperature Sensor",
            notes: "Select TMP1 and move the temperature. The output is 0.5 V plus 10 mV per °C.",
            components: [supply, sensor, meter, ground],
            wires: [
                wire(supply, "pos", sensor, "vcc", .red),
                wire(supply, "neg", sensor, "gnd", .black),
                wire(sensor, "vout", meter, "pos", .blue),
                wire(meter, "neg", supply, "neg", .black),
                wire(supply, "neg", ground, "gnd", .black)
            ]
        )
    }

    public static func makeHBridge() -> CircuitDocument {
        let logic = part("dc_voltage_source", "V1", 0, 0, ["voltage": .double(5)])
        let motorSupply = part("dc_voltage_source", "V2", 0, 8, ["voltage": .double(9)])
        let first = part("switch_spdt", "SW1", 10, 2, ["position": .string("A")])
        let second = part("switch_spdt", "SW2", 10, 8, ["position": .string("B")])
        let driver = part("ic_l293d", "U1", 18, 2)
        let motor = part("dc_motor", "M1", 28, 4)
        let ground = part("ground", "GND1", 0, 16)

        return CircuitDocument(
            title: "L293D Motor H-Bridge",
            notes: "SW1 and SW2 set IN1 and IN2. Different positions turn the motor; matching positions stop it.",
            components: [logic, motorSupply, first, second, driver, motor, ground],
            wires: [
                wire(logic, "pos", driver, "vcc1", .red),
                wire(logic, "pos", driver, "en1", .red),
                wire(motorSupply, "pos", driver, "vcc2", .orange),
                wire(logic, "neg", driver, "gnd1", .black),
                wire(motorSupply, "neg", logic, "neg", .black),
                wire(logic, "neg", ground, "gnd", .black),
                wire(logic, "pos", first, "a", .red),
                wire(logic, "neg", first, "b", .black),
                wire(logic, "pos", second, "a", .red),
                wire(logic, "neg", second, "b", .black),
                wire(first, "com", driver, "in1", .yellow),
                wire(second, "com", driver, "in2", .blue),
                wire(driver, "out1", motor, "pos"),
                wire(driver, "out2", motor, "neg")
            ]
        )
    }

    public static func makeLowPassFilter() -> CircuitDocument {
        let generator = part("function_generator", "FG1", 0, 4, [
            "waveform": .string("Sine"),
            "amplitude": .double(2),
            "frequency": .double(2),
            "dcOffset": .double(0)
        ])
        let resistor = part("resistor", "R1", 10, 4, ["resistance": .double(1_000)])
        let capacitor = part("capacitor_ceramic", "C1", 20, 4, ["capacitance": .double(0.000_001)])
        let input = part("oscilloscope_probe", "CH1", 8, 0, ["channelColor": .string("Yellow")])
        let output = part("oscilloscope_probe", "CH2", 22, 0, ["channelColor": .string("Blue")])
        let ground = part("ground", "GND1", 0, 12)

        return CircuitDocument(
            title: "RC Low-Pass Filter",
            notes: "The corner frequency is 1 / (2πRC), about 159 Hz. Sweep from FG1 to CH2 for the Bode plot.",
            components: [generator, resistor, capacitor, input, output, ground],
            wires: [
                wire(generator, "pos", resistor, "a", .red),
                wire(resistor, "b", capacitor, "a", .blue),
                wire(capacitor, "b", generator, "neg", .black),
                wire(generator, "neg", ground, "gnd", .black),
                wire(generator, "pos", input, "probe", .yellow),
                wire(resistor, "b", output, "probe", .blue)
            ]
        )
    }
}
