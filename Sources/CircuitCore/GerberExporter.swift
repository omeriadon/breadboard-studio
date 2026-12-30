import Foundation

/// The fabrication files for a board, each as text.
public struct GerberPackage: Hashable, Sendable {
    public var frontCopperGTL: String
    public var backCopperGBL: String
    public var frontSilkscreenGTO: String
    public var boardOutlineGM1: String
    public var excellonDrillDRL: String
}

/// Exports the PCB layout as RS-274X Gerber, Excellon drill data and layered SVG.
///
/// Coordinates are millimetres with the origin at the bottom-left of the layout, so the
/// canvas Y axis (which grows downward) is flipped.
public enum GerberExporter {
    private static let silkscreenWidthMM = 0.15
    private static let outlineWidthMM = 0.1
    private static let planeClearanceMM = 0.3

    public static func export(document: CircuitDocument) -> GerberPackage {
        let layout = Layout(document: document)
        return GerberPackage(
            frontCopperGTL: copper(.frontCopper, layout: layout, function: "Copper,L1,Top"),
            backCopperGBL: copper(.backCopper, layout: layout, function: "Copper,L2,Bot"),
            frontSilkscreenGTO: silkscreen(layout),
            boardOutlineGM1: outline(layout),
            excellonDrillDRL: drill(layout)
        )
    }

    // MARK: - Layout

    private struct Point: Hashable {
        var x: Double
        var y: Double
    }

    private struct Pad: Hashable {
        var position: GridPoint
        var isGround: Bool
    }

    private struct Layout {
        var boards: [PCBBoardInstance]
        var traces: [PCBTrace]
        var vias: [PCBVia]
        var pads: [Pad]
        var outlines: [[GridPoint]]
        var minX = 0
        var maxY = 0

        init(document: CircuitDocument) {
            boards = document.pcbBoards
            traces = document.pcbTraces.filter { !$0.points.isEmpty }
            vias = document.pcbVias

            var nets = NetBuilder(document: document)
            var parts: [(ComponentInstance, ComponentDescriptor)] = []
            var groundNets: Set<NetBuilder.Node> = []
            for component in document.components {
                guard let descriptor = document.descriptor(for: component.typeID) else {
                    continue
                }
                parts.append((component, descriptor))
                for pin in descriptor.pins where component.typeID == "ground" || pin.role == .ground {
                    groundNets.insert(nets.find(.pin(component.id, pin.id)))
                }
            }

            // Only parts that sit wholly on a board are part of the fabricated layout.
            var found: [GridPoint: Bool] = [:]
            var silkscreen: [[GridPoint]] = []
            for (component, descriptor) in parts where component.typeID != "ground" {
                let positions = descriptor.pins.map { component.worldPosition(for: $0) }
                let isOnBoard = document.pcbBoards.contains { board in
                    positions.allSatisfy { board.contains($0) }
                }
                guard isOnBoard else {
                    continue
                }
                for pin in descriptor.pins {
                    let position = component.worldPosition(for: pin)
                    let isGround = groundNets.contains(nets.find(.pin(component.id, pin.id)))
                    found[position] = (found[position] ?? false) || isGround
                }
                let size = descriptor.bodySize
                silkscreen.append([
                    GridPoint(x: 0, y: 0),
                    GridPoint(x: size.width, y: 0),
                    GridPoint(x: size.width, y: size.height),
                    GridPoint(x: 0, y: size.height),
                    GridPoint(x: 0, y: 0)
                ].map { component.position + $0.rotated(by: component.rotation) })
            }
            pads = found
                .map { Pad(position: $0.key, isGround: $0.value) }
                .sorted { ($0.position.y, $0.position.x) < ($1.position.y, $1.position.x) }
            outlines = silkscreen

            var corners: [GridPoint] = []
            for board in boards {
                corners.append(board.position)
                corners.append(board.position + GridPoint(x: board.size.width, y: board.size.height))
            }
            if corners.isEmpty {
                corners = traces.flatMap(\.points) + vias.map(\.position)
            }
            minX = corners.map(\.x).min() ?? 0
            maxY = corners.map(\.y).max() ?? 0
        }

