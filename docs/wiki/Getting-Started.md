# Getting Started

## Requirements
- To run: macOS 14 or later. Liquid Glass styling appears on macOS 26 and later.
- To build: Xcode 27.3 (Swift 6.4).
- iPhone and iPad app: iOS 17 or later.

There is no downloadable release. You build it from source.

## Run from source
```sh
git clone https://github.com/omeriadon/breadboard-studio.git
cd breadboard-studio
export DEVELOPER_DIR="/Applications/Xcode_27.3.app/Contents/Developer"   # your Xcode
swift run BreadboardStudio
swift test
```

## Build the app
```sh
./scripts/bundle-app.sh
open "build/Breadboard Studio.app"
```
The script builds a release app with the MCP server and both Quick Look extensions inside. Set `DEVELOPER_DIR` first: without it the script looks for `/Applications/Xcode 27.3 rc.app`.

It signs with Apple Development and iCloud sync when the Mac has a matching provisioning profile, and ad hoc otherwise. `BREADBOARD_ADHOC=1` forces ad hoc.

`swift run` is enough for trying the app. Finder previews and the bundled MCP server need the built app.

## First steps
The Welcome window (⇧⌘1) offers:
- New free-form circuit (⌘N) or breadboard circuit (⇧⌘N), including a custom board size
- Open, and recent circuits
- Starter templates and guided labs (⌥⌘N)
- A guided tour (also in the Help menu)

Each window has:
- **Left sidebar** (⌘1): parts library, and an outline of parts and nets
- **Canvas**: the circuit, with a tool rail
- **Right sidebar** (⌘2): inspector and AI assistant
- **Bottom drawer** (⌘3): oscilloscope and logic analyzer
- **Command palette** (⇧⌘P): search parts, boards, templates and commands

Then try [the first tutorial](Tutorials-and-Projects).

## Templates
| Template | What it shows |
| --- | --- |
| Breadboard LED & Switch | 9V battery powering a Red LED through a 330Ω resistor & toggle switch on a Half-Size Breadboard. |
| NE555 LED Blinker (PCB) | NE555 astable blinker with a placed & routed two-layer PCB — ready for DRC, 3D preview and Gerber export. |
| Raspberry Pi GPIO LEDs | Raspberry Pi 40-pin header driving Red (HIGH) and Blue (BLINK) LEDs on a Half-Size Breadboard. |
| RC Charging & Oscilloscope | Watch a 220µF capacitor charge & discharge in real time on the Oscilloscope. |
| Potentiometer Voltage Divider | Interactive 10kΩ potentiometer with live Voltmeter and Oscilloscope probe. |
| NPN Transistor LED Driver | Low-current base switch controlling a bright Green LED via a 2N2222 NPN transistor. |
| Free-Form LED & Switch | Point-to-point 9V battery, switch, 330Ω resistor, and Red LED wired directly on the open grid — no breadboard required. |
| Blank Half-Size Breadboard | Clean 400-tie-point breadboard with a 5V DC supply ready for prototyping. |
| 5V Regulated Power Supply | A 9V battery, an LM7805, smoothing capacitors and an LED load. |
| 74HC595 Shift Register & Clock | Two clock generators walk bits across an LED bar graph. |
| TMP36 Temperature Sensor | Read the sensor's output on a voltmeter and change the temperature. |
| L293D Motor H-Bridge | Two slide switches drive a DC motor forwards, backwards or to a stop. |
| RC Low-Pass Filter | 1 kΩ and 1 µF with a 159 Hz corner, ready for a Bode sweep. |

## Files
Circuits are saved as `.breadboard` files, which are JSON. Documents open in tabs (⌘T, ⌘W). You can rename or move the open file from the title menu, and **File → Revert to Saved** returns to the last saved version. Save with ⌘S.

## Settings (⌘,)
| Pane | What you set |
| --- | --- |
| General | Live LAN Sync, delete confirmation, notifications, zoom to fit, iCloud settings sync, reset |
| Canvas & Grid | Grid style, opacity and interval, crosshair, snapping, free-form placement, mini-map, labels, hover, zoom |
| Wiring | Routing style, wire colour and thickness |
| Simulation | Default speed, current flow animation, voltage heat-map |
| Appearance | Canvas theme, light or dark, breadboard finish, physical or schematic parts |
| Export | PNG scale (1× to 4×), grid and simulation overlays, BOM format |
| AI | Provider, model, command-line tool path or server address |

Settings sync through iCloud. The cloud button beside a setting keeps that setting on this Mac only.
