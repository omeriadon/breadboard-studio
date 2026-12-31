import Foundation

/// The fabrication files for a board, each as text.
public struct GerberPackage: Hashable, Sendable {
    public var frontCopperGTL: String
    public var backCopperGBL: String
    public var frontSilkscreenGTO: String
    public var topSolderMaskGTS: String
    public var bottomSolderMaskGBS: String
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
    /// Solder mask opening beyond each pad edge.
    public static let defaultMaskExpansionMM = 0.05

    public static func export(
        document: CircuitDocument,
        maskExpansionMM: Double = GerberExporter.defaultMaskExpansionMM
    ) -> GerberPackage {
        let layout = Layout(document: document)
        return GerberPackage(
            frontCopperGTL: copper(.frontCopper, layout: layout, function: "Copper,L1,Top"),
            backCopperGBL: copper(.backCopper, layout: layout, function: "Copper,L2,Bot"),
            frontSilkscreenGTO: silkscreen(layout),
            topSolderMaskGTS: solderMask(.frontCopper, layout: layout, expansionMM: maskExpansionMM, function: "Soldermask,Top"),
            bottomSolderMaskGBS: solderMask(.backCopper, layout: layout, expansionMM: maskExpansionMM, function: "Soldermask,Bot"),
            boardOutlineGM1: outline(layout),
            excellonDrillDRL: drill(layout)
        )
    }

    // MARK: - Layout

    private struct Point: Hashable {
        var x: Double
        var y: Double
    }

    private struct Pad {
        var copper: PCBCopperPad
        var isGround: Bool
    }

    private struct Layout {
        var boards: [PCBBoardInstance]
        var traces: [PCBTrace]
        var vias: [PCBVia]
        var pads: [Pad]
        var holes: [PCBMountingHole]
        var markings: [PCBPartMarking]
        var labels: [PCBSilkLabel]
        var minX = 0.0
        var maxY = 0.0

        init(document: CircuitDocument) {
            boards = document.pcbBoards
            traces = document.pcbTraces.filter { !$0.points.isEmpty }
            vias = document.pcbVias

            var nets = NetBuilder(document: document)
            var groundNets: Set<NetBuilder.Node> = []
            for component in document.components {
                guard let descriptor = document.descriptor(for: component.typeID) else {
                    continue
                }
                for pin in descriptor.pins where component.typeID == "ground" || pin.role == .ground {
                    groundNets.insert(nets.find(.pin(component.id, pin.id)))
                }
            }

            let model = PCBCopperModel(document: document)
            var grounded: [Bool] = []
            for pad in model.pads {
                grounded.append(pad.pinID.map { groundNets.contains(nets.find(.pin(pad.componentID, $0))) } ?? false)
            }
            pads = zip(model.pads, grounded)
                .map { Pad(copper: $0, isGround: $1) }
                .sorted { ($0.copper.center.y, $0.copper.center.x) < ($1.copper.center.y, $1.copper.center.x) }
            holes = model.holes
            markings = model.markings
            labels = PCBSilkscreen.labels(boards: boards, model: model)

            var corners: [PCBPointMM] = []
            for board in boards {
                corners.append(PCBPointMM(board.position))
                corners.append(PCBPointMM(board.position + GridPoint(x: board.size.width, y: board.size.height)))
            }
            if corners.isEmpty {
                corners = traces.flatMap(\.pointsMM) + vias.map { PCBPointMM($0.position) } + pads.map(\.copper.center)
            }
            minX = corners.map(\.x).min() ?? 0
            maxY = corners.map(\.y).max() ?? 0
        }

        func millimetres(_ point: PCBPointMM) -> Point {
            Point(x: point.x - minX, y: maxY - point.y)
        }

        func millimetres(_ point: GridPoint) -> Point {
            millimetres(PCBPointMM(point))
        }

        func isGroundNet(_ name: String) -> Bool {
            let upper = name.uppercased()
            return upper == "GND" || upper == "GROUND" || upper == "0"
        }

