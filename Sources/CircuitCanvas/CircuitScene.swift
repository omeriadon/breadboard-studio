import CircuitCore
import CircuitEngine
import CoreGraphics
import Foundation

/// Something under a tap.
public enum CircuitHit: Hashable, Sendable {
    case pin(componentID: UUID, pinID: String)
    case hole(breadboardID: UUID, holeID: String)
    case component(UUID)
    case wire(UUID)
    case label(UUID)
    case netLabel(UUID)
    case breadboard(UUID)

    /// Where a wire can start or end.
    public var endpoint: PinEndpoint? {
        switch self {
        case .pin(let component, let pin): .componentPin(componentID: component, pinID: pin)
        case .hole(let board, let hole): .breadboardHole(breadboardID: board, holeID: hole)
        default: nil
        }
    }
}

/// Draws and hit-tests a whole document in world coordinates (origin top-left, y down),
/// for hosts that are not `CircuitCanvasNSView`.
public struct CircuitScene {
    public var document: CircuitDocument
    public var snapshot: SimulationSnapshot
    public var selection: CanvasSelection
    public var options: CanvasDisplayOptions
    public var theme: CanvasTheme
    public var animationPhase: Double
    /// A wire being drawn, from an existing endpoint to a finger or Pencil.
    public var wirePreview: (start: PinEndpoint, to: CGPoint)?
    /// Routes the Direct preview around bodies and wires too, as the Mac canvas does.
    public var routesDirectPreview = false
    /// Spots with a scope probe on them.
    public var probePoints: [CGPoint] = []
    /// The scale the caller applied to the context, so outlines and markers keep their screen size.
    public var zoom: CGFloat = 1

    public init(
        document: CircuitDocument,
        theme: CanvasTheme,
        snapshot: SimulationSnapshot = .empty,
        selection: CanvasSelection = CanvasSelection(),
        options: CanvasDisplayOptions = CanvasDisplayOptions(),
        animationPhase: Double = 0
    ) {
        self.document = document
        self.theme = theme
        self.snapshot = snapshot
        self.selection = selection
        self.options = options
        self.animationPhase = animationPhase
    }

    // MARK: - Geometry

    public static func wirePoints(_ wire: Wire, in document: CircuitDocument) -> [CGPoint]? {
        guard let start = document.worldPosition(for: wire.start),
              let end = document.worldPosition(for: wire.end) else { return nil }
        return WireRouter.route(from: start, to: end, style: wire.routingStyle, waypoints: wire.waypoints)
            .map { $0.toCanvasPoint() }
    }

    /// Where a scope quantity is measured.
    public static func anchor(of quantity: ProbeQuantity, in document: CircuitDocument) -> CGPoint? {
        switch quantity {
        case .voltage(.endpoint(let endpoint)), .differential(.endpoint(let endpoint), _):
            return document.worldPosition(for: endpoint)?.toCanvasPoint()
        case .voltage(.wire(let id)), .differential(.wire(let id), _):
            guard let wire = document.wires.first(where: { $0.id == id }),
                  let points = wirePoints(wire, in: document), points.count > 1 else { return nil }
            let middle = (points.count - 1) / 2
            return CGPoint(x: (points[middle].x + points[middle + 1].x) / 2,
                           y: (points[middle].y + points[middle + 1].y) / 2)
        case .current(let id), .power(let id):
            guard let component = document.component(id: id),
                  let descriptor = document.descriptor(for: component.typeID) else { return nil }
            let bounds = ComponentRenderer.componentWorldBounds(component: component, descriptor: descriptor)
            return CGPoint(x: bounds.midX, y: bounds.midY)
        }
    }

    private static func boardRect(_ board: BreadboardInstance) -> CGRect {
        let pitch = ComponentRenderer.pitch
        let origin = board.position.toCanvasPoint()
        return CGRect(
            x: origin.x, y: origin.y,
            width: CGFloat(board.spec.gridSize.width) * pitch,
            height: CGFloat(board.spec.gridSize.height) * pitch
        )
    }

