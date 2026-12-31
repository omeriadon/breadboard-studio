# PCB Layout and Gerber Export

## In the app
- **View → PCB View** (⌃⌘3) shows the board. The first time, a board is made and footprints are placed.
- Edit by hand: drag footprints (they snap to half a grid unit), route tracks with W, switch layer with / to drop a via, rotate with R, delete with ⌫.
- **Circuit → PCB Sync, DRC & Gerber Export…** lists differences between schematic and board, shows routing progress, runs the design rules check and exports the files.
- **3D PCB Preview…** shows the board with rough models of the parts, with a choice of solder mask colour.

The **NE555 LED Blinker (PCB)** template is a finished, routed example. Check any fabrication files in your manufacturer's viewer before ordering.

## Board geometry

Every grid unit on the canvas equals **`2.54 mm` (`0.1 inch`)**, matching standard through-hole DIP and breadboard pitch.

| Constant | Value | Meaning |
| --- | --- | --- |
| `millimetresPerGridUnit` | `2.54 mm` | 1 grid unit = 0.1″ standard pitch |
| `padDiameterMM` | `1.70 mm` | Through-hole component copper pad diameter |
| `padDrillMM` | `1.00 mm` | Through-hole component lead drill diameter |
| `mountingHoleDrillMM` | `3.20 mm` | M3 corner mounting hole drill diameter (inset 1 grid unit from each corner) |

### Board Properties (`PCBBoardInstance`)
- **Board outline:** `position` (top-left `GridPoint`) and `size` (`GridSize` in grid units).
- **Solder mask finishes (`PCBSolderMaskColor`):**
  - `Classic Green` (`#1b6b3a`)
  - `Matte Black` (`#1c1c1e`)
  - `Midnight Blue` (`#14294f`)
  - `OSH Purple` (`#43206b`)
  - `Crimson Red` (`#7c1620`)
  - `Arctic White` (`#e8eaed`)
- **Ground Plane (`hasGroundPlane`):** When enabled, pours a copper ground plane inset `0.30 mm` from the board edge on each copper layer and automatically cuts `0.30 mm` clear-polarity (`%LPC*%`) clearances around non-ground traces, pads, vias, and mounting holes.
- **Corner Mounting Holes (`mountingHoles`):** Automatically places four `3.2 mm` corner mounting holes (when board width and height are ≥ 2 grid units).

---

## Copper

### Copper Layers (`PCBCopperLayer`)
- **Front Copper (`F.Cu`):** Top copper layer (CAD function `Copper,L1,Top`).
- **Back Copper (`B.Cu`):** Bottom copper layer (CAD function `Copper,L2,Bot`).

### Traces (`PCBTrace`)
- Polylines routed through grid coordinates on either `F.Cu` or `B.Cu`.
- Configurable trace width in millimetres (default `0.40 mm`) and optional `netName` (e.g. `GND`, `VCC`, `NET1`).
- Unnamed traces only count as the same net where they physically share a point.

### Vias (`PCBVia`)
- Plated through-holes joining `F.Cu` and `B.Cu` at a grid coordinate.
- Default dimensions: **`0.40 mm` drill**, **`0.80 mm` outer copper ring**.
- Through-hole component pads reach both copper layers automatically.

---

## Keeping the board up to date
The sync sheet lists changes (parts added or removed, footprint, value or net changes). **Apply All (Smart Sync)** applies them.

## Ratsnest

Airwires show pads of one net that copper does not yet join, with the percentage routed.

---

## Design rules check

Defaults: trace width `0.20 mm`, clearance `0.20 mm`, drill `0.30 mm`, annular ring `0.13 mm`, board edge clearance `0.20 mm`.

| Check | Severity | Condition |
| --- | --- | --- |
| **Minimum Trace Width** | Error | A trace is narrower than the minimum. |
| **Minimum Drill** | Error | A via or pad drill is below the minimum. |
| **Annular Ring** | Error | The copper ring around a via or pad drill is too thin. |
| **Copper Short** | Error | Joined copper connects two different nets. |
| **Copper Clearance** | Error | Pads, traces or vias of different nets on a shared layer touch or are too close (spacing inside one footprint is not checked). |
| **Mounting Hole Clearance** | Error | Copper is too close to a mounting hole. |
| **Outside Board** | Error | A via or trace leaves every board outline. |
| **Board Edge Clearance** | Error | Copper crosses or is too close to the board edge. |
| **Component Pins Outside Board** | Error | A part has pins off the board and outside any breadboard (only before footprints are in use). |
| **Unrouted Net** | Warning | Pads on one net have no copper path between them. |

---

## Fabrication files

**Export Fab-Ready Gerbers…** writes the files below, with coordinates in **millimetres** (`%FSLAX46Y46*%`, `%MOMM*%`), origin at the bottom-left of the layout (automatically flipping the downward canvas Y axis):

| File | Extension | Gerber / Excellon Standard | Contents |
| --- | --- | --- | --- |
| **Front Copper** | `.GTL` | RS-274X (`Copper,L1,Top`) | Front traces, through-hole pads, vias, and optional ground plane pours (`G36*`/`G37*`, `%LPC*%` clearances) |
| **Back Copper** | `.GBL` | RS-274X (`Copper,L2,Bot`) | Back traces, through-hole pads, vias, and optional ground plane pours |
| **Front Silkscreen** | `.GTO` | RS-274X (`Legend,Top`) | `0.15 mm` part outlines and reference designators for parts wholly on a board |
| **Front Solder Mask** | `.GTS` | RS-274X (`Soldermask,Top`, negative) | Openings over front pads and mounting holes, expanded `0.05 mm` per side by default (`maskExpansionMM`); vias stay tented |
| **Back Solder Mask** | `.GBS` | RS-274X (`Soldermask,Bot`, negative) | Openings over back pads and mounting holes; vias stay tented |
| **Board Outline** | `.GKO` | RS-274X (`Profile,NP`) | `0.10 mm` board perimeter stroke |
| **Excellon Drill** | `.DRL` | Excellon (`M48`, `METRIC,TZ`, `FMAT,2`) | Sorted drill tool table (`T1`, `T2`, …) for component pads (`1.000 mm`), vias (`0.400 mm`), and mounting holes (`3.200 mm`) |

### Layered SVG
A millimetre-scaled SVG is exported alongside, with these layers:
- `Board` (solder-mask colored rounded board outline)
- `B.Cu` (back copper traces in blue)
- `F.Cu` (front copper traces in red)
- `F.SilkS` (silkscreen outlines in white)
- `Pads` (gold pads & copper vias)
- `Drill` (black drill holes for pads, vias, and mounting holes)
