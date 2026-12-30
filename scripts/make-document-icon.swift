// Generates Assets/BreadboardDocument.icns, the Finder icon for .breadboard files.
// Run from anywhere: swift scripts/make-document-icon.swift [preview.png]
// The optional argument also writes a 512×512 PNG preview. Needs macOS 26 or later.
//
// Layers, bottom to top:
//   1. the `doc.fill` SF Symbol outline as real Liquid Glass,
//   2. the app icon's square grid at half size,
//   3. a gentle progressive blur rising from the bottom edge (`CAFilter` variableBlur),
//   4. the app icon's circuit-glyph.svg as one blue Liquid Glass shape, and "BREADBOARD" in SF Mono.
//
// Liquid Glass is composited by the window server, so `ImageRenderer` and `cacheDisplay` can't see
// it. Each pass is shown in a window far off screen (never activated) and that window is captured.
import AppKit
import SwiftUI

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let assets = root.appendingPathComponent("Assets")
let iconAssets = assets.appendingPathComponent("BreadboardStudio.icon/Assets")
/// The glass rim and bevel have a fixed width in points, so lay the scene out at half the 1024
/// design size: they come out twice as prominent, and a Retina capture is still 1024 pixels.
let canvas: CGFloat = 512
let unitsToPoints = canvas / 1024
let blue = Color(.sRGB, red: 0, green: 0x7A / 255.0, blue: 1)

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

// MARK: - Shapes

/// The vector outline of the `doc.fill` symbol (y-down, like SwiftUI). AppKit only exposes it privately.
let symbolOutline: CGPath = {
    let symbol = NSImage(systemSymbolName: "doc.fill", accessibilityDescription: nil)!
        .withSymbolConfiguration(.init(pointSize: 800, weight: .regular))!
    let glyph = symbol.representations[0].value(forKey: "vectorGlyph") as! NSObject
    typealias Getter = @convention(c) (AnyObject, Selector) -> Unmanaged<CGPath>
    let selector = NSSelectorFromString("CGPath")
    return unsafeBitCast(glyph.method(for: selector), to: Getter.self)(glyph, selector).takeUnretainedValue()
}()

/// The symbol, 896 points tall and centred on the 1024-point canvas.
func documentPath(yUp: Bool) -> CGPath {
    let box = symbolOutline.boundingBoxOfPath
    let scale = 896 / box.height
    var transform = CGAffineTransform(translationX: 512, y: 512)
        .scaledBy(x: scale, y: yUp ? -scale : scale)
        .translatedBy(x: -box.midX, y: -box.midY)
    return symbolOutline.copy(using: &transform)!
}

/// The wire and ring terminals of `circuit-glyph.svg`, in its top-left-origin space.
/// Handles the commands that file uses: M, H, V, L and circular A.
let glyph: (wire: CGPath, terminals: [(center: CGPoint, radius: CGFloat)], strokeWidth: CGFloat) = {
    let document = try! XMLDocument(contentsOf: iconAssets.appendingPathComponent("circuit-glyph.svg"))
    func elements(_ name: String) -> [XMLElement] {
        (try! document.nodes(forXPath: "//*[local-name()='\(name)']")).compactMap { $0 as? XMLElement }
    }
    func value(_ element: XMLElement, _ name: String) -> CGFloat {
        CGFloat(Double(element.attribute(forName: name)!.stringValue!)!)
    }
    let data = elements("path").map { $0.attribute(forName: "d")!.stringValue! }.joined(separator: " ")
    let path = CGMutablePath()
    var tokens = data.replacingOccurrences(of: "([A-Za-z])", with: " $1 ", options: .regularExpression)
        .split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)[...]
    func number() -> CGFloat { CGFloat(Double(tokens.removeFirst())!) }
    func point() -> CGPoint { let x = number(); return CGPoint(x: x, y: number()) }
    while let command = tokens.popFirst() {
        switch command {
        case "M": path.move(to: point())
        case "L": path.addLine(to: point())
        case "H": path.addLine(to: CGPoint(x: number(), y: path.currentPoint.y))
        case "V": path.addLine(to: CGPoint(x: path.currentPoint.x, y: number()))
        case "A":
            let radius = number()
            _ = number(); _ = number()
            let large = number() != 0, sweep = number() != 0
            let start = path.currentPoint, end = point()
            let half = CGPoint(x: (end.x - start.x) / 2, y: (end.y - start.y) / 2)
            let chord = hypot(half.x, half.y)
            let rise = (max(0, radius * radius - chord * chord)).squareRoot() / chord * (large == sweep ? -1 : 1)
            let center = CGPoint(x: start.x + half.x - half.y * rise, y: start.y + half.y + half.x * rise)
            path.addArc(center: center, radius: radius,
                        startAngle: atan2(start.y - center.y, start.x - center.x),
                        endAngle: atan2(end.y - center.y, end.x - center.x), clockwise: !sweep)
        default: fatalError("Unsupported path command \(command) in circuit-glyph.svg")
        }
    }
    let terminals = elements("circle").map {
        (center: CGPoint(x: value($0, "cx"), y: value($0, "cy")), radius: value($0, "r"))
    }
    return (path, terminals, value(elements("g")[0], "stroke-width"))
}()