        func millimetres(_ point: GridPoint) -> Point {
            Point(
                x: Double(point.x - minX) * PCBGeometry.millimetresPerGridUnit,
                y: Double(maxY - point.y) * PCBGeometry.millimetresPerGridUnit
            )
        }

        func isGroundNet(_ name: String) -> Bool {
            let upper = name.uppercased()
            return upper == "GND" || upper == "GROUND" || upper == "0"
        }

        /// A via belongs to the plane when it sits on a ground pad or a ground trace.
        func isGround(_ via: PCBVia) -> Bool {
            if pads.contains(where: { $0.position == via.position && $0.isGround }) {
                return true
            }
            return traces.contains { trace in
                isGroundNet(trace.netName) && trace.segments.contains {
                    PCBGeometry.distance(from: via.position, toSegment: $0.start, $0.end) < 1e-9
                }
            }
        }
    }

    // MARK: - Gerber

    private struct GerberWriter {
        private var apertures: [String] = []
        private var body: [String] = []
        private var current = ""

        /// A round aperture of this diameter, defined on first use.
        private mutating func select(_ diameterMM: Double) {
            let definition = String(format: "C,%.6f", max(diameterMM, 0.01))
            if !apertures.contains(definition) {
                apertures.append(definition)
            }
            let code = "D\(10 + (apertures.firstIndex(of: definition) ?? 0))"
            if code != current {
                current = code
                body.append("\(code)*")
            }
        }

        private func coordinate(_ point: Point) -> String {
            "X\(Int((point.x * 1_000_000).rounded()))Y\(Int((point.y * 1_000_000).rounded()))"
        }

        mutating func flash(_ point: Point, diameterMM: Double) {
            select(diameterMM)
            body.append("\(coordinate(point))D03*")
        }

        mutating func stroke(_ points: [Point], widthMM: Double) {
            guard let first = points.first else {
                return
            }
            select(widthMM)
            body.append("\(coordinate(first))D02*")
            for point in points.count == 1 ? points : Array(points.dropFirst()) {
                body.append("\(coordinate(point))D01*")
            }
        }

        mutating func region(_ points: [Point]) {
            guard let first = points.first else {
                return
            }
            body.append("G36*")
            body.append("\(coordinate(first))D02*")
            for point in points.dropFirst() + [first] {
                body.append("\(coordinate(point))D01*")
            }
            body.append("G37*")
        }

        /// `LPD` adds copper; `LPC` removes it from what was drawn earlier.
        mutating func polarity(isDark: Bool) {
            body.append(isDark ? "%LPD*%" : "%LPC*%")
        }

        func file(function: String) -> String {
            var lines = [
                "G04 Breadboard Studio*",
                "%TF.FileFunction,\(function)*%",
                "%FSLAX46Y46*%",
                "%MOMM*%"
            ]
            lines += apertures.enumerated().map { "%ADD\(10 + $0.offset)\($0.element)*%" }
            lines.append("G01*")
            lines += body
            lines.append("M02*")
            return lines.joined(separator: "\n") + "\n"
        }
    }

