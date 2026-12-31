# Board Scripting Guide

The Raspberry Pi Pico, Arduino Uno R3, ESP32 DevKit and Raspberry Pi 4 parts can run a short pin script. No compiler is needed. (Other parts in the Boards category do not take scripts.)

---

## Supported Boards

| Board | `typeID` | Logic Voltage | Output Resistance | Input Resistance | Example Pin Names |
| --- | --- | --- | --- | --- | --- |
| **Raspberry Pi Pico** | `raspberry_pi_pico` | `3.3 V` | `33 Ω` | `1 MΩ` | `GP0`–`GP7`, `GP11`–`GP15` (or bare `0`, `1`, `15`) |
| **Arduino Uno R3** | `arduino_uno_r3` | `5.0 V` | `33 Ω` | `1 MΩ` | `D0`–`D13`, `A0`–`A5` (or bare `2`, `13`) |
| **ESP32 DevKit** | `esp32_devkit` | `3.3 V` | `33 Ω` | `1 MΩ` | `D2`, `D4`, `D5`, `D18`, `D19`, `GPIO2` (input-only: `D34`, `D35`, `VN`, `VP`) |
| **Raspberry Pi 4** | `raspberry_pi_4` | `3.3 V` | `33 Ω` | `1 MΩ` | `GP17`, `GP18`, `GP27`, `GP22`, `GP23`, `GPIO17` (or bare `17`) |

- Any pin written to by a script is automatically configured as a `33 Ω` push-pull output; all other GPIO pins act as `1 MΩ` inputs and can be read in `IF` conditions (threshold = `logicVoltage / 2`).
- Editing a script automatically restarts it from line 1.
- If both **Script Preset** and custom **Script** text are set, custom script text takes precedence. Leave both empty/None to use manual per-pin Inspector modes (`LOW`, `HIGH`, `BLINK`, `INPUT`).

---

## Built-In Presets

Select a preset from the **Script Preset** picker in the Inspector — pin names automatically adapt to whichever board you placed:

| Preset | Behavior | Default Output Pins (Pico / Uno / ESP32 / RPi 4) |
| --- | --- | --- |
| **None** | Disables scripting; reverts to manual per-pin Inspector modes | — |
| **Blink** | Toggles the first output pin every 500 ms (1 Hz) | `GP0` / `D2` / `D2` / `GP17` |
| **Knight Rider Chase** | Sweeps a 120 ms pulse back and forth across 4 output pins | `GP0–GP3` / `D2–D5` / `D2,D4,D5,D18` / `GP17,27,22,23` |
| **Traffic Light** | Cycles Red (2 s) → Green (2 s) → Amber (600 ms) | First 3 outputs |
| **Binary Counter** | Counts 0–15 in 4-bit binary, advancing every 300 ms | All 4 outputs |
| **Button Controlled LED** | Mirrors a button input pin onto an LED output every 20 ms | `GP4 → GP0` / `D7 → D13` / `D19 → D2` / `GP4 → GP17` |

---

## Language Syntax

- Write **one command per line**, or separate multiple commands on one line with `;`.
- Keywords are **case-insensitive** (`HIGH`, `high`, `High` all work).
- Comments start with `#` or `//` and run to the end of the line.
- Pin names accept the pin's **label** (`GP0`, `D13`), its internal **pin ID** (`gp0`, `gpio17`, `d13`), or a **bare GPIO number** (`0`, `13`, `17`).

| Command | Syntax | Description |
| --- | --- | --- |
| **Set High** | `HIGH <pin>` | Drives `<pin>` to 100% logic voltage (`3.3 V` or `5.0 V`). |
| **Set Low** | `LOW <pin>` | Drives `<pin>` to `0 V` (0% duty). |
| **Toggle** | `TOGGLE <pin>` | Flips `<pin>` between 0% and 100% duty. |
| **PWM Output** | `PWM <pin> <duty>` | Drives a **490 Hz** switching PWM waveform with duty cycle `0` to `100` (%). |
| **Wait** | `WAIT <ms>` | Pauses script execution for `<ms>` milliseconds (drift-free scheduling). |
| **Conditional** | `IF <pin> == HIGH THEN <cmd>` | Runs `<cmd>` only if `<pin>` is `HIGH` (or `LOW`). Can be nested. |
| **Loop** | `LOOP` | Jumps back to the first command. |

---

## PWM

`PWM <pin> <duty>` works like this:
- During **transient simulation**, it switches between `0 V` and `logicVoltage` at **490 Hz** (matching Arduino `analogWrite`), and schedules exact rising/falling edges into SPICE Engine v2's adaptive substepper.
- At **DC operating point**, it outputs the average voltage `logicVoltage × (duty / 100)`.
- LED brightness and motor speed are averaged over time, while the scope shows the square wave.

---

## Live Diagnostics

Both the Inspector and **ERC** (`BoardScriptEngine.problems`) validate scripts in real time and report:
- **Syntax errors** with exact line numbers (`script line 4: cannot read “…”`).
- **Unknown pins** that do not exist on the selected board (`script uses unknown pin GP99`).
- **Input-only pin writes** (e.g., trying to `HIGH` or `PWM` ESP32's `D34`, `D35`, `VN`, or `VP`).

---

## Examples

### 1. LED fade (Raspberry Pi Pico)
Wire a red LED and 220 Ω resistor from `GP0` to `GND`:

```text
# Fade on GP0
PWM GP0 10; WAIT 120
PWM GP0 25; WAIT 120
PWM GP0 50; WAIT 120
PWM GP0 75; WAIT 120
PWM GP0 100; WAIT 200
PWM GP0 75; WAIT 120
PWM GP0 50; WAIT 120
PWM GP0 25; WAIT 120
PWM GP0 10; WAIT 120
PWM GP0 0;  WAIT 250
LOOP
```

### 2. Debounced Button Toggle Switch (Arduino Uno R3)
Wire a pushbutton from `5V` to `D7` (with a 10 kΩ pull-down resistor to `GND`), and an LED + 330 Ω resistor on `D13`:

```text
// Toggle D13 each time D7 is pressed
IF D7 == HIGH THEN TOGGLE D13
IF D7 == HIGH THEN WAIT 250
WAIT 20
LOOP
```

### 3. Two-Speed Fan / Motor Controller (ESP32 DevKit)
Wire a toggle switch to `D19` (pull-down to `GND`) and an N-MOSFET gate to `D2` driving a DC motor (with a flyback diode!):

```text
# Low speed (40% PWM) normally, full speed (100%) when D19 is HIGH
IF D19 == LOW  THEN PWM D2 40
IF D19 == HIGH THEN PWM D2 100
WAIT 50
LOOP
```

### 4. Dual-Rail Alternating Strobe (Raspberry Pi 4)
Wire red and blue LEDs (each with a 220 Ω resistor) to `GP17` and `GP27`:

```text
# Double-flash red, then double-flash blue
HIGH GP17; WAIT 80; LOW GP17; WAIT 80
HIGH GP17; WAIT 80; LOW GP17; WAIT 180
HIGH GP27; WAIT 80; LOW GP27; WAIT 80
HIGH GP27; WAIT 80; LOW GP27; WAIT 180
LOOP
```
