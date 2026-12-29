import Cocoa
import CoreGraphics
import SwiftUI

// Generates the macOS app icon (1024px PNG + .iconset): Xcode-blue Liquid Glass,
// the Liquid Glass grid from Assets/liquid-glass-grid.png, and a uniform-stroke
// circuit trace between two hollow nodes. Run from the repository root.
let outputDir = "Assets"
let fm = FileManager.default
try? fm.createDirectory(atPath: outputDir, withIntermediateDirectories: true)

// All geometry is in a 1024x1024 design space (y up).
let center: CGFloat = 512
let unit: CGFloat = 48          // glyph module: the radius of every bend and node ring
let strokeWidth: CGFloat = 34   // the one and only foreground stroke width

let iconRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let cornerRadius: CGFloat = 185.4
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: colorSpace, components: [
        CGFloat((hex >> 16) & 0xFF) / 255,
        CGFloat((hex >> 8) & 0xFF) / 255,
        CGFloat(hex & 0xFF) / 255,
        alpha
    ])!
}

func gradient(_ stops: [(CGColor, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: colorSpace, colors: stops.map(\.0) as CFArray, locations: stops.map(\.1))!
}

/// Continuous-corner (Apple style) squircle.
func squircle(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
}

func drawBackground(_ ctx: CGContext) {
    ctx.drawLinearGradient(
        gradient([(rgb(0x1F94FF), 0), (rgb(0x007AFF), 0.45), (rgb(0x0A2F8F), 1)]),
        start: CGPoint(x: center, y: iconRect.maxY),
        end: CGPoint(x: center, y: iconRect.minY),
        options: []
    )
    // Light diffusing inside the glass
    ctx.drawRadialGradient(
        gradient([(rgb(0x3DA8FF, 0.32), 0), (rgb(0x3DA8FF, 0), 1)]),
        startCenter: CGPoint(x: center, y: 560), startRadius: 0,
        endCenter: CGPoint(x: center, y: 560), endRadius: 430,
        options: []
    )
}

/// The grid PNG's coverage lives in its alpha channel. Returns it as a grayscale
/// mask, with the faint noise (1-3/255) between the lines zeroed.
func loadGridMask(_ path: String) -> CGImage {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        fatalError("Cannot read \(path); run this script from the repository root")
    }
    let width = image.width, height = image.height
    var rgba = [UInt8](repeating: 0, count: width * height * 4)
    rgba.withUnsafeMutableBytes { buffer in
        let ctx = CGContext(
            data: buffer.baseAddress, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    let noise = 4
    let gray = (0..<width * height).map { i in
        UInt8(max(0, Int(rgba[i * 4 + 3]) - noise) * 255 / (255 - noise))
    }
    return CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
        provider: CGDataProvider(data: Data(gray) as CFData)!,
        decode: nil, shouldInterpolate: true, intent: .defaultIntent
    )!
}

let gridMask = loadGridMask("\(outputDir)/liquid-glass-grid.png")

/// Frosted-glass grid: a soft dark offset below for depth, then translucent white
/// that is brightest where the light falls on the top of the glass.
func drawGrid(_ ctx: CGContext) {
    ctx.interpolationQuality = .high

    ctx.saveGState()
    ctx.clip(to: iconRect.offsetBy(dx: 0, dy: -3), mask: gridMask)
    ctx.setFillColor(rgb(0x001A66, 0.14))
    ctx.fill(iconRect)
    ctx.restoreGState()

    ctx.saveGState()
    ctx.clip(to: iconRect, mask: gridMask)
    ctx.drawLinearGradient(
        gradient([(rgb(0xFFFFFF, 0.36), 0), (rgb(0xFFFFFF, 0.27), 0.45), (rgb(0xFFFFFF, 0.24), 0.8), (rgb(0xBFE3FF, 0.30), 1)]),
        start: CGPoint(x: center, y: iconRect.maxY),
        end: CGPoint(x: center, y: iconRect.minY),
        options: []
    )
    ctx.restoreGState()
}

func drawSpecular(_ ctx: CGContext) {
    // Soft light falling on the top of the glass, with no hard edge
    ctx.saveGState()
    ctx.translateBy(x: center, y: iconRect.maxY + 20)
    ctx.scaleBy(x: 1.7, y: 1)
    ctx.drawRadialGradient(
        gradient([(rgb(0xFFFFFF, 0.30), 0), (rgb(0xFFFFFF, 0.09), 0.55), (rgb(0xFFFFFF, 0), 1)]),
        startCenter: .zero, startRadius: 0,
        endCenter: .zero, endRadius: 340,
        options: []
    )
    ctx.restoreGState()
}

/// Strokes an inner rim of the squircle with a vertical gradient.
func drawRim(_ ctx: CGContext, inset: CGFloat, width: CGFloat, stops: [(CGColor, CGFloat)]) {
    ctx.saveGState()
    ctx.addPath(squircle(iconRect.insetBy(dx: inset, dy: inset), cornerRadius - inset))
    ctx.setLineWidth(width)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(
        gradient(stops),
        start: CGPoint(x: center, y: iconRect.maxY),
        end: CGPoint(x: center, y: iconRect.minY),
        options: []
    )
    ctx.restoreGState()
}

/// Trace plus both node rings as one path. Every bend is a circular arc of radius `unit`,
/// the same radius as the node rings, and vertices sit on a `unit` lattice.
func glyphPath() -> CGPath {
    let r = unit
    let baseline = center
    let peakY = center + 2 * unit    // centre of the top arc
    let troughY = center - 2 * unit  // centre of the bottom arcs
    let leftNode = CGPoint(x: center - 6 * unit, y: baseline)
    let rightNode = CGPoint(x: center + 6 * unit, y: baseline)
    let x0 = center - 4 * unit

    let path = CGMutablePath()
    // Leads start and end on the ring's centreline, so nothing enters the hole
    path.move(to: CGPoint(x: leftNode.x + r, y: baseline))
    path.addLine(to: CGPoint(x: x0, y: baseline))
    path.addArc(center: CGPoint(x: x0, y: baseline - r), radius: r, startAngle: .pi / 2, endAngle: 0, clockwise: true)
    path.addLine(to: CGPoint(x: x0 + r, y: troughY))
    path.addArc(center: CGPoint(x: x0 + 2 * r, y: troughY), radius: r, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
    path.addLine(to: CGPoint(x: x0 + 3 * r, y: peakY))
    path.addArc(center: CGPoint(x: x0 + 4 * r, y: peakY), radius: r, startAngle: .pi, endAngle: 0, clockwise: true)
    path.addLine(to: CGPoint(x: x0 + 5 * r, y: troughY))
    path.addArc(center: CGPoint(x: x0 + 6 * r, y: troughY), radius: r, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
    path.addLine(to: CGPoint(x: x0 + 7 * r, y: baseline - r))
    path.addArc(center: CGPoint(x: x0 + 8 * r, y: baseline - r), radius: r, startAngle: .pi, endAngle: .pi / 2, clockwise: true)
    path.addLine(to: CGPoint(x: rightNode.x - r, y: baseline))

    for node in [leftNode, rightNode] {
        path.addEllipse(in: CGRect(x: node.x - r, y: node.y - r, width: 2 * r, height: 2 * r))
    }
    return path
}

func renderIcon(dimension: Int) -> NSBitmapImageRep {
    // An explicit bitmap gives exact pixel sizes regardless of the display's backing scale
    let ctx = CGContext(
        data: nil, width: dimension, height: dimension,
        bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    let scale = CGFloat(dimension) / 1024
    ctx.scaleBy(x: scale, y: scale)
    let shape = squircle(iconRect, cornerRadius)

    // Drop shadow (shadow values ignore the CTM, so scale them by hand)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 28 * scale, color: rgb(0x000000, 0.32))
    ctx.addPath(shape)
    ctx.setFillColor(rgb(0x007AFF))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()

    drawBackground(ctx)
    drawGrid(ctx)
    drawSpecular(ctx)

    // Rim: bright top edge, quiet sides, faint bounce light at the bottom
    drawRim(ctx, inset: 2, width: 4, stops: [(rgb(0xFFFFFF, 0.70), 0), (rgb(0xFFFFFF, 0.14), 0.4), (rgb(0xFFFFFF, 0.08), 0.75), (rgb(0x8FD0FF, 0.40), 1)])
    // Second, softer layer for glass thickness
    drawRim(ctx, inset: 9, width: 10, stops: [(rgb(0xFFFFFF, 0.13), 0), (rgb(0xFFFFFF, 0.03), 0.5), (rgb(0x001A66, 0.14), 1)])

    // Foreground glyph: a single stroke, so trace and rings share one thickness
    ctx.setShadow(offset: CGSize(width: 0, height: -8 * scale), blur: 22 * scale, color: rgb(0x00145A, 0.40))
    ctx.addPath(glyphPath())
    ctx.setLineWidth(strokeWidth)
    ctx.setLineCap(.butt)
    ctx.setLineJoin(.round)
    ctx.setStrokeColor(rgb(0xFFFFFF))
    ctx.strokePath()

    ctx.restoreGState()
    return NSBitmapImageRep(cgImage: ctx.makeImage()!)
}

func savePNG(_ rep: NSBitmapImageRep, to path: String) {
    guard let png = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to render PNG for \(path)")
    }
    try! png.write(to: URL(fileURLWithPath: path))
}

savePNG(renderIcon(dimension: 1024), to: "\(outputDir)/AppIcon-1024.png")

// Also generate .iconset for macOS .icns
let iconsetPath = "\(outputDir)/AppIcon.iconset"
try? fm.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    savePNG(renderIcon(dimension: points), to: "\(iconsetPath)/icon_\(points)x\(points).png")
    savePNG(renderIcon(dimension: points * 2), to: "\(iconsetPath)/icon_\(points)x\(points)@2x.png")
}
print("Generated icon assets in \(outputDir)")
