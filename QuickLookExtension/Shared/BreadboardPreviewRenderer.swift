import AppKit
import CircuitCanvas
import CircuitCore
import CoreGraphics
import Foundation

/// A `.breadboard` file rendered to a one-page vector PDF, shared by both Quick Look extensions.
public struct BreadboardPreview: Sendable {
    public let pdf: Data
    public let size: CGSize

    private static let lock = NSLock()

    public init(contentsOf url: URL) throws {
        let document = try CircuitDocument.decodeJSON(Data(contentsOf: url))

        // The renderer shares font caches, and Quick Look may run requests concurrently.
        let data = Self.lock.withLock { Self.renderPDF(document, style: PreviewStyle()) }
        guard let data, let page = Self.page(in: data) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        pdf = data
        size = page.getBoxRect(.mediaBox).size
    }

    /// Draws the circuit aspect-fitted and centred in `rect`.
    public func draw(in context: CGContext, rect: CGRect) {
        guard let page = Self.page(in: pdf), size.width > 0, size.height > 0 else { return }
        let scale = min(rect.width / size.width, rect.height / size.height)
        context.saveGState()
        context.translateBy(
            x: rect.midX - size.width * scale / 2,
            y: rect.midY - size.height * scale / 2
        )
        context.scaleBy(x: scale, y: scale)
        context.drawPDFPage(page)
        context.restoreGState()
    }

    /// `CircuitExporter.exportPDF` only knows light and dark, so the scene is drawn here,
    /// the way the canvas draws it in Edit mode.
    private static func renderPDF(_ document: CircuitDocument, style: PreviewStyle) -> Data? {
        let content = CircuitExporter.contentBounds(for: document).insetBy(dx: -44, dy: -44)
        var mediaBox = CGRect(origin: .zero, size: content.size)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return nil
        }

        context.beginPDFPage(nil)
        context.saveGState()
        // Top-left origin, matching the canvas.
        context.translateBy(x: 0, y: content.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: -content.minX, y: -content.minY)

        let theme = style.theme
        context.setFillColor(theme.canvasBackground)
        context.fill(content)
        drawGrid(style, in: context, rect: content)

        for board in document.breadboards {
            ComponentRenderer.drawBreadboard(
                board, in: context, theme: theme, isSelected: false,
                showReferenceDesignators: style.showDesignators,
                isSimulating: false, renderStyle: style.renderStyle
            )
        }

