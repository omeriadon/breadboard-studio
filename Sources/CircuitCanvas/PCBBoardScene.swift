import CircuitCore
import CircuitEngine
import CoreGraphics
import Foundation

/// The board layout as the Mac and iOS canvases draw it, in canvas coordinates: boards, copper,
/// pads, vias, silkscreen and what is left to route.
public struct PCBBoardScene {
    public var document: CircuitDocument
    public var copper: PCBCopperModel
    public var silkLabels: [PCBSilkLabel]
    public var airwires: [RatsnestAirwire]
    public var activeLayer: PCBCopperLayer
    /// In split view, what the pick relates to; everything else draws dimmed.
    public var crossProbe: CrossProbeHighlight?
    /// The net whose airwires are drawn brightly.
    public var litNet: String?
    public var zoom: CGFloat

    public init(
        document: CircuitDocument, copper: PCBCopperModel, silkLabels: [PCBSilkLabel],
        airwires: [RatsnestAirwire], activeLayer: PCBCopperLayer = .frontCopper,
        crossProbe: CrossProbeHighlight? = nil, litNet: String? = nil, zoom: CGFloat = 1
    ) {
        self.document = document
        self.copper = copper
        self.silkLabels = silkLabels
        self.airwires = airwires
        self.activeLayer = activeLayer
        self.crossProbe = crossProbe
        self.litNet = litNet
        self.zoom = zoom
    }

    /// Where a point of the layout is drawn.
    public static func canvasPoint(_ point: PCBPointMM) -> CGPoint {
        CGPoint(x: CGFloat(point.x) * PCBRenderer.pointsPerMillimetre,
                y: CGFloat(point.y) * PCBRenderer.pointsPerMillimetre)
    }

    /// The layout position under a canvas point.
    public static func millimetres(at point: CGPoint) -> PCBPointMM {
        PCBPointMM(x: Double(point.x / PCBRenderer.pointsPerMillimetre),
                   y: Double(point.y / PCBRenderer.pointsPerMillimetre))
    }

    /// Everything drawn, or `nil` for an empty board.
    public var bounds: CGRect? {
        var bounds = PCBRenderer.layoutBounds(of: document)
        for pad in copper.pads {
            let centre = Self.canvasPoint(pad.center)
            bounds = bounds.union(CGRect(x: centre.x - 10, y: centre.y - 10, width: 20, height: 20))
        }
        return bounds.isNull ? nil : bounds
    }

    public func draw(in ctx: CGContext) {
        for board in document.pcbBoards {
            PCBRenderer.drawBoard(board, in: ctx)
        }
        // The layer being worked on goes last, at full strength.
        drawCopper(activeLayer == .frontCopper ? .backCopper : .frontCopper, alpha: 0.35, in: ctx)
        drawCopper(activeLayer, alpha: 1, in: ctx)
        drawPads(in: ctx)
        drawVias(in: ctx)
        drawSilkscreen(in: ctx)
        drawAirwires(in: ctx)
    }