        /// A via belongs to the plane when it sits on a ground pad or a ground trace.
        func isGround(_ via: PCBVia) -> Bool {
            let center = PCBPointMM(via.position)
            if pads.contains(where: { $0.isGround && $0.copper.center.distance(to: center) < 0.01 }) {
                return true
            }
            return traces.contains { trace in
                let points = trace.pointsMM
                return isGroundNet(trace.netName) && zip(points, points.dropFirst()).contains {
                    PCBShape.distance(center, toSegment: $0, $1) < 0.01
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
            select(definition: String(format: "C,%.6f", max(diameterMM, 0.01)))
        }

        private mutating func select(definition: String) {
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

        /// Flashes a pad, grown by `expansionMM` on every side.
        mutating func flash(_ pad: PCBCopperPad, at point: Point, expansionMM: Double = 0) {
            let width = 2 * (pad.halfWidthMM + expansionMM)
            if pad.shape == .round {
                select(width)
            } else {
                select(definition: String(format: "R,%.6fX%.6f", width, 2 * (pad.halfHeightMM + expansionMM)))
            }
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

        func file(function: String, isNegative: Bool = false) -> String {
            var lines = [
                "G04 Breadboard Studio*",
                "%TF.FileFunction,\(function)*%",
                "%FSLAX46Y46*%",
                "%MOMM*%"
            ]
            if isNegative {
                // Mask images mark where the mask is absent.
                lines.append("%TF.FilePolarity,Negative*%")
            }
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
                writer.stroke(trace.pointsMM.map { layout.millimetres($0) }, widthMM: trace.widthMM + 2 * planeClearanceMM)
            }
            for pad in layout.pads where !pad.isGround && pad.copper.layers.contains(layer) {
                writer.flash(pad.copper, at: layout.millimetres(pad.copper.center), expansionMM: planeClearanceMM)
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
            writer.stroke(trace.pointsMM.map { layout.millimetres($0) }, widthMM: trace.widthMM)
        }
        for pad in layout.pads where pad.copper.layers.contains(layer) {
            writer.flash(pad.copper, at: layout.millimetres(pad.copper.center))
        }
        for via in layout.vias {
            writer.flash(layout.millimetres(via.position), diameterMM: via.outerDiameterMM)
        }
        return writer.file(function: function)
    }

    /// Openings over every pad and mounting hole. Vias stay covered (tented).
    private static func solderMask(
        _ layer: PCBCopperLayer,
        layout: Layout,
        expansionMM: Double,
        function: String
    ) -> String {
        var writer = GerberWriter()
        for pad in layout.pads where pad.copper.layers.contains(layer) {
            writer.flash(pad.copper, at: layout.millimetres(pad.copper.center), expansionMM: expansionMM)
        }
        for hole in layout.holes {
            writer.flash(layout.millimetres(hole.center), diameterMM: PCBGeometry.mountingHoleDrillMM + 2 * expansionMM)
        }
        return writer.file(function: function, isNegative: true)
    }

    /// Top silkscreen: part outlines and reference designators.
    private static func silkscreen(_ layout: Layout) -> String {
        var writer = GerberWriter()
        for marking in layout.markings where marking.side == .frontCopper {
            writer.stroke(marking.outline.map { layout.millimetres($0) }, widthMM: silkscreenWidthMM)
        }
        for label in layout.labels where label.side == .frontCopper {
            for line in PCBSilkscreen.strokes(for: label) {
                writer.stroke(line.map { layout.millimetres($0) }, widthMM: silkscreenWidthMM)
            }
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
            writer.stroke(corners(of: board).map { layout.millimetres($0) }, widthMM: outlineWidthMM)
        }
        return writer.file(function: "Profile,NP")
    }

    // MARK: - Excellon

    private static func drill(_ layout: Layout) -> String {
        var holes: [String: [Point]] = [:]
        func add(_ diameter: Double, _ position: Point) {
            holes[String(format: "%.3f", diameter), default: []].append(position)
        }
        for pad in layout.pads where pad.copper.drillMM > 0 {
            add(pad.copper.drillMM, layout.millimetres(pad.copper.center))
        }
        for via in layout.vias {
            add(via.drillMM, layout.millimetres(via.position))
        }
        for hole in layout.holes {
            add(PCBGeometry.mountingHoleDrillMM, layout.millimetres(hole.center))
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
            allPoints += corners(of: board).map { layout.millimetres($0) }
        }
        allPoints += layout.traces.flatMap(\.pointsMM).map { layout.millimetres($0) }
        allPoints += layout.vias.map { layout.millimetres($0.position) }
        allPoints += layout.pads.map { layout.millimetres($0.copper.center) }
        let margin = 2.0
        let width = (allPoints.map(\.x).max() ?? 0) + 2 * margin
        let height = (allPoints.map(\.y).max() ?? 0) + 2 * margin

        func place(_ point: PCBPointMM) -> (x: Double, y: Double) {
            let mm = layout.millimetres(point)
            return (mm.x + margin, height - margin - mm.y)
        }
        func xy(_ point: GridPoint) -> (x: Double, y: Double) {
            place(PCBPointMM(point))
        }
        func polyline(_ points: [PCBPointMM], stroke: String, width: Double) -> String {
            let list = points.map { point in
                let p = place(point)
                return String(format: "%.3f,%.3f", p.x, p.y)
            }.joined(separator: " ")
            return String(
                format: #"    <polyline points="%@" fill="none" stroke="%@" stroke-width="%.3f" stroke-linecap="round" stroke-linejoin="round"/>"#,
                list, stroke, width
            )
        }
        func circle(_ point: PCBPointMM, diameter: Double, fill: String) -> String {
            let p = place(point)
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
                let points = trace.pointsMM
                lines.append(polyline(points.count == 1 ? points + points : points, stroke: color, width: trace.widthMM))
            }
            lines.append("  </g>")
        }
        lines.append(#"  <g id="F.SilkS">"#)
        for marking in layout.markings {
            lines.append(polyline(marking.outline, stroke: "#f2f2f2", width: silkscreenWidthMM))
        }
        for label in layout.labels where label.side == .frontCopper {
            for line in PCBSilkscreen.strokes(for: label) {
                lines.append(polyline(line.count == 1 ? line + line : line, stroke: "#f2f2f2", width: silkscreenWidthMM))
            }
        }
        lines.append("  </g>")
        lines.append(#"  <g id="Pads">"#)
        for pad in layout.pads.map(\.copper) {
            if pad.shape == .round {
                lines.append(circle(pad.center, diameter: pad.halfWidthMM * 2, fill: "#d4af37"))
            } else {
                let p = place(pad.center)
                lines.append(String(
                    format: #"    <rect x="%.3f" y="%.3f" width="%.3f" height="%.3f" fill="%@"/>"#,
                    p.x - pad.halfWidthMM, p.y - pad.halfHeightMM, pad.halfWidthMM * 2, pad.halfHeightMM * 2, "#d4af37"
                ))
            }
        }
        for via in layout.vias {
            lines.append(circle(PCBPointMM(via.position), diameter: via.outerDiameterMM, fill: "#c97b3c"))
        }
        lines.append("  </g>")
        lines.append(#"  <g id="Drill">"#)
        for pad in layout.pads.map(\.copper) where pad.drillMM > 0 {
            lines.append(circle(pad.center, diameter: pad.drillMM, fill: "#111111"))
        }
        for via in layout.vias {
            lines.append(circle(PCBPointMM(via.position), diameter: via.drillMM, fill: "#111111"))
        }
        for hole in layout.holes {
            lines.append(circle(hole.center, diameter: PCBGeometry.mountingHoleDrillMM, fill: "#111111"))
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
