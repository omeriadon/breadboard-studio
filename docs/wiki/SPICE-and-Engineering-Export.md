# SPICE, BOM and Image Export

Exchange netlists with ngspice and LTspice, export a parts list, or save the drawing as an image.

---

## Importing SPICE files

**File → Import SPICE Netlist or Model…** (or the `import_spice` [MCP](MCP-and-AI) tool) reads `.cir`, `.lib` and `.mod` files. A netlist with its own elements replaces the open circuit. A file of only `.SUBCKT` or `.MODEL` definitions adds [custom ICs](Custom-Parts) instead.

### Supported SPICE Elements & Syntax
| SPICE Element | Mapped Component | Supported Parameters |
| --- | --- | --- |
| `R<name> n1 n2 <val>` | `resistor` | Engineering suffixes (`k`, `meg`, `m`, `u`/`µ`, `n`, `p`, `f`, `t`, `g`, `mil`) |
| `C<name> n1 n2 <val>` | `capacitor_ceramic` | Capacitance value |
| `L<name> n1 n2 <val>` | `inductor` | Inductance value (`seriesResistance` defaults to `1 mΩ`) |
| `V<name> n+ n- <spec>` | `dc_voltage_source`, `function_generator`, or `clock_generator` | `DC <v>`, `SIN(offset amp freq)`, `PULSE(v1 v2 td tr tf pw per)` (automatically maps 0–3.3 V / 0–5 V non-50% duty pulses to `clock_generator`, long-rise pulses to Triangle `function_generator`, others to Square) |
| `D<name> a k <model>` | `diode`, `zener_diode`, or `led_red`/`led_green`/`led_blue` | `.model` parameters `IS`, `N`, `BV` (auto-detects Zeners when `BV` is present and LEDs when fitted `Vf ≥ 1.5 V`) |
| `Q<name> c b e [sub] <model>` | `npn_bjt` / `pnp_bjt` | `.model` type (`NPN`/`PNP`) and forward gain `BF` |
| `M<name> d g s [b] <model>` | `n_mosfet` / `p_mosfet` | `.model` type (`NMOS`/`PMOS`), `VTO`, and `RD` |

- **Ground nodes:** Both `0` and `GND` map to a `ground` symbol.
- **Formatting:** Supports `*` full-line comments, `;` and ` $ ` inline comments, `+` continuation lines, and `.model` cards declared anywhere in the file.
- **Auto-layout:** Parts are arranged on a non-overlapping grid (`10 × 8` spacing) with orthogonal green signal wires and black ground wires.
- **Subcircuits and models:** `.SUBCKT`, `.MODEL`, `.PARAM`, `{expressions}`, controlled sources (`E F G H`), behavioural `B` sources, and `DC`, `SIN`, `PULSE` and `PWL` waveforms are supported.
- **Warnings:** anything that cannot be read, such as `.control` scripts, is skipped and reported.

---

## Exporting a netlist

Choose **File → Export → SPICE Netlist (.cir)…** or **File → View BOM & SPICE Netlist…** to produce an **ngspice / LTspice-compatible** netlist:

- Automatically extracts electrical nets across wires, breadboard strips, and internal development-board rails (`GND` → `0`, unnamed nets → `N001`, `N002`, …).
- Exports resistors, potentiometers (split into two resistors), photoresistors, thermistors, capacitors, inductors (with ESR), diodes, Zeners, LEDs, RGB LEDs, 7-segment displays, LED bar graphs, NPN/PNP BJTs, N/P-MOSFETs, switches, fuses, ammeters (as `0 V` sense sources), SPDT relays (coil + `SW` voltage-controlled switches), DC/LiPo/solar/function generators, and powered board rails + static GPIO modes (`HIGH`/`LOW`/`BLINK`).
- Emits fitted `.model` cards, `.options rshunt=1e12`, `.op`, and `.end`.
- Any high-level digital IC or scripted board GPIO that has no SPICE equivalent is listed in `* Not exported:` comments at the top of the file.

---

## Bill of materials

Export a grouped parts list via **File → Export → BOM (Markdown)…**, **File → Export → BOM (CSV)…**, or inspect it live in **File → View BOM & SPICE Netlist…**:

- Groups identical components and breadboards by **Part** and **Value**, using natural designator sorting (`R2` before `R10`).
- Excludes schematic-only `ground` symbols (not physical parts to buy).
- Formats engineering values cleanly (e.g., `330 Ω`, `100 µF`, `10 kΩ NTC`, `500 Ω to 100 kΩ`, `16 MHz`, `2S`).
- **CSV** output conforms to RFC 4180 (`\r\n` line endings, proper quoting) for direct import into Excel, Numbers, DigiKey, or Mouser.

Example Markdown BOM output:

```markdown
# Bill of Materials: LED Blinker

| Qty | Designators | Part | Value |
| ---: | --- | --- | --- |
| 1 | BB1 | Breadboard | Half-Size Breadboard (400) |
| 1 | LED1 | Red LED | Red |
| 1 | R1 | Resistor | 330 Ω |
| 1 | V1 | DC Power Supply | 5 V |
```

---

## Images

From **File → Export**, export the drawing, rendered as on screen:

| Format | Details & Settings |
| --- | --- |
| **PNG (`PNG…`)** | High-DPI raster export (`1×` to `4×` scale configured in **Settings → Export**). Crops to the content (breadboards, components, moved leader labels, standalone labels, wires, and PCBs) with a 44 pt margin. |
| **Vector PDF (`PDF…`)** | Vector PDF matching your chosen Light/Dark theme, grid visibility, pin labels, and optional live simulation overlay (voltage heat-map & live telemetry). |
| **Standalone SVG (`SVG…`)** | Self-contained SVG with optional `<pattern>` blueprint grid, for documents and design tools. |

Configure default export scale, grid inclusion, live simulation overlay, and default BOM format in **Settings → Export** (<kbd>⌘,</kbd>).
