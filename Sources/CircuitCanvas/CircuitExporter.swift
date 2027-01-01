#if os(macOS)
import AppKit
import CircuitCore
import CircuitEngine
import CoreGraphics
import Foundation

/// High-resolution native exporters (PNG, vector PDF, standalone SVG) sharing `ComponentRenderer`.
public enum CircuitExporter {
    /// Computes the tight world-space bounding rectangle containing all breadboards, components, and wires.
    public static func contentBounds(for document: CircuitDocument) -> CGRect {
        var bounds = CGRect.null

        for bb in document.breadboards {
            let origin = bb.position.toCanvasPoint()
            let r = CGRect(
                x: origin.x,
                y: origin.y - 16,
                width: CGFloat(bb.spec.gridSize.width) * ComponentRenderer.pitch,
                height: CGFloat(bb.spec.gridSize.height) * ComponentRenderer.pitch + 16
            )
            bounds = bounds.union(r)
        }

        let labelSides = ComponentRenderer.componentLabelSides(in: document, avoidingWires: document.components.contains(where: \.isSchematicSymbol))
        for comp in document.components {
            guard let desc = document.descriptor(for: comp.typeID) else { continue }
            let r = ComponentRenderer.componentWorldBounds(component: comp, descriptor: desc).insetBy(dx: -18, dy: -24)
            bounds = bounds.union(r)
            // Labels may sit beside or below the part, so measure every one where it will be drawn.
            if let layout = ComponentRenderer.componentLabelLayout(
                component: comp, descriptor: desc, side: labelSides[comp.id] ?? .above
            ) {
                bounds = bounds.union(layout.rect.insetBy(dx: -18, dy: -8))
            }
        }

        for label in document.labels {
            bounds = bounds.union(ComponentRenderer.canvasLabelWorldRect(label))
        }

        for label in document.netLabels {
            bounds = bounds.union(ComponentRenderer.netLabelWorldRect(label))
        }

        for wire in document.wires {
            for waypoint in wire.waypoints {
                let p = waypoint.toCanvasPoint()
                bounds = bounds.union(CGRect(x: p.x - 10, y: p.y - 10, width: 20, height: 20))
            }
            if let s = document.worldPosition(for: wire.start) {
                let p = s.toCanvasPoint()
                bounds = bounds.union(CGRect(x: p.x - 10, y: p.y - 10, width: 20, height: 20))
            }
            if let e = document.worldPosition(for: wire.end) {
                let p = e.toCanvasPoint()
                bounds = bounds.union(CGRect(x: p.x - 10, y: p.y - 10, width: 20, height: 20))
            }
        }

        bounds = bounds.union(PCBRenderer.bounds(of: document))

        if bounds.isNull {
            return CGRect(x: 0, y: 0, width: 640, height: 400)
        }
        return bounds
    }

    // MARK: - PNG Export