/// The glyph as one filled outline, scaled about its centre. Small icons get a much heavier,
/// taller stroke so it survives at 16 and 32 pixels.
func emblemPath(small: Bool) -> CGPath {
    let scale: CGFloat = small ? 0.9 : 0.92
    var map = CGAffineTransform(translationX: 512, y: small ? 600 : 626)
        .scaledBy(x: scale, y: scale * (small ? 1.5 : 1))
        .translatedBy(x: -512, y: -512)
    let width = small ? 62 : glyph.strokeWidth * scale * 1.45
    func outline(_ path: CGPath) -> CGPath {
        path.copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .round, miterLimit: 4)
    }
    var result = outline(glyph.wire.copy(using: &map)!)
    for terminal in glyph.terminals {
        let center = terminal.center.applying(map)
        let radius = terminal.radius * scale
        let ring = CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2), transform: nil)
        result = result.union(outline(ring))
    }
    return result
}

struct Outline: Shape {
    let outline: Path
    /// Takes a path on the 1024-point design canvas.
    init(path: CGPath) { outline = Path(path).applying(CGAffineTransform(scaleX: unitsToPoints, y: unitsToPoints)) }
    func path(in rect: CGRect) -> Path { outline }
}

// MARK: - Layers

/// The app icon's square grid at half size: its two SVGs together rule a line every 128 units,
/// alternating 9.4 and 4.7 wide. Tiling the SVGs would repeat their rounded frame, so draw the lines.
struct Grid: View {
    var body: some View {
        Canvas { context, size in
            let pitch = 64 * unitsToPoints
            for index in -8...8 {
                let width = (index.isMultiple(of: 2) ? 4.7 : 2.6) * unitsToPoints
                let offset = size.width / 2 + CGFloat(index) * pitch - width / 2
                var lines = Path()
                lines.addRect(CGRect(x: offset, y: 0, width: width, height: size.height))
                lines.addRect(CGRect(x: 0, y: offset, width: size.width, height: width))
                context.fill(lines, with: .color(Color(.sRGB, red: 0.1, green: 0.32, blue: 0.62)))
            }
        }
        .opacity(0.2)
    }
}

struct Page: View {
    let small: Bool

    var body: some View {
        let outline = Outline(path: documentPath(yUp: false))
        ZStack {
            // Glass needs something behind it; a flat light grey, later cut away by the outline.
            Color(white: 0.9)
            Color.clear.glassEffect(.regular, in: outline)
            if !small {
                Grid().clipShape(outline)
            }
        }
    }
}

/// An image with a blur that grows from nothing at `start` (0 = top, 1 = bottom) to `radius` points
/// at the bottom edge. `CAFilter` is private, and only the window server applies it.
struct ProgressiveBlur: NSViewRepresentable {
    let image: CGImage
    let start: CGFloat
    let radius: CGFloat

    func makeNSView(context: Context) -> NSView {
        let mask = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let gradient = CGGradient(colorsSpace: nil, colors: [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)] as CFArray,
                                  locations: [0, 1])!
        // Bitmap contexts are y-up: opaque (full blur) at the bottom, clear at `start`.
        mask.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: CGFloat(image.height) * (1 - start)),
                                options: .drawsBeforeStartLocation)

        let type = NSClassFromString("CAFilter") as! NSObject.Type
        let filter = type.perform(NSSelectorFromString("filterWithType:"), with: "variableBlur")!
            .takeUnretainedValue() as! NSObject
        filter.setValue(radius, forKey: "inputRadius")
        filter.setValue(mask.makeImage()!, forKey: "inputMaskImage")
        filter.setValue(true, forKey: "inputNormalizeEdges")

        let content = CALayer()
        content.frame = CGRect(x: 0, y: 0, width: canvas, height: canvas)
        content.contents = image
        content.filters = [filter]
        let view = NSView(frame: content.frame)
        view.wantsLayer = true
        view.layer!.addSublayer(content)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// The single blue glass emblem and the label, over the finished page.
