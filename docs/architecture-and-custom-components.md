# Architecture and custom components

[← README](../README.md) · Back to [Getting started](getting-started.md)

## Package layout

A Swift package with five main modules:

```text
CircuitCore  ←  CircuitEngine  ←  CircuitCanvas  ←  BreadboardStudioApp
     ↑
BreadboardStudioMCP  (talks to the running app over localhost)
```

| Target | Path | Responsibility |
| --- | --- | --- |
| `CircuitCore` | `Sources/CircuitCore` | Document model, geometry, breadboards, wire routing, catalog, templates, labs, SPICE import |
| `CircuitEngine` | `Sources/CircuitEngine` | Netlist builder, solvers, simulator, part models, ERC, analyzers |
| `CircuitCanvas` | `Sources/CircuitCanvas` | AppKit canvas, component renderers, exporters |
| `BreadboardStudioApp` | `Sources/BreadboardStudioApp` | Windows, sidebars, instruments, settings, AI panel, MCP bridge (product: `BreadboardStudio`) |
| `BreadboardStudioMCP` | `Sources/BreadboardStudioMCP` | Stdio MCP server |

[`QuickLookExtension/`](../QuickLookExtension) adds a shared renderer (`BreadboardQuickLook`) and the thumbnail and preview extensions. Tests are in `Tests/`.

`CircuitCanvas` is built with `-Onone` in release because the Swift 6.4 optimizer in Xcode 27.3 RC crashes on it (see [`Package.swift`](../Package.swift)).

## Adding a component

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
