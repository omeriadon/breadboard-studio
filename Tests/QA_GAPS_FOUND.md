# QA gaps found

An adversarial test suite for Breadboard Studio. Every assertion is strict.

## New tests by area

| Area | Functions | Cases |
| --- | ---: | ---: |
| Catalog shape and every part in the simulator | 12 | 1,261 |
| Logic chips, multiplexers, DAC | 16 | 195 |
| Device physics | 39 | 150 |
| Complete circuits, filters, edge cases | 25 | 51 |
| Routing, editing, file format | 28 | 121 |
| PCB, Gerber, SPICE and BOM export | 25 | 341 |
| Instruments, analysis, SPICE subcircuits | 30 | 112 |
| Assistant requests and errors | 18 | 44 |
| Assistant actions | 12 | 178 |
| MCP | 20 | 210 |
| Mac windows, panels, guardrails | 15 | 183 |
| iCloud settings | 5 | 88 |
| Sync under bad networks, security, framing | 15 | 94 |
| Speed budgets | 9 | 17 |

## Status

Every bug and gap this suite first reported has been fixed, and no test is marked as a known issue:

- The boost module converges, no chip creates voltage from nothing, and capacitor voltage ratings are read and reported.
- A file from a newer app version is refused rather than opened silently.
- The Inspector width is clamped, part display names are unique, and "include circuit context" is honoured.
- The interface no longer says "LAN".
- The launch screen has its own Join button, Stop was replaced by the Edit and Simulate control, and launch screen text passes the contrast audit.
- The value editor accepts `4k7`, `2R2`, `1,000` and `3.3v`.
- The assistant can undo, export Gerbers, run DC, AC and transient analysis, and read the PCB.

## Not covered

- Thumbnails are checked as non-blank in light and dark, not as distinct from each other.
- Many modules only get the generic solve check: ADC, I²C DAC, EEPROM, RTC, displays, IMU, BME280, CAN, RS-485, stepper drivers, charger, 74HC165.
- Canvas gestures (detaching wire ends, ⌥-drag, ⌘B from the keyboard).
- The breadboard image cache speed-up and library category toggle speed.
- No new tests for `DocumentFileTracker` or sync-safe undo; only the existing ones.
- Cross-network sync between real devices.
- The testbench, lab check, part designer and PCB sync sheets are not built headlessly.
- Speed budgets ran in a debug build with 4× slack (catalog start: 100 ms rather than 25 ms). Release timings were not measured.
- Not run on your local Xcode 27.3 RC or on a real device.

## iPhone and iPad UI tests

`Tests/iOSUITests/` with a new `BreadboardStudioiOSUITests` target and scheme entry in the Xcode project. Outside `Tests/`, the PR changes only that and `.github/workflows/macos.yml`, which gained an `ios-ui-tests` job that runs `xcodebuild test` on an iPhone and an iPad simulator. A run takes about 35 to 50 minutes.

The hosted simulators are slow and sometimes drop the first tap on the launch screen, so the tests repeat that one tap and log it.
