import CircuitCore
import SwiftUI
import UIKit

/// Crisp 36×28pt blueprint-style schematic thumbnail for the iOS/iPadOS component library.
struct SchematicThumbnailView: View {
    let subject: SchematicThumbnailRenderer.Subject
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image(uiImage: SchematicThumbnailRenderer.image(for: subject, isDark: colorScheme == .dark))
            .resizable()
            .interpolation(.high)
            .frame(width: SchematicThumbnailRenderer.displaySize.width,
                   height: SchematicThumbnailRenderer.displaySize.height)
            .accessibilityHidden(true)
    }
}

/// Blueprint-style schematic symbols for the component library.
///
/// Line art is a single adaptive ink. Colour appears only where it means something physical:
/// emitted light, and the + / − polarity of sources and breadboard rails.
/// Images are cached by `(subject, isDark)`, so scrolling never redraws a symbol.
enum SchematicThumbnailRenderer {
    nonisolated static let logicalSize = CGSize(width: 40, height: 32)
    nonisolated static let displaySize = CGSize(width: 36, height: 28)

    enum Subject: Hashable, Sendable {
        case component(typeID: String, kind: SymbolKind)
        case breadboard(BreadboardKind)
    }

    private struct Key: Hashable {
        let subject: Subject
        let isDark: Bool
    }

    @MainActor private static var cache: [Key: UIImage] = [:]

    @MainActor
    static func image(for subject: Subject, isDark: Bool) -> UIImage {
        let key = Key(subject: subject, isDark: isDark)
        if let cached = cache[key] { return cached }
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: displaySize, format: format)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.scaleBy(
                x: displaySize.width / logicalSize.width,
                y: displaySize.height / logicalSize.height
            )
            var pen = Pen(context: cg, isDark: isDark)
            pen.draw(subject)
        }
        cache[key] = image
        return image
    }
}

// MARK: - Drawing

/// Draws in a 40×32 space with the origin at the top left.
private struct Pen {
    let context: CGContext
    let isDark: Bool

    private var ink: UIColor {
        isDark ? UIColor(red: 0.90, green: 0.92, blue: 0.95, alpha: 1)
               : UIColor(red: 0.10, green: 0.13, blue: 0.19, alpha: 1)
    }
    private var red: UIColor {
        isDark ? UIColor(red: 1.0, green: 0.42, blue: 0.40, alpha: 1)
               : UIColor(red: 0.80, green: 0.13, blue: 0.12, alpha: 1)
    }
    private var blue: UIColor {
        isDark ? UIColor(red: 0.40, green: 0.68, blue: 1.0, alpha: 1)
               : UIColor(red: 0.05, green: 0.34, blue: 0.78, alpha: 1)
    }
    private var green: UIColor {
        isDark ? UIColor(red: 0.30, green: 0.90, blue: 0.45, alpha: 1)
               : UIColor(red: 0.05, green: 0.56, blue: 0.22, alpha: 1)
    }
    private var yellow: UIColor {
        isDark ? UIColor(red: 1.0, green: 0.84, blue: 0.20, alpha: 1)
               : UIColor(red: 0.76, green: 0.54, blue: 0.0, alpha: 1)
    }

    private func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    // MARK: Primitives

    private func stroke(_ path: CGPath, _ color: UIColor? = nil, width: CGFloat = 1.5) {
        context.addPath(path)
        context.setStrokeColor((color ?? ink).cgColor)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
    }

    private func fill(_ path: CGPath, _ color: UIColor? = nil) {
        context.addPath(path)
        context.setFillColor((color ?? ink).cgColor)
        context.fillPath()
    }

    private func line(_ points: [(CGFloat, CGFloat)], _ color: UIColor? = nil, width: CGFloat = 1.5, closed: Bool = false) {
        let path = CGMutablePath()
        path.addLines(between: points.map { pt($0.0, $0.1) })
        if closed { path.closeSubpath() }
        stroke(path, color, width: width)
    }

    private func solid(_ points: [(CGFloat, CGFloat)], _ color: UIColor? = nil) {
        let path = CGMutablePath()
        path.addLines(between: points.map { pt($0.0, $0.1) })
        path.closeSubpath()
        fill(path, color)
    }

