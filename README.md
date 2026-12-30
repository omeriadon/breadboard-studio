<div align="center">

<img src="Assets/AppIcon-1024.png" alt="Breadboard Studio app icon" width="128">

# Breadboard Studio

**Breadboard it, wire it, watch it run. A native circuit lab for the Mac.**

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)
![Liquid Glass on macOS 26+](https://img.shields.io/badge/Liquid%20Glass-macOS%2026%2B-0A84FF)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![Pure AppKit](https://img.shields.io/badge/UI-Pure%20AppKit-5856D6)
![253 tests](https://img.shields.io/badge/tests-253-34C759)

</div>

## Highlights

- **Real breadboards:** full, half, mini, power rail and custom sizes, freely mixed with free-form wiring.
- **99 built-in parts:** passives, logic and analog ICs, sensors, displays, motors and four dev boards.
- **Live simulation:** nonlinear and transient solving with pause, single step and speed control.
- **Bench tools:** multimeter, oscilloscope, DC sweep, Bode plot, FFT, truth tables and rules checks.
- **Scriptable boards:** blink LEDs from a Raspberry Pi, Pico, Arduino or ESP32.
- **AI built in:** a chat sidebar using your Claude Code, Codex, Antigravity or Ollama setup (no API keys), plus an MCP server that lets assistants build circuits.
- **Mac native:** document tabs, command palette (<kbd>⌘K</kbd>), Quick Look and guided labs.
- **Interchange:** SPICE import and export, BOM, and PNG, PDF and SVG export.

## Quick start

Building needs Xcode 27.3 or later (Swift 6.4).

```sh
git clone https://github.com/omeriadon/breadboard-studio.git
cd breadboard-studio
export DEVELOPER_DIR="/Applications/Xcode_27.3.app/Contents/Developer"  # your Xcode

swift run BreadboardStudio      # build and run
swift test                      # run the tests
./scripts/bundle-app.sh         # package the .app
open "build/Breadboard Studio.app"
```

## Documentation

| Page | What's inside |
| --- | --- |
| [Getting started](docs/getting-started.md) | Building, bundling, Quick Look, Welcome window, tabs, tour |
| [Components and breadboards](docs/components-and-breadboards.md) | All 99 parts, board sizes, rendering styles, labels |
| [Simulation and analysis](docs/simulation-and-analysis.md) | Solver, instruments, analyzer, rules check, board scripts |
| [MCP and AI](docs/mcp-and-ai.md) | MCP setup and tools, the AI sidebar |
| [Shortcuts](docs/shortcuts.md) | Keyboard reference and canvas gestures |
| [Architecture and custom components](docs/architecture-and-custom-components.md) | Package layout and adding parts in Swift |