struct Decorations: View {
    let base: CGImage
    let small: Bool

    var body: some View {
        ZStack {
            Image(decorative: base, scale: CGFloat(base.width) / canvas)
            Color.clear.glassEffect(.regular.tint(blue), in: Outline(path: emblemPath(small: small)))
            if !small {
                Text("BREADBOARD")
                    .font(.system(size: 70 * unitsToPoints, weight: .medium, design: .monospaced))
                    .tracking(8 * unitsToPoints)
                    .foregroundStyle(Color(.sRGB, red: 0.23, green: 0.29, blue: 0.39))
                    .position(x: 516 * unitsToPoints, y: 852 * unitsToPoints)
            }
        }
    }
}

// MARK: - Rendering

/// Reports itself as active so the glass renders in its focused appearance.
final class OffscreenWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    @objc(_hasKeyAppearance) func hasKeyAppearanceOverride() -> Bool { true }
    @objc(_hasMainAppearance) func hasMainAppearanceOverride() -> Bool { true }
    @objc(_hasActiveAppearance) func hasActiveAppearanceOverride() -> Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

func capture(_ view: some View) -> CGImage {
    let window = OffscreenWindow(contentRect: NSRect(x: -10000, y: -10000, width: canvas, height: canvas),
                                 styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.contentView = NSHostingView(rootView: view.frame(width: canvas, height: canvas).environment(\.colorScheme, .light))
    window.orderBack(nil)
    defer { window.close() }
    RunLoop.main.run(until: Date().addingTimeInterval(1.5))

    // Capturing one's own window needs no Screen Recording permission. The function is gone from
    // the SDK headers, so look it up. 8 = only this window; 1 | 8 = no framing, best resolution.
    typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage")!
    let create = unsafeBitCast(symbol, to: Capture.self)
    guard let image = create(.null, 8, UInt32(window.windowNumber), 1 | 8)?.takeRetainedValue() else {
        fatalError("window capture failed")
    }
    return image
}

func render(small: Bool) -> CGImage {
    var base = capture(Page(small: small))
    if !small {
        base = capture(ProgressiveBlur(image: base, start: 0.64, radius: 5))
    }
    return capture(Decorations(base: base, small: small))
}

let large = render(small: false)
let small = render(small: true)

/// Cuts a render to the symbol's outline, adds the drop shadow and resamples it.
func png(pixels: Int) -> Data {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let unit = CGFloat(pixels) / 1024
    context.interpolationQuality = .high
    context.scaleBy(x: unit, y: unit)
    context.setShadow(offset: CGSize(width: 0, height: -12 * unit), blur: 30 * unit,
                      color: CGColor(srgbRed: 0.04, green: 0.1, blue: 0.2, alpha: 0.32))
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    let outline = documentPath(yUp: true)
    context.saveGState()
    context.addPath(outline)
    context.clip()
    context.draw(pixels <= 64 ? small : large, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    context.restoreGState()
    // A hairline keeps the pale page legible on white Finder windows.
    context.addPath(outline)
    context.setStrokeColor(CGColor(srgbRed: 0.35, green: 0.43, blue: 0.55, alpha: 0.45))
    context.setLineWidth(max(2, 0.8 / unit))
    context.strokePath()
    context.endTransparencyLayer()
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

// MARK: - Output

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("BreadboardDocument-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        try png(pixels: points * scale).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}

let output = assets.appendingPathComponent("BreadboardDocument.icns")
let iconutil = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", iconset.path, "-o", output.path])
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Wrote \(output.path)")

// Script mode passes compiler flags through in `arguments`, so match the path by its extension.
if let path = CommandLine.arguments.dropFirst().last, path.hasSuffix(".png") {
    let preview = URL(fileURLWithPath: path)
    try png(pixels: 512).write(to: preview)
    print("Wrote \(preview.path)")
}
