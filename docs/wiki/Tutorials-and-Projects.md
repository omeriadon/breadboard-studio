# Tutorials

Each circuit is wired pin to pin on a free-form canvas (⌘N). Place parts with **A**, wire with **W**, and press ⌘P to simulate. The values quoted for tutorials 1, 2 and 4 were checked in the simulator.

## 1. LED and resistor
Parts: DC Power Supply (5 V), Ground, Resistor (220 Ω), Red LED.

1. Supply `+` to resistor `1`.
2. Resistor `2` to LED `+`.
3. LED `−` to supply `−`.
4. Supply `−` to Ground.
5. Simulate. The LED lights at about 14 mA, with about 2.0 V across it and 3.0 V across the resistor.
6. Press ⇧⌘M and probe each side of the resistor to confirm.

## 2. Transistor switch
Parts: 9V Battery, Ground, Pushbutton, two Resistors (10 kΩ and 330 Ω), Green LED, NPN Transistor.

1. Battery `−` to Ground and to transistor `E`.
2. Battery `+` to pushbutton `1`; pushbutton `2` to the 10 kΩ resistor; its other end to transistor `B`.
3. Battery `+` to the 330 Ω resistor; its other end to LED `+`; LED `−` to transistor `C`.
4. Simulate and hold the pushbutton. About 20 mA flows through the LED and the transistor saturates. Release it and the LED goes out.

## 3. RC low-pass filter
Parts: Function Generator (Sine), Ground, Resistor (1 kΩ), Ceramic Capacitor (100 nF), Oscilloscope Probe.

1. Generator `GND` to Ground.
2. Generator `OUT` to the resistor.
3. Resistor's other end to the capacitor and the probe `IN`.
4. Capacitor's other end to Ground.
5. Open the analyzer (⌥⌘A), choose **AC Bode**, pick the generator as source and the capacitor as probe, and run from 10 Hz to 100000 Hz.
6. The −3 dB point should be near 1 / (2π × 1 kΩ × 100 nF) ≈ 1.6 kHz.

## 4. 555 blinker
Parts: DC Power Supply (5 V), Ground, 555 Timer IC, Resistors (10 kΩ, 47 kΩ, 220 Ω), Electrolytic Capacitor (10 µF), Red LED.

1. Supply `−`, 555 `GND` and Ground together.
2. 555 `VCC` and `RST` to supply `+`.
3. 10 kΩ from supply `+` to `DIS`.
4. 47 kΩ from `DIS` to `THR`.
5. Wire `THR` to `TRIG`.
6. Capacitor `+` to `THR`, `−` to Ground.
7. `OUT` to the 220 Ω resistor, then LED `+`; LED `−` to Ground.
8. Simulate. The LED blinks about 1.4 times a second, and `THR` swings between 1.67 V and 3.33 V.

For a microcontroller project, see the examples in [Board Scripting](Board-Scripting-Guide).
