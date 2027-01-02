# Keyboard shortcuts

Taken from the code: the menu bar in `AppDelegate`, the key handlers in `CircuitCanvasNSView` and `PCBCanvasNSView`, and the iOS views. Single-letter keys do nothing while you are typing in a text field.

## Mac: menus

| Keys | Action |
|---|---|
| ⌘, | Settings |
| ⌘H / ⌥⌘H / ⌘Q | Hide / Hide Others / Quit |
| ⌘N | New circuit |
| ⌘T | New tab |
| ⇧⌘N | New breadboard circuit |
| ⌥⌘N | New from template |
| ⌘O | Open |
| ⌘W / ⇧⌘W | Close tab or window / Close window |
| ⌘S / ⇧⌘S | Save / Save As |
| ⇧⌘E | Export PNG |
| ⌘Z / ⇧⌘Z | Undo / Redo |
| ⌘X / ⌘C / ⌘V | Cut / Copy / Paste |
| ⌘A / ⇧⌘A | Select all / Deselect all |
| ⌘D | Duplicate |
| ⇧D | Repeat last placement |
| M / G | Move (detach wires) / Drag (stretch wires) |
| ⌘⌫ (⌫ on the canvas) | Delete |
| V / W / H / P | Select / Wire / Pan / Probe tool |
| A | Quick add component |
| T / L | Add label / Add net label |
| ⇧P | Add power port |
| E | Quick edit value |
| R / ⇧R | Rotate clockwise / counter-clockwise |
| X / Y | Flip horizontal / vertical |
| ⌘B | Bundle or unbundle wire bus |
| ⌘P | Simulate mode |
| ⌥⌘P / ⌥⇧⌘P | Play or pause / Step once |
| ⇧⌘K | Reset simulation |
| ⌘3 | Oscilloscope |
| ⌥⌘A | Circuit analyzer |
| ⇧⌘M | Multimeter |
| ⌃⌘1 / ⌃⌘2 / ⌃⌘3 | Breadboard / Schematic / PCB view |
| ⌥⌘S | Split view |
| ⇧⌘P | Command palette |
| ⌘1 / ⌘2 | Library sidebar / Inspector sidebar |
| ⌃⌘M | Mini-map |
| ⌘F | Find a component |
| ⌥⌘I | AI Assistant |
| ⌃⌘4 | 3D preview |
| ⌥⌘B | Bill of materials |
| ⌘+ / ⌘− | Zoom in / out |
| ⌘0 / ⌘9 | Actual size / Zoom to fit |
| ⌥⌘T | Show / hide toolbar |
| ⇧⌘T | Show / hide tab bar |
| ⇧⌘\ | Show all tabs |
| ⌃⌘F | Enter / exit full screen |
| ⌘M | Minimise |
| ⌃⇥ / ⌃⇧⇥ | Next / previous tab |
| ⇧⌘1 | Welcome window |
| ⌘/ | Keyboard shortcuts window |
| ? | Cheat sheet |

## Mac: breadboard and schematic canvas

| Keys | Action |
|---|---|
| Return | Finish the wire at its last bend. With no bends, cancel it. Commits a move or drag. |
| Esc | Cancel the current gesture, probe, placement or wire, then leave the tool, then clear the selection |
| Arrows / ⇧ arrows | Move the selection one / five grid squares |
| ⌫ or ⌦ | Remove the last bend while wiring, otherwise delete the selection |
| Tab or F | Flip the elbow while wiring |
| R / ⇧R | Rotate the part being placed, or the selection |
| Space + drag, middle drag | Pan |
| Scroll | Pan (or zoom, if the mouse wheel is set to zoom) |
| ⌥ or ⌘ + scroll, pinch | Zoom |
| Click / ⇧ click | Select / add to or remove from the selection |
| Double-click a wire | Add a bend |
| Double-click a label | Edit it |
| ⌥ click a bend | Remove it |
| Right-click a bend | Remove it |
| Right-click | Cancel the current gesture, or open the menu |
| ⌥ drag a wire end | Move every wire end at that point together |
| Click (probe tool) | Probe voltage on a wire or pin, current through a part |
| Drag (probe tool) | Voltage between two points |
| ⌥ click a part (simulating) | Probe its power |

## Mac: PCB canvas

| Keys | Action |
|---|---|
| V / W / H | Select / Route / Pan |
| / | Switch between front and back copper |
| R / ⇧R | Rotate the selected footprints |
| Return, or double-click | Finish the route |
| Esc | Cancel the route, then leave the tool, then clear the selection |
| ⌫ or ⌦ | Delete the selected traces and vias |
| Arrows / ⇧ arrows | Move the selected footprints one / five grid squares |
| Space + drag | Pan |
| ⌥ or ⌘ + scroll, pinch | Zoom |
| ⇧ click | Add to the selection |
| ⌥ + drag | Lasso select |

## Mac: panels

| Where | Keys | Action |
|---|---|---|
| Power port picker | ↑ ↓, 1–9, Return or Space, Esc | Choose, pick by number, insert, cancel |
| Cheat sheet | ? or Esc | Close |
| Sheets | Esc / Return | Cancel / default button |
| Outline list | ↑ ↓ | Move and reveal on the canvas |
| Part designer canvas | ⌫ or ⌦ | Delete the selection |

## iPad (hardware keyboard)

| Keys | Action |
|---|---|
| ⌘Z / ⇧⌘Z | Undo / Redo |
| Arrows / ⇧ arrows | Move the selection one / five grid squares |
| R | Rotate the selected parts |
| ⌫ | Delete the selection |
| Space | Play or pause |
| ⌘+ / ⌘− / ⌘0 | Zoom in / out / reset |
| ⌃⌘4 | 3D preview |
| ⌘F | Find a component |
| Esc | Cancel placement, or close settings |

These come from the code. None has been tried on a physical iPad.

## Review

No two commands share a key combination.

Clashes with macOS conventions, left for the owner to decide:

- ⌘P usually prints. Here it toggles simulation.
- ⇧⌘P opens the command palette, which sits next to ⌘P.
- ⌘1 and ⌘2 toggle panels while ⌃⌘1–⌃⌘3 switch views. Most apps give views the plain ⌘ digits.

Missing or hard to find:

- The iPad has no shortcuts for duplicate, save, copy, paste, select all, tools, or switching between breadboard, schematic, and PCB views.

Suggested changes: move simulation to ⌘R, keep ⌘P free for printing, and add the iPad shortcuts above.