    public static func exportPNG(
        document: CircuitDocument,
        snapshot: SimulationSnapshot = .empty,
        scale: CGFloat = 2.0,
        isDarkMode: Bool = false,
        showGrid: Bool = true,
        showVoltageColors: Bool = false,
        showPinLabels: Bool = true,
        wiring: WireAppearance = WireAppearance(),
        wireWidth: CGFloat = 2.6,
        renderStyle: ComponentRenderStyle = .physical
    ) -> Data? {
        let padding: CGFloat = 44
        let content = contentBounds(for: document).insetBy(dx: -padding, dy: -padding)
        let pixelW = max(1, Int((content.width * scale).rounded()))
        let pixelH = max(1, Int((content.height * scale).rounded()))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ),
        let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }

        let ctx = nsCtx.cgContext
        // Flip Y so top-left is (0, 0), matching CircuitCanvasNSView
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(pixelH))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -content.minX, y: -content.minY)

        renderScene(
            document: document,
            snapshot: snapshot,
            rect: content,
            theme: CanvasTheme(isDark: isDarkMode),
            showGrid: showGrid,
            showVoltageColors: showVoltageColors,
            showPinLabels: showPinLabels,
            wiring: wiring,
            wireWidth: wireWidth,
            useBreadboardCache: true,
            renderStyle: renderStyle,
            in: ctx
        )
        ctx.restoreGState()

        return rep.representation(using: .png, properties: [:])
    }

    // MARK: - Vector PDF Export

    public static func exportPDF(
        document: CircuitDocument,
        snapshot: SimulationSnapshot = .empty,
        isDarkMode: Bool = false,
        showGrid: Bool = true,
        showVoltageColors: Bool = false,
        showPinLabels: Bool = true,
        wiring: WireAppearance = WireAppearance(),
        wireWidth: CGFloat = 2.6,
        renderStyle: ComponentRenderStyle = .physical
    ) -> Data? {
        let padding: CGFloat = 44
        let content = contentBounds(for: document).insetBy(dx: -padding, dy: -padding)
        var mediaBox = CGRect(x: 0, y: 0, width: content.width, height: content.height)

        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return nil
        }

        ctx.beginPDFPage(nil)
        ctx.saveGState()
        // Flip Y for top-left origin matching canvas
        ctx.translateBy(x: 0, y: content.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -content.minX, y: -content.minY)

        renderScene(
            document: document,
            snapshot: snapshot,
            rect: content,
            theme: CanvasTheme(isDark: isDarkMode),
            showGrid: showGrid,
            showVoltageColors: showVoltageColors,
            showPinLabels: showPinLabels,
            wiring: wiring,
            wireWidth: wireWidth,
            useBreadboardCache: false,
            renderStyle: renderStyle,
            in: ctx
        )
        ctx.restoreGState()
        ctx.endPDFPage()
        ctx.closePDF()

        return pdfData as Data
    }

    // MARK: - Standalone SVG Export

    public static func exportSVG(
        document: CircuitDocument,
        snapshot: SimulationSnapshot = .empty,
        isDarkMode: Bool = false,
        showGrid: Bool = true,
        showVoltageColors: Bool = false,
        showPinLabels: Bool = true,
        wiring: WireAppearance = WireAppearance(),
        wireWidth: CGFloat = 2.6,
        renderStyle: ComponentRenderStyle = .physical
    ) -> String {
        let theme = CanvasTheme(isDark: isDarkMode)
        let padding: CGFloat = 44
        let content = contentBounds(for: document).insetBy(dx: -padding, dy: -padding)
        let pitch = ComponentRenderer.pitch

        var lines: [String] = []
        lines.append(#"<?xml version="1.0" encoding="UTF-8"?>"#)
        lines.append(String(
            format: #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="%.1f %.1f %.1f %.1f" width="%.0f" height="%.0f">"#,
            content.minX, content.minY, content.width, content.height, content.width, content.height
        ))
        lines.append(#"  <defs>"#)
        if showGrid {
            lines.append(String(
                format: #"    <pattern id="voltgrid" width="%.0f" height="%.0f" patternUnits="userSpaceOnUse">"#,
                pitch, pitch
            ))
            lines.append(String(
                format: #"      <path d="M %.0f 0 L 0 0 0 %.0f" fill="none" stroke="%@" stroke-width="0.7" opacity="0.55"/>"#,
                pitch, pitch, theme.hexString(for: theme.gridMinorLine)
            ))
            lines.append(#"    </pattern>"#)
        }
        lines.append(#"  </defs>"#)

        // Background + Grid
        lines.append(String(
            format: #"  <rect x="%.1f" y="%.1f" width="%.1f" height="%.1f" fill="%@"/>"#,
            content.minX, content.minY, content.width, content.height, theme.hexString(for: theme.canvasBackground)
        ))
        if showGrid {
            lines.append(String(
                format: #"  <rect x="%.1f" y="%.1f" width="%.1f" height="%.1f" fill="url(#voltgrid)"/>"#,
                content.minX, content.minY, content.width, content.height
            ))
        }

        // Breadboards
        let textCol = theme.hexString(for: theme.textPrimary)
        let subTextCol = theme.hexString(for: theme.textSecondary)

        for bb in document.breadboards {
            let palette = BreadboardPalette(finish: bb.colorTheme)
            let bbFill = theme.hexString(for: palette.body)
            let bbStroke = theme.hexString(for: palette.border)
            let holeFill = theme.hexString(for: palette.holeInterior)
            let origin = bb.position.toCanvasPoint()
            let w = CGFloat(bb.spec.gridSize.width) * pitch
            let h = CGFloat(bb.spec.gridSize.height) * pitch
            lines.append(String(
                format: #"  <g id="bb-%@">"#,
                escapeXML(bb.label)
            ))
            lines.append(String(
                format: #"    <rect x="%.1f" y="%.1f" width="%.1f" height="%.1f" rx="10" fill="%@" fill-opacity="%.2f" stroke="%@" stroke-width="1.5"/>"#,
                origin.x, origin.y, w, h, bbFill, palette.body.alpha, bbStroke
            ))
            lines.append(String(
                format: #"    <text x="%.1f" y="%.1f" font-family="\#(svgFont)" font-size="10" font-weight="600" text-anchor="middle" fill="%@">%@</text>"#,
                origin.x + w / 2, origin.y - 6, subTextCol, svgLabel("\(bb.label) • \(bb.kind.shortName)")
            ))
            for hole in bb.spec.holes {
                let p = bb.worldPosition(for: hole).toCanvasPoint()
                lines.append(String(
                    format: #"    <rect x="%.1f" y="%.1f" width="6" height="6" rx="1" fill="%@"/>"#,
                    p.x - 3, p.y - 3, holeFill
                ))
            }
            lines.append(#"  </g>"#)
        }

        // PCB boards and copper
        for board in document.pcbBoards {
            let r = PCBRenderer.rect(of: board)
            lines.append(String(
                format: #"  <rect x="%.1f" y="%.1f" width="%.1f" height="%.1f" rx="8" fill="%@"/>"#,
                r.minX, r.minY, r.width, r.height, theme.hexString(for: PCBRenderer.maskColor(board.solderMask))
            ))
        }
        for layer in [PCBCopperLayer.backCopper, .frontCopper] {
            for trace in document.pcbTraces where trace.layer == layer {
                let points = trace.points.map { point in
                    let p = point.toCanvasPoint()
                    return String(format: "%.1f,%.1f", p.x, p.y)
                }.joined(separator: " ")
                lines.append(String(
                    format: #"  <polyline points="%@" fill="none" stroke="%@" stroke-width="%.1f" stroke-linecap="round" stroke-linejoin="round"/>"#,
                    points,
                    layer == .frontCopper ? "#d9463b" : "#3b78e7",
                    max(2, trace.widthMM / PCBGeometry.millimetresPerGridUnit * Double(pitch))
                ))
            }
        }
        for via in document.pcbVias {
            let p = via.position.toCanvasPoint()
            lines.append(String(format: ##"  <circle cx="%.1f" cy="%.1f" r="4" fill="#c97b3c"/>"##, p.x, p.y))
        }

        // Wires, along the same paths the canvas draws
        let paths = document.wirePaths(appearance: wiring, wireWidth: wireWidth)
        for wire in document.wires {
            guard let path = paths[wire.id] else { continue }
            let wColor: String
            if showVoltageColors, let tel = snapshot.wireTelemetry[wire.id] {
                wColor = theme.hexString(for: theme.voltageColor(for: tel.voltage))
            } else {
                wColor = theme.hexString(for: theme.color(for: wire.color))
            }
            let data = path.runs.map { run in
                "M " + run.points.map { String(format: "%.2f %.2f", $0.x, $0.y) }.joined(separator: " L ")
            }.joined(separator: " ")
            lines.append(String(
                format: #"  <path d="%@" fill="none" stroke="%@" stroke-width="%.1f" stroke-linecap="round" stroke-linejoin="round"/>"#,
                data, wColor, wireWidth
            ))
        }
        if let radius = wiring.junction.radius(wireWidth: Double(wireWidth)) {
            for junction in ComponentRenderer.junctions(in: document).sorted(by: {
                ($0.point.y, $0.point.x) < ($1.point.y, $1.point.x)
            }) {
                let centre = junction.point.toCanvasPoint()
                let color = junction.color.map { theme.hexString(for: theme.color(for: $0)) }
                    ?? theme.hexString(for: theme.textPrimary)
                lines.append(String(
                    format: #"  <circle cx="%.1f" cy="%.1f" r="%.1f" fill="%@"/>"#,
                    centre.x, centre.y, radius, color
                ))
            }
        }

        // Components
        let labelSides = ComponentRenderer.componentLabelSides(in: document, avoidingWires: document.components.contains(where: \.isSchematicSymbol))
        let bodyFill = theme.hexString(for: theme.componentBodyFill)
        let bodyStroke = theme.hexString(for: theme.componentBodyStroke)
        let accentHex = theme.hexString(for: theme.accentBlue)

        for comp in document.components {
            guard let desc = document.descriptor(for: comp.typeID) else { continue }
            let wb = ComponentRenderer.componentWorldBounds(component: comp, descriptor: desc)
            let isPCB = desc.category == .boards
            let fill = isPCB ? "#146B38" : bodyFill
            let stroke = isPCB ? "#2A9E57" : bodyStroke

            lines.append(String(format: #"  <g id="comp-%@">"#, escapeXML(comp.label)))
            lines.append(String(
                format: #"    <rect x="%.1f" y="%.1f" width="%.1f" height="%.1f" rx="6" fill="%@" stroke="%@" stroke-width="1.5"/>"#,
                wb.minX + 4, wb.minY + 4, max(8, wb.width - 8), max(8, wb.height - 8), fill, stroke
            ))
            let labelShift = (comp.labelOffset ?? .zero).toCanvasPoint()
            let titleAt = ComponentRenderer.componentLabelLayout(
                component: comp, descriptor: desc, side: labelSides[comp.id] ?? .above
            )?.title?.center ?? CGPoint(x: wb.midX, y: wb.minY - 9)
            if labelShift != .zero {
                lines.append(String(
                    format: #"    <path d="M %.1f %.1f L %.1f %.1f" fill="none" stroke="%@" stroke-width="1" stroke-dasharray="4 3"/>"#,
                    wb.midX, wb.midY, wb.midX + labelShift.x, wb.minY + labelShift.y - 9, subTextCol
                ))
                lines.append(String(
                    format: #"    <path d="M %.1f %.1f h 8 M %.1f %.1f v 8" fill="none" stroke="%@" stroke-width="1"/>"#,
                    wb.midX - 4, wb.midY, wb.midX, wb.midY - 4, subTextCol
                ))
            }
            lines.append(String(
                format: #"    <text x="%.1f" y="%.1f" font-family="\#(svgFont)" font-size="10" font-weight="700" text-anchor="middle" fill="%@">%@</text>"#,
                titleAt.x, titleAt.y + 3, textCol, svgLabel(comp.label)
            ))
            lines.append(String(
                format: #"    <text x="%.1f" y="%.1f" font-family="\#(svgFont)" font-size="9" text-anchor="middle" fill="%@">%@</text>"#,
                wb.midX, wb.midY + 3, isPCB ? "#FFFFFF" : subTextCol, escapeXML(desc.displayName)
            ))
            for pin in desc.pins {
                let p = comp.worldPosition(for: pin).toCanvasPoint()
                let pinStroke = pin.role == .powerPositive ? "#EB3B38" : (pin.role == .gpio ? accentHex : "#7A8494")
                lines.append(String(
                    format: #"    <circle cx="%.1f" cy="%.1f" r="3.8" fill="%@" stroke="%@" stroke-width="1.5"/>"#,
                    p.x, p.y, bodyFill, pinStroke
                ))
                if showPinLabels {
                    lines.append(String(
                        format: #"    <text x="%.1f" y="%.1f" font-family="\#(svgFont)" font-size="7" text-anchor="middle" fill="%@">%@</text>"#,
                        p.x, p.y - 7, subTextCol, svgLabel(pin.label)
                    ))
                }
            }
            lines.append(#"  </g>"#)
        }

        // Standalone labels
        for label in document.labels {
            let p = label.position.toCanvasPoint()
            let size = ComponentRenderer.canvasLabelFontSize(label)
            let color = label.colorHex.map {
                theme.hexString(for: CanvasTheme.color(fromHex: $0, fallback: theme.textPrimary))
            } ?? textCol
            let textLines = label.text.components(separatedBy: .newlines)
            let lineHeight = size * 1.2
            for (index, text) in textLines.enumerated() {
                let y = p.y + (CGFloat(index) - CGFloat(textLines.count - 1) / 2) * lineHeight
                lines.append(String(
                    format: #"  <text x="%.1f" y="%.1f" font-family="\#(svgFont)" font-size="%.1f" font-weight="500" text-anchor="middle" dominant-baseline="central" fill="%@">%@</text>"#,
                    p.x, y, size, color, svgLabel(text)
                ))
            }
        }

        // Net labels
        for label in document.netLabels {
            let p = label.position.toCanvasPoint()
            lines.append(String(format: #"  <circle cx="%.1f" cy="%.1f" r="3" fill="%@"/>"#, p.x, p.y, textCol))
            lines.append(String(
                format: #"  <text x="%.1f" y="%.1f" font-family="\#(svgFont)" font-size="9.5" font-weight="700" dominant-baseline="central" fill="%@">%@</text>"#,
                p.x + 8, p.y, textCol, svgLabel(label.normalizedName)
            ))
        }

        lines.append(#"</svg>"#)
        return lines.joined(separator: "\n")
    }

    // MARK: - Shared Scene Renderer

    private static func renderScene(
        document: CircuitDocument,
        snapshot: SimulationSnapshot,
        rect: CGRect,
        theme: CanvasTheme,
        showGrid: Bool,
        showVoltageColors: Bool,
        showPinLabels: Bool,
        wiring: WireAppearance,
        wireWidth: CGFloat,
        useBreadboardCache: Bool = true,
        renderStyle: ComponentRenderStyle = .physical,
        in ctx: CGContext
    ) {
        ctx.setFillColor(theme.canvasBackground)
        ctx.fill(rect)

        if showGrid {
            let pitch = ComponentRenderer.pitch
            let startX = Int(floor(rect.minX / pitch))
            let endX = Int(ceil(rect.maxX / pitch))
            let startY = Int(floor(rect.minY / pitch))
            let endY = Int(ceil(rect.maxY / pitch))

            ctx.setStrokeColor(theme.gridMinorLine)
            ctx.setLineWidth(0.75)
            ctx.beginPath()
            for x in startX...endX where x % 5 != 0 {
                let px = CGFloat(x) * pitch
                ctx.move(to: CGPoint(x: px, y: rect.minY))
                ctx.addLine(to: CGPoint(x: px, y: rect.maxY))
            }
            for y in startY...endY where y % 5 != 0 {
                let py = CGFloat(y) * pitch
                ctx.move(to: CGPoint(x: rect.minX, y: py))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: py))
            }
            ctx.strokePath()

            ctx.setStrokeColor(theme.gridMajorLine)
            ctx.setLineWidth(1.0)
            ctx.beginPath()
            for x in startX...endX where x % 5 == 0 {
                let px = CGFloat(x) * pitch
                ctx.move(to: CGPoint(x: px, y: rect.minY))
                ctx.addLine(to: CGPoint(x: px, y: rect.maxY))
            }
            for y in startY...endY where y % 5 == 0 {
                let py = CGFloat(y) * pitch
                ctx.move(to: CGPoint(x: rect.minX, y: py))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: py))
            }
            ctx.strokePath()
        }

        var connected = Set<PinEndpoint>()
        for w in document.wires {
            connected.insert(w.start)
            connected.insert(w.end)
        }

        for bb in document.breadboards {
            ComponentRenderer.drawBreadboard(
                bb,
                in: ctx,
                theme: theme,
                isSelected: false,
                nodeVoltages: snapshot.nodeVoltages,
                showVoltageColors: showVoltageColors,
                useCache: useBreadboardCache
            )
        }

        PCBRenderer.draw(document, in: ctx, theme: theme)

        let paths = document.wirePaths(appearance: wiring, wireWidth: wireWidth)
        for wire in document.wires {
            guard let startGrid = document.worldPosition(for: wire.start),
                  let endGrid = document.worldPosition(for: wire.end) else { continue }
            let pts = WireRouter.route(from: startGrid, to: endGrid, style: wire.routingStyle, waypoints: wire.waypoints).map { $0.toCanvasPoint() }
            let wTel = snapshot.wireTelemetry[wire.id]
            let voltageCol = showVoltageColors ? wTel.map { theme.voltageColor(for: $0.voltage) } : nil
            ComponentRenderer.drawWire(
                points: pts,
                style: wire.routingStyle,
                baseColor: theme.color(for: wire.color),
                voltageColor: voltageCol,
                current: wTel?.current ?? 0,
                showCurrentFlow: false,
                wireThickness: wireWidth,
                renderStyle: renderStyle,
                theme: theme,
                path: paths[wire.id],
                in: ctx
            )
        }
        ComponentRenderer.drawSolderJunctionDots(
            for: document, wireThickness: wireWidth, size: wiring.junction, theme: theme, in: ctx
        )

        let labelSides = ComponentRenderer.componentLabelSides(in: document, avoidingWires: renderStyle == .schematic)
        // The boards above are drawn in their own finish in either style.
        let ink = CanvasInk(boards: document.breadboards, theme: theme, renderStyle: .physical)
        for comp in document.components {
            guard let desc = document.descriptor(for: comp.typeID) else { continue }
            ComponentRenderer.drawComponent(
                comp,
                descriptor: desc,
                telemetry: snapshot.componentTelemetry[comp.id],
                nodeVoltages: snapshot.nodeVoltages,
                in: ctx,
                theme: theme,
                showPinLabels: showPinLabels,
                connectedEndpoints: connected,
                renderStyle: renderStyle,
                labelSide: labelSides[comp.id] ?? .above,
                ink: ink
            )
        }

        for label in document.labels {
            ComponentRenderer.drawCanvasLabel(label, theme: ink.theme(at: label.position.toCanvasPoint()), in: ctx)
        }

        for label in document.netLabels {
            ComponentRenderer.drawNetLabel(label, theme: ink.theme(at: label.position.toCanvasPoint()), in: ctx)
        }
    }

    private static let svgFont = "SF Mono, ui-monospace, monospace"

    /// Label text with its `^{…}` / `_{…}` markup as shifted spans.
    private static func svgLabel(_ text: String) -> String {
        LabelMarkup.runs(LabelMarkup.withRailSubscripts(text)).map { run in
            switch run.script {
            case .normal: return escapeXML(run.text)
            case .superscript: return #"<tspan baseline-shift="super" font-size="72%">"# + escapeXML(run.text) + "</tspan>"
            case .subscripted: return #"<tspan baseline-shift="sub" font-size="72%">"# + escapeXML(run.text) + "</tspan>"
            }
        }.joined()
    }

    private static func escapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
         .replacingOccurrences(of: "'", with: "&apos;")
    }
}
#endif
