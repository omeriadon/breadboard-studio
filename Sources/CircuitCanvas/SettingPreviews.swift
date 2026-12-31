#if os(macOS)
import AppKit
import CircuitCore
import CircuitEngine
import SwiftUI

/// What one canvas setting's preview shows.
public enum CanvasPreviewScene: CaseIterable, Sendable {
    /// Three parts wired in a loop.
    case parts
    /// The same, with the pointer on the resistor.
    case partUnderPointer
    /// The same, with the pointer on a wire.
    case wireUnderPointer
    /// The same, being simulated.
    case simulating
    /// A wider circuit, for the overview map.
    case overview
}

/// A small circuit drawn by the canvas itself, with whatever the setting changes outlined.
///
/// The outline comes from drawing the circuit a second time with the setting the other way and
/// comparing the two, so it always marks exactly what differs.
public struct CanvasSettingPreview: NSViewRepresentable {
    private let scene: CanvasPreviewScene
    private let options: CanvasDisplayOptions
    private let alternative: CanvasDisplayOptions?
    private let isOn: Bool

    /// - Parameters:
    ///   - options: what the canvas draws with now.
    ///   - toggled: turns those into the options to compare against; `nil` outlines nothing.
    ///   - isOn: an outline is solid for something shown, dashed for where it would be.
    public init(
        scene: CanvasPreviewScene, options: CanvasDisplayOptions, isOn: Bool = true,
        toggled: ((inout CanvasDisplayOptions) -> Void)? = nil
    ) {
        self.scene = scene
        self.options = options
        self.isOn = isOn
        alternative = toggled.map { change in
            var copy = options
            change(&copy)
            return copy
        }
    }

    public func makeNSView(context: Context) -> CanvasSettingPreviewView { CanvasSettingPreviewView() }

    public func updateNSView(_ view: CanvasSettingPreviewView, context: Context) {
        view.show(scene: scene, options: options, alternative: alternative, isOn: isOn)
    }
}

/// Draws still images only: no timers, so nothing to stop when it goes out of sight.
public final class CanvasSettingPreviewView: NSView {
    private struct Input: Equatable {
        var scene: CanvasPreviewScene
        var options: CanvasDisplayOptions
        var alternative: CanvasDisplayOptions?
        var isOn: Bool
        var size: CGSize = .zero
    }

    private var input: Input?
    private var drawn: (input: Input, image: NSBitmapImageRep, changes: [CGRect])?

    public override var isFlipped: Bool { true }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(scene: CanvasPreviewScene, options: CanvasDisplayOptions, alternative: CanvasDisplayOptions?, isOn: Bool) {
        input = Input(scene: scene, options: options, alternative: alternative, isOn: isOn)
        needsDisplay = true
    }