    /// Everything in the document, or `nil` when it is empty.
    public static func contentBounds(of document: CircuitDocument) -> CGRect? {
        var bounds = CGRect.null
        for board in document.breadboards { bounds = bounds.union(boardRect(board)) }
        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID) else { continue }
            bounds = bounds.union(ComponentRenderer.componentWorldBounds(component: component, descriptor: descriptor))
        }
        for wire in document.wires {
            for point in wirePoints(wire, in: document) ?? [] {
                bounds = bounds.union(CGRect(origin: point, size: .zero))
            }
        }
        for label in document.labels { bounds = bounds.union(ComponentRenderer.canvasLabelWorldRect(label)) }
        for label in document.netLabels { bounds = bounds.union(ComponentRenderer.netLabelWorldRect(label)) }
        return bounds.isNull ? nil : bounds
    }

    /// The topmost thing within `tolerance` world points. Pins and holes win over the bodies under them.
    public static func hitTest(
        _ point: CGPoint, in document: CircuitDocument, tolerance: CGFloat,
        appearance: WireAppearance = WireAppearance(),
        wireWidth: CGFloat = 2.6
    ) -> CircuitHit? {
        func distance(_ other: CGPoint) -> CGFloat { hypot(point.x - other.x, point.y - other.y) }

        var pin: (hit: CircuitHit, distance: CGFloat)?
        for component in document.components.reversed() {
            guard let descriptor = document.descriptor(for: component.typeID) else { continue }
            for definition in descriptor.pins {
                let d = distance(component.worldPosition(for: definition).toCanvasPoint())
                if d <= tolerance, d < pin?.distance ?? .infinity {
                    pin = (.pin(componentID: component.id, pinID: definition.id), d)
                }
            }
        }
        if let pin { return pin.hit }

        if let label = document.netLabels.reversed().first(where: {
            ComponentRenderer.netLabelWorldRect($0).contains(point)
        }) { return .netLabel(label.id) }
        if let label = document.labels.reversed().first(where: {
            ComponentRenderer.canvasLabelWorldRect($0).contains(point)
        }) { return .label(label.id) }

        if let component = document.components.reversed().first(where: {
            guard let descriptor = document.descriptor(for: $0.typeID) else { return false }
            return ComponentRenderer.componentWorldBounds(component: $0, descriptor: descriptor)
                .insetBy(dx: -4, dy: -4).contains(point)
        }) { return .component(component.id) }

        let paths = document.wirePaths(appearance: appearance, wireWidth: wireWidth)
        for wire in document.wires.reversed() {
            if let path = paths[wire.id], path.distance(to: point) <= tolerance * 0.7 { return .wire(wire.id) }
        }

        let grid = GridPoint.fromCanvasPoint(point)
        for board in document.breadboards.reversed() {
            if let hole = board.hole(atWorldPoint: grid),
               distance(board.worldPosition(for: hole).toCanvasPoint()) <= tolerance {
                return .hole(breadboardID: board.id, holeID: hole.id)
            }
        }
        return document.breadboards.reversed().first { boardRect($0).contains(point) }
            .map { .breadboard($0.id) }
    }

    /// What a box or lasso picks up. A board is big and always underneath, so it needs to be
    /// wholly inside in every mode.
    public static func selection(in region: SelectionRegion, of document: CircuitDocument) -> CanvasSelection {
        var result = CanvasSelection()
        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID) else { continue }
            if region.picks(ComponentRenderer.componentWorldBounds(component: component, descriptor: descriptor)) {
                result.componentIDs.insert(component.id)
            }
        }
        let whole = SelectionRegion(shape: region.shape, enclosing: true)
        for board in document.breadboards {
            let origin = board.position.toCanvasPoint()
            let rect = CGRect(
                x: origin.x,
                y: origin.y,
                width: CGFloat(board.spec.gridSize.width) * ComponentRenderer.pitch,
                height: CGFloat(board.spec.gridSize.height) * ComponentRenderer.pitch
            )
            if whole.picks(rect) { result.breadboardIDs.insert(board.id) }
        }
        for wire in document.wires {
            if let points = wirePoints(wire, in: document), region.picks(runs: [points]) {
                result.wireIDs.insert(wire.id)
            }
        }
        for label in document.labels where region.picks(ComponentRenderer.canvasLabelWorldRect(label)) {
            result.labelIDs.insert(label.id)
        }
        for label in document.netLabels where region.picks(ComponentRenderer.netLabelWorldRect(label)) {
            result.netLabelIDs.insert(label.id)
        }
        return result
    }

    // MARK: - Drawing

    public func draw(in ctx: CGContext) {
        // Outlines and markers need the zoom the caller scaled the context by.
        ComponentRenderer.withViewZoom(zoom) { drawContent(in: ctx) }
    }

    private func drawContent(in ctx: CGContext) {
        let simulating = options.isSimulating
        let live = simulating ? snapshot : .empty
        let showVoltage = simulating && options.showVoltageColors
        let wireWidth = CGFloat(max(0.8, min(10, options.wireThickness)))

        if options.showGrid, options.gridStyle != .hidden, theme.gridOpacity > 0.001, options.gridOpacity > 0.001 { drawGrid(in: ctx) }

        for board in document.breadboards {
            ComponentRenderer.drawBreadboard(
                board, in: ctx, theme: theme,
                isSelected: selection.breadboardIDs.contains(board.id),
                nodeVoltages: live.nodeVoltages,
                showVoltageColors: showVoltage,
                showReferenceDesignators: options.showReferenceDesignators,
                isSimulating: simulating,
                renderStyle: options.renderStyle
            )
        }

        PCBRenderer.draw(document, in: ctx, theme: theme)

        let paths = document.wirePaths(appearance: options.wireAppearance, wireWidth: wireWidth)
        for wire in document.wires {
            guard let points = Self.wirePoints(wire, in: document) else { continue }
            let telemetry = live.wireTelemetry[wire.id]
            ComponentRenderer.drawWire(
                points: points,
                style: wire.routingStyle,
                baseColor: theme.color(for: wire.color),
                voltageColor: showVoltage ? telemetry.map { theme.voltageColor(for: $0.voltage) } : nil,
                current: telemetry?.current ?? 0,
                showCurrentFlow: simulating && options.showCurrentFlow,
                isSelected: selection.wireIDs.contains(wire.id),
                animationPhase: animationPhase,
                wireThickness: wireWidth,
                currentDotSpeed: options.currentDotSpeed,
                isSimulating: simulating,
                renderStyle: options.renderStyle,
                theme: theme,
                path: paths[wire.id],
                currentDirection: options.currentDirection,
                in: ctx
            )
        }

        ComponentRenderer.drawSolderJunctionDots(
            for: document, nodeVoltages: live.nodeVoltages, showVoltageColors: showVoltage,
            wireThickness: wireWidth, isSimulating: simulating, size: options.wireAppearance.junction,
            theme: theme, in: ctx
        )

        let connected = Set(document.wires.flatMap { [$0.start, $0.end] })
        let ink = CanvasInk(boards: document.breadboards, theme: theme, renderStyle: options.renderStyle)
        let labelSides = ComponentRenderer.componentLabelSides(
            in: document, avoidingWires: options.renderStyle == .schematic,
            telemetry: live.componentTelemetry, isSimulating: simulating,
            showReferenceDesignators: options.showReferenceDesignators,
            showComponentValues: options.showComponentValues
        )
        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID) else { continue }
            let telemetry = live.componentTelemetry[component.id]
            ComponentRenderer.drawComponent(
                component,
                descriptor: descriptor,
                telemetry: telemetry,
                nodeVoltages: live.nodeVoltages,
                in: ctx,
                theme: theme,
                isSelected: selection.componentIDs.contains(component.id),
                showPinLabels: options.showPinLabels,
                showReferenceDesignators: options.showReferenceDesignators,
                showComponentValues: options.showComponentValues,
                connectedEndpoints: connected,
                animationPhase: animationPhase,
                isSimulating: simulating,
                renderStyle: options.renderStyle,
                overload: simulating ? OverloadDetector.overload(
                    for: component, symbolKind: descriptor.symbolKind,
                    telemetry: telemetry, power: live.componentPowers[component.id]
                ) : nil,
                labelSide: labelSides[component.id] ?? .above,
                ink: ink
            )
        }

        drawLabels(in: ctx, live: live, ink: ink)

        for center in probePoints {
            ComponentRenderer.drawProbeTargetRing(at: center, isRed: true, theme: theme, in: ctx)
        }

        if let wirePreview, let start = document.worldPosition(for: wirePreview.start) {
            drawPreview(from: start, to: GridPoint.fromCanvasPoint(wirePreview.to), wireWidth: wireWidth, in: ctx)
            // Marks where the wire starts, which is all there is to see until the other end moves.
            let origin = start.toCanvasPoint()
            let color = theme.color(for: options.wireColor)
            ctx.setFillColor(color.copy(alpha: 0.25) ?? color)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(2)
            let ring = CGRect(x: origin.x - 11, y: origin.y - 11, width: 22, height: 22)
            ctx.fillEllipse(in: ring)
            ctx.strokeEllipse(in: ring)
        }
    }

    private func drawPreview(from start: GridPoint, to end: GridPoint, wireWidth: CGFloat, in ctx: CGContext) {
        let style = options.effectiveWireStyle
        var waypoints: [GridPoint] = []
        if options.routingMode == .autoRoute || routesDirectPreview {
            waypoints = document.newWireWaypoints(
                from: start, to: end, through: [], mode: options.routingMode, style: style
            )
        }
        let points = WireRouter.route(from: start, to: end, style: style, waypoints: waypoints).map { $0.toCanvasPoint() }
        ComponentRenderer.drawWire(
            points: points,
            style: style,
            baseColor: theme.color(for: options.wireColor),
            showCurrentFlow: false,
            isPreview: true,
            wireThickness: wireWidth,
            isSimulating: false,
            renderStyle: options.renderStyle,
            theme: theme,
            path: WireGeometry.Input.previewPath(
                points: points, style: style, over: document.wireGeometryInputs(),
                appearance: options.wireAppearance, wireWidth: wireWidth
            ),
            in: ctx
        )
    }

    private func drawLabels(in ctx: CGContext, live: SimulationSnapshot, ink: CanvasInk) {
        var equations: CircuitEquationContext?
        if options.isSimulating,
           document.labels.contains(where: { EquationEvaluator.expression(inLabel: $0.text) != nil }) {
            equations = CircuitEquationContext(
                document: document, nets: CircuitSimulator.electricalNets(document: document), snapshot: live
            )
        }
        for label in document.labels {
            let isSelected = selection.labelIDs.contains(label.id)
            if let equations, let expression = EquationEvaluator.expression(inLabel: label.text) {
                ComponentRenderer.drawEquationCard(
                    label, expression: expression,
                    result: EquationEvaluator.evaluate(expression, context: equations),
                    isSelected: isSelected, theme: theme, in: ctx
                )
            } else {
                ComponentRenderer.drawCanvasLabel(
                    label, isSelected: isSelected,
                    theme: ink.theme(at: label.position.toCanvasPoint()), in: ctx
                )
            }
        }
        for label in document.netLabels {
            ComponentRenderer.drawNetLabel(
                label, isSelected: selection.netLabelIDs.contains(label.id),
                theme: ink.theme(at: label.position.toCanvasPoint()), in: ctx
            )
        }
    }

    private func drawGrid(in ctx: CGContext) {
        let effectiveOptionOpacity = options.gridOpacity.isFinite ? min(1.0, max(0.0, options.gridOpacity)) : 1.0
        guard theme.gridOpacity > 0.001, effectiveOptionOpacity > 0.001 else { return }
        let visible = ctx.boundingBoxOfClipPath
        let pitch = ComponentRenderer.pitch
        let major = max(1, options.majorGridInterval)
        // Far zoomed out, only the major grid stays legible.
        let step = pitch * ctx.ctm.a.magnitude < 9 ? major : 1
        let xs = stride(from: Int((visible.minX / pitch).rounded(.down)) / step * step,
                        through: Int((visible.maxX / pitch).rounded(.up)), by: step)
        let ys = stride(from: Int((visible.minY / pitch).rounded(.down)) / step * step,
                        through: Int((visible.maxY / pitch).rounded(.up)), by: step)

        ctx.saveGState()
        defer { ctx.restoreGState() }
        // If the caller only set `options.gridOpacity` without passing it into `theme`, apply it here.
        if theme.gridOpacity >= 0.999, effectiveOptionOpacity < 0.999 {
            ctx.setAlpha(CGFloat(effectiveOptionOpacity))
        }
        if options.gridStyle == .blueprintLines {
            for isMajor in [false, true] {
                ctx.setStrokeColor(isMajor ? theme.gridMajorLine : theme.gridMinorLine)
                ctx.setLineWidth(isMajor ? 1 : 0.5)
                for x in xs where (x % major == 0) == isMajor {
                    ctx.move(to: CGPoint(x: CGFloat(x) * pitch, y: visible.minY))
                    ctx.addLine(to: CGPoint(x: CGFloat(x) * pitch, y: visible.maxY))
                }
                for y in ys where (y % major == 0) == isMajor {
                    ctx.move(to: CGPoint(x: visible.minX, y: CGFloat(y) * pitch))
                    ctx.addLine(to: CGPoint(x: visible.maxX, y: CGFloat(y) * pitch))
                }
                ctx.strokePath()
            }
            return
        }
        ctx.setFillColor(theme.gridMajorLine)
        ctx.setStrokeColor(theme.gridMajorLine)
        ctx.setLineWidth(1)
        for x in xs {
            for y in ys {
                let center = CGPoint(x: CGFloat(x) * pitch, y: CGFloat(y) * pitch)
                if options.gridStyle == .crosshairs {
                    ctx.move(to: CGPoint(x: center.x - 3, y: center.y))
                    ctx.addLine(to: CGPoint(x: center.x + 3, y: center.y))
                    ctx.move(to: CGPoint(x: center.x, y: center.y - 3))
                    ctx.addLine(to: CGPoint(x: center.x, y: center.y + 3))
                } else {
                    ctx.addEllipse(in: CGRect(x: center.x - 1, y: center.y - 1, width: 2, height: 2))
                }
            }
        }
        if options.gridStyle == .crosshairs { ctx.strokePath() } else { ctx.fillPath() }
    }
}

extension ComponentRenderer {
    /// The box or lasso being dragged. A box that only needs to touch is dashed, as in CAD tools.
    public static func drawSelectionRegion(_ region: SelectionRegion, zoom: CGFloat, theme: CanvasTheme, in ctx: CGContext) {
        guard let first = region.outline.first else { return }
        let path = CGMutablePath()
        path.move(to: first)
        for point in region.outline.dropFirst() { path.addLine(to: point) }
        path.closeSubpath()
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(theme.selectionFill)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(theme.selectionRing)
        ctx.setLineWidth(1 / zoom)
        if !region.enclosing { ctx.setLineDash(phase: 0, lengths: [5 / zoom, 3 / zoom]) }
        ctx.strokePath()
        ctx.restoreGState()
    }
}
