# Canvas and Views

## Tools
| Tool | Key | Use |
| --- | --- | --- |
| Select | V | Select, move and reshape |
| Wire | W | Draw wires |
| Pan | H | Drag the canvas |
| Probe | P | Put voltage and current traces on the scope |

Space-drag or two-finger scroll pans from any tool. Pinch, or ⌘/⌥ with the scroll wheel, zooms. ⌘9 fits the circuit, ⌘0 returns to 100%.

## Placing parts
Drag from the library, press **A** to quick-add, or use the command palette. With parts selected:
- **R / ⇧R** rotate. **X / Y** flip.
- **M** moves them and detaches their wires. **G** drags them and stretches the wires. Return places, Esc cancels.
- **⌘D** duplicates. **⇧D** repeats the last placement.
- **E** edits the main value. It accepts forms such as `4.7k`, `100n` and `50%`.
- **Circuit → Align** needs two or more parts, **Distribute** three or more.

While simulating, selecting one adjustable part (potentiometer, supply, sensor and so on) shows a slider over the canvas.

## Wiring
1. Click a pin, hole or grid point to start.
2. Click empty canvas to add a bend. ⇥ or F flips the elbow. ⌫ removes the last bend.
3. Click a target to finish. Return finishes at the last bend. Right-click cancels.

Clicking an existing wire joins to it. Select a wire to drag its ends or bends, double-click to add a bend, and ⌥-click a bend to remove it. ⌥-dragging an end moves every end at that point.

The **Circuit** menu also has routing style (Orthogonal, Jumper, Straight), colour, Auto-Route Wires, Clean Up Wires, Reset Selected Wire Waypoints and Bundle / Unbundle Bus (⌘B).

## Breadboards
| Board | Columns | Power rails | Terminal strips |
| --- | --- | --- | --- |
| Full size (830) | 63 | top and bottom | yes |
| Half size (400) | 30 | top and bottom | yes |
| Mini (170) | 17 | none | yes |
| Power rail strip | 30 | top | no |
| Custom | 4 to 100 | your choice | your choice |

Holes are joined as on a real board: five-hole column strips, and long power rails. Finishes are Classic Ivory, Slate Dark and Translucent Blue.

## Labels
- **T** adds a text label.
- **L** adds a net label. Labels with the same name are one net. Names are case-sensitive. `GND` or `0` is ground. New ones are named `NET1`, `NET2`, …
- **⇧P** adds a power port: GND, VCC, +3.3V, +5V, +12V, −12V or VBAT.
- Drag a part's name or value to move it; a dashed line keeps it attached. Double-click to reset.

## Equation blocks
**Circuit → Add Equation Block**, or any label starting with `=`, shows a calculated value, for example `= V(OUT) * 2`. `V(net)` reads a net voltage, `I(part)` a current and `P(part)` a power. Functions: `abs sqrt log10 ln sin cos db`.

## Views
| View | Key | Shows |
| --- | --- | --- |
| Breadboard | ⌃⌘1 | The physical layout |
| Schematic | ⌃⌘2 | Circuit symbols |
| PCB | ⌃⌘3 | The board, see [PCB](PCB-Layout-and-Gerber-Export) |
| Split | ⌥⌘S | Two views side by side, with selection highlighted in both |

## Display
**View** menu: colour theme, render style, grid style, crosshairs, snapping, pin labels, designators, values, current flow, voltage heat-map and mini-map (⌘4).
