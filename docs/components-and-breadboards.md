# Components and breadboards

[← README](../README.md) · Next: [Simulation and analysis](simulation-and-analysis.md)

## Breadboards

| Board | Notes |
| --- | --- |
| Full-size | 830 tie points |
| Half-size | 400 tie points |
| Mini | 170 tie points |
| Power rail strip | Rails only |
| Custom | 4–100 columns, with optional top rails, bottom rails and terminal strips |

Holes in the same strip or rail are connected, as on a real board. Add boards from the library or Circuit → Add Breadboard. A circuit can hold several.

## Free-form and breadboards together

Parts can sit on a breadboard or anywhere on the canvas, and wires can run between the two. **Circuit → Allow Free-Form Placement** turns off-board placement on or off. When it is off and the circuit has a breadboard, parts must go on a board.

## Built-in parts (99)

| Category | Parts |
| --- | --- |
| **Power & Sources** (15) | DC power supply, 9 V battery, AA pack, CR2032, USB 5 V rail, ground, function generator, clock generator, LM7805, AMS1117-3.3, LiPo pack, solar cell, DC barrel jack, LM317, TL431 |
| **Passives** (11) | Resistor, potentiometer, slide potentiometer, electrolytic and ceramic capacitors, inductor, fuse, LDR, NTC thermistor, 16 MHz crystal, step-down transformer |
| **Diodes & LEDs** (15) | 1N4148, 5.1 V Zener, red, green, blue, yellow, white and RGB LEDs, 7-segment display, 10-segment bar graph, WS2812B strip, DB107 bridge rectifier, 1N5819 Schottky, infrared LED, IR photodiode |
| **Switches & Input** (12) | Toggle, pushbutton, slide switch, 4-way DIP switch, relay, solid-state relay, rotary encoder, joystick, PIR, ultrasonic (HC-SR04), Hall effect, electret microphone |
| **Transistors & ICs** (30) | 2N2222, 2N3906, N-channel MOSFET, LM741, LM358, LM339, LM386, 555, 74HC00 / 02 / 04 / 08 / 14 / 32 / 74 / 86 / 138 / 161 / 595, CD4017, CD4511, L293D, PC817, 4-channel level shifter, TMP36, ACS712, 74HC4051, 74HC165, 24LC256, DS3231 |
| **Boards & MCUs** (4) | Raspberry Pi 4, Raspberry Pi Pico, Arduino Uno R3, ESP32 DevKit |
| **Outputs & Probes** (12) | Piezo buzzer, speaker, DC motor, servo, 28BYJ-48 stepper, OLED 128×64, 16×2 LCD, 4-digit 7-segment, voltmeter, ammeter, oscilloscope probe, logic probe |

Boards can run [pin scripts](simulation-and-analysis.md#board-scripts).

## Custom ICs

Select parts and choose **Circuit → Package Selection as Custom IC…** to turn them into a reusable chip. To write a new part in Swift, see [custom components](architecture-and-custom-components.md#adding-a-component).

## Physical and schematic rendering

Switch with **View → Render Style**:

- **Physical** draws parts as they look in real life.
- **Schematic** draws circuit-diagram symbols and ignores the breadboard finish.

Settings also offers canvas themes, grid styles and breadboard finishes.

## Labels

- **Standalone labels:** press <kbd>T</kbd> to add text anywhere. Double-click to edit it.
- **Component labels:** drag a part's name or value to move it. A dashed leader line points back to the part. Double-click to reset the position.

## Editing tools

- Rotate with <kbd>R</kbd> or <kbd>⇧R</kbd>, and duplicate with <kbd>⌘D</kbd>.
- Align two or more parts, or distribute three or more.
- Search parts, boards, templates and actions with <kbd>⌘K</kbd>.
