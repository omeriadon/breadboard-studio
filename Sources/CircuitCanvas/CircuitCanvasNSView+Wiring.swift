#if os(macOS)
import AppKit
import CircuitCore
import CoreGraphics
import Foundation

/// What a button drawn beside wires or a bus does.
enum CanvasPillAction: Equatable {
    case bundle
    case toggleBus(UUID)
    case unbundle(UUID)
}

/// A canvas button, in view coordinates.
struct CanvasPill {
    var rect: CGRect
    var title: String
    var symbol: String
    var action: CanvasPillAction
}

extension CircuitCanvasNSView {
    // MARK: - Auto-routing

    /// Wires that are on screen as wires, i.e. not inside a collapsed bus.
    var looseWires: [Wire] {
        let bundled = document.collapsedWireIDs
        return bundled.isEmpty ? document.wires : document.wires.filter { !bundled.contains($0.id) }
    }

    /// The corners needed to get from `start` to `end` around bodies; empty when the plain route is clear.
    func autoRoutedInterior(from start: GridPoint, to end: GridPoint) -> [GridPoint] {
        if let cache = autoRouteCache, cache.from == start, cache.to == end {
            return cache.interior
        }
        let interior = routedInterior(from: start, to: end, in: document, excluding: [])
        autoRouteCache = (start, end, interior)
        return interior
    }