    private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, radius: CGFloat = 1, _ color: UIColor? = nil, width: CGFloat = 1.5) {
        stroke(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: radius, cornerHeight: radius, transform: nil), color, width: width)
    }

    private func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: UIColor? = nil, width: CGFloat = 1.5) {
        stroke(CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2), transform: nil), color, width: width)
    }

    private func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat = 1.6, _ color: UIColor? = nil) {
        fill(CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2), transform: nil), color)
    }

    /// An arc through `from`–`to` degrees; with y pointing down, angles run clockwise.
    private func arc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ from: CGFloat, _ to: CGFloat, _ color: UIColor? = nil, width: CGFloat = 1.5) {
        let path = CGMutablePath()
        path.addArc(center: pt(x, y), radius: r, startAngle: from * .pi / 180, endAngle: to * .pi / 180, clockwise: false)
        stroke(path, color, width: width)
    }

    private func arrow(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ color: UIColor? = nil, head: CGFloat = 3.5, width: CGFloat = 1.3) {
        let angle = atan2(y1 - y0, x1 - x0)
        line([(x0, y0), (x1 - cos(angle) * head * 0.6, y1 - sin(angle) * head * 0.6)], color, width: width)
        solid([
            (x1, y1),
            (x1 - cos(angle - 0.5) * head, y1 - sin(angle - 0.5) * head),
            (x1 - cos(angle + 0.5) * head, y1 - sin(angle + 0.5) * head),
        ], color)
    }

    /// Monospaced text centred on a point.
    private func text(_ string: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 7, _ color: UIColor? = nil) {
        let attributed = NSAttributedString(string: string, attributes: [
            .font: UIFont.monospacedSystemFont(ofSize: size, weight: .bold),
            .foregroundColor: color ?? ink,
        ])
        let bounds = attributed.size()
        attributed.draw(at: pt(x - bounds.width / 2, y - bounds.height / 2))
    }

    private func plus(_ x: CGFloat, _ y: CGFloat, _ color: UIColor? = nil, r: CGFloat = 2.2) {
        line([(x - r, y), (x + r, y)], color ?? red, width: 1.3)
        line([(x, y - r), (x, y + r)], color ?? red, width: 1.3)
    }

    private func minus(_ x: CGFloat, _ y: CGFloat, _ color: UIColor? = nil, r: CGFloat = 2.2) {
        line([(x - r, y), (x + r, y)], color ?? blue, width: 1.3)
    }

    /// Horizontal leads into a symbol that spans `from`…`to`.
    private func leads(_ from: CGFloat, _ to: CGFloat, y: CGFloat = 16) {
        line([(3, y), (from, y)])
        line([(to, y), (37, y)])
    }

    // MARK: Card

    private func card() {
        let bounds = CGRect(x: 0.5, y: 0.5, width: 39, height: 31)
        let shape = CGPath(roundedRect: bounds, cornerWidth: 6, cornerHeight: 6, transform: nil)
        let paper = isDark ? UIColor(red: 0.45, green: 0.62, blue: 0.95, alpha: 0.11)
                           : UIColor(red: 0.20, green: 0.40, blue: 0.80, alpha: 0.055)
        let rule = isDark ? UIColor(red: 0.62, green: 0.76, blue: 1.0, alpha: 0.075)
                          : UIColor(red: 0.12, green: 0.30, blue: 0.66, alpha: 0.075)
        fill(shape, paper)
        context.saveGState()
        context.addPath(shape)
        context.clip()
        for x in stride(from: CGFloat(4), to: 40, by: 8) { line([(x, 0), (x, 32)], rule, width: 0.5) }
        for y in stride(from: CGFloat(4), to: 32, by: 8) { line([(0, y), (40, y)], rule, width: 0.5) }
        context.restoreGState()
        stroke(shape, isDark ? UIColor(white: 1, alpha: 0.14) : UIColor(white: 0, alpha: 0.12), width: 1)
    }

    // MARK: Shared symbols

    private func zigzag(y: CGFloat = 16, amplitude a: CGFloat = 5, from: CGFloat = 9, to: CGFloat = 31) {
        let step = (to - from) / 12
        var points: [(CGFloat, CGFloat)] = [(3, y), (from, y)]
        for (index, offset) in [1, 3, 5, 7, 9, 11].enumerated() {
            points.append((from + CGFloat(offset) * step, index.isMultiple(of: 2) ? y - a : y + a))
        }
        points += [(to, y), (37, y)]
        line(points)
    }

    /// Triangle and cathode bar on a horizontal wire.
    private enum Cathode { case plain, zener, schottky }

    private func diode(y: CGFloat = 16, cathode: Cathode = .plain, color: UIColor? = nil) {
        line([(3, y), (15, y)])
        line([(24, y), (37, y)])
        let triangle: [(CGFloat, CGFloat)] = [(15, y - 6), (24, y), (15, y + 6)]
        if let color { solid(triangle, color.withAlphaComponent(0.45)) }
        line(triangle, closed: true)
        switch cathode {
        case .plain:    line([(24.5, y - 6), (24.5, y + 6)], width: 1.8)
        case .zener:    line([(21.5, y - 8), (24.5, y - 6), (24.5, y + 6), (27.5, y + 8)], width: 1.7)
        case .schottky: line([(27.5, y - 3.5), (27.5, y - 6), (24.5, y - 6), (24.5, y + 6), (21.5, y + 6), (21.5, y + 3.5)])
        }
    }

    private func lightOut(_ color: UIColor) {
        arrow(19, 11, 25, 4, color, head: 4, width: 1.5)
        arrow(26, 13, 32, 6, color, head: 4, width: 1.5)
    }

    private func lightIn(_ x: CGFloat = 0) {
        arrow(8 + x, 3, 14 + x, 9, head: 3.5)
        arrow(15 + x, 2, 21 + x, 8, head: 3.5)
    }

    private func ground(_ x: CGFloat, _ y: CGFloat) {
        line([(x - 7, y), (x + 7, y)], width: 1.8)
        line([(x - 4.5, y + 3.5), (x + 4.5, y + 3.5)], width: 1.8)
        line([(x - 2, y + 7), (x + 2, y + 7)], width: 1.8)
    }

    /// A three-terminal regulator with a labelled bottom pin instead of ground.
    private func regulator(_ bottom: String) {
        rect(10, 6, 20, 14, radius: 2)
        line([(3, 13), (10, 13)])
        line([(30, 13), (37, 13)])
        line([(20, 20), (20, 24)])
        text(bottom, 20, 27.5, size: 5.5)
    }

    /// Battery cells on a horizontal wire: long plate positive, short plate negative.
    private func cells(_ count: Int) {
        let width = CGFloat(count * 8 - 4)
        var x = 20 - width / 2
        line([(3, 16), (x, 16)])
        for index in 0..<count {
            line([(x, 11.5), (x, 20.5)], width: 2.2)
            line([(x + 4, 7), (x + 4, 25)], width: 1.4)
            if index < count - 1 { line([(x + 4, 16), (x + 8, 16)], width: 0.8) }
            x += 8
        }
        line([(x - 4, 16), (37, 16)])
        plus(min(x + 5, 34), 7)
        minus(max(20 - width / 2 - 8, 6), 7)
    }

    /// An IC block with pin ticks on the left and right.
    private func chip(_ label: String, pins: Int = 4, footnote: String? = nil) {
        rect(9, 4, 22, 24, radius: 2)
        arc(20, 4, 2.6, 0, 180, width: 1.1)
        for index in 0..<pins {
            let y = 4 + 24 * (CGFloat(index) + 0.5) / CGFloat(pins)
            line([(4.5, y), (9, y)], width: 1.2)
            line([(31, y), (35.5, y)], width: 1.2)
        }
        let size: CGFloat = label.count > 4 ? 5.5 : label.count > 3 ? 6.5 : 7.5
        if let footnote {
            text(label, 20, 13, size: size)
            text(footnote, 20, 21.5, size: 6)
        } else {
            text(label, 20, 17, size: size)
        }
    }

    /// A tall development board: module outline, pin headers, name.
    private func board(_ label: String, sub: String) {
        rect(4, 5, 32, 22, radius: 3)
        for x in stride(from: CGFloat(8), through: 32, by: 4) {
            dot(x, 8.2, 1.1)
            dot(x, 23.8, 1.1)
        }
        text(label, 20, 13.8, size: label.count > 4 ? 6 : 7)
        text(sub, 20, 19.4, size: 5)
    }

    // MARK: Logic gates

    private enum Gate { case and, nand, or, nor, xor, not, schmitt }

    private func gate(_ kind: Gate, number: String) {
        let cy: CGFloat = 13
        let body = CGMutablePath()
        var tip: CGFloat = 27
        var inputX: CGFloat = 12
        switch kind {
        case .and, .nand:
            body.move(to: pt(12, 4))
            body.addLine(to: pt(18, 4))
            body.addCurve(to: pt(27, cy), control1: pt(23, 4), control2: pt(27, 8))
            body.addCurve(to: pt(18, 22), control1: pt(27, 18), control2: pt(23, 22))
            body.addLine(to: pt(12, 22))
            body.closeSubpath()
        case .or, .nor, .xor:
            body.move(to: pt(11, 4))
            body.addQuadCurve(to: pt(28, cy), control: pt(23, 4))
            body.addQuadCurve(to: pt(11, 22), control: pt(23, 22))
            body.addQuadCurve(to: pt(11, 4), control: pt(17, cy))
            tip = 28
            inputX = kind == .xor ? 10.5 : 13.5
        case .not, .schmitt:
            body.addLines(between: [pt(11, 3), pt(28, cy), pt(11, 23)])
            body.closeSubpath()
            tip = 28
            inputX = 11
        }
        stroke(body)
        if kind == .xor {
            let back = CGMutablePath()
            back.move(to: pt(8, 4))
            back.addQuadCurve(to: pt(8, 22), control: pt(14, cy))
            stroke(back)
        }
        if kind == .not || kind == .schmitt {
            line([(3, cy), (inputX, cy)])
        } else {
            line([(3, 8), (inputX, 8)])
            line([(3, 18), (inputX, 18)])
        }
        if kind == .nand || kind == .nor || kind == .not || kind == .schmitt {
            circle(tip + 2.5, cy, 2.3, width: 1.3)
            tip += 5
        }
        line([(tip, cy), (37, cy)])
        if kind == .schmitt {
            line([(13, 16), (18, 16), (18, 10), (21, 10)], width: 1.1)
            line([(15, 16), (15, 10), (18, 10)], width: 1.1)
        }
        text(number, 20, 27, size: 6)
    }

    // MARK: Transistors

    private func bjt(npn: Bool, center cx: CGFloat = 20, cy: CGFloat = 16, envelope: Bool = true) {
        if envelope { circle(cx + 2, cy, 12, width: 1) }
        line([(cx - 16, cy), (cx - 3, cy)])
        line([(cx - 3, cy - 7), (cx - 3, cy + 7)], width: 2.2)
        line([(cx - 3, cy - 3), (cx + 6, cy - 9), (cx + 6, cy - 14)])
        line([(cx + 6, cy + 9), (cx + 6, cy + 14)])
        line([(cx - 3, cy + 3), (cx + 6, cy + 9)])
        if npn {
            arrow(cx - 1, cy + 4.4, cx + 5.4, cy + 8.6, head: 5)
        } else {
            arrow(cx + 5, cy + 8.4, cx - 2.4, cy + 3.4, head: 5)
        }
    }

    private func mosfet(isPChannel: Bool = false) {
        mosfetBody()
        if isPChannel {
            arrow(18.5, 16, 27, 16, head: 4.5)
        } else {
            arrow(27, 16, 18.5, 16, head: 4.5)
        }
        text(isPChannel ? "P" : "N", 34, 16, size: 7)
    }

    private func mosfetBody() {
        // Gate, the insulating gap, then an enhancement (broken) channel.
        line([(4, 23), (13, 23), (13, 8)])
        for y in [CGFloat(7), 14, 21] { line([(17, y), (17, y + 4)], width: 2) }
        line([(17, 9), (27, 9), (27, 2)])
        line([(17, 23), (27, 23), (27, 30)])
        line([(27, 23), (27, 16)])
    }

    // MARK: Subjects

    mutating func draw(_ subject: SchematicThumbnailRenderer.Subject) {
        card()
        switch subject {
        case .breadboard(let kind):
            breadboard(kind)
        case .component(let typeID, let kind):
            component(typeID: typeID, kind: kind)
        }
    }

    private func breadboard(_ kind: BreadboardKind) {
        func holes(_ x0: CGFloat, _ x1: CGFloat, _ y: CGFloat, step: CGFloat = 3) {
            for x in stride(from: x0, through: x1, by: step) { dot(x, y, 0.8) }
        }
        func rails(_ y: CGFloat, _ x0: CGFloat, _ x1: CGFloat) {
            line([(x0, y), (x1, y)], red, width: 1)
            holes(x0 + 1, x1, y + 2.6)
            line([(x0, y + 5.2), (x1, y + 5.2)], blue, width: 1)
        }
        /// Two blocks of terminal strips either side of the centre channel.
        func terminals(_ x0: CGFloat, _ x1: CGFloat, _ top: CGFloat, rows: Int) {
            for row in 0..<rows {
                holes(x0, x1, top + CGFloat(row) * 2.6)
                holes(x0, x1, top + CGFloat(rows) * 2.6 + 2.2 + CGFloat(row) * 2.6)
            }
        }
        switch kind {
        case .full830:
            rect(2, 3, 36, 26, radius: 2, width: 1.2)
            rails(5.5, 5, 35)
            terminals(6, 34, 13.5, rows: 2)
            rails(24, 5, 35)
        case .half400:
            rect(8, 3, 24, 26, radius: 2, width: 1.2)
            rails(5.5, 11, 29)
            terminals(12.5, 27.5, 13.5, rows: 2)
            rails(24, 11, 29)
        case .mini170:
            rect(9, 6, 22, 20, radius: 2, width: 1.2)
            terminals(12.5, 27.5, 9, rows: 3)
        case .powerRail:
            rect(2, 9, 36, 14, radius: 2, width: 1.2)
            line([(5, 12.5), (35, 12.5)], red, width: 1.3)
            holes(6, 34, 16)
            line([(5, 19.5), (35, 19.5)], blue, width: 1.3)
            plus(6, 5)
            minus(6, 27)
        case .custom:
            rect(5, 5, 30, 22, radius: 2, width: 1.2)
            terminals(9, 30, 9, rows: 3)
        }
    }

    /// Parts that share a `SymbolKind` with another part but need their own drawing.
    private func distinctPart(_ typeID: String) -> Bool {
        switch typeID {
        case "jfet_n": jfet(pChannel: false)
        case "jfet_p": jfet(pChannel: true)
        case "p_mosfet":
            mosfetBody()
            arrow(18.5, 16, 27, 16, head: 4.5)
            text("P", 34, 16, size: 7)
        case "varactor_diode":
            // A diode whose cathode doubles as a capacitor plate.
            diode()
            line([(28.5, 10), (28.5, 22)], width: 1.8)
            arrow(10, 28, 30, 5, head: 3.5, width: 1.1)
        case "tvs_diode":
            // Back-to-back avalanche diodes with a surge arrow.
            leads(8, 32, y: 19)
            line([(8, 13), (20, 19), (8, 25)], closed: true)
            line([(32, 13), (20, 19), (32, 25)], closed: true)
            line([(17.5, 12), (20, 13.5), (20, 24.5), (22.5, 26)], width: 1.7)
            line([(23, 2), (18, 7), (22, 7), (18, 11)], yellow, width: 1.3)
        case "triac_bt136":
            line([(20, 2), (20, 9)])
            line([(20, 23), (20, 30)])
            line([(10, 9), (30, 9)], width: 1.6)
            line([(10, 23), (30, 23)], width: 1.6)
            line([(10, 9), (20, 9), (15, 23)], closed: true)
            line([(20, 23), (30, 23), (25, 9)], closed: true)
            line([(3, 28), (9, 28), (15, 23)], width: 1.3)
        case "scr_thyristor":
            line([(20, 2), (20, 9)])
            line([(20, 21), (20, 30)])
            line([(13, 9), (27, 9), (20, 21)], closed: true)
            line([(13, 21.5), (27, 21.5)], width: 1.9)
            line([(3, 27), (11, 27), (18, 21.5)], width: 1.3)
        case "darlington_npn":
            circle(22, 16, 14, width: 1)
            line([(2, 12), (11, 12)])
            line([(11, 7), (11, 17)], width: 2)
            line([(11, 9), (20, 4), (31, 4), (31, 1.5)], width: 1.2)
            arrow(11, 15, 19, 19, head: 4)
            line([(19, 19), (22, 19)], width: 1.2)
            line([(22, 14), (22, 24)], width: 2)
            line([(22, 16), (31, 10), (31, 4)], width: 1.2)
            arrow(22, 22, 31, 28, head: 4)
            line([(31, 28), (31, 31)])
        case "ic_ina128":
            line([(9, 3), (34, 16), (9, 29)], closed: true)
            line([(3, 9), (9, 9)])
            line([(3, 23), (9, 23)])
            line([(34, 16), (38, 16)])
            plus(13.5, 10)
            minus(13.5, 22)
            text("IA", 20, 16.3, size: 7.5)
        case "buck_lm2596": converter("BUCK", stepsUp: false)
        case "boost_mt3608": converter("BOOST", stepsUp: true)
        case "current_source":
            leads(9, 31)
            circle(20, 16, 11)
            arrow(13, 16, 27, 16, head: 5, width: 1.7)
            text("I", 20, 9.5, size: 6.5)
            plus(34, 9)
        case "polyfuse_ptc":
            leads(9, 31)
            rect(9, 11, 22, 10, radius: 1)
            line([(8, 27), (13, 27), (29, 5)], width: 1.3)
            text("PTC", 31, 27, size: 6)
        case "ic_74hc73":
            rect(10, 3, 20, 26, radius: 1.5)
            for y in [CGFloat(8), 24] { line([(3, y), (10, y)], width: 1.2) }
            line([(3, 16), (7, 16)], width: 1.2)
            circle(8.5, 16, 1.5, width: 1)
            line([(10, 13), (14.5, 16), (10, 19)], width: 1.1)
            for y in [CGFloat(8), 24] { line([(30, y), (37, y)], width: 1.2) }
            text("J", 15, 8.5, size: 6.5)
            text("K", 15, 24, size: 6.5)
            text("Q", 25, 8.5, size: 6.5)
            text("Q̄", 25, 24, size: 6.5)
        case "ic_cd4051":
            line([(13, 3), (27, 8), (27, 24), (13, 29)], closed: true)
            for index in 0..<8 {
                let y = 6 + CGFloat(index) * 2.85
                line([(6, y), (13, y)], width: 0.9)
            }
            line([(27, 16), (37, 16)])
            line([(20, 26.5), (20, 31)], width: 1.2)
            text("8:1", 20.3, 16, size: 6.5)
        case "ic_dac8":
            line([(7, 5), (25, 5), (35, 16), (25, 27), (7, 27)], closed: true)
            for y in [CGFloat(9), 13, 19, 23] { line([(2, y), (7, y)], width: 1) }
            line([(35, 16), (38.5, 16)])
            text("D/A", 19, 13, size: 7)
            line([(10, 23), (13, 23), (13, 21), (16, 21), (16, 19), (19, 19)], width: 1)
        case "opamp_tl072": dualOpAmp("072")
        case "opamp_ne5532": dualOpAmp("5532")
        case "ota_lm13700":
            // An OTA: the amplifier triangle with a current output and a bias pin underneath.
            line([(9, 3), (26, 13), (9, 23)], closed: true)
            line([(3, 8), (9, 8)])
            line([(3, 18), (9, 18)])
            minus(13, 8.5, ink, r: 1.8)
            plus(13, 17.5, ink, r: 1.8)
            line([(26, 13), (27, 13)])
            circle(30, 13, 3, width: 1.2)
            circle(33.5, 13, 3, width: 1.2)
            line([(36.5, 13), (38.5, 13)], width: 1.2)
            arrow(18, 30, 18, 19, head: 4)
            text("Iabc", 28, 26.5, size: 5.5)
        case "dac_mcp4725":
            converterBlock(outputOnRight: true)
            text("DAC", 19, 12.5, size: 7)
            // A staircase: the analog output of successive codes.
            line([(11, 24), (14, 24), (14, 22), (17, 22), (17, 20), (20, 20), (20, 18), (23, 18)], width: 1)
        case "adc_ads1115":
            converterBlock(outputOnRight: false)
            text("ADC", 21, 12.5, size: 7)
            text("16b", 21, 21.5, size: 6)
        case "analog_mux_cd4051":
            line([(13, 2), (27, 9), (27, 23), (13, 30)], closed: true)
            for index in 0..<8 {
                let y = 5 + CGFloat(index) * 3.1
                line([(5, y), (13, y)], width: 0.9)
            }
            line([(27, 16), (37, 16)])
            // The wiper, set to one of the inputs.
            line([(16, 11.2), (24, 16)], width: 1.2)
            dot(16, 11.2, 1.2)
            dot(24, 16, 1.2)
            text("4051", 31, 27, size: 5)
        case "buck_lm2596_regulator": powerStage("2596", stepsUp: false)
        case "boost_mt3608_ic": powerStage("3608", stepsUp: true)
        case "lipo_charger_tp4056":
            // A cell being charged.
            rect(14, 7, 13, 17, radius: 2)
            line([(18, 7), (18, 4.5), (23, 4.5), (23, 7)], width: 1.2)
            solid([(22, 9.5), (17, 16.5), (20.3, 16.5), (18.8, 22), (24, 14.5), (20.7, 14.5)], yellow)
            arrow(2, 15.5, 13, 15.5, head: 4)
            line([(27, 15.5), (37, 15.5)])
            plus(32, 9)
            text("4.2V", 20, 28, size: 5.5)
        case "load_switch_tps22919":
            line([(2, 11), (11, 11)])
            line([(28, 11), (38, 11)])
            circle(12.5, 11, 1.8)
            circle(26.5, 11, 1.8)
            line([(14, 10), (26, 4)], width: 1.7)
            rect(11, 17, 18, 10, radius: 1.5, width: 1.1)
            line([(20, 17), (20, 8)], width: 0.8)
            line([(3, 22), (11, 22)], width: 1.1)
            text("ON", 20, 22, size: 6)
        case "hbridge_drv8833": hBridge()
        case "stepper_driver_a4988":
            rect(8, 3, 24, 26, radius: 2)
            // STEP pulses in, two coil phases out.
            line([(2, 12), (4, 12), (4, 8), (6, 8), (6, 12), (8, 12)], width: 1)
            line([(2, 22), (8, 22)], width: 1.1)
            for y in [CGFloat(8), 13, 19, 24] { line([(32, y), (37, y)], width: 1.1) }
            text("STEP", 20, 11, size: 6)
            text("DIR", 20, 21, size: 6)
        case "stepper_motor_nema17":
            // The square NEMA flange with its four screws and shaft.
            rect(7, 3, 26, 26, radius: 3)
            for x in [CGFloat(10.5), 29.5] {
                for y in [CGFloat(6.5), 25.5] { circle(x, y, 1.3, width: 0.9) }
            }
            circle(20, 16, 8, width: 1.2)
            dot(20, 16, 2.6)
            line([(2, 11), (7, 11)], width: 1.1)
            line([(2, 21), (7, 21)], width: 1.1)
            line([(33, 11), (38, 11)], width: 1.1)
            line([(33, 21), (38, 21)], width: 1.1)
        case "temp_sensor_tmp36":
            // A thermometer beside its analog output.
            line([(11, 20.5), (11, 6)], width: 1.3)
            arc(14, 6, 3, 180, 360, width: 1.3)
            line([(17, 6), (17, 20.5)], width: 1.3)
            circle(14, 24, 4.5, width: 1.3)
            dot(14, 24, 2.4, red)
            line([(14, 23), (14, 10)], red, width: 1.8)
            line([(21, 22), (24, 19), (27, 19), (33, 11), (37, 11)], width: 1.2)
            text("°C", 29, 26, size: 6.5)
        case "imu_mpu6050":
            // Three axes with rotation about the vertical one.
            dot(15, 20, 1.8)
            arrow(15, 20, 33, 20, head: 4)
            arrow(15, 20, 15, 3, head: 4)
            arrow(15, 20, 5, 29, head: 4)
            arc(15, 9, 6, -40, 220, width: 1)
            text("IMU", 29, 10, size: 6.5)
        case "env_sensor_bme280":
            // Vented sensor lid, a humidity drop and a pressure wave.
            rect(4, 5, 18, 18, radius: 2)
            circle(13, 14, 2.2, width: 1.1)
            let drop = CGMutablePath()
            drop.move(to: pt(30, 3))
            drop.addCurve(to: pt(30, 16), control1: pt(38, 12), control2: pt(35, 16))
            drop.addCurve(to: pt(30, 3), control1: pt(25, 16), control2: pt(22, 12))
            stroke(drop, blue, width: 1.2)
            line([(25, 22), (28, 19.5), (31, 22), (34, 19.5), (37, 22)], width: 1)
            text("BME", 13, 28, size: 5.5)
        case "rotary_encoder_ec11":
            // A detented knob over its two quadrature channels.
            circle(20, 10, 7)
            line([(20, 10), (24, 5)], width: 1.8)
            line([(5, 23), (10, 23), (10, 19), (18, 19), (18, 23), (26, 23), (26, 19), (34, 19)], width: 1)
            line([(5, 29), (14, 29), (14, 25), (22, 25), (22, 29), (30, 29), (30, 25), (34, 25)], width: 1)
        case "hall_effect_sensor":
            // A horseshoe magnet approaching the switch.
            arc(10, 14, 7, 90, 270, width: 3)
            line([(10, 7), (14, 7)], red, width: 3)
            line([(10, 21), (14, 21)], blue, width: 3)
            for y in [CGFloat(11), 17] { line([(16, y), (20, y)], width: 0.9) }
            rect(22, 7, 14, 15, radius: 2)
            text("H", 29, 14.5, size: 8)
            line([(29, 22), (29, 29)], width: 1.2)
        case "current_sensor_ina219":
            // A shunt in the supply line, read differentially.
            line([(2, 7), (11, 7), (13, 4), (17, 10), (21, 4), (25, 10), (27, 7), (38, 7)], width: 1.2)
            line([(9, 7), (9, 14), (14, 14)], width: 1)
            line([(30, 7), (30, 14), (26, 14)], width: 1)
            line([(11, 14), (29, 14), (20, 29)], closed: true)
            text("I", 20, 19, size: 7)
        case "can_transceiver_mcp2551": transceiver("CAN")
        case "rs485_max485": transceiver("485")
        default:
            return false
        }
        return true
    }

    /// Two amplifiers sharing a package.
    private func dualOpAmp(_ number: String) {
        for y in [CGFloat(9), 23] {
            line([(12, y - 7), (27, y), (12, y + 7)], closed: true)
            line([(5, y - 3.5), (12, y - 3.5)], width: 1.1)
            line([(5, y + 3.5), (12, y + 3.5)], width: 1.1)
            line([(27, y), (32, y)], width: 1.2)
            minus(15.5, y - 3, ink, r: 1.5)
            plus(15.5, y + 3, ink, r: 1.5)
        }
        text(number, 32.5, 16, size: 5)
    }

    /// The arrow-shaped block of a data converter, pointing from digital to analog or back.
    private func converterBlock(outputOnRight: Bool) {
        if outputOnRight {
            line([(7, 4), (26, 4), (35, 16), (26, 28), (7, 28)], closed: true)
            line([(35, 16), (38.5, 16)])
            for y in [CGFloat(10), 22] { line([(2, y), (7, y)], width: 1.1) }
        } else {
            line([(33, 4), (14, 4), (5, 16), (14, 28), (33, 28)], closed: true)
            line([(1.5, 16), (5, 16)])
            for y in [CGFloat(10), 22] { line([(33, y), (38, y)], width: 1.1) }
        }
    }

    /// A bare switching regulator IC: its waveform, voltage step and part number.
    private func powerStage(_ number: String, stepsUp: Bool) {
        rect(6, 3, 28, 26, radius: 2)
        line([(1.5, 10), (6, 10)])
        line([(34, 10), (38.5, 10)])
        line([(1.5, 22), (6, 22)], width: 1.1)
        line([(34, 22), (38.5, 22)], width: 1.1)
        line([(10, 14), (13, 14), (13, 7), (18, 7), (18, 14), (22, 14)], width: 1.1)
        if stepsUp {
            arrow(28, 15, 28, 6, head: 4)
        } else {
            arrow(28, 6, 28, 15, head: 4)
        }
        text(number, 20, 22.5, size: 6.5)
    }

    /// Four switches around a motor.
    private func hBridge() {
        line([(9, 3), (31, 3)], width: 1.2)
        line([(9, 29), (31, 29)], width: 1.2)
        for x in [CGFloat(9), 31] {
            line([(x, 3), (x, 7)], width: 1.2)
            line([(x, 7), (x + 3.5, 11.5)], width: 1.4)
            line([(x, 12), (x, 20)], width: 1.2)
            line([(x, 20), (x + 3.5, 24.5)], width: 1.4)
            line([(x, 25), (x, 29)], width: 1.2)
        }
        line([(9, 16), (14.5, 16)], width: 1.2)
        line([(25.5, 16), (31, 16)], width: 1.2)
        circle(20, 16, 5.5, width: 1.3)
        text("M", 20, 16.2, size: 7)
    }

    /// A bus transceiver: driver and receiver sharing a differential pair.
    private func transceiver(_ bus: String) {
        line([(15, 3), (27, 9), (15, 15)], closed: true)
        line([(27, 17), (15, 23), (27, 29)], closed: true)
        line([(3, 9), (15, 9)], width: 1.2)
        line([(3, 23), (15, 23)], width: 1.2)
        line([(27, 9), (37, 9)], width: 1.2)
        line([(30, 13), (37, 13)], width: 1.2)
        circle(28.8, 12, 1.4, width: 1)
        line([(33, 9), (33, 20), (27, 20)], width: 0.9)
        line([(36, 13), (36, 26), (27, 26)], width: 0.9)
        text(bus, 8, 16.2, size: 5.5)
    }

    private func jfet(pChannel: Bool) {
        // Depletion mode: one unbroken channel, with the arrow on the gate.
        line([(19, 6), (19, 26)], width: 2.4)
        line([(19, 9), (28, 9), (28, 2)])
        line([(19, 23), (28, 23), (28, 30)])
        line([(4, 21), (19, 21)])
        if pChannel {
            arrow(17.5, 21, 9, 21, head: 5)
        } else {
            arrow(9, 21, 17.5, 21, head: 5)
        }
        text(pChannel ? "P" : "N", 34, 16, size: 7)
    }

    /// Switching regulator: an inductor over the part's name, with the direction of the voltage step.
    private func converter(_ name: String, stepsUp: Bool) {
        rect(7, 4, 26, 24, radius: 2)
        line([(2, 11), (7, 11)])
        line([(33, 11), (38, 11)])
        line([(2, 23), (7, 23)], width: 1.1)
        line([(33, 23), (38, 23)], width: 1.1)
        for x in [CGFloat(15), 20, 25] { arc(x, 11, 2.5, 180, 360, width: 1.3) }
        if stepsUp {
            arrow(20, 19.5, 20, 13, head: 3.5)
        } else {
            arrow(20, 13, 20, 19.5, head: 3.5)
        }
        text(name, 20, 24, size: 5.5)
    }

    private func component(typeID: String, kind: SymbolKind) {
        if distinctPart(typeID) { return }
        switch kind {
        // MARK: Power
        case .voltageSource:
            leads(9, 31)
            circle(20, 16, 11)
            plus(25.5, 16, r: 2.6)
            minus(14.5, 16, r: 2.6)
            arrow(12, 28, 29, 4, head: 4)
        case .battery9V:
            cells(2)
            text("9V", 20, 28, size: 6.5)
        case .batteryPackAA:
            cells(3)
            text("AA", 20, 28.5, size: 5.5)
        case .coinCell:
            cells(1)
            circle(20, 16, 11.5, width: 1)
            text("3V", 33, 26, size: 6)
        case .lipoPack:
            cells(2)
            text("LiPo", 20, 28.5, size: 5.5)
        case .usbPower:
            line([(9, 27), (31, 27)], width: 0.8)
            line([(20, 27), (20, 14)])
            circle(20, 11, 3, red)
            text("+5V", 20, 4.5, size: 7, red)
            text("USB", 9, 18, size: 5)
        case .ground:
            line([(20, 4), (20, 16)])
            ground(20, 16)
        case .barrelJack:
            circle(14, 16, 9)
            dot(14, 16, 3)
            line([(14, 16), (37, 16)], width: 1.3)
            line([(14, 25), (37, 25)])
            plus(31, 10)
            minus(31, 29.5)
        case .solarCell:
            leads(17, 23)
            line([(17, 11.5), (17, 20.5)], width: 2.2)
            line([(23, 9), (23, 25)])
            circle(20, 17, 11, width: 1)
            lightIn(-4)
            plus(33, 10)
        case .functionGenerator:
            leads(9, 31)
            circle(20, 16, 11)
            let wave = CGMutablePath()
            wave.move(to: pt(13, 16))
            wave.addCurve(to: pt(20, 16), control1: pt(15, 8), control2: pt(18, 8))
            wave.addCurve(to: pt(27, 16), control1: pt(22, 24), control2: pt(25, 24))
            stroke(wave)
        case .clockGenerator:
            line([(4, 22), (9, 22), (9, 10), (15, 10), (15, 22), (21, 22), (21, 10), (27, 10), (27, 22), (33, 22), (33, 16), (36, 16)])
            text("CLK", 20, 27.5, size: 5.5)
        case .lm7805, .ams1117:
            rect(10, 6, 20, 14, radius: 2)
            line([(3, 13), (10, 13)])
            line([(30, 13), (37, 13)])
            line([(20, 20), (20, 23)])
            ground(20, 23)
            text(kind == .lm7805 ? "5V" : "3V3", 20, 13, size: 7.5)

        // MARK: Passives
        case .resistor:
            zigzag()
        case .potentiometer:
            zigzag(y: 21, amplitude: 4.5)
            arrow(20, 4, 20, 15.5, head: 5)
            line([(20, 4), (37, 4)])
        case .slidePotentiometer:
            zigzag(y: 20, amplitude: 4)
            arrow(25, 8, 25, 15, head: 5)
            line([(8, 6), (32, 6)], width: 1)
            line([(25, 3), (25, 9)], width: 3)
        case .photoresistor:
            zigzag(y: 21, amplitude: 4.5)
            lightIn(4)
        case .thermistor:
            zigzag()
            line([(8, 27), (13, 27), (29, 5)], width: 1.3)
            text("−t°", 32, 26, size: 6.5)
        case .capacitorCeramic:
            leads(17, 23)
            line([(17, 7), (17, 25)], width: 2)
            line([(23, 7), (23, 25)], width: 2)
        case .capacitorElectrolytic:
            leads(17, 23)
            line([(17, 7), (17, 25)], width: 2)
            arc(32, 16, 10, 128, 232, width: 2)
            plus(10, 9)
        case .inductor:
            leads(8, 32)
            for x in [CGFloat(11), 17, 23, 29] { arc(x, 16, 3, 180, 360, width: 1.7) }
        case .fuse:
            leads(9, 31)
            rect(9, 10, 22, 12, radius: 2)
            let s = CGMutablePath()
            s.move(to: pt(9, 16))
            s.addCurve(to: pt(20, 16), control1: pt(12, 10), control2: pt(17, 10))
            s.addCurve(to: pt(31, 16), control1: pt(23, 22), control2: pt(28, 22))
            stroke(s, width: 1.3)
        case .crystal:
            leads(12, 28)
            line([(12, 8), (12, 24)], width: 2)
            line([(28, 8), (28, 24)], width: 2)
            rect(16, 6, 8, 20, radius: 0.5)

        // MARK: Diodes and LEDs
        case .diode:
            diode()
        case .zenerDiode:
            diode(cathode: .zener)
        case .led:
            let light = ledColor(typeID)
            diode(y: 21, color: light)
            arrow(18, 13, 24, 5, light, head: 4.5, width: 1.7)
            arrow(25, 15, 31, 7, light, head: 4.5, width: 1.7)
        case .rgbLed:
            diode(y: 21)
            arrow(10, 14, 14, 4, red, head: 4, width: 1.6)
            arrow(19, 13, 23, 3, green, head: 4, width: 1.6)
            arrow(28, 14, 32, 4, blue, head: 4, width: 1.6)
        case .bridgeRectifier:
            let corners: [(CGFloat, CGFloat)] = [(20, 3), (33, 16), (20, 29), (7, 16)]
            line(corners, closed: true)
            // Four diodes, all pointing towards the positive (right) corner.
            func arm(_ from: (CGFloat, CGFloat), _ to: (CGFloat, CGFloat)) {
                let mx = (from.0 + to.0) / 2, my = (from.1 + to.1) / 2
                let dx = (to.0 - from.0) / 18.4, dy = (to.1 - from.1) / 18.4
                solid([
                    (mx + dx * 3.5, my + dy * 3.5),
                    (mx - dx * 3 - dy * 3.5, my - dy * 3 + dx * 3.5),
                    (mx - dx * 3 + dy * 3.5, my - dy * 3 - dx * 3.5),
                ])
                line([(mx + dx * 3.5 - dy * 3.8, my + dy * 3.5 + dx * 3.8), (mx + dx * 3.5 + dy * 3.8, my + dy * 3.5 - dx * 3.8)])
            }
            arm(corners[3], corners[0])
            arm(corners[0], corners[1])
            arm(corners[3], corners[2])
            arm(corners[2], corners[1])
            plus(36, 16)
            minus(4, 16)
        case .ledBarGraph:
            for index in 0..<5 {
                let x = 7 + CGFloat(index) * 6.5
                rect(x - 2, 7, 4, 18, radius: 0.5, width: 1.1)
                if index < 3 {
                    fill(CGPath(rect: CGRect(x: x - 2, y: 7, width: 4, height: 18), transform: nil), green)
                }
            }
        case .neoPixelStrip:
            line([(2, 16), (38, 16)], width: 1)
            for (x, color) in [(CGFloat(9), red), (20, green), (31, blue)] {
                rect(x - 4.5, 11.5, 9, 9, radius: 1.5, width: 1.2)
                dot(x, 16, 2.6, color)
            }
            arrow(12, 26, 28, 26, head: 4)

        // MARK: Switches and input
        case .switchSPST:
            line([(3, 20), (11, 20)])
            line([(29, 20), (37, 20)])
            circle(12.5, 20, 2)
            circle(27.5, 20, 2)
            line([(14, 19), (27, 9)], width: 1.7)
        case .pushbutton:
            line([(3, 22), (10, 22)])
            line([(30, 22), (37, 22)])
            circle(12, 22, 2)
            circle(28, 22, 2)
            line([(9, 15), (31, 15)], width: 1.8)
            line([(20, 15), (20, 7)])
            line([(15, 7), (25, 7)], width: 2.2)
        case .switchSPDT:
            line([(3, 16), (10, 16)])
            circle(12, 16, 2)
            circle(28, 7, 2)
            circle(28, 25, 2)
            line([(30, 7), (37, 7)])
            line([(30, 25), (37, 25)])
            line([(14, 15), (27, 8)], width: 1.7)
        case .dipSwitch4:
            rect(5, 6, 30, 20, radius: 2)
            for index in 0..<4 {
                let x = 9 + CGFloat(index) * 7.33
                rect(x - 2.2, 10, 4.4, 12, radius: 0.5, width: 1)
                let on = index == 0 || index == 2
                fill(CGPath(rect: CGRect(x: x - 2.2, y: on ? 10 : 16, width: 4.4, height: 6), transform: nil))
                line([(x, 2.5), (x, 6)], width: 1.2)
                line([(x, 26), (x, 29.5)], width: 1.2)
            }
        case .rotaryEncoder:
            circle(20, 16, 8)
            line([(20, 16), (20, 9)], width: 1.8)
            arc(20, 16, 12, 130, 240)
            arc(20, 16, 12, 300, 410)
            arrow(12.9, 6.6, 15.5, 5, head: 4)
            arrow(27.1, 25.4, 24.5, 27, head: 4)
        case .joystick:
            circle(20, 16, 6.5)
            dot(20, 16, 2.5)
            arrow(20, 8.5, 20, 2, head: 4)
            arrow(20, 23.5, 20, 30, head: 4)
            arrow(12.5, 16, 5, 16, head: 4)
            arrow(27.5, 16, 35, 16, head: 4)
        case .pirSensor:
            // Fresnel dome over its base, with incoming heat.
            arc(15, 23, 10, 180, 360)
            line([(3, 23), (27, 23)], width: 1.8)
            line([(15, 13), (15, 23)], width: 0.8)
            arc(15, 23, 5.5, 180, 360, width: 0.8)
            for r in [CGFloat(5), 9, 13] { arc(36, 11, r, 145, 205, width: 1.2) }
            text("PIR", 15, 28, size: 5.5)
        case .ultrasonicSensor:
            circle(9, 14, 5.5)
            circle(31, 14, 5.5)
            dot(9, 14, 1.8)
            dot(31, 14, 1.8)
            for r in [CGFloat(3), 6] {
                arc(16, 14, r, -50, 50, width: 1.2)
            }
            text("HC-SR04", 20, 26.5, size: 5.5)
        case .hallSensor:
            rect(17, 6, 14, 16, radius: 2)
            for y in [CGFloat(10), 16] { arrow(4, y, 17, y, head: 4) }
            line([(21, 22), (21, 29)], width: 1.2)
            line([(27, 22), (27, 29)], width: 1.2)
            text("H", 24, 14.5, size: 8)
            text("B", 9, 24, size: 6.5)

        // MARK: Semiconductors
        case .npnTransistor:
            bjt(npn: true)
        case .pnpTransistor:
            bjt(npn: false)
        case .nMosfet:
            mosfet()
        case .pMosfet:
            mosfet(isPChannel: true)
        case .pc817:
            rect(3, 3, 34, 26, radius: 3, width: 1)
            line([(11, 6), (11, 12)])
            solid([(7, 12), (15, 12), (11, 19)])
            line([(7, 19.5), (15, 19.5)])
            line([(11, 19.5), (11, 26)])
            arrow(17, 12, 23, 14, head: 3.5)
            arrow(17, 18, 23, 20, head: 3.5)
            line([(26, 10), (26, 22)], width: 2)
            line([(26, 13), (32, 8), (32, 5)])
            line([(26, 19), (32, 24), (32, 27)])
            arrow(27, 20, 31.5, 23.6, head: 4.5)
        case .opAmp, .lm358, .lm339, .lm386:
            line([(10, 3), (32, 16), (10, 29)], closed: true)
            line([(3, 10), (10, 10)])
            line([(3, 22), (10, 22)])
            line([(32, 16), (37, 16)])
            minus(14, 10, ink)
            plus(14, 22, ink)
            let tag = kind == .lm358 ? "358" : kind == .lm339 ? "339" : kind == .lm386 ? "386" : nil
            if let tag { text(tag, 21, 16.3, size: 5.5) }
            if kind == .lm339 { text("CMP", 31, 27, size: 5.5) }
            if kind == .lm358 { text("×2", 31, 27, size: 5.5) }
            if kind == .lm386 { arc(31, 25, 2.5, -55, 55, width: 1); arc(31, 25, 5.5, -55, 55, width: 1) }
        case .timer555:
            chip("555")
        case .ic74HC00: gate(.nand, number: "74HC00")
        case .ic74HC02: gate(.nor, number: "74HC02")
        case .ic74HC04: gate(.not, number: "74HC04")
        case .ic74HC08: gate(.and, number: "74HC08")
        case .ic74HC14: gate(.schmitt, number: "74HC14")
        case .ic74HC32: gate(.or, number: "74HC32")
        case .ic74HC86: gate(.xor, number: "74HC86")
        case .ic74HC74: chip("D-FF", footnote: "74")
        case .ic74HC595: chip("SR", footnote: "595")
        case .ic74HC161: chip("CTR", footnote: "161")
        case .ic74HC138: chip("DEC", footnote: "3:8")
        case .cd4511: chip("BCD", footnote: "7SEG")
        case .cd4017: chip("CTR", footnote: "÷10")
        case .l293d: chip("H-BR", pins: 5, footnote: "293")
        case .levelShifter:
            chip("LVL", footnote: "3↔5")
        case .customIC:
            chip("IC", pins: 4)
        case .tmp36:
            // TO-92 body with a thermometer.
            arc(16, 15, 11, 180, 360)
            line([(5, 15), (5, 21), (27, 21), (27, 15)])
            for x in [CGFloat(9), 16, 23] { line([(x, 21), (x, 29)], width: 1.2) }
            text("TMP", 16, 14, size: 6)
            line([(33, 5), (33, 19)], width: 2.2)
            dot(33, 22, 3.2)

        // MARK: Power and interface pack
        case .lm317:
            regulator("ADJ")
            text("317", 20, 13, size: 7.5)
        case .schottkyDiode:
            diode(cathode: .schottky)
        case .tl431:
            // Shunt reference: a zener with its REF terminal.
            diode(cathode: .zener)
            line([(19.5, 19), (19.5, 29)], width: 1.3)
            text("REF", 30, 27, size: 5.5)
        case .acs712:
            // Current path with a Hall element reading it.
            line([(3, 7), (11, 7), (11, 25), (3, 25)])
            arrow(11, 11, 11, 21, head: 4)
            rect(17, 6, 18, 20, radius: 2)
            text("712", 26, 12.5, size: 6.5)
            text("I→V", 26, 20, size: 5.5)
        case .ic74HC4051: chip("MUX", footnote: "8:1")
        case .ic74HC165: chip("SR", footnote: "165")
        case .irLED:
            diode(y: 21)
            arrow(18, 13, 24, 5, red, head: 4.5, width: 1.7)
            arrow(25, 15, 31, 7, red, head: 4.5, width: 1.7)
            text("IR", 8, 7, size: 6.5)
        case .irPhotodiode:
            diode(y: 21)
            lightIn(4)
            text("IR", 33, 7, size: 6.5)
        case .eeprom24LC256: chip("ROM", footnote: "I²C")
        case .ds3231:
            rect(5, 3, 30, 26, radius: 3)
            circle(20, 13, 7.5, width: 1.2)
            line([(20, 8), (20, 13), (24, 15)], width: 1.3)
            text("RTC", 20, 25, size: 6)

        // MARK: Boards
        case .raspberryPiHeader: board("PI 4", sub: "GPIO")
        case .raspberryPiPico: board("PICO", sub: "MCU")
        case .arduinoUno: board("UNO", sub: "ARDUINO")
        case .esp32DevKit: board("ESP32", sub: "Wi-Fi MCU")

        // MARK: Outputs and probes
        case .sevenSegment:
            rect(10, 2, 20, 28, radius: 2, width: 1)
            digit(x: 14.5, y: 6, w: 10, h: 20, lit: [true, true, true, true, true, true, true], width: 2.2)
            dot(27.2, 26.5, 1.3)
        case .quadSevenSegment:
            rect(2, 7, 36, 18, radius: 2, width: 1)
            for index in 0..<4 {
                digit(x: 5.5 + CGFloat(index) * 8.5, y: 10.5, w: 4.5, h: 11, lit: Array(repeating: true, count: 7), width: 1.2)
            }
            dot(20, 29, 0.8)
        case .lcd1602:
            rect(2, 6, 36, 20, radius: 2)
            rect(5, 9.5, 30, 13, radius: 1, width: 0.8)
            for row in 0..<2 {
                for column in 0..<8 {
                    fill(CGPath(rect: CGRect(x: 6.8 + CGFloat(column) * 3.4, y: 11 + CGFloat(row) * 5.6, width: 2.4, height: 4.2), transform: nil), ink.withAlphaComponent(column < 6 - row * 2 ? 0.95 : 0.25))
                }
            }
            text("16×2", 20, 29.3, size: 4.5)
        case .oledDisplay:
            rect(5, 3, 30, 26, radius: 2)
            rect(8, 9, 24, 16, radius: 0.5, width: 0.8)
            for x in [CGFloat(15), 18.3, 21.6, 25] { dot(x, 6, 0.9) }
            text("OLED", 20, 14.5, size: 6.5)
            line([(11, 21.5), (15, 21.5), (18, 18.5), (21, 23), (24, 20), (29, 20)], width: 1)
        case .buzzer:
            line([(3, 11), (10, 11)])
            line([(3, 21), (10, 21)])
            let dome = CGMutablePath()
            dome.move(to: pt(10, 6))
            dome.addLine(to: pt(10, 26))
            dome.addCurve(to: pt(10, 6), control1: pt(28, 26), control2: pt(28, 6))
            stroke(dome)
            arc(21, 16, 7, -45, 45, width: 1.3)
            arc(21, 16, 12, -45, 45, width: 1.3)
            plus(6, 5.5)
        case .speaker:
            line([(3, 12), (9, 12)])
            line([(3, 20), (9, 20)])
            rect(9, 10, 6, 12, radius: 0.5)
            line([(15, 10), (24, 3), (24, 29), (15, 22)])
            arc(23, 16, 6, -48, 48, width: 1.3)
            arc(23, 16, 11, -48, 48, width: 1.3)
        case .dcMotor:
            leads(10, 30)
            circle(20, 16, 10)
            text("M", 20, 16.2, size: 11)
        case .servoMotor:
            rect(4, 11, 24, 17, radius: 2)
            circle(12, 11, 4)
            line([(12, 11), (23, 3)], width: 2.4)
            arc(12, 11, 12, -62, -12, width: 1)
            text("SERVO", 16, 21, size: 5.5)
            for y in [CGFloat(16), 20, 24] { line([(28, y), (36, y)], width: 1.1) }
        case .stepperMotor:
            circle(24, 17, 9)
            text("M", 24, 17.2, size: 9)
            // Two coil phases.
            for y in [CGFloat(9), 15, 21] { arc(8, y, 3, 90, 270, width: 1.3) }
            line([(8, 6), (15, 6), (18, 10)], width: 1.2)
            line([(8, 24), (15, 24), (17, 22)], width: 1.2)
            text("STEP", 24, 4, size: 5)
        case .relaySPDT:
            rect(5, 9, 10, 14, radius: 1)
            line([(5, 20), (15, 12)], width: 1.1)
            line([(10, 3), (10, 9)])
            line([(10, 23), (10, 29)])
            line([(15, 16), (22, 16)], width: 0.8)
            dot(26, 27, 2)
            dot(23, 7, 2)
            dot(34, 7, 2)
            line([(26, 27), (23.5, 10)], width: 1.7)
            line([(23, 7), (23, 2)])
            line([(34, 7), (34, 2)])
        case .solidStateRelay:
            rect(4, 4, 32, 24, radius: 2, width: 1.1)
            solid([(8, 12), (14, 12), (11, 18)])
            line([(8, 18.5), (14, 18.5)])
            line([(11, 7), (11, 25)], width: 1)
            arrow(15, 14, 21, 14, head: 3)
            arrow(15, 19, 21, 19, head: 3)
            circle(27, 10, 1.8)
            circle(27, 22, 1.8)
            line([(27, 20), (32, 11)], width: 1.6)
            text("SSR", 20, 7.5, size: 4.5)
        case .transformer:
            for y in [CGFloat(8), 14, 20] {
                arc(12, y + 2, 3, 270, 450, width: 1.5)
                arc(28, y + 2, 3, 90, 270, width: 1.5)
            }
            line([(3, 7), (12, 7)])
            line([(3, 25), (12, 25)])
            line([(28, 7), (37, 7)])
            line([(28, 25), (37, 25)])
            line([(18.5, 6), (18.5, 26)], width: 1.3)
            line([(21.5, 6), (21.5, 26)], width: 1.3)
        case .electretMicrophone:
            circle(19, 16, 10)
            line([(29, 5), (29, 27)], width: 2)
            line([(29, 11), (37, 11)])
            line([(29, 21), (37, 21)])
            arc(1, 16, 4, -50, 50, width: 1.2)
            arc(1, 16, 7.5, -50, 50, width: 1.2)
        case .voltmeter:
            meter("V")
            plus(33, 9)
            minus(7, 9)
        case .ammeter:
            meter("A")
            plus(33, 9)
            minus(7, 9)
        case .oscilloscopeProbe:
            // Probe tip touching a node, and its trace.
            line([(5, 28), (10, 23)], width: 1)
            line([(10, 23), (18, 15)], width: 4)
            dot(4.5, 28.5, 1.8)
            rect(17, 3, 20, 16, radius: 2, width: 1.2)
            line([(20, 11), (23, 6.5), (27, 15.5), (31, 6.5), (34, 11)], width: 1.3)
        case .logicProbe:
            line([(3, 16), (9, 16)])
            dot(4, 16, 1.8)
            line([(9, 16), (15, 8), (36, 8), (36, 24), (15, 24)], closed: true)
            text("H/L", 25, 16.3, size: 8)
        }
    }

    private func meter(_ letter: String) {
        leads(10, 30)
        circle(20, 16, 10)
        text(letter, 20, 16.2, size: 11)
    }

    /// Segments a–g of one digit.
    private func digit(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, lit: [Bool], width: CGFloat) {
        let mid = y + h / 2
        let segments: [[(CGFloat, CGFloat)]] = [
            [(x, y), (x + w, y)],
            [(x + w, y), (x + w, mid)],
            [(x + w, mid), (x + w, y + h)],
            [(x, y + h), (x + w, y + h)],
            [(x, mid), (x, y + h)],
            [(x, y), (x, mid)],
            [(x, mid), (x + w, mid)],
        ]
        for (segment, on) in zip(segments, lit) where on { line(segment, width: width) }
    }

    private func ledColor(_ typeID: String) -> UIColor {
        switch typeID {
        case "led_red": return red
        case "led_green": return green
        case "led_blue": return blue
        case "led_yellow": return yellow
        default: return ink  // White light reads as plain ink.
        }
    }
}
