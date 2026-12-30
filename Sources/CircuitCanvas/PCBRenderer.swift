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
    static var pointsPerMillimetre: CGFloat {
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
        drawSilkscreen(document, in: ctx)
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

    static func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    static func maskColor(_ mask: PCBSolderMaskColor) -> CGColor {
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

    static func drawBoard(_ board: PCBBoardInstance, in ctx: CGContext) {
        let body = rect(of: board)
        let path = CGPath(roundedRect: body, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 10, color: color(0, 0, 0, 0.3))
        ctx.addPath(path)
        ctx.setFillColor(maskColor(board.solderMask))
        ctx.fillPath()
        ctx.restoreGState()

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

        // Bevel: a light edge outside a dark one.
        ctx.addPath(path)
        ctx.setStrokeColor(color(1, 1, 1, 0.28))
        ctx.setLineWidth(1.5)
        ctx.strokePath()
        ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 2, dy: 2), cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setStrokeColor(color(0, 0, 0, 0.35))
        ctx.setLineWidth(1)
        ctx.strokePath()

        for (index, hole) in board.mountingHolePositions.enumerated() {
            let centre = hole.toCanvasPoint()
            let plating = index.isMultiple(of: 2) ? color(0.86, 0.72, 0.32) : color(0.80, 0.82, 0.85)
            fillCircle(centre, radius: 11, color: plating, in: ctx)
            fillCircle(centre, radius: CGFloat(PCBGeometry.mountingHoleDrillMM / 2) * pointsPerMillimetre * 0.55, color: color(0.05, 0.05, 0.06), in: ctx)
        }

        ComponentRenderer.drawText(
            board.label,
            at: CGPoint(x: body.midX, y: body.minY - 10),
            font: ComponentRenderer.cachedSystemFont(size: 10, weight: .semibold),
            color: color(0.55, 0.57, 0.62),
            in: ctx
        )
    }

    static func drawTrace(_ trace: PCBTrace, in ctx: CGContext) {
        guard let first = trace.points.first else {
            return
        }
        ctx.saveGState()
        ctx.setStrokeColor(trace.layer == .frontCopper ? color(0.85, 0.27, 0.23, 0.95) : color(0.23, 0.47, 0.91, 0.95))
        ctx.setLineWidth(max(2, CGFloat(trace.widthMM) * pointsPerMillimetre))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: first.toCanvasPoint())
        for point in trace.points.dropFirst() {
            ctx.addLine(to: point.toCanvasPoint())
        }
        if trace.points.count == 1 {
            ctx.addLine(to: first.toCanvasPoint())
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func drawVia(_ via: PCBVia, in ctx: CGContext) {
        let centre = via.position.toCanvasPoint()
        fillCircle(centre, radius: max(4, CGFloat(via.outerDiameterMM / 2) * pointsPerMillimetre), color: color(0.82, 0.52, 0.27), in: ctx)
        fillCircle(centre, radius: max(2, CGFloat(via.drillMM / 2) * pointsPerMillimetre), color: color(0.05, 0.05, 0.06), in: ctx)
    }

    private static func drawSilkscreen(_ document: CircuitDocument, in ctx: CGContext) {
        for component in document.components where component.typeID != "ground" {
            guard let descriptor = document.descriptor(for: component.typeID) else {
                continue
            }
            let positions = descriptor.pins.map { component.worldPosition(for: $0) }
            guard let board = document.pcbBoards.first(where: { board in positions.allSatisfy { board.contains($0) } }) else {
                continue
            }
            let outline = ComponentRenderer.componentWorldBounds(component: component, descriptor: descriptor).insetBy(dx: -3, dy: -3)
            ctx.setStrokeColor(silkscreenColor(on: board.solderMask))
            ctx.setLineWidth(1.2)
            ctx.stroke(outline)
        }
    }

    static func fillCircle(_ centre: CGPoint, radius: CGFloat, color: CGColor, in ctx: CGContext) {
        ctx.setFillColor(color)
        ctx.fillEllipse(in: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
    }
}
