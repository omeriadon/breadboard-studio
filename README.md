<div align="center">

<img src="Assets/AppIcon-1024.png" alt="Breadboard Studio app icon" width="120">

# Breadboard Studio

**Design, breadboard and simulate electronic circuits, natively on the Mac.**

![macOS 27+](https://img.shields.io/badge/macOS-27%2B-000000?logo=apple&logoColor=white)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![AppKit](https://img.shields.io/badge/UI-AppKit-0A84FF)
![143 tests](https://img.shields.io/badge/Swift%20Testing-143%20tests-34C759)

</div>

Place parts, wire them up, and watch voltages, currents and LEDs respond live. Build on real breadboards, draw free-form schematics, or mix both in one circuit.

## Highlights

**Build**

- **Breadboards with real connectivity:** full (830), half (400), mini (170), power rail and custom sizes. Put several in one circuit and mix them with free-form wiring.
- **89 built-in parts:**
  - **Boards:** Raspberry Pi 4, Raspberry Pi Pico, Arduino Uno R3, ESP32 DevKit.
  - **Logic and analog ICs:** 74HC series, CD4017, CD4511, 555, LM741, LM358, LM339, LM386, LM7805, L293D H-bridge.
  - **Sensors and inputs:** ultrasonic, PIR, Hall effect, TMP36, LDR, rotary encoder, joystick.
  - **Outputs:** OLED, 16×2 LCD, NeoPixel strip, 7-segment displays, servo, stepper, speaker.
- **Custom ICs:** package a selection into a reusable chip.
- **Fast editing:** command palette (⌘K), align and distribute, wire colors and routing styles, undo and redo.

**Simulate and analyze**

- **Live physics:** Modified Nodal Analysis with nonlinear and transient solving, pause, single step and adjustable speed.
- **Bench tools:** multimeter and oscilloscope.
- **Circuit Analyzer:** DC sweep, AC Bode plot, FFT spectrum and truth tables.
- **Electrical rules check (ERC):** catches problems such as overcurrent.

**Learn and share**

- **Guided Electronics Labs** with checked objectives, an interactive tour and starter templates.
- **SPICE** `.cir` import and export, **BOM** as Markdown or CSV, and **PNG / PDF / SVG** export.
- Circuits are saved as `.breadboard` JSON files.
- **MCP server:** let an AI assistant read, build, simulate and screenshot the open circuit.

## Quick start

You need **macOS 27** or later and **Xcode 27.3** or later (Swift 6.4 toolchain).

```sh
git clone https://github.com/omeriadon/breadboard-studio.git
cd breadboard-studio

# Point this at your Xcode 27.3+ install
export DEVELOPER_DIR="/Applications/Xcode_27.3.app/Contents/Developer"

swift run BreadboardStudio      # build and run
swift test                      # 143 Swift Testing tests
./scripts/bundle-app.sh         # release build of the .app
open "build/Breadboard Studio.app"
```

The bundle script compiles the Liquid Glass icon, writes `Info.plist` and ad-hoc signs the app. The result is for local use and is not notarized. Without `DEVELOPER_DIR`, the script looks for `/Applications/Xcode 27.3 rc.app`.

## MCP server

`BreadboardStudioMCP` is a stdio server that drives the running app. `./scripts/bundle-app.sh` places it inside the app bundle. Add it to your MCP client, using the absolute path to your build:

```json
{
  "mcpServers": {
    "breadboard-studio": {
      "command": "/path/to/build/Breadboard Studio.app/Contents/MacOS/BreadboardStudioMCP"
    }
  }
}
```

Or with Claude Code, from the repository root:

```sh
claude mcp add breadboard-studio -- "$PWD/build/Breadboard Studio.app/Contents/MacOS/BreadboardStudioMCP"
```

| Purpose | Tools |
| --- | --- |
| Inspect | `get_circuit_state`, `get_circuit_screenshot`, `list_catalog` |
| Edit | `add_breadboard`, `add_component`, `update_component`, `remove_items`, `connect_wire` |
| Simulate | `set_simulate_mode`, `run_erc_lint` |
| Load | `load_template`, `import_spice` |

`list_catalog` works on its own; every other tool needs the app running (`open -g "build/Breadboard Studio.app"` starts it in the background).

> [!NOTE]
> The app listens on `127.0.0.1:47892`, and any program on your Mac can use that port. To change it, set `BREADBOARD_STUDIO_MCP_PORT` for both the app and the server.

## Keyboard shortcuts

| Action | Keys | Action | Keys |
| --- | --- | --- | --- |
| Select / Wire / Pan tool | <kbd>V</kbd> <kbd>W</kbd> <kbd>H</kbd> | Simulate / Edit | <kbd>⌘P</kbd> |
| Rotate / reverse | <kbd>R</kbd> / <kbd>⇧R</kbd> | Pause / Resume | <kbd>⇧⌘P</kbd> |
| Flip wire elbow (while wiring) | <kbd>F</kbd> or <kbd>Tab</kbd> | Single step | <kbd>⌥⌘P</kbd> |
| Command palette | <kbd>⌘K</kbd> | Reset simulation | <kbd>⇧⌘K</kbd> |
| New free-form / breadboard | <kbd>⌘N</kbd> / <kbd>⇧⌘N</kbd> | Multimeter | <kbd>⇧⌘M</kbd> |
| New from template | <kbd>⌥⌘N</kbd> | Circuit Analyzer | <kbd>⌥⌘A</kbd> |
| Duplicate | <kbd>⌘D</kbd> | Library / Inspector / Scope | <kbd>⌘1</kbd> <kbd>⌘2</kbd> <kbd>⌘3</kbd> |
| Zoom to fit / actual size | <kbd>⌘9</kbd> / <kbd>⌘0</kbd> | All shortcuts | <kbd>⌘/</kbd> |

## Architecture

A modular Swift package:

| Target | Responsibility |
| --- | --- |
| `CircuitCore` | Document model, geometry, breadboards, wire routing, component catalog, templates, labs, SPICE import. |
| `CircuitEngine` | Netlist builder, linear and AC solvers, simulator, simulation models, ERC, analyzers. |
| `CircuitCanvas` | AppKit canvas, component renderers, image exporters. |
| `BreadboardStudioApp` | The app: windows, sidebars, inspector, instruments, file handling and the MCP bridge. |
| `BreadboardStudioMCP` | Stdio MCP server that talks to the running app. |

`CircuitCanvas` is built with `-Onone` in release because the Swift 6.4 optimizer in Xcode 27.3 RC crashes on it (see [`Package.swift`](Package.swift)).

### Adding components

A part is a `ComponentDescriptor` (appearance, pins and properties) plus a `ComponentSimulationModel` (electrical behavior), linked by `simulationModelID`. Group descriptors in a `ComponentPack`:

```swift
import CircuitCore
import CircuitEngine

struct HeaterPack: ComponentPack {
    let packID = "example.heater"

    var descriptors: [ComponentDescriptor] {
        [
            ComponentDescriptor(
                typeID: "heater",
                displayName: "Heater",
                shortPrefix: "H",
                category: .outputs,
                summary: "Resistive heating element.",
                bodySize: GridSize(width: 4, height: 2),
                pins: [
                    PinDefinition(id: "a", label: "1", offset: GridPoint(x: 0, y: 1)),
                    PinDefinition(id: "b", label: "2", offset: GridPoint(x: 4, y: 1))
                ],
                properties: [
                    PropertySpec(key: "resistance", label: "Resistance", defaultValue: .double(47),
                                 control: .numeric(min: 1, max: 1000, step: 1, unit: "Ω"))
                ],
                symbolKind: .resistor, // reuse a built-in symbol
                simulationModelID: "heater"
            )
        ]
    }
}

struct HeaterModel: ComponentSimulationModel {
    let modelID = "heater"

    func stamp(_ context: inout StampContext) {
        context.resistor("a", "b", context.double("resistance", 47))
    }

    func telemetry(_ context: inout StampContext) -> ComponentTelemetry {
        let volts = context.voltage("a", "b")
        let amps = context.pinCurrent("a")
        return ComponentTelemetry(voltageDrop: volts, current: amps, power: volts * amps,
                                  isActive: volts * amps > 0.1)
    }
}
```

Register both once at launch, before any document is simulated:

```swift
ComponentCatalog.shared.register(pack: HeaterPack())
SimulationStampRegistry.shared.register(HeaterModel())
```

`stamp` runs on every Newton iteration. Use `postSolve` for behavior that changes after a solution (such as a fuse blowing), and `context.state` for values that persist between time steps. A new symbol needs a `SymbolKind` case and drawing code in `ComponentRenderer`.
