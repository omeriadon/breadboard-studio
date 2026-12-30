# Shortcuts and canvas gestures

[← README](../README.md) · Next: [Architecture and custom components](architecture-and-custom-components.md)

<kbd>⌘/</kbd> lists the menu shortcuts in the app. <kbd>⌘K</kbd> opens the Command Palette.

## Tools and editing

| Keys | Action |
| --- | --- |
| <kbd>V</kbd> / <kbd>W</kbd> / <kbd>H</kbd> | Select / Wire / Pan |
| <kbd>R</kbd> / <kbd>⇧R</kbd> | Rotate clockwise / counter-clockwise |
| <kbd>T</kbd> | Add label |
| <kbd>⌘D</kbd> | Duplicate |
| <kbd>⌫</kbd> | Delete |
| <kbd>⌘Z</kbd> / <kbd>⇧⌘Z</kbd> | Undo / redo |
| <kbd>⌘A</kbd> / <kbd>⇧⌘A</kbd> | Select all / deselect all |
| <kbd>⌘K</kbd> | Command Palette |

## Files and windows

| Keys | Action |
| --- | --- |
| <kbd>⌘N</kbd> / <kbd>⇧⌘N</kbd> | New free-form / breadboard circuit |
| <kbd>⌥⌘N</kbd> | New from template |
| <kbd>⌘T</kbd> | New tab |
| <kbd>⌘W</kbd> / <kbd>⇧⌘W</kbd> | Close tab / window |
| <kbd>⌘O</kbd> | Open |
| <kbd>⌘S</kbd> / <kbd>⇧⌘S</kbd> | Save / Save As |
| <kbd>⇧⌘1</kbd> | Welcome window |
| <kbd>⌘,</kbd> | Settings |

## Simulation

| Keys | Action |
| --- | --- |
| <kbd>⌘P</kbd> | Simulate / Edit |
| <kbd>⇧⌘P</kbd> | Pause / resume |
| <kbd>⌥⌘P</kbd> | Single step |
| <kbd>⇧⌘K</kbd> | Reset |
| <kbd>⇧⌘M</kbd> | Multimeter |
| <kbd>⌥⌘A</kbd> | Circuit Analyzer |

## View

| Keys | Action |
| --- | --- |
| <kbd>⌘1</kbd> / <kbd>⌘2</kbd> | Library / Inspector |
| <kbd>⌘3</kbd> / <kbd>⌘4</kbd> | Oscilloscope / Mini-map |
| <kbd>⌘+</kbd> / <kbd>⌘-</kbd> | Zoom in / out |
| <kbd>⌘0</kbd> / <kbd>⌘9</kbd> | Actual size / zoom to fit |
| <kbd>⌃⌘F</kbd> | Full screen |

## Moving around

- **Pan:** scroll, <kbd>Space</kbd>-drag or middle-drag.
- **Zoom:** pinch, or <kbd>⌘</kbd>/<kbd>⌥</kbd> + scroll.

## Wiring

Only **Wire mode** (<kbd>W</kbd>) starts wires. **Select mode** (<kbd>V</kbd>) selects, moves and reshapes.

### While drawing

| Input | Action |
| --- | --- |
| Click a pin, hole or grid point | Start the wire |
| Click empty canvas | Add a waypoint |
| <kbd>F</kbd> or <kbd>Tab</kbd> | Flip the elbow |
| Click another wire | Make a T-junction |
| <kbd>⌫</kbd> | Remove the last waypoint |
| Double-click or <kbd>Return</kbd> | Finish at a free point |
| <kbd>Esc</kbd> | Finish at the last waypoint, or cancel if there is none |
| Right-click | Cancel |

### Reshaping

| Input | Action |
| --- | --- |
| Drag a selected wire's endpoint | Detach it and reconnect elsewhere |
| <kbd>⌥</kbd>-drag an endpoint | Move every wire end at that point together |
| Drag a waypoint or midpoint handle | Bend the wire |
| Double-click a wire | Add a waypoint |
| <kbd>⌥</kbd>-click or right-click a waypoint | Remove it |

## Haptics

On a Force Touch trackpad you feel a tick as wires snap to pins and holes, and when parts land on a board.
