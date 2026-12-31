#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CircuitCore
import CoreGraphics
import Foundation

/// CoreGraphics artwork for PCB boards, traces, vias and silkscreen, in world coordinates.
public enum PCBRenderer {
    private static let pitch = ComponentRenderer.pitch
    public static var pointsPerMillimetre: CGFloat {
        pitch / CGFloat(PCBGeometry.millimetresPerGridUnit)
    }

    /// Draws boards, then back copper, front copper, vias and silkscreen.
    public static func draw(_ document: CircuitDocument, in ctx: CGContext, theme: CanvasTheme) {
        guard showsOnCircuitCanvas(document),
              !document.pcbBoards.isEmpty || !document.pcbTraces.isEmpty || !document.pcbVias.isEmpty else {
            return
        }
        for board in document.pcbBoards {
            drawBoard(board, in: ctx)
        }
        for layer in [PCBCopperLayer.backCopper, .frontCopper] {
            for trace in document.pcbTraces where trace.layer == layer {
                drawTrace(trace, in: ctx)
            }
        }
        for via in document.pcbVias {
            drawVia(via, in: ctx)
        }
        let model = PCBCopperModel(document: document)
        drawSilkscreen(model, labels: PCBSilkscreen.labels(boards: document.pcbBoards, model: model), boards: document.pcbBoards, in: ctx)
    }

    /// World-space rectangle covering the PCB layout, or `.null` when there is none.
    public static func bounds(of document: CircuitDocument) -> CGRect {
        showsOnCircuitCanvas(document) ? layoutBounds(of: document) : .null
    }

    /// Once footprints are placed the layout lives in the PCB view, not under the schematic.
    static func showsOnCircuitCanvas(_ document: CircuitDocument) -> Bool {
        document.pcbFootprints.isEmpty
    }

    static func layoutBounds(of document: CircuitDocument) -> CGRect {
        var bounds = CGRect.null
        for board in document.pcbBoards {
            bounds = bounds.union(rect(of: board).insetBy(dx: -8, dy: -20))
        }
        for point in document.pcbTraces.flatMap(\.points) + document.pcbVias.map(\.position) {
            let p = point.toCanvasPoint()
            bounds = bounds.union(CGRect(x: p.x - 10, y: p.y - 10, width: 20, height: 20))
        }
        return bounds
    }

    static func rect(of board: PCBBoardInstance) -> CGRect {
        let origin = board.position.toCanvasPoint()
        return CGRect(
            x: origin.x,
            y: origin.y,
            width: CGFloat(board.size.width) * pitch,
            height: CGFloat(board.size.height) * pitch
        )
    }

    public static func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    public static func maskColor(_ mask: PCBSolderMaskColor) -> CGColor {
        switch mask {
        case .classicGreen: return color(0.11, 0.42, 0.23)
        case .matteBlack: return color(0.11, 0.11, 0.12)
        case .midnightBlue: return color(0.08, 0.16, 0.31)
        case .oshPurple: return color(0.26, 0.13, 0.42)
        case .crimsonRed: return color(0.49, 0.09, 0.13)
        case .arcticWhite: return color(0.91, 0.92, 0.93)
        }
    }

    static func silkscreenColor(on mask: PCBSolderMaskColor) -> CGColor {
        mask == .arcticWhite ? color(0.12, 0.13, 0.15, 0.9) : color(0.96, 0.96, 0.94, 0.9)
    }

    public static func copperColor(_ layer: PCBCopperLayer) -> CGColor {
        layer == .frontCopper ? color(0.85, 0.30, 0.25) : color(0.27, 0.51, 0.93)
    }