    /// The outlined areas, in the view's coordinates.
    var changedAreas: [CGRect] { drawn?.changes ?? [] }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        drawn = nil
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard var input, bounds.width > 1, bounds.height > 1 else { return }
        input.size = bounds.size
        if drawn?.input != input {
            guard let image = render(input.scene, options: input.options) else { return }
            let other = input.alternative.flatMap { render(input.scene, options: $0) }
            drawn = (input, image, other.map { Self.differences(image, $0, size: bounds.size) } ?? [])
        }
        guard let drawn else { return }
        drawn.image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1,
                         respectFlipped: true, hints: nil)
        NSColor(srgbRed: 0, green: 122 / 255, blue: 1, alpha: 0.95).setStroke()
        for area in drawn.changes {
            let path = NSBezierPath(roundedRect: area, xRadius: 5, yRadius: 5)
            path.lineWidth = 1.25
            if !input.isOn { path.setLineDash([3, 3], count: 2, phase: 0) }
            path.stroke()
        }
    }

    private func render(_ scene: CanvasPreviewScene, options: CanvasDisplayOptions) -> NSBitmapImageRep? {
        // The overview map, pointer card and voltage key have fixed sizes, so they need a
        // larger canvas, shown scaled down.
        let scale: CGFloat = switch scene {
        case .overview, .simulating: 1.7
        case .partUnderPointer: 1.5
        case .parts, .wireUnderPointer: 1
        }
        let canvas = CircuitCanvasNSView(frame: CGRect(x: 0, y: 0, width: bounds.width * scale, height: bounds.height * scale))
        canvas.appearance = effectiveAppearance
        var options = options
        options.crosshairMode = .off
        // The pointer card has readings to show only while the circuit runs.
        let simulates = scene == .simulating || scene == .partUnderPointer
        options.isSimulating = simulates
        if scene != .overview { options.showMiniMap = false }
        let sample = Self.sample(scene)
        canvas.displayOptions = options
        canvas.document = sample.document
        if simulates {
            canvas.snapshot = CircuitSimulator().solveDC(document: sample.document)
        }
        canvas.showStill(of: sample.area, hover: sample.hover)
        // Twice the shown size, so it stays sharp on a Retina display.
        guard let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2), pixelsHigh: Int(bounds.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        image.size = canvas.bounds.size
        canvas.cacheDisplay(in: canvas.bounds, to: image)
        return image
    }

    // MARK: Sample circuits

    private static func id(_ n: UInt8) -> UUID { UUID(uuid: (3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, n)) }

    static func sample(_ scene: CanvasPreviewScene) -> (document: CircuitDocument, area: CGRect, hover: CGPoint?) {
        // Fixed IDs, so two renderings of one scene match pixel for pixel.
        let battery = ComponentInstance(
            id: id(1), typeID: "battery_9v", label: "BAT1", position: GridPoint(x: 0, y: 2),
            properties: ["voltage": .double(9)]
        )
        let resistor = ComponentInstance(
            id: id(2), typeID: "resistor", label: "R1", position: GridPoint(x: 7, y: 0),
            properties: ["resistance": .double(330)]
        )
        let led = ComponentInstance(id: id(3), typeID: "led_red", label: "LED1", position: GridPoint(x: 14, y: 2))
        var document = CircuitDocument(components: [battery, resistor, led])
        func pin(_ part: ComponentInstance, _ index: Int) -> PinEndpoint {
            let pins = document.descriptor(for: part.typeID)?.pins ?? []
            return .componentPin(componentID: part.id, pinID: pins.indices.contains(index) ? pins[index].id : "")
        }
        let wires = [
            (pin(battery, 0), pin(resistor, 0)), (pin(resistor, 1), pin(led, 0)), (pin(led, 1), pin(battery, 1)),
        ]
        document.wires = wires.enumerated().map { index, ends in
            Wire(id: id(UInt8(10 + index)), start: ends.0, end: ends.1,
                 color: index == 2 ? .black : .green, routingStyle: .orthogonal)
        }

        let bounds = CircuitScene.contentBounds(of: document) ?? .zero
        var area = bounds.insetBy(dx: -30, dy: -36)
        var hover: CGPoint?
        switch scene {
        case .parts, .simulating:
            break
        case .overview:
            area = bounds.insetBy(dx: -bounds.width * 0.3, dy: -bounds.height * 0.5)
        case .partUnderPointer:
            // On the left, leaving room for the card to its right.
            let part = ComponentRenderer.componentWorldBounds(
                component: battery, descriptor: document.descriptor(for: battery.typeID)!)
            hover = CGPoint(x: part.midX, y: part.midY)
            area = area.insetBy(dx: 0, dy: -16)
        case .wireUnderPointer:
            if let points = CircuitScene.wirePoints(document.wires[0], in: document), points.count > 1 {
                // The middle of the longest stretch, clear of any part.
                let longest = zip(points, points.dropFirst()).max {
                    hypot($0.1.x - $0.0.x, $0.1.y - $0.0.y) < hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y)
                }!
                hover = CGPoint(x: (longest.0.x + longest.1.x) / 2, y: (longest.0.y + longest.1.y) / 2)
            }
        }
        return (document, area, hover)
    }

    // MARK: Comparison

    /// The areas where two renderings differ, as a few rectangles in points.
    static func differences(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, size: CGSize) -> [CGRect] {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh, a.bytesPerRow == b.bytesPerRow,
              let left = a.bitmapData, let right = b.bitmapData else { return [] }
        let cell: CGFloat = 6
        let columns = Int((size.width / cell).rounded(.up))
        let rows = Int((size.height / cell).rounded(.up))
        var marked = [Bool](repeating: false, count: columns * rows)
        let bytes = a.bitsPerPixel / 8
        for y in 0..<a.pixelsHigh {
            let row = y * a.bytesPerRow
            let cellRow = min(rows - 1, Int(CGFloat(y) / CGFloat(a.pixelsHigh) * size.height / cell))
            for x in 0..<a.pixelsWide {
                let offset = row + x * bytes
                var difference = 0
                for channel in 0..<bytes { difference = max(difference, abs(Int(left[offset + channel]) - Int(right[offset + channel]))) }
                if difference > 24 {
                    marked[cellRow * columns + min(columns - 1, Int(CGFloat(x) / CGFloat(a.pixelsWide) * size.width / cell))] = true
                }
            }
        }
        // A change over most of the picture needs no pointing out.
        if marked.filter({ $0 }).count > marked.count / 2 { return [] }

        var areas: [CGRect] = []
        for index in marked.indices where marked[index] {
            var area = CGRect(x: CGFloat(index % columns) * cell, y: CGFloat(index / columns) * cell, width: cell, height: cell)
            // Join neighbours, repeating while the grown rectangle reaches another.
            while let other = areas.firstIndex(where: { $0.insetBy(dx: -cell, dy: -cell).intersects(area) }) {
                area = area.union(areas.remove(at: other))
            }
            areas.append(area)
        }
        let edge = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
        return areas.map { $0.insetBy(dx: -2, dy: -2).intersection(edge) }
    }
}
/// Two tracks as close as the clearance allows, and a via, drawn as the board draws them.
public struct PCBRulesPreview: View {
    private let rules: PCBRules

    public init(rules: PCBRules) {
        self.rules = rules
    }

    public var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(cgColor: PCBRenderer.maskColor(.classicGreen))))
            context.withCGContext { ctx in
                let perMM = PCBRenderer.pointsPerMillimetre
                // Fixed, so a wider track looks wider.
                let zoom = size.width / (9 * perMM)
                ctx.scaleBy(x: zoom, y: zoom)
                let width = size.width / zoom / perMM
                let height = size.height / zoom / perMM
                let first = height * 0.36
                let second = first + rules.trackWidthMM + rules.clearanceMM
                for y in [first, second] {
                    PCBRenderer.strokeTrack(
                        [PCBPointMM(x: 0.6, y: y), PCBPointMM(x: width - 2.2, y: y)],
                        widthMM: rules.trackWidthMM, color: PCBRenderer.copperColor(.frontCopper), in: ctx)
                }
                let via = CGPoint(x: (width - 1.3) * perMM, y: (first + second) / 2 * perMM)
                PCBRenderer.fillCircle(via, radius: rules.viaDiameterMM / 2 * perMM,
                                       color: PCBRenderer.color(0.74, 0.74, 0.76), in: ctx)
                PCBRenderer.fillCircle(via, radius: rules.viaDrillMM / 2 * perMM,
                                       color: PCBRenderer.color(0.05, 0.05, 0.06), in: ctx)
            }
        }
        .accessibilityHidden(true)
    }
}
#endif
