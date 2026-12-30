# Simulation and analysis

[← README](../README.md) · Next: [MCP and AI](mcp-and-ai.md)

## Edit and Simulate modes

Edit mode is still. <kbd>⌘P</kbd> starts simulating: switches respond, current flows and readings update. You can pause, single step, reset, and run at 0.25× to 2× speed.

## The solver

- **Modified Nodal Analysis (MNA)** over the circuit's nets
- **Newton-Raphson** iteration for nonlinear parts
- **Backward-Euler** transient steps
- A separate small-signal AC solver for Bode plots

If there is no ground symbol, a source's negative terminal is used as 0 V and a diagnostic says so. If the solver does not converge, readings are marked as approximate.

## Multimeter

<kbd>⇧⌘M</kbd>. Place the red and black probes on pins or holes.

| Mode | Shows |
| --- | --- |
| DC voltage | V(red) − V(black) |
| Differential and node info | Each probed node |
| Continuity and resistance | Shorts, opens and resistance through passive parts |

## Oscilloscope

Add an **Oscilloscope Probe**, wire it to a node, and open the drawer with <kbd>⌘3</kbd> to see live waveforms. The drawer also lists diagnostics; click one to select the part.

## Circuit Analyzer

<kbd>⌥⌘A</kbd>. None of these change your circuit.

| Tab | What it does |
| --- | --- |
| **DC Sweep** | Steps a numeric property and plots the probe |
| **AC Bode Plot** | Gain and phase over frequency, with the −3 dB cutoff |
| **Truth Table** | Tries every combination of up to 10 switches or supplies. Each row is a DC solution, so clocked parts are not stepped |
| **FFT Spectrum** | Hann-windowed radix-2 FFT (512–4096 samples) with fundamental and THD |

## Electrical rules check (ERC)

Run it from the Simulation menu. It flags, among other things:

- shorted supplies
- an LED across a supply with no resistor
- reverse-polarized electrolytic capacitors
- resistors over their power rating
- regulators below dropout voltage
- floating logic inputs
- mistakes in board scripts

## Board scripts

Raspberry Pi, Pico, Arduino and ESP32 boards can drive their pins from a short script. Pick a preset (Blink, Knight Rider Chase, Traffic Light, Binary Counter, Button Controlled LED) or write your own in the Inspector.

```text
# Blink D13 while D7 is high
IF D7 == HIGH THEN HIGH D13
WAIT 500
LOW D13
WAIT 500
LOOP
```

| Command | Effect |
| --- | --- |
| `HIGH pin`, `LOW pin`, `TOGGLE pin` | Set an output |
| `PWM pin duty` | Duty cycle from 0 to 100 |
| `WAIT ms` | Pause the script |
| `IF pin == HIGH THEN command` | Run a command conditionally (`LOW` also works) |
| `LOOP` | Start again from the top |

Write one command per line or separate them with `;`. Comments start with `#` or `//`. This is a small pin-scripting language, not Arduino or Python code.
