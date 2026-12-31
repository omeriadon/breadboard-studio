# Architecture and Contributing

A Swift package (tools version 6.4, Swift 6 language mode) plus an Xcode project for the iPhone and iPad app.

| Target | Contents |
| --- | --- |
| `CircuitCore` | Document model, parts catalog, breadboards, routing, templates, labs, PCB model, Gerber, SPICE and BOM formats |
| `CircuitEngine` | Netlist, simulator, analyses, rules check, PCB sync and design rules, board scripts |
| `CircuitCanvas` | CoreGraphics drawing and the AppKit canvases, image export |
| `CircuitSync` | Live Sync over the local network |
| `BreadboardStudioApp` | The Mac app (product `BreadboardStudio`) |
| `BreadboardStudioMCP` | MCP server |
| `QuickLookExtension/` | Finder previews and thumbnails |
| `iOS/` | iPhone and iPad app |

The Mac app is AppKit, with SwiftUI used for Settings (through Luminare) and some sidebar chrome. The iOS app is SwiftUI around a UIKit document controller and canvas. `CircuitCore` has no UI dependency and `CircuitEngine` depends only on it.

Package dependencies: `sf-giant` (symbols), `Haze` (toolbar blur) and `Luminare` (Settings).

## Tests and CI
```sh
swift test
swift test --filter SpicePhysicsV2Tests
```
Swift Testing suites are in `Tests/CircuitCoreTests`, `CircuitEngineTests` and `CircuitSyncTests`. A GitHub Actions workflow builds, tests and bundles the app on every pull request. It does not build the iOS app on `main`.

## Adding a built-in part

Every component has two halves linked by `simulationModelID`:
1. **`ComponentDescriptor`** (in `CircuitCore`) — defines `typeID`, pins, properties, category, and `symbolKind`.
2. **`ComponentSimulationModel`** (in `CircuitEngine`) — stamps electrical behavior into the MNA matrix and reports telemetry.

### Step 1: Define a `ComponentPack` (`CircuitCore`)
```swift
import CircuitCore

public struct HeaterPack: ComponentPack {
    public let packID = "custom.heater"
    public init() {}

    public var descriptors: [ComponentDescriptor] {
        [
            ComponentDescriptor(
                typeID: "resistive_heater",
                displayName: "Resistive Heater",
                shortPrefix: "H",
                category: .outputs,
                summary: "Heating element that warms up proportionally to power.",
                bodySize: GridSize(width: 4, height: 2),
                pins: [
                    PinDefinition(id: "a", label: "1", offset: GridPoint(x: 0, y: 1), role: .passive),
                    PinDefinition(id: "b", label: "2", offset: GridPoint(x: 4, y: 1), role: .passive)
                ],
                properties: [
                    PropertySpec(
                        key: "resistance",
                        label: "Resistance",
                        defaultValue: .double(47.0),
                        control: .numeric(min: 1.0, max: 1000.0, step: 1.0, unit: "Ω")
                    )
                ],
                symbolKind: .resistor, // reuse an existing symbol, or add a new SymbolKind
                simulationModelID: "resistive_heater"
            )
        ]
    }
}
```

### Step 2: Implement `ComponentSimulationModel` (`CircuitEngine`)
```swift
import CircuitCore
import CircuitEngine

public struct ResistiveHeaterModel: ComponentSimulationModel {
    public let modelID = "resistive_heater"
    public init() {}

    public func stamp(_ c: inout StampContext) {
        c.resistor("a", "b", c.double("resistance", 47.0))
    }

    public func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("a", "b")
        let i = c.pinCurrent("a")
        let p = abs(v * i)
        return ComponentTelemetry(
            voltageDrop: v,
            current: i,
            power: p,
            isOvercurrent: p > 5.0,
            isActive: p > 0.1
        )
    }
}
```
- `stamp(_:)` runs on every Newton-Raphson iteration.
- Implement `postSolve(_:)` for state transitions after convergence (like fuses tripping or relays pulling in).
- Keep values that must survive between time steps in `c.state`.

### Step 3: Register the Pack & Model
Register both at startup before simulating:
```swift
ComponentCatalog.shared.register(pack: HeaterPack())
SimulationStampRegistry.shared.register(ResistiveHeaterModel())
```

### Step 4: (Optional) Add Custom Rendering & Tests
- Add a new `SymbolKind` case in `CircuitCore/ComponentModels.swift` and draw it in `CircuitCanvas/ComponentRenderer.swift` (or one of the pack renderers).
- A new `SymbolKind` case also has to be handled in the `switch` statements in the Mac and iOS app targets.
- Add unit tests in `Tests/CircuitCoreTests` and `Tests/CircuitEngineTests` verifying pin geometry, MNA behavior, and ERC/SPICE compatibility, then verify `swift test` passes cleanly.

---

## License

MIT. See `LICENSE` in the repository.