    private func routedInterior(
        from start: GridPoint,
        to end: GridPoint,
        in document: CircuitDocument,
        excluding: Set<UUID>
    ) -> [GridPoint] {
        let pitch = ComponentRenderer.pitch
        var obstacles: [RoutingObstacle] = []
        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID) else { continue }
            let bounds = ComponentRenderer.componentWorldBounds(component: component, descriptor: descriptor)
            obstacles.append(RoutingObstacle(
                minX: Int((bounds.minX / pitch + 0.001).rounded(.down)),
                minY: Int((bounds.minY / pitch + 0.001).rounded(.down)),
                maxX: Int((bounds.maxX / pitch - 0.001).rounded(.up)),
                maxY: Int((bounds.maxY / pitch - 0.001).rounded(.up))
            ))
        }
        for board in document.breadboards {
            let footprint = RoutingObstacle(
                minX: board.position.x,
                minY: board.position.y,
                maxX: board.position.x + board.spec.gridSize.width - 1,
                maxY: board.position.y + board.spec.gridSize.height - 1
            )
            // Wiring across the board you are wiring to is normal; only other boards are in the way.
            if !footprint.contains(start) && !footprint.contains(end) {
                obstacles.append(footprint)
            }
        }

        var segments: [RoutingSegment] = []
        let bundled = document.collapsedWireIDs
        for wire in document.wires where wire.routingStyle != .jumperCurved
            && !excluding.contains(wire.id) && !bundled.contains(wire.id) {
            guard let a = document.worldPosition(for: wire.start),
                  let b = document.worldPosition(for: wire.end),
                  // Wires fanning out from the same node are expected to share a stretch.
                  a != start, a != end, b != start, b != end else { continue }
            let points = WireRouter.route(from: a, to: b, style: wire.routingStyle, waypoints: wire.waypoints)
            segments += zip(points, points.dropFirst()).map { RoutingSegment(a: $0, b: $1) }
        }

        let path = WireRouter.routeAvoidingObstacles(
            from: start, to: end, obstacles: obstacles, existingSegments: segments
        )
        if path == WireRouter.route(from: start, to: end, style: .orthogonal) {
            return []
        }
        return Array(path.dropFirst().dropLast())
    }

    /// Re-routes the selected orthogonal wires, or every one when none is selected.
    public func autoRouteSelectedWires() {
        var updated = document
        let targets = selection.wireIDs
        for index in updated.wires.indices {
            let wire = updated.wires[index]
            guard wire.routingStyle == .orthogonal, targets.isEmpty || targets.contains(wire.id),
                  let start = updated.worldPosition(for: wire.start),
                  let end = updated.worldPosition(for: wire.end) else { continue }
            updated.wires[index].waypoints = routedInterior(from: start, to: end, in: updated, excluding: [wire.id])
        }
        commitWiring(updated)
    }

    /// Removes stubs, merges runs and joins loose ends across the whole document.
    public func cleanUpWires() {
        var updated = document
        updated.cleanUpWires()
        commitWiring(updated)
    }

    private func commitWiring(_ updated: CircuitDocument) {
        guard updated != document else { return }
        document = updated
        let existing = Set(updated.wires.map(\.id))
        if !selection.wireIDs.isSubset(of: existing) {
            var next = selection
            next.wireIDs.formIntersection(existing)
            setSelection(next)
        }
        callbacks.onDocumentChange(updated, true)
        needsDisplay = true
    }

    // MARK: - Buses

    /// Whether the selection can be bundled: two or more wires that are not already one bus.
    public var canBundleSelectedWires: Bool {
        selection.wireIDs.count >= 2 && selectedBus == nil
    }

    /// The bus holding every selected wire.
    public var selectedBus: WireBus? {
        guard !selection.wireIDs.isEmpty else { return nil }
        return document.wireBuses.first { selection.wireIDs.isSubset(of: $0.wireIDs) }
    }

    public func bundleSelectedWires() {
        var updated = document
        guard updated.bundleWires(selection.wireIDs) != nil else { return }
        commitWiring(updated)
    }

    public func toggleBus(id: UUID) {
        var updated = document
        updated.toggleBusCollapsed(busID: id)
        guard let bus = updated.wireBus(id: id) else { return }
        setSelection(CanvasSelection(wireIDs: Set(bus.wireIDs)))
        commitWiring(updated)
    }

    public func unbundle(busID: UUID) {
        var updated = document
        updated.unbundle(busID: busID)
        commitWiring(updated)
    }

    func perform(_ action: CanvasPillAction) {
        switch action {
        case .bundle: bundleSelectedWires()
        case .toggleBus(let id): toggleBus(id: id)
        case .unbundle(let id): unbundle(busID: id)
        }
        hoveredPill = nil
    }

    func busGeometry(_ bus: WireBus, in document: CircuitDocument) -> WireBusGeometry {
        let members = Set(bus.wireIDs)
        let ends: [(CGPoint, CGPoint)] = document.wires.compactMap { wire in
            guard members.contains(wire.id),
                  let a = document.worldPosition(for: wire.start),
                  let b = document.worldPosition(for: wire.end) else { return nil }
            return (a.toCanvasPoint(), b.toCanvasPoint())
        }
        return WireBusGeometry(ends: ends)
    }

    func hitTestBus(worldPoint: CGPoint, tolerance: CGFloat = 7.0) -> WireBus? {
        let reach = tolerance * max(1.0, 1.0 / zoom)
        return document.wireBuses.reversed().first { bus in
            guard bus.collapsed else { return false }
            let geometry = busGeometry(bus, in: document)
            return (geometry.lines + geometry.taps).contains { line in
                zip(line, line.dropFirst()).contains { distanceFromPoint(worldPoint, toSegment: $0, $1) <= reach }
            }
        }
    }

    func busIntersects(_ bus: WireBus, _ rect: CGRect) -> Bool {
        let geometry = busGeometry(bus, in: document)
        return (geometry.lines + geometry.taps).contains { line in
            zip(line, line.dropFirst()).contains { a, b in
                let segment = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                return rect.intersects(segment.insetBy(dx: -1, dy: -1))
            }
        }
    }

    /// A thick double stroke for each collapsed bus, with thin 45° entries from the wire ends.
    func drawCollapsedBuses(
        in ctx: CGContext,
        theme: CanvasTheme,
        document: CircuitDocument,
        selection: CanvasSelection,
        wireWidth: CGFloat
    ) {
        for bus in document.wireBuses where bus.collapsed {
            let geometry = busGeometry(bus, in: document)
            let color = theme.color(for: bus.color)
            let isSelected = bus.wireIDs.contains(where: selection.wireIDs.contains)
            func stroke(_ lines: [[CGPoint]], width: CGFloat, color: CGColor) {
                ctx.setStrokeColor(color)
                ctx.setLineWidth(width)
                for line in lines where line.count > 1 {
                    ctx.beginPath()
                    ctx.addLines(between: line)
                    ctx.strokePath()
                }
            }
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let outer = max(6.0, wireWidth * 2.6)
            if isSelected {
                let halo = theme.accentBlue.copy(alpha: 0.4) ?? theme.accentBlue
                stroke(geometry.lines, width: outer + 6, color: halo)
                stroke(geometry.taps, width: wireWidth + 5, color: halo)
            }
            stroke(geometry.taps, width: wireWidth, color: color)
            stroke(geometry.lines, width: outer, color: color)
            stroke(geometry.lines, width: outer * 0.36, color: theme.canvasBackground)
            ctx.restoreGState()
        }
    }

    // MARK: - Pills

    private static var pillFont: NSFont { ComponentRenderer.cachedMonospacedFont(size: 10.5, weight: .semibold) }
    private static let pillHeight: CGFloat = 22

    private func makePill(_ title: String, symbol: String, center: CGPoint, action: CanvasPillAction) -> CanvasPill {
        let text = (title as NSString).size(withAttributes: [.font: ComponentRenderer.retained(Self.pillFont)])
        let width = text.width.rounded(.up) + 36
        return CanvasPill(
            rect: CGRect(x: center.x - width / 2, y: center.y - Self.pillHeight / 2, width: width, height: Self.pillHeight),
            title: title, symbol: symbol, action: action
        )
    }

    /// Every button currently on the canvas: one per bus, plus those for the selected wires.
    func wiringPills() -> [CanvasPill] {
        var pills: [CanvasPill] = []
        for bus in document.wireBuses {
            let anchor: CGPoint
            if bus.collapsed {
                anchor = busGeometry(bus, in: document).badge
            } else if let middle = middleOfWire(ids: Set(bus.wireIDs)) {
                anchor = middle
            } else {
                continue
            }
            var center = worldToView(anchor)
            center.y -= 16
            pills.append(makePill(
                bus.name,
                symbol: bus.collapsed ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left",
                center: center,
                action: .toggleBus(bus.id)
            ))
        }

        guard tool == .select, isDragIdle, selection.wireIDs.count >= 2 else { return pills }
        let bus = selectedBus
        let anchor: CGPoint
        if let bus, bus.collapsed {
            anchor = busGeometry(bus, in: document).badge
        } else if let middle = middleOfWire(ids: selection.wireIDs) {
            anchor = middle
        } else {
            return pills
        }
        var center = worldToView(anchor)
        center.y += 18

        var buttons: [CanvasPill] = []
        if let bus {
            buttons = [
                makePill(bus.collapsed ? "Expand Bus" : "Collapse Bus",
                         symbol: bus.collapsed ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left",
                         center: center, action: .toggleBus(bus.id)),
                makePill("Unbundle", symbol: "scissors", center: center, action: .unbundle(bus.id)),
            ]
        } else {
            buttons = [makePill("Bundle Bus", symbol: "rectangle.compress.vertical", center: center, action: .bundle)]
        }
        // Lay them side by side, kept clear of the sidebars.
        let total = buttons.reduce(0) { $0 + $1.rect.width } + CGFloat(buttons.count - 1) * 6
        let minX = bounds.minX + leftSidebarInset + 8
        let maxX = bounds.maxX - rightSidebarInset - 8 - total
        var x = max(minX, min(maxX, center.x - total / 2))
        let y = max(bounds.minY + 8, min(bounds.maxY - bottomPanelInset - Self.pillHeight - 8, buttons[0].rect.minY))
        for index in buttons.indices {
            buttons[index].rect.origin = CGPoint(x: x, y: y)
            x += buttons[index].rect.width + 6
        }
        return pills + buttons
    }

    /// Midpoint of the longest straight piece of the first of these wires.
    private func middleOfWire(ids: Set<UUID>) -> CGPoint? {
        guard let wire = document.wires.first(where: { ids.contains($0.id) }),
              let start = document.worldPosition(for: wire.start),
              let end = document.worldPosition(for: wire.end) else { return nil }
        let points = WireRouter.route(from: start, to: end, style: wire.routingStyle, waypoints: wire.waypoints)
        let longest = zip(points, points.dropFirst()).max {
            $0.0.manhattanDistance(to: $0.1) < $1.0.manhattanDistance(to: $1.1)
        }
        guard let (a, b) = longest else { return start.toCanvasPoint() }
        let p = a.toCanvasPoint(), q = b.toCanvasPoint()
        return CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2)
    }

    func wiringPill(at viewPoint: CGPoint) -> CanvasPill? {
        wiringPills().last { $0.rect.contains(viewPoint) }
    }

    func drawWiringPills(in ctx: CGContext, theme: CanvasTheme) {
        for pill in wiringPills() {
            let hovered = hoveredPill == pill.action
            let path = CGPath(roundedRect: pill.rect, cornerWidth: pill.rect.height / 2, cornerHeight: pill.rect.height / 2, transform: nil)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 7, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.22))
            ctx.addPath(path)
            ctx.setFillColor(theme.isDark
                ? CGColor(red: 0.16, green: 0.19, blue: 0.25, alpha: 0.88)
                : CGColor(red: 1, green: 1, blue: 1, alpha: 0.88))
            ctx.fillPath()
            ctx.restoreGState()
            ctx.addPath(path)
            ctx.setStrokeColor(hovered ? theme.accentBlue : (theme.accentBlue.copy(alpha: 0.45) ?? theme.accentBlue))
            ctx.setLineWidth(hovered ? 1.6 : 1.0)
            ctx.strokePath()

            let tint = NSColor(cgColor: theme.accentBlue) ?? .controlAccentColor
            if let image = callbacks.symbolImage?(pill.symbol) {
                let size = image.size
                let box = CGRect(
                    x: pill.rect.minX + 9 + (13 - min(13, size.width)) / 2,
                    y: pill.rect.midY - min(13, size.height) / 2,
                    width: min(13, size.width), height: min(13, size.height)
                )
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
                let tinted = NSImage(size: size, flipped: false) { rect in
                    image.draw(in: rect)
                    tint.set()
                    rect.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
            }
            ComponentRenderer.drawText(
                pill.title,
                at: CGPoint(x: pill.rect.midX + 8, y: pill.rect.midY),
                font: Self.pillFont,
                color: theme.textPrimary,
                in: ctx
            )
        }
    }

    // MARK: - Context menu

    func addWiringMenuItems(to menu: NSMenu) {
        func add(_ title: String, _ action: Selector) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        add(selection.wireIDs.count == 1 ? "Auto-Route Wire" : "Auto-Route Wires", #selector(ctxAutoRouteWires))
        add("Clean Up All Wires", #selector(ctxCleanUpWires))
        if canBundleSelectedWires {
            add("Bundle into Bus", #selector(ctxBundleWires))
        }
        if let bus = selectedBus {
            add(bus.collapsed ? "Expand Bus" : "Collapse Bus", #selector(ctxToggleBus))
            add("Unbundle \(bus.name)", #selector(ctxUnbundle))
        }
    }

    @objc private func ctxAutoRouteWires() { autoRouteSelectedWires() }
    @objc private func ctxCleanUpWires() { cleanUpWires() }
    @objc private func ctxBundleWires() { bundleSelectedWires() }
    @objc private func ctxToggleBus() { if let bus = selectedBus { toggleBus(id: bus.id) } }
    @objc private func ctxUnbundle() { if let bus = selectedBus { unbundle(busID: bus.id) } }

    // MARK: - Power ports

    /// The grid point under the pointer, or `nil` when the pointer is not over the canvas.
    public var pointerGridPoint: GridPoint? {
        guard let window else { return nil }
        let location = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(location),
              location.x >= leftSidebarInset, location.x <= bounds.width - rightSidebarInset else { return nil }
        return GridPoint.fromCanvasPoint(viewToWorld(location))
    }

    /// A small rectangle around a grid point, for anchoring popovers.
    public func viewRect(for point: GridPoint) -> CGRect {
        let center = worldToView(point.toCanvasPoint())
        return CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)
    }
}
#endif
