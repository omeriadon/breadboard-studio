# Breadboard Studio

A native macOS circuit and breadboard simulator written in SwiftUI and AppKit. Place parts, wire them up, and watch voltages, currents and LEDs respond live.

## Features

- Breadboards with real hole-to-hole connectivity, plus free schematic-style wiring.
- Built-in parts: power sources, passives, diodes and LEDs, switches, transistors, op-amp, 555 timer, Raspberry Pi and Pico headers, buzzer, motor, meters and oscilloscope probes.
- Live DC and transient simulation (Modified Nodal Analysis), with diagnostics for problems such as overcurrent.
- Oscilloscope drawer, component inspector, and starter templates (⇧⌘T).
- Package a selection into a reusable custom IC.
- Undo/redo, copy/paste, rotate, zoom.
- Circuits saved as `.breadboard` JSON. Export to PNG, PDF or SVG.

## Architecture

| Target | Contents |
| --- | --- |
| `CircuitCore` | Document model, geometry, breadboards, wire routing, component catalog and templates. |
| `CircuitEngine` | Netlist builder, linear solver, simulator and simulation models. |
| `CircuitCanvas` | AppKit canvas, component renderer and exporters. |
| `BreadboardStudioMCP` | Stdio MCP server that drives the running app. |
| `BreadboardStudioApp` | The SwiftUI app: window, sidebars, inspector, oscilloscope and file handling. |

## Build and run

Requires macOS 27 or later and a Swift 6.4 toolchain. If your selected toolchain is not Xcode, set `DEVELOPER_DIR` first:

```sh
export DEVELOPER_DIR="/Applications/Xcode 27.3 rc.app/Contents/Developer"

swift test
swift run BreadboardStudio
./scripts/bundle-app.sh
open "build/Breadboard Studio.app"
```

`scripts/bundle-app.sh` makes a release build, compiles the Liquid Glass icon (`Assets/BreadboardStudio.icon`) with `actool`, writes `Info.plist` and ad-hoc signs the app. It defaults to the Xcode path above; override it with `DEVELOPER_DIR`. The app is signed for local use only and is not notarized.

`CircuitCanvas` is built with `-Onone` in release because the Swift 6.4 optimizer in Xcode 27.3 RC crashes on it (see `Package.swift`).

## MCP server

`BreadboardStudioMCP` lets an MCP client read, edit, simulate and screenshot the circuit open in the app. `./scripts/bundle-app.sh` puts it inside the app bundle. Add it to your client's configuration, using the absolute path to your build:

```json
{
  "mcpServers": {
    "breadboard-studio": {
      "command": "/path/to/build/Breadboard Studio.app/Contents/MacOS/BreadboardStudioMCP"
    }
  }
}
```

Or with Claude Code:

```sh
claude mcp add breadboard-studio -- "$PWD/build/Breadboard Studio.app/Contents/MacOS/BreadboardStudioMCP"
```

`list_catalog` works on its own; every other tool needs the app running (`open -g "build/Breadboard Studio.app"` starts it in the background). The app listens on `127.0.0.1:47892`; set `BREADBOARD_STUDIO_MCP_PORT` for both the app and the server to change it. Any program on your Mac can use that port.

Tools: `get_circuit_state`, `get_circuit_screenshot`, `list_catalog`, `add_breadboard`, `add_component`, `update_component`, `remove_items`, `connect_wire`, `set_simulate_mode`, `run_erc_lint`, `load_template`, `import_spice`.

## Adding components

A part is a `ComponentDescriptor` (what it looks like and which pins and properties it has) plus a `ComponentSimulationModel` (how it behaves electrically), linked by `simulationModelID`.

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

`stamp` runs on every Newton iteration. Use `postSolve` for behaviour that changes after a solution (such as a fuse blowing), and `context.state` for values that persist between time steps. A new symbol needs a `SymbolKind` case and drawing code in `ComponentRenderer`.
