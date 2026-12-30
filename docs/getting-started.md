# Getting started

[← README](../README.md) · Next: [Components and breadboards](components-and-breadboards.md)

## Requirements

- **To run:** macOS 14 or later. Liquid Glass appears on macOS 26 and later.
- **To build:** Xcode 27.3 or later (Swift 6.4 toolchain).

## Build and run

```sh
git clone https://github.com/omeriadon/breadboard-studio.git
cd breadboard-studio
export DEVELOPER_DIR="/Applications/Xcode_27.3.app/Contents/Developer"

swift run BreadboardStudio
swift test
```

Point `DEVELOPER_DIR` at your own Xcode install.

## Bundle the app

```sh
./scripts/bundle-app.sh
open "build/Breadboard Studio.app"
```

The script:

- makes a release build and assembles `build/Breadboard Studio.app`, including the [MCP server](mcp-and-ai.md)
- compiles the Liquid Glass icon and writes `Info.plist`
- registers the `.breadboard` document type
- embeds and registers the Quick Look extensions
- ad-hoc signs everything

The app is for local use and is not notarized. Without `DEVELOPER_DIR`, the script looks for `/Applications/Xcode 27.3 rc.app`.

> [!NOTE]
> The script also refreshes `Assets/AppIcon-1024.png` and `Assets/AppIcon.icns` from the icon source.

## Quick Look

The bundled app includes two extensions, so `.breadboard` files show the circuit in Finder:

- **Thumbnails** for file icons
- **Preview** when you press <kbd>Space</kbd>

They are only available from the bundled app, not from `swift run`.

## Welcome window

Shown at launch, and again when you click the Dock icon with no windows open (<kbd>⇧⌘1</kbd> any time). From it you can:

- start a free-form or breadboard circuit
- open a file or a recent circuit
- pick a template or guided lab
- take the guided tour

## Documents and tabs

- Each tab is its own circuit. <kbd>⌘T</kbd> opens a tab and <kbd>⌘W</kbd> closes it.
- Tabs mark unsaved changes and running simulations.
- Circuits are saved as `.breadboard` JSON files.

## Learning

- **Guided Tour:** Help → Interactive Guided Tour walks through the canvas, library, wiring, simulation, instruments and shortcuts.
- **Templates:** File → New from Template (<kbd>⌥⌘N</kbd>).
- **Guided labs** with checked objectives: safe LED current, voltage divider, 5 V regulated supply, NPN switch, RC low-pass filter, logic gate verification, CD4017 LED chaser and bridge rectifier.

## Settings

<kbd>⌘,</kbd> opens General, Canvas & Grid, Wiring, Simulation, Appearance, Export and AI settings.

## Import and export

- **Import:** SPICE `.cir` netlists.
- **Export:** PNG, PDF, SVG, SPICE netlist, and a bill of materials as Markdown or CSV.
