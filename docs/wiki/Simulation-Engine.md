# Simulation Engine

The simulator (`Sources/CircuitEngine`) is a modified nodal analysis solver written in Swift. It solves a DC operating point, then steps through time.

## Building the circuit
Pins, breadboard strips, wires, matching net labels and board power rails are merged into nets. Custom ICs are flattened into their parts. `ground` is 0 V. With no ground, a supply's negative terminal is used and a diagnostic says so. Parts of the circuit with no DC path to ground are weakly tied to 0 V, with a diagnostic.

## Devices
| Device | Model |
| --- | --- |
| Diode, LED | Shockley equation with series resistance, fitted to the forward voltage |
| Zener | Diode plus reverse breakdown |
| NPN, PNP | Ebers-Moll, including saturation and reverse operation |
| N and P MOSFET | Level 1 square law with channel-length modulation and body diode |
| Transformer | Two coupled inductors; passes AC, blocks DC |
| Logic, 555, op-amps | Outputs are driven from the part's own supply pins |

Junction voltages are limited between Newton steps, and thermal voltage is 25.852 mV.

## Solving
- Newton-Raphson, up to 100 iterations. A result is accepted when voltages settle and the current balance at every node is within tolerance.
- If that fails: Gmin stepping (from 10⁻² S down to 10⁻¹² S), then source stepping in 20 steps.
- If it still fails, readings are marked approximate.
- Digital parts, relays and fuses change state after a solve, with up to 256 follow-up cycles. A loop that never settles is reported as oscillation.

## Time stepping
- Trapezoidal integration, with backward Euler for the step after a sudden change.
- Each frame is split into up to 2,000 substeps, smaller around fast sources, LC resonances and clock or PWM edges. A substep with too much error is undone and retried at half size.
- LED brightness and motor speed are averaged over the substeps.

## Heat and damage
Resistors, LEDs, diodes, Zeners, transistors, MOSFETs, electrolytic capacitors, fuses and the LM7805, AMS1117 and LM317 regulators have a simple thermal model, at 25 °C ambient. Parts are flagged as warm or overloaded, regulators shut down when too hot, and fuses open. Ratings are typical values and are no substitute for a datasheet.

## Limits
This is a teaching and design aid. Models are simplified, many ICs are behavioural, and results should be checked before you rely on them for hardware.
