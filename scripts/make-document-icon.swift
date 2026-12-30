// Generates Assets/BreadboardDocument.icns, the Finder icon for .breadboard files.
// Run from anywhere: swift scripts/make-document-icon.swift (needs Assets/AppIcon-1024.png).
import AppKit

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let assets = root.appendingPathComponent("Assets")
guard let emblem = NSImage(contentsOf: assets.appendingPathComponent("AppIcon-1024.png")) else {
    fatalError("Assets/AppIcon-1024.png is missing")
}

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// Draws on a 1024-point, bottom-left-origin canvas. Small sizes drop the badge text.
func draw(pixels: Int) {
    let small = pixels <= 64
    let page = CGRect(x: 160, y: 64, width: 704, height: 896)
    let radius: CGFloat = 44
    let fold: CGFloat = 196

    let sheet = NSBezierPath()
    sheet.move(to: CGPoint(x: page.minX + radius, y: page.minY))
    sheet.appendArc(from: CGPoint(x: page.maxX, y: page.minY), to: CGPoint(x: page.maxX, y: page.maxY), radius: radius)
    sheet.line(to: CGPoint(x: page.maxX, y: page.maxY - fold))
    sheet.line(to: CGPoint(x: page.maxX - fold, y: page.maxY))
    sheet.appendArc(from: CGPoint(x: page.minX, y: page.maxY), to: CGPoint(x: page.minX, y: page.minY), radius: radius)
    sheet.appendArc(from: CGPoint(x: page.minX, y: page.minY), to: CGPoint(x: page.maxX, y: page.minY), radius: radius)
    sheet.close()

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    // Shadow metrics are in pixels, not user space.
    shadow.shadowBlurRadius = 28 * CGFloat(pixels) / 1024
    shadow.shadowOffset = CGSize(width: 0, height: -12 * CGFloat(pixels) / 1024)
    shadow.set()
    NSColor.white.setFill()
    sheet.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(0xEEF0F3), ending: .white)!.draw(in: sheet, angle: 90)
    color(0xC4C8CE).setStroke()
    sheet.lineWidth = max(3, 1024 / CGFloat(pixels))
    sheet.stroke()

    let corner = NSBezierPath()
    corner.move(to: CGPoint(x: page.maxX - fold, y: page.maxY))
    corner.line(to: CGPoint(x: page.maxX - fold, y: page.maxY - fold + radius))
    corner.appendArc(from: CGPoint(x: page.maxX - fold, y: page.maxY - fold), to: CGPoint(x: page.maxX, y: page.maxY - fold), radius: radius)
    corner.line(to: CGPoint(x: page.maxX, y: page.maxY - fold))
    corner.close()
    NSGradient(starting: .white, ending: color(0xD3D7DD))!.draw(in: corner, angle: -135)
    color(0xC4C8CE).setStroke()
    corner.lineWidth = sheet.lineWidth
    corner.stroke()

    let side: CGFloat = small ? 720 : 590
    emblem.draw(in: CGRect(x: 512 - side / 2, y: (small ? 450 : 540) - side / 2, width: side, height: side))

    let badge = CGRect(x: 214, y: 122, width: 596, height: 124)
    color(0x1F8A4C).setFill()
    if small {
        NSBezierPath(roundedRect: CGRect(x: 272, y: 128, width: 480, height: 80), xRadius: 40, yRadius: 40).fill()
        return
    }
    NSBezierPath(roundedRect: badge, xRadius: 34, yRadius: 34).fill()
    let text = NSAttributedString(string: "BREADBOARD", attributes: [
        .font: NSFont.systemFont(ofSize: 70, weight: .heavy),
        .foregroundColor: NSColor.white,
        .kern: 2
    ])
    let size = text.size()
    text.draw(at: CGPoint(x: badge.midX - size.width / 2 + 1, y: badge.midY - size.height / 2))
}

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("BreadboardDocument-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        draw(pixels: pixels)
        NSGraphicsContext.current!.flushGraphics()
        let suffix = scale == 2 ? "@2x" : ""
        try rep.representation(using: .png, properties: [:])!
            .write(to: iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}

let output = assets.appendingPathComponent("BreadboardDocument.icns")
let iconutil = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", iconset.path, "-o", output.path])
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Wrote \(output.path)")
