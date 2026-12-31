<div align="center">

<img src="Assets/AppIcon-1024.png" alt="Breadboard Studio app icon" width="128">

# Breadboard Studio

**Breadboard it, wire it, watch it run. A native circuit lab for the Mac.**

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)
![Liquid Glass on macOS 26+](https://img.shields.io/badge/Liquid%20Glass-macOS%2026%2B-0A84FF)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![Pure AppKit](https://img.shields.io/badge/UI-Pure%20AppKit-5856D6)
![698 tests](https://img.shields.io/badge/tests-698-34C759)

</div>

## Highlights

- **Real breadboards:** full, half, mini, power rail and custom sizes, freely mixed with free-form wiring.
- **140 built-in parts:** passives, logic and analog ICs, sensors, displays, motors and four dev boards.
- **Live simulation (SPICE Engine v2):** nonlinear and transient solving with pause, single step and speed control.
- **Bench tools:** multimeter, oscilloscope, DC sweep, Bode plot, FFT, truth tables and rules checks.
- **Scriptable boards:** blink LEDs from a Raspberry Pi, Pico, Arduino or ESP32.
- **AI built in:** a chat sidebar using your Claude Code, Codex, Antigravity or Ollama setup (no API keys), plus an MCP server that lets assistants build circuits.
- **Mac native:** document tabs, command palette (<kbd>⇧⌘P</kbd>), Quick Look and guided labs.
- **PCB & interchange:** PCB layout with DRC and Gerber export, SPICE import and export, BOM, and PNG, PDF and SVG export.

## Quick start

Building needs Xcode 27.3 or later (Swift 6.4). The version is set in `Version.xcconfig`; the build number is the git commit count, so app builds need a full (not shallow) clone.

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

Full documentation and support guides live on the [Breadboard Studio Wiki](https://github.com/omeriadon/breadboard-studio/wiki).

| Page | What's inside |
| --- | --- |
| [Getting Started](https://github.com/omeriadon/breadboard-studio/wiki/Getting-Started) | Building (Xcode 27.3 / Swift 6.4), bundling `.app`, Quick Look, Welcome window, tabs, Guided Tour, Settings |
| [Canvas & Workflows](https://github.com/omeriadon/breadboard-studio/wiki/Canvas-and-Workflows) | Select/Wire/Pan tools, detachable wire endpoints, T-junctions, custom breadboards (4–100 cols), labels, themes, haptics |
| [Component Reference](https://github.com/omeriadon/breadboard-studio/wiki/Component-Reference) | Complete categorized reference of all **140 built-in parts** (IDs, pins, properties, simulation notes) |
| [Simulation Engine (SPICE v2)](https://github.com/omeriadon/breadboard-studio/wiki/Simulation-Engine) | MNA solver, Shockley diodes, Ebers-Moll BJTs, Level-1 MOSFETs, transformers, adaptive substepping, fault physics |
| [Instruments & Analysis](https://github.com/omeriadon/breadboard-studio/wiki/Instruments-and-Analysis) | Multimeter (`⇧⌘M`), Oscilloscope (`⌘3`), DC Sweep, AC Bode Plot, Radix-2 FFT, Truth Tables, all ERC rules |
| [Board Scripting Guide](https://github.com/omeriadon/breadboard-studio/wiki/Board-Scripting-Guide) | Scripting Raspberry Pi 4, Pico, Arduino Uno, and ESP32 — presets, 490 Hz PWM, syntax, and examples |
| [PCB Layout & Gerber Export](https://github.com/omeriadon/breadboard-studio/wiki/PCB-Layout-and-Gerber-Export) | Two-layer copper PCB models, vias, ground planes, PCB DRC checks, RS-274X Gerbers, Excellon drill, layered SVG |
| [SPICE & Engineering Export](https://github.com/omeriadon/breadboard-studio/wiki/SPICE-and-Engineering-Export) | Importing & exporting `.cir` SPICE netlists, Markdown/CSV BOM, and high-res PNG, PDF, and SVG export |
| [MCP & AI](https://github.com/omeriadon/breadboard-studio/wiki/MCP-and-AI) | Built-in CLI-subscription AI sidebar (Claude Code, Codex, Antigravity, Ollama) and all 12 `BreadboardStudioMCP` tools |
| [Tutorials & Projects](https://github.com/omeriadon/breadboard-studio/wiki/Tutorials-and-Projects) | 5 hands-on projects: LED + Resistor, NPN Switch, RC Filter + Bode Plot, 555 Timer Blinker, Scripted Pico PWM |
| [Keyboard Shortcuts](https://github.com/omeriadon/breadboard-studio/wiki/Keyboard-Shortcuts) | Complete macOS keyboard shortcut and trackpad/mouse gesture cheat sheet |
| [Troubleshooting & Support](https://github.com/omeriadon/breadboard-studio/wiki/Troubleshooting-and-Support) | FAQ, fixing ERC/convergence errors, Quick Look cache reset, CLI auth renewal, macOS 14–27 notes |
| [Architecture & Contributing](https://github.com/omeriadon/breadboard-studio/wiki/Architecture-and-Contributing) | SwiftPM package layout, Swift 6 concurrency, pure AppKit rules, 684-test suite, and adding custom components |
