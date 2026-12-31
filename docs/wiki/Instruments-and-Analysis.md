# Instruments and Analysis

## Multimeter (⇧⌘M)
Place the red and black probes on pins or holes.

| Mode | Reads |
| --- | --- |
| DC V | Voltage from black to red |
| Nodes | Each probe's voltage and the difference |
| Resistance | Continuity, open circuit or resistance through passive parts |

## Oscilloscope (⌘3)
While simulating, add a trace with any of these:
- ⌥-click a wire or pin, or use the Probe tool (P): click for voltage or current, drag between two points for a difference, ⌥-click a part for power
- Place an **Oscilloscope Probe** part and wire its `IN` pin

The scope has a rising or falling edge trigger, two time cursors, and statistics per channel: average, RMS, min, max, peak to peak, frequency and duty cycle. The drawer's second tab is the logic analyzer. **Simulation → Clear Oscilloscope** empties the traces.

## Circuit Analyzer (⌥⌘A)
Analyses work on a copy of the circuit and do not change your document.

| Tab | What it does |
| --- | --- |
| DC Sweep | Steps one numeric property and plots output voltage and current |
| AC Bode | Gain and phase against frequency, with the −3 dB point. Needs a source and a probe |
| Truth Table | Drives up to 10 switches or supplies through every combination and reads the chosen outputs |
| FFT | Spectrum of a probed signal: fundamental, peak and distortion |
| Parametric | One curve per value of a property, as DC, transient or AC |
| Monte Carlo | Repeated runs with part values spread within a tolerance, shown as a histogram |
| Logic Analyzer | Captures digital channels and decodes PWM, UART, SPI or I²C |

Truth tables solve each row as a fresh DC state, so they suit combinational logic, not clocked circuits.

## Rules check
**Simulation → Run Electrical Rules Check (ERC)**, or the `run_erc_lint` MCP tool.

| Finds | Severity |
| --- | --- |
| Supply shorted to ground | Error |
| LED across a supply with no resistor | Error |
| Reversed electrolytic capacitor | Error |
| Two outputs fighting on one net | Error |
| Resistor over its power rating | Warning |
| LM7805 or AMS1117 below dropout | Warning |
| Floating logic inputs | Warning |
| Unpowered chip or board | Warning |
| Transistor-switched coil or motor with no flyback diode | Warning |
| Board script problems | Warning |
| Two parts with the same designator | Warning |
| Wire ending in nothing | Warning |
| Net label used once, not on a pin, or two spellings that differ slightly | Warning |