    /// The footprint under a layout position, for picking a part.
    /// Parts, tracks and vias that a box or lasso picks up, with the region in canvas points.
    public func items(in region: SelectionRegion) -> (components: Set<UUID>, traces: Set<UUID>, vias: Set<UUID>) {
        var components: Set<UUID> = []
        for placement in document.pcbFootprints {
            let corners = placement.courtyard().map(Self.canvasPoint)
            guard let first = corners.first else { continue }
            let rect = corners.reduce(CGRect(origin: first, size: .zero)) {
                $0.union(CGRect(origin: $1, size: .zero))
            }
            if region.picks(rect) { components.insert(placement.componentID) }
        }
        var traces: Set<UUID> = []
        for trace in document.pcbTraces where region.picks(runs: [trace.pointsMM.map(Self.canvasPoint)]) {
            traces.insert(trace.id)
        }
        var vias: Set<UUID> = []
        for via in document.pcbVias {
            let centre = Self.canvasPoint(PCBPointMM(via.position))
            let radius = CGFloat(via.outerDiameterMM / 2) * PCBRenderer.pointsPerMillimetre
            if region.picks(CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)) {
                vias.insert(via.id)
            }
        }
        return (components, traces, vias)
    }

    public func componentID(at point: PCBPointMM, reachMM: Double) -> UUID? {
        if let pad = copper.pads.last(where: {
            abs($0.center.x - point.x) <= $0.halfWidthMM + reachMM
                && abs($0.center.y - point.y) <= $0.halfHeightMM + reachMM
        }) { return pad.componentID }
        return document.pcbFootprints.last { placement in
            let corners = placement.courtyard()
            guard let first = corners.first else { return false }
            let xs = corners.map(\.x), ys = corners.map(\.y)
            return point.x >= (xs.min() ?? first.x) && point.x <= (xs.max() ?? first.x)
                && point.y >= (ys.min() ?? first.y) && point.y <= (ys.max() ?? first.y)
        }?.componentID
    }

    /// The same thin outline the circuit canvas draws around what is selected, and a ring at `marker`.
    public func drawSelection(components: Set<UUID>, marker: PCBPointMM?, theme: CanvasTheme, in ctx: CGContext) {
        ComponentRenderer.withViewZoom(zoom) {
            let gap = 6 * ComponentRenderer.screenPoint
            for marking in copper.markings where components.contains(marking.componentID) {
                let points = marking.outline.map(Self.canvasPoint)
                guard let first = points.first else { continue }
                let rect = points.reduce(CGRect(origin: first, size: .zero)) {
                    $0.union(CGRect(origin: $1, size: .zero))
                }
                ComponentRenderer.strokeOutline(
                    CGPath(rect: rect.insetBy(dx: -gap, dy: -gap), transform: nil), theme: theme, in: ctx
                )
            }
            if let marker {
                let centre = Self.canvasPoint(marker)
                let radius = 14 * ComponentRenderer.screenPoint
                ComponentRenderer.strokeOutline(
                    CGPath(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius,
                                             width: radius * 2, height: radius * 2), transform: nil),
                    theme: theme, in: ctx
                )
            }
        }
    }

    private func dim(_ isDimmed: Bool, _ ctx: CGContext) {
        ctx.setAlpha(isDimmed ? CGFloat(CrossProbeHighlight.dimmedAlpha) : 1)
    }

    private func isDimmed(component: UUID) -> Bool {
        crossProbe.map { !$0.componentIDs.contains(component) } ?? false
    }

    /// A whole layer at once, so overlapping tracks of a dimmed layer do not build up.
    private func drawCopper(_ layer: PCBCopperLayer, alpha: CGFloat, in ctx: CGContext) {
        let traces = document.pcbTraces.filter { $0.layer == layer }
        guard !traces.isEmpty else { return }
        for isLit in [false, true] {
            ctx.saveGState()
            ctx.setAlpha(alpha * (isLit ? 1 : crossProbe == nil ? 1 : CGFloat(CrossProbeHighlight.dimmedAlpha)))
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            for trace in traces where (crossProbe?.traceIDs.contains(trace.id) ?? false) == isLit {
                PCBRenderer.drawTrace(trace, in: ctx)
            }
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
    }

    private func drawPads(in ctx: CGContext) {
        let scale = PCBRenderer.pointsPerMillimetre
        for pad in copper.pads {
            ctx.saveGState()
            dim(isDimmed(component: pad.componentID), ctx)
            let centre = Self.canvasPoint(pad.center)
            let rect = CGRect(
                x: centre.x - CGFloat(pad.halfWidthMM) * scale,
                y: centre.y - CGFloat(pad.halfHeightMM) * scale,
                width: CGFloat(pad.halfWidthMM * 2) * scale,
                height: CGFloat(pad.halfHeightMM * 2) * scale
            )
            // Plated through holes are on both sides; a surface pad belongs to one.
            if let only = pad.layers.count == 1 ? pad.layers.first : nil {
                ctx.setFillColor(PCBRenderer.copperColor(only))
                if only != activeLayer { ctx.setAlpha(0.35) }
            } else {
                ctx.setFillColor(PCBRenderer.color(0.80, 0.68, 0.34))
            }
            if pad.shape == .round {
                ctx.fillEllipse(in: rect)
            } else {
                ctx.fill(rect)
            }
            if pad.drillMM > 0 {
                PCBRenderer.fillCircle(
                    centre,
                    radius: CGFloat(pad.drillMM / 2) * scale,
                    color: PCBRenderer.color(0.05, 0.05, 0.06),
                    in: ctx
                )
            }
            ctx.restoreGState()
        }
    }

    private func drawVias(in ctx: CGContext) {
        for via in document.pcbVias {
            ctx.saveGState()
            dim(crossProbe.map { !$0.viaIDs.contains(via.id) } ?? false, ctx)
            PCBRenderer.drawVia(via, in: ctx)
            ctx.restoreGState()
        }
    }

    private func drawSilkscreen(in ctx: CGContext) {
        let ink = PCBRenderer.silkscreenColor(on: document.pcbBoards.first?.solderMask ?? .classicGreen)
        for marking in copper.markings {
            ctx.saveGState()
            ctx.setAlpha(marking.side == activeLayer ? 1 : 0.35)
            if isDimmed(component: marking.componentID) { dim(true, ctx) }
            PCBRenderer.drawOutline(marking, color: ink, in: ctx)
            ctx.restoreGState()
        }
        for label in silkLabels {
            ctx.saveGState()
            ctx.setAlpha(label.side == activeLayer ? 1 : 0.35)
            if isDimmed(component: label.componentID) { dim(true, ctx) }
            PCBRenderer.drawLabel(label, color: ink, in: ctx)
            ctx.restoreGState()
        }
    }

    private func drawAirwires(in ctx: CGContext) {
        let lightMask = document.pcbBoards.first?.solderMask == .arcticWhite
        // Thin and quiet, unless the net is the one being looked at.
        let quiet = lightMask ? PCBRenderer.color(0, 0, 0, 0.4) : PCBRenderer.color(1, 1, 1, 0.45)
        ctx.saveGState()
        for airwire in airwires {
            let lit = crossProbe?.pcbNetNames.contains(airwire.netName) == true || litNet == airwire.netName
            let dimmed = crossProbe.map { !$0.pcbNetNames.contains(airwire.netName) } ?? false
            ctx.setAlpha(dimmed ? CGFloat(CrossProbeHighlight.dimmedAlpha) : 1)
            ctx.setStrokeColor(lit ? PCBRenderer.color(1, 0.82, 0.25) : quiet)
            ctx.setLineWidth((lit ? 1.25 : 0.75) / zoom)
            ctx.move(to: Self.canvasPoint(airwire.from.positionMM))
            ctx.addLine(to: Self.canvasPoint(airwire.to.positionMM))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}