        var connected = Set<PinEndpoint>()
        for wire in document.wires {
            connected.insert(wire.start)
            connected.insert(wire.end)
            guard let start = document.worldPosition(for: wire.start),
                  let end = document.worldPosition(for: wire.end) else { continue }
            let points = WireRouter.route(from: start, to: end, style: wire.routingStyle, waypoints: wire.waypoints)
            ComponentRenderer.drawWire(
                points: points.map { $0.toCanvasPoint() },
                style: wire.routingStyle,
                baseColor: theme.color(for: wire.color),
                showCurrentFlow: false,
                wireThickness: style.wireThickness,
                isSimulating: false,
                renderStyle: style.renderStyle,
                theme: theme,
                in: context
            )
        }
        ComponentRenderer.drawSolderJunctionDots(
            for: document, wireThickness: style.wireThickness,
            isSimulating: false, theme: theme, in: context
        )

        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID) else { continue }
            ComponentRenderer.drawComponent(
                component, descriptor: descriptor, telemetry: nil, in: context, theme: theme,
                showPinLabels: style.showPinLabels,
                showReferenceDesignators: style.showDesignators,
                showComponentValues: style.showValues,
                connectedEndpoints: connected,
                isSimulating: false, renderStyle: style.renderStyle
            )
        }

        for label in document.labels {
            ComponentRenderer.drawCanvasLabel(label, theme: theme, in: context)
        }

        context.restoreGState()
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// The canvas grid at 100% zoom.
    private static func drawGrid(_ style: PreviewStyle, in context: CGContext, rect: CGRect) {
        guard style.gridStyle != .hidden else { return }
        let theme = style.theme
        let pitch = ComponentRenderer.pitch
        let interval = style.majorGridInterval
        let columns = Int(floor(rect.minX / pitch))...Int(ceil(rect.maxX / pitch))
        let rows = Int(floor(rect.minY / pitch))...Int(ceil(rect.maxY / pitch))

        func isMajor(_ index: Int) -> Bool { index % interval == 0 }
        func forEachIntersection(_ body: (CGPoint, _ major: Bool) -> Void) {
            for x in columns {
                for y in rows {
                    body(CGPoint(x: CGFloat(x) * pitch, y: CGFloat(y) * pitch), isMajor(x) && isMajor(y))
                }
            }
        }
        func dot(_ point: CGPoint, radius: CGFloat) -> CGRect {
            CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        }

        context.saveGState()
        context.clip(to: rect)
        switch style.gridStyle {
        case .hidden:
            break

        case .blueprintLines:
            func strokeLines(major: Bool, color: CGColor, width: CGFloat) {
                context.setStrokeColor(color)
                context.setLineWidth(width)
                context.beginPath()
                for x in columns where (interval > 1 || !major) ? isMajor(x) == major : true {
                    context.move(to: CGPoint(x: CGFloat(x) * pitch, y: rect.minY))
                    context.addLine(to: CGPoint(x: CGFloat(x) * pitch, y: rect.maxY))
                }
                for y in rows where (interval > 1 || !major) ? isMajor(y) == major : true {
                    context.move(to: CGPoint(x: rect.minX, y: CGFloat(y) * pitch))
                    context.addLine(to: CGPoint(x: rect.maxX, y: CGFloat(y) * pitch))
                }
                context.strokePath()
            }
            strokeLines(major: false, color: theme.gridMinorLine, width: 0.75)
            strokeLines(major: true, color: theme.gridMajorLine, width: 1)
            context.setFillColor(theme.gridDot)
            forEachIntersection { point, _ in context.fill(dot(point, radius: 1.15)) }

        case .dots:
            let minor = theme.gridDot.copy(alpha: 0.55) ?? theme.gridDot
            forEachIntersection { point, major in
                context.setFillColor(major ? theme.gridDot : minor)
                context.fillEllipse(in: dot(point, radius: major ? 1.9 : 1.1))
            }

        case .crosshairs:
            forEachIntersection { point, major in
                let arm: CGFloat = major ? 4.2 : 2
                context.setStrokeColor(major ? theme.gridMajorLine : theme.gridMinorLine)
                context.setLineWidth(major ? 1.15 : 0.8)
                context.strokeLineSegments(between: [
                    CGPoint(x: point.x - arm, y: point.y), CGPoint(x: point.x + arm, y: point.y),
                    CGPoint(x: point.x, y: point.y - arm), CGPoint(x: point.x, y: point.y + arm),
                ])
            }
        }
        context.restoreGState()
    }

    private static func page(in data: Data) -> CGPDFPage? {
        CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init)?.page(at: 1)
    }
}

/// The app's look, read from its saved settings (keys and fallbacks as in `StudioSettings`).
private struct PreviewStyle {
    let theme: CanvasTheme
    let renderStyle: ComponentRenderStyle
    let gridStyle: CanvasGridStyle
    let majorGridInterval: Int
    let wireThickness: CGFloat
    let showPinLabels: Bool
    let showDesignators: Bool
    let showValues: Bool

    init() {
        let defaults = UserDefaults(suiteName: "com.breadboardstudio.app")

        func value<T>(_ key: String, _ fallback: T) -> T {
            defaults?.object(forKey: "studio." + key) as? T ?? fallback
        }
        func choice<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            defaults?.string(forKey: "studio." + key).flatMap(T.init(rawValue:)) ?? fallback
        }

        // The extension has no window to ask, so "System" comes from the global preference.
        let systemIsDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        theme = CanvasTheme.current(
            for: NSAppearance(named: systemIsDark ? .darkAqua : .aqua),
            override: choice("theme", CanvasAppearanceOverride.system),
            themePreset: choice("themePreset", CanvasThemePreset.xcodeBlue)
        )
        renderStyle = choice("renderStyle", .physical)
        gridStyle = choice("gridStyle", .blueprintLines)
        majorGridInterval = max(1, value("majorGridInterval", 5))
        wireThickness = CGFloat(max(0.8, min(10, value("wireThickness", 2.6))))
        showPinLabels = value("showPinLabels", true)
        showDesignators = value("showDesignators", true)
        showValues = value("showValues", true)
    }
}