    private static func copper(_ layer: PCBCopperLayer, layout: Layout, function: String) -> String {
        var writer = GerberWriter()
        let traces = layout.traces.filter { $0.layer == layer }
        let planes = layout.boards.filter(\.hasGroundPlane)

        if !planes.isEmpty {
            let inset = planeClearanceMM
            for board in planes {
                let topLeft = layout.millimetres(board.position)
                let bottomRight = layout.millimetres(board.position + GridPoint(x: board.size.width, y: board.size.height))
                writer.region([
                    Point(x: topLeft.x + inset, y: bottomRight.y + inset),
                    Point(x: bottomRight.x - inset, y: bottomRight.y + inset),
                    Point(x: bottomRight.x - inset, y: topLeft.y - inset),
                    Point(x: topLeft.x + inset, y: topLeft.y - inset)
                ])
            }
            // Cut a gap around everything that is not ground.
            writer.polarity(isDark: false)
            for trace in traces where !layout.isGroundNet(trace.netName) {
                writer.stroke(trace.points.map(layout.millimetres), widthMM: trace.widthMM + 2 * planeClearanceMM)
            }
            for pad in layout.pads where !pad.isGround {
                writer.flash(layout.millimetres(pad.position), diameterMM: PCBGeometry.padDiameterMM + 2 * planeClearanceMM)
            }
            for via in layout.vias where !layout.isGround(via) {
                writer.flash(layout.millimetres(via.position), diameterMM: via.outerDiameterMM + 2 * planeClearanceMM)
            }
            for hole in planes.flatMap(\.mountingHolePositions) {
                writer.flash(layout.millimetres(hole), diameterMM: PCBGeometry.mountingHoleDrillMM + 2 * planeClearanceMM)
            }
            writer.polarity(isDark: true)
        }

        for trace in traces {
            writer.stroke(trace.points.map(layout.millimetres), widthMM: trace.widthMM)
        }
        for pad in layout.pads {
            writer.flash(layout.millimetres(pad.position), diameterMM: PCBGeometry.padDiameterMM)
        }
        for via in layout.vias {
            writer.flash(layout.millimetres(via.position), diameterMM: via.outerDiameterMM)
        }
        return writer.file(function: function)
    }

    private static func silkscreen(_ layout: Layout) -> String {
        var writer = GerberWriter()
        for outline in layout.outlines {
            writer.stroke(outline.map(layout.millimetres), widthMM: silkscreenWidthMM)
        }
        return writer.file(function: "Legend,Top")
    }

    private static func corners(of board: PCBBoardInstance) -> [GridPoint] {
        let origin = board.position
        return [
            origin,
            origin + GridPoint(x: board.size.width, y: 0),
            origin + GridPoint(x: board.size.width, y: board.size.height),
            origin + GridPoint(x: 0, y: board.size.height),
            origin
        ]
    }

    private static func outline(_ layout: Layout) -> String {
        var writer = GerberWriter()
        for board in layout.boards {
            writer.stroke(corners(of: board).map(layout.millimetres), widthMM: outlineWidthMM)
        }
        return writer.file(function: "Profile,NP")
    }

    // MARK: - Excellon

