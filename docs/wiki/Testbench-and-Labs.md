# Testbench and Guided Labs

## Testbench
**Simulation → Testbench…** builds a list of pass or fail checks and runs them against the circuit without changing it.

| Check | Examples of what is measured |
| --- | --- |
| DC voltage or current | A value within a minimum and maximum |
| Transient | Rise and fall time, overshoot, ripple, frequency, duty cycle, min, max, average |
| AC response | −3 dB cutoff, passband gain, gain at a frequency, phase margin |
| No damage | No part overloaded, shut down or blown |
| Max temperature | No part above a limit |

Fill in at least one limit for each check. Numbers accept prefixes such as `10m` and `4.7k`. A testbench can be saved to a file and opened again.

## Guided labs
Start one from the Welcome window or ⌥⌘N, then **Simulation → Check Lab Work…** to see which objectives are met.

| Lab | Level | Task | Objectives |
| --- | --- | --- | --- |
| Safe LED Current | Beginner | Light the red LED from the 9 V battery without overdriving it. | LED current is between 10 and 25 mA; The LED is lit with no rule-check warnings |
| Precision Voltage Divider | Beginner | Make 3.3 V from a 9 V supply and read it on the VOUT meter. | The 9 V supply is the only power source; VOUT reads 3.3 V ± 0.15 V; Uses at least two resistors |
| 5V Regulated Bench Supply | Intermediate | Use an LM7805 to turn 9 V into a steady 5 V that can feed a load. | Uses the LM7805; VOUT reads 5.0 V ± 0.1 V; A load resistor draws at least 10 mA at 5 V |
| NPN Transistor Switch | Intermediate | Control a load of more than 10 mA with a base current under 1 mA. | Collector current is over 10 mA with SW1 closed; Base current is under 1 mA; The transistor is fully on (VCE under 0.5 V); Opening SW1 turns the load off |
| RC Low-Pass Filter | Intermediate | Build a filter from FG1 to the VOUT meter with its −3 dB point near 720 Hz. | Uses a resistor; Cutoff is 720 Hz ± 10%; High frequencies are reduced |
| Logic Gate Verification | Intermediate | Wire a 74HC08 AND gate to two switches and show its output on a logic probe. | The 74HC08 is powered; The probe reads a 74HC08 output; The truth table matches AND |
| CD4017 LED Chaser | Advanced | Clock a CD4017 so that LEDs light one after another. | The CD4017 is powered; At least four LEDs light one at a time; No LED draws more than 25 mA |
| Full-Wave Bridge Rectifier | Advanced | Turn the 50 Hz AC from FG1 into smooth DC across a load, read on VOUT. | A bridge rectifier is fed from AC; Output stays positive, averaging at least 6 V; Ripple is 1 V peak to peak or less; The load draws at least 5 mA |