    static func drawBoard(_ board: PCBBoardInstance, in ctx: CGContext) {
        let body = rect(of: board)
        let path = CGPath(roundedRect: body, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(maskColor(board.solderMask))
        ctx.fillPath()

        if board.hasGroundPlane {
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            ctx.setStrokeColor(color(0.85, 0.55, 0.28, 0.16))
            ctx.setLineWidth(1)
            var x = body.minX - body.height
            while x < body.maxX {
                ctx.move(to: CGPoint(x: x, y: body.maxY))
                ctx.addLine(to: CGPoint(x: x + body.height, y: body.minY))
                x += 10
            }
            ctx.strokePath()
            ctx.restoreGState()
        }

        ctx.addPath(path)
        ctx.setStrokeColor(color(0.5, 0.52, 0.55, 0.6))
        ctx.setLineWidth(1)
        ctx.strokePath()

        for hole in board.mountingHolePositions {
            let centre = hole.toCanvasPoint()
            let drill = CGFloat(PCBGeometry.mountingHoleDrillMM / 2) * pointsPerMillimetre
            fillCircle(centre, radius: drill + 3, color: color(0.80, 0.68, 0.34), in: ctx)
            fillCircle(centre, radius: drill, color: color(0.05, 0.05, 0.06), in: ctx)
        }

        ComponentRenderer.drawText(
            board.label,
            at: CGPoint(x: body.midX, y: body.minY - 10),
            font: ComponentRenderer.cachedMonospacedFont(size: 10, weight: .semibold),
            color: color(0.55, 0.57, 0.62),
            in: ctx
        )
    }

    static func drawTrace(_ trace: PCBTrace, in ctx: CGContext) {
        strokeTrack(trace.pointsMM, widthMM: trace.widthMM, color: copperColor(trace.layer), in: ctx)
    }

    static func trackPath(_ points: [PCBPointMM]) -> CGPath {
        let path = CGMutablePath()
        let canvas = points.map { CGPoint(x: CGFloat($0.x) * pointsPerMillimetre, y: CGFloat($0.y) * pointsPerMillimetre) }
        guard let first = canvas.first else { return path }
        path.move(to: first)
        for point in canvas.count == 1 ? canvas : Array(canvas.dropFirst()) {
            path.addLine(to: point)
        }
        return path
    }

    public static func strokeTrack(_ points: [PCBPointMM], widthMM: Double, color: CGColor, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(max(1.5, CGFloat(widthMM) * pointsPerMillimetre))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(trackPath(points))
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func drawVia(_ via: PCBVia, in ctx: CGContext) {
        let centre = via.position.toCanvasPoint()
        fillCircle(centre, radius: max(3, CGFloat(via.outerDiameterMM / 2) * pointsPerMillimetre), color: color(0.74, 0.74, 0.76), in: ctx)
        fillCircle(centre, radius: max(1.5, CGFloat(via.drillMM / 2) * pointsPerMillimetre), color: color(0.05, 0.05, 0.06), in: ctx)
    }

    /// Part outlines and reference designators.
    static func drawSilkscreen(_ model: PCBCopperModel, labels: [PCBSilkLabel], boards: [PCBBoardInstance], in ctx: CGContext) {
        let ink = silkscreenColor(on: boards.first?.solderMask ?? .classicGreen)
        for marking in model.markings {
            drawOutline(marking, color: ink, in: ctx)
        }
        for label in labels {
            drawLabel(label, color: ink, in: ctx)
        }
    }

    static func drawOutline(_ marking: PCBPartMarking, color: CGColor, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(CGFloat(PCBSilkscreen.lineWidthMM) * pointsPerMillimetre)
        ctx.setLineCap(.square)
        ctx.addPath(trackPath(marking.outline))
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func drawLabel(_ label: PCBSilkLabel, color: CGColor, in ctx: CGContext) {
        // SF Mono's capitals are 0.705 em tall and each character advances 0.6 em.
        let size = CGFloat(PCBSilkscreen.advanceMM / 0.6) * pointsPerMillimetre
        let centre = CGPoint(
            x: CGFloat(label.center.x) * pointsPerMillimetre,
            y: CGFloat(label.center.y) * pointsPerMillimetre
        )
        ctx.saveGState()
        if label.isVertical {
            ctx.translateBy(x: centre.x, y: centre.y)
            ctx.rotate(by: -.pi / 2)
            ctx.translateBy(x: -centre.x, y: -centre.y)
        }
        ComponentRenderer.drawText(
            label.text, at: centre,
            font: ComponentRenderer.cachedMonospacedFont(size: size, weight: .medium),
            color: color, in: ctx
        )
        ctx.restoreGState()
    }

    public static func fillCircle(_ centre: CGPoint, radius: CGFloat, color: CGColor, in ctx: CGContext) {
        ctx.setFillColor(color)
        ctx.fillEllipse(in: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
    }
}