    private static func drill(_ layout: Layout) -> String {
        var holes: [String: [Point]] = [:]
        func add(_ diameter: Double, _ position: GridPoint) {
            holes[String(format: "%.3f", diameter), default: []].append(layout.millimetres(position))
        }
        for pad in layout.pads {
            add(PCBGeometry.padDrillMM, pad.position)
        }
        for via in layout.vias {
            add(via.drillMM, via.position)
        }
        for hole in layout.boards.flatMap(\.mountingHolePositions) {
            add(PCBGeometry.mountingHoleDrillMM, hole)
        }

        let tools = holes.keys.sorted { (Double($0) ?? 0) < (Double($1) ?? 0) }
        var lines = ["M48", "; Breadboard Studio", "METRIC,TZ", "FMAT,2"]
        lines += tools.enumerated().map { "T\($0.offset + 1)C\($0.element)" }
        lines += ["%", "G90", "G05"]
        for (index, tool) in tools.enumerated() {
            lines.append("T\(index + 1)")
            lines += (holes[tool] ?? []).map { String(format: "X%.3fY%.3f", $0.x, $0.y) }
        }
        lines += ["T0", "M30"]
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - SVG

    /// The layout as one SVG with a group per layer, in millimetres.
    public static func exportLayeredSVG(document: CircuitDocument) -> String {
        let layout = Layout(document: document)
        var allPoints: [Point] = []
        for board in layout.boards {
            allPoints += corners(of: board).map(layout.millimetres)
        }
        allPoints += layout.traces.flatMap(\.points).map(layout.millimetres)
        allPoints += layout.vias.map { layout.millimetres($0.position) }
        let margin = 2.0
        let width = (allPoints.map(\.x).max() ?? 0) + 2 * margin
        let height = (allPoints.map(\.y).max() ?? 0) + 2 * margin

        func xy(_ point: GridPoint) -> (x: Double, y: Double) {
            let mm = layout.millimetres(point)
            return (mm.x + margin, height - margin - mm.y)
        }
        func polyline(_ points: [GridPoint], stroke: String, width: Double) -> String {
            let list = points.map { point in
                let p = xy(point)
                return String(format: "%.3f,%.3f", p.x, p.y)
            }.joined(separator: " ")
            return String(
                format: #"    <polyline points="%@" fill="none" stroke="%@" stroke-width="%.3f" stroke-linecap="round" stroke-linejoin="round"/>"#,
                list, stroke, width
            )
        }
        func circle(_ point: GridPoint, diameter: Double, fill: String) -> String {
            let p = xy(point)
            return String(format: #"    <circle cx="%.3f" cy="%.3f" r="%.3f" fill="%@"/>"#, p.x, p.y, diameter / 2, fill)
        }

        var lines = [
            String(
                format: #"<svg xmlns="http://www.w3.org/2000/svg" width="%.3fmm" height="%.3fmm" viewBox="0 0 %.3f %.3f">"#,
                width, height, width, height
            )
        ]
        lines.append(#"  <g id="Board">"#)
        for board in layout.boards {
            let p = xy(board.position)
            lines.append(String(
                format: #"    <rect x="%.3f" y="%.3f" width="%.3f" height="%.3f" rx="0.8" fill="%@"/>"#,
                p.x, p.y,
                Double(board.size.width) * PCBGeometry.millimetresPerGridUnit,
                Double(board.size.height) * PCBGeometry.millimetresPerGridUnit,
                maskHex(board.solderMask)
            ))
        }
        lines.append("  </g>")
        for (layer, color) in [(PCBCopperLayer.backCopper, "#3b78e7"), (.frontCopper, "#d9463b")] {
            lines.append("  <g id=\"\(layer.rawValue)\">")
            for trace in layout.traces where trace.layer == layer {
                lines.append(polyline(trace.points.count == 1 ? trace.points + trace.points : trace.points, stroke: color, width: trace.widthMM))
            }
            lines.append("  </g>")
        }
        lines.append(#"  <g id="F.SilkS">"#)
        for outline in layout.outlines {
            lines.append(polyline(outline, stroke: "#f2f2f2", width: silkscreenWidthMM))
        }
        lines.append("  </g>")
        lines.append(#"  <g id="Pads">"#)
        for pad in layout.pads {
            lines.append(circle(pad.position, diameter: PCBGeometry.padDiameterMM, fill: "#d4af37"))
        }
        for via in layout.vias {
            lines.append(circle(via.position, diameter: via.outerDiameterMM, fill: "#c97b3c"))
        }
        lines.append("  </g>")
        lines.append(#"  <g id="Drill">"#)
        for pad in layout.pads {
            lines.append(circle(pad.position, diameter: PCBGeometry.padDrillMM, fill: "#111111"))
        }
        for via in layout.vias {
            lines.append(circle(via.position, diameter: via.drillMM, fill: "#111111"))
        }
        for hole in layout.boards.flatMap(\.mountingHolePositions) {
            lines.append(circle(hole, diameter: PCBGeometry.mountingHoleDrillMM, fill: "#111111"))
        }
        lines.append("  </g>")
        lines.append("</svg>")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func maskHex(_ mask: PCBSolderMaskColor) -> String {
        switch mask {
        case .classicGreen: return "#1b6b3a"
        case .matteBlack: return "#1c1c1e"
        case .midnightBlue: return "#14294f"
        case .oshPurple: return "#43206b"
        case .crimsonRed: return "#7c1620"
        case .arcticWhite: return "#e8eaed"
        }
    }
}
