# QA gaps found

An adversarial test suite for Breadboard Studio. No production code under `Sources/` changed. Every assertion stays strict; real failures are wrapped in `withKnownIssue("BUG: …")` or `("GAP: …")` (`XCTExpectFailure` in the UI tests), so CI stays green, prints the count, and fails when one is fixed and its marker needs removing.

## Result on the Mac

macOS runner, Xcode 27.3, debug build, `swift test`.

- **959 Swift Testing functions and 8 XCTest tests pass**, with 25 known issues.
- Counting each parameterised argument as a case, that is about **4,050 cases**.
- New in this PR: **269 test functions, about 3,045 cases**. Most cases are sweeps over the 140 catalog parts, so the function count is the better measure of distinct checks.
- New iPhone and iPad UI tests: **17**, run by CI on simulators. All 17 run on iPad; iPhone runs 14 and skips 3 iPad-only ones. Both pass with the known issues below.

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

## Bugs

1. **Boost module can freeze the app.** `boost_mt3608` fed through resistors never converges. On Linux one 1 ms step took about 12 seconds.
2. **Seven chips create voltage from nothing.** `opamp_tl072`, `opamp_ne5532`, `ota_lm13700`, `dac_mcp4725`, `hbridge_drv8833`, `rs485_max485` and `lipo_charger_tp4056` push a pin above the only supply. In the chips that drive outputs, sunk current appears to flow back into VCC instead of ground.
3. **A capacitor's Max Voltage setting does nothing.** The engine reads `voltageRating`. A 10 V capacitor at 20 V reads as fine, and a 100 V one at 30 V reads as overloaded.
4. **An over-voltage capacitor gives no message** in diagnostics or the rules check.
5. **A file from a newer app version opens silently**, so saving it can lose data.
6. **The Inspector collapses** if the stored sidebar width is below 200 pt, because it is not clamped on load.
7. **Two parts share a display name** (`sensor_hall` and `hall_effect_sensor`), so the assistant can't be asked for one of them by name.
8. **`AISettings(includeCircuitContext: false)` is ignored.** The circuit is always sent.
9. **The interface says "LAN".** PR 11 fixes this; the test turns strict by itself once that wording is in.

Found by the iPhone and iPad UI tests, on simulators only (not checked by hand or on a device):

10. **Join Network on the launch screen does nothing.** The button is tappable and no sheet appears, on iPhone and iPad.
11. **Stop ignores taps on iPad.** Two taps left the simulation running. Its accessibility frame is 12.5 × 12.5 pt.
12. **Editor toolbar buttons are under 40 pt** (36 on iPad, 38 on iPhone). UIKit sizes these bar items; the app asks for nothing larger.
13. **Launch screen text fails the contrast audit** (failed on iPad, nearly passed on iPhone).

## Gaps

- The value editor rejects `4k7`, `2R2`, `1,000` and lowercase `3.3v`.
- MCP has no tool to export Gerbers, undo, run AC or transient analysis, or read the PCB.

## Not covered

- Thumbnails are checked as non-blank in light and dark, not as distinct from each other.
- Many modules only get the generic solve check: ADC, I²C DAC, EEPROM, RTC, displays, IMU, BME280, CAN, RS-485, stepper drivers, charger, 74HC165.
- Canvas gestures (detaching wire ends, ⌥-drag, ⌘B from the keyboard).
- The breadboard image cache speed-up and library category toggle speed.
- No new tests for `DocumentFileTracker` or sync-safe undo; only the existing ones.
- PR 11's cross-network sync. The suite was run once with PR 11 merged in and only the "LAN" marker failed.
- The testbench, lab check, part designer and PCB sync sheets are not built headlessly.
- Speed budgets ran in a debug build with 4× slack (catalog start: 100 ms rather than 25 ms). Release timings were not measured.
- Not run on your local Xcode 27.3 RC or on a real device.

## iPhone and iPad UI tests

`Tests/iOSUITests/` with a new `BreadboardStudioiOSUITests` target and scheme entry in the Xcode project. Outside `Tests/`, the PR changes only that and `.github/workflows/macos.yml`, which gained an `ios-ui-tests` job that runs `xcodebuild test` on an iPhone and an iPad simulator. A run takes about 35 to 50 minutes.

The hosted simulators are slow and sometimes drop the first tap on the launch screen, so the tests repeat that one tap and log it.
