import CircuitCanvas
import CircuitCore
import SwiftUI

enum SettingsPalette {
    /// Xcode Blue, `#007AFF`.
    static let accent = Color(red: 0, green: 122 / 255, blue: 1)
}

/// A grid of preview cards, one per choice, with a blue ring on the selected one.
struct VisualPicker<Value: Hashable, Thumbnail: View>: View {
    let values: [Value]
    @Binding var selection: Value
    let columns: Int
    let title: (Value) -> String
    @ViewBuilder let thumbnail: (Value) -> Thumbnail

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 12) {
            ForEach(values, id: \.self) { value in
                card(value)
            }
        }
    }

    private func card(_ value: Value) -> some View {
        let isSelected = value == selection
        return Button {
            selection = value
        } label: {
            VStack(spacing: 6) {
                thumbnail(value)
                    .frame(height: 70)
                    .frame(maxWidth: .infinity)
                    .clipShape(.rect(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(.primary.opacity(0.14), lineWidth: 1)
                    }
                    .padding(3)
                    .overlay {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(isSelected ? SettingsPalette.accent : .clear, lineWidth: 2.5)
                    }
                Text(title(value))
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title(value))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Drawing Helpers

private extension GraphicsContext {
    func dot(_ center: CGPoint, radius: CGFloat, _ color: Color) {
        fill(
            Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
            with: .color(color)
        )
    }

    func line(_ points: [CGPoint], _ color: Color, width: CGFloat) {
        var path = Path()
        path.addLines(points)
        stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    func gridLines(_ size: CGSize, spacing: CGFloat, _ color: Color, width: CGFloat) {
        for x in stride(from: spacing / 2, to: size.width, by: spacing) {
            line([CGPoint(x: x, y: 0), CGPoint(x: x, y: size.height)], color, width: width)
        }
        for y in stride(from: spacing / 2, to: size.height, by: spacing) {
            line([CGPoint(x: 0, y: y), CGPoint(x: size.width, y: y)], color, width: width)
        }
    }

    func background(_ size: CGSize, _ color: Color) {
        fill(Path(CGRect(origin: .zero, size: size)), with: .color(color))
    }
}

// MARK: - Canvas Theme

struct ThemeThumbnail: View {
    let theme: CanvasTheme

    var body: some View {
        Canvas { context, size in
            context.background(size, Color(cgColor: theme.canvasBackground))
            context.gridLines(size, spacing: 11, Color(cgColor: theme.gridMinorLine), width: 0.8)

            let wire: CGColor = switch theme.themePreset {
            case .xcodeBlue, .oscilloscopePhosphor: theme.color(for: .green)
            case .midnightBlueprint: theme.electricCyan
            case .warmLabPaper: theme.color(for: .red)
            case .retroPCB: theme.warningAmber
            case .monochrome: theme.textPrimary
            }
            let start = CGPoint(x: size.width * 0.16, y: size.height * 0.68)
            let end = CGPoint(x: size.width * 0.78, y: size.height * 0.3)
            let middle = size.width * 0.47
            context.line(
                [start, CGPoint(x: middle, y: start.y), CGPoint(x: middle, y: end.y), end],
                Color(cgColor: wire), width: 2.4
            )
            context.dot(start, radius: 3.2, Color(cgColor: wire))
            context.dot(end, radius: 3.2, Color(cgColor: wire))

            // The accent, as the selection ring around a pin.
            context.stroke(
                Path(ellipseIn: CGRect(x: end.x - 7, y: end.y - 7, width: 14, height: 14)),
                with: .color(Color(cgColor: theme.accentBlue)), lineWidth: 1.8
            )
            context.draw(
                Text("R1  220 Ω")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color(cgColor: theme.textPrimary)),
                at: CGPoint(x: size.width * 0.72, y: size.height * 0.8)
            )
        }
    }
}

// MARK: - Interface Appearance

struct InterfaceThumbnail: View {
    let choice: ThemeChoice

    var body: some View {
        Canvas { context, size in
            switch choice {
            case .light: window(context, size, dark: false)
            case .dark: window(context, size, dark: true)
            case .system:
                window(context, size, dark: false)
                var half = context
                half.clip(to: Path(CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height)))
                window(half, size, dark: true)
                context.line(
                    [CGPoint(x: size.width / 2, y: 0), CGPoint(x: size.width / 2, y: size.height)],
                    .gray, width: 1
                )
            }
        }
    }

    /// A miniature app window on a desktop.
    private func window(_ context: GraphicsContext, _ size: CGSize, dark: Bool) {
        context.background(size, dark ? Color(white: 0.28) : Color(white: 0.80))
        let frame = CGRect(x: 14, y: 11, width: size.width - 28, height: size.height)
        let shape = Path(roundedRect: frame, cornerRadius: 6)
        context.fill(shape, with: .color(dark ? Color(white: 0.13) : .white))
        context.stroke(shape, with: .color(dark ? Color(white: 0.45) : Color(white: 0.62)), lineWidth: 1)

        let sidebar = CGRect(x: frame.minX + 3, y: frame.minY + 3, width: frame.width * 0.28, height: size.height)
        context.fill(Path(roundedRect: sidebar, cornerRadius: 4), with: .color(dark ? Color(white: 0.21) : Color(white: 0.92)))
        for (index, color) in [Color.red, .yellow, .green].enumerated() {
            context.dot(CGPoint(x: frame.minX + 9 + CGFloat(index) * 7, y: frame.minY + 9), radius: 2.3, color)
        }

        let left = sidebar.maxX + 8
        let width = frame.maxX - left - 8
        let ink = dark ? Color(white: 0.42) : Color(white: 0.78)
        for (index, fraction) in [0.7, 1.0, 0.85].enumerated() {
            let bar = CGRect(x: left, y: frame.minY + 10 + CGFloat(index) * 11, width: width * fraction, height: 5)
            context.fill(Path(roundedRect: bar, cornerRadius: 2.5), with: .color(ink))
        }
        let button = CGRect(x: frame.maxX - 30, y: size.height - 14, width: 22, height: 7)
        context.fill(Path(roundedRect: button, cornerRadius: 3.5), with: .color(SettingsPalette.accent))
    }
}

// MARK: - Breadboard Finish

struct FinishThumbnail: View {
    let finish: String

    private var colors: (body: Color, hole: Color, desk: Color) {
        switch finish {
        case "Slate Dark":
            (Color(red: 0.20, green: 0.23, blue: 0.27), Color(white: 0.04), Color(white: 0.5).opacity(0.18))
        case "Translucent Blue":
            (Color(red: 0.36, green: 0.66, blue: 0.96).opacity(0.55), Color(red: 0.03, green: 0.22, blue: 0.45), Color(white: 0.5).opacity(0.18))
        default:
            (Color(red: 0.95, green: 0.93, blue: 0.86), Color(white: 0.32), Color(white: 0.5).opacity(0.18))
        }
    }

    var body: some View {
        Canvas { context, size in
            let colors = colors
            context.background(size, colors.desk)
            let board = CGRect(x: 7, y: 6, width: size.width - 14, height: size.height - 12)
            context.fill(Path(roundedRect: board, cornerRadius: 5), with: .color(colors.body))

            let columns = Array(stride(from: board.minX + 9, through: board.maxX - 8, by: 8))
            func holes(_ y: CGFloat) {
                for x in columns {
                    context.fill(Path(CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3)), with: .color(colors.hole))
                }
            }
            func rail(_ y: CGFloat, _ color: Color) {
                context.line([CGPoint(x: board.minX + 6, y: y), CGPoint(x: board.maxX - 6, y: y)], color, width: 1.4)
            }

            rail(board.minY + 4, .blue)
            holes(board.minY + 9)
            rail(board.minY + 14, .red)
            for row in 0..<2 {
                holes(board.minY + 21 + CGFloat(row) * 6)
                holes(board.maxY - 21 - CGFloat(row) * 6)
            }
            rail(board.maxY - 14, .blue)
            holes(board.maxY - 9)
            rail(board.maxY - 4, .red)
        }
    }
}

// MARK: - Grid Style

struct GridThumbnail: View {
    let style: CanvasGridStyle
    let theme: CanvasTheme

    var body: some View {
        Canvas { context, size in
            context.background(size, Color(cgColor: theme.canvasBackground))
            let spacing: CGFloat = 11
            let minor = Color(cgColor: theme.gridMinorLine)
            let major = Color(cgColor: theme.gridMajorLine)
            let points = stride(from: spacing / 2, to: size.width, by: spacing).enumerated().flatMap { column, x in
                stride(from: spacing / 2, to: size.height, by: spacing).enumerated().map { row, y in
                    (point: CGPoint(x: x, y: y), isMajor: column % 4 == 1 && row % 4 == 1)
                }
            }

            switch style {
            case .dots:
                for item in points {
                    context.dot(item.point, radius: item.isMajor ? 2 : 1.1, Color(cgColor: theme.gridDot))
                }
            case .blueprintLines:
                context.gridLines(size, spacing: spacing, minor, width: 0.8)
                context.gridLines(size, spacing: spacing * 4, major, width: 1.2)
            case .crosshairs:
                for item in points {
                    let arm: CGFloat = item.isMajor ? 4.2 : 2
                    let color = item.isMajor ? major : minor
                    let p = item.point
                    context.line([CGPoint(x: p.x - arm, y: p.y), CGPoint(x: p.x + arm, y: p.y)], color, width: 1)
                    context.line([CGPoint(x: p.x, y: p.y - arm), CGPoint(x: p.x, y: p.y + arm)], color, width: 1)
                }
            case .hidden:
                break
            }
        }
    }
}

// MARK: - Crosshair Style

struct CrosshairThumbnail: View {
    let mode: CanvasCrosshairMode
    let theme: CanvasTheme

    var body: some View {
        Canvas { context, size in
            context.background(size, Color(cgColor: theme.canvasBackground))
            context.gridLines(size, spacing: 11, Color(cgColor: theme.gridMinorLine), width: 0.6)

            let cursor = CGPoint(x: size.width * 0.54, y: size.height * 0.48)
            let accent = Color(cgColor: theme.accentBlue)

            switch mode {
            case .off:
                break
            case .centered:
                let arm: CGFloat = 15
                let gap: CGFloat = 4.5
                let guide = accent.opacity(0.8)
                context.line([CGPoint(x: cursor.x - arm, y: cursor.y), CGPoint(x: cursor.x - gap, y: cursor.y)], guide, width: 1.4)
                context.line([CGPoint(x: cursor.x + gap, y: cursor.y), CGPoint(x: cursor.x + arm, y: cursor.y)], guide, width: 1.4)
                context.line([CGPoint(x: cursor.x, y: cursor.y - arm), CGPoint(x: cursor.x, y: cursor.y - gap)], guide, width: 1.4)
                context.line([CGPoint(x: cursor.x, y: cursor.y + gap), CGPoint(x: cursor.x, y: cursor.y + arm)], guide, width: 1.4)
            case .full:
                let guide = accent.opacity(0.7)
                var horizontal = Path()
                horizontal.move(to: CGPoint(x: 0, y: cursor.y))
                horizontal.addLine(to: CGPoint(x: size.width, y: cursor.y))
                var vertical = Path()
                vertical.move(to: CGPoint(x: cursor.x, y: 0))
                vertical.addLine(to: CGPoint(x: cursor.x, y: size.height))
                let dashed = StrokeStyle(lineWidth: 1.2, dash: [4, 3])
                context.stroke(horizontal, with: .color(guide), style: dashed)
                context.stroke(vertical, with: .color(guide), style: dashed)
            }

            context.dot(cursor, radius: 5.5, accent.opacity(0.22))
            context.dot(cursor, radius: 2.8, accent)
        }
    }
}

// MARK: - Wire Routing

struct WireThumbnail: View {
    let style: WireRoutingStyle
    let theme: CanvasTheme
    let color: WireColor
    let thickness: Double

    /// Exaggerates the 1.5–4.5 pt stroke range (to 1–8 pt) so each step shows at thumbnail size.
    private var previewWidth: CGFloat { max(1, 1 + (thickness - 1.5) * 7 / 3) }

    var body: some View {
        Canvas { context, size in
            context.background(size, Color(cgColor: theme.canvasBackground))
            context.gridLines(size, spacing: 11, Color(cgColor: theme.gridMinorLine), width: 0.6)

            let start = CGPoint(x: size.width * 0.18, y: size.height * 0.74)
            let end = CGPoint(x: size.width * 0.82, y: size.height * (style == .jumperCurved ? 0.6 : 0.26))
            var path = Path()
            path.move(to: start)
            switch style {
            case .orthogonal:
                let x = (start.x + end.x) / 2
                path.addArc(tangent1End: CGPoint(x: x, y: start.y), tangent2End: CGPoint(x: x, y: end.y), radius: 5)
                path.addArc(tangent1End: CGPoint(x: x, y: end.y), tangent2End: end, radius: 5)
                path.addLine(to: end)
            case .jumperCurved:
                path.addQuadCurve(to: end, control: CGPoint(x: (start.x + end.x) / 2, y: size.height * -0.08))
            case .straight:
                path.addLine(to: end)
            }

            let wire = Color(cgColor: theme.color(for: color))
            context.stroke(
                path, with: .color(wire),
                style: StrokeStyle(lineWidth: previewWidth, lineCap: .round, lineJoin: .round)
            )
            for pin in [start, end] {
                context.dot(pin, radius: max(4.5, previewWidth / 2 + 2), Color(cgColor: theme.textPrimary))
                context.dot(pin, radius: max(2.5, previewWidth / 2), wire)
            }
        }
    }
}

// MARK: - Component Rendering

struct RenderStyleThumbnail: View {
    let style: ComponentRenderStyle
    let theme: CanvasTheme

    var body: some View {
        Canvas { context, size in
            context.background(size, Color(cgColor: theme.canvasBackground))
            context.gridLines(size, spacing: 11, Color(cgColor: theme.gridMinorLine), width: 0.6)
            let y = size.height / 2
            let resistor = size.width * 0.3
            let led = size.width * 0.72
            switch style {
            case .physical: physical(context, size, y: y, resistor: resistor, led: led)
            case .schematic: schematic(context, size, y: y, resistor: resistor, led: led)
            }
        }
    }

    private func physical(_ context: GraphicsContext, _ size: CGSize, y: CGFloat, resistor: CGFloat, led: CGFloat) {
        let metal = Color(white: 0.62)
        context.line([CGPoint(x: size.width * 0.08, y: y), CGPoint(x: led - 9, y: y)], metal, width: 2.5)
        context.line([CGPoint(x: led + 9, y: y), CGPoint(x: size.width * 0.92, y: y)], metal, width: 2.5)

        let body = CGRect(x: resistor - 24, y: y - 9, width: 48, height: 18)
        context.fill(Path(roundedRect: body, cornerRadius: 8), with: .color(Color(red: 0.85, green: 0.72, blue: 0.52)))
        let bands: [Color] = [.red, .red, Color(red: 0.45, green: 0.25, blue: 0.1), Color(red: 0.83, green: 0.66, blue: 0.2)]
        for (x, band) in zip([10.0, 18, 26, 37], bands) {
            context.fill(Path(CGRect(x: body.minX + x, y: body.minY, width: 4, height: 18)), with: .color(band))
        }

        let red = Color(red: 1, green: 0.24, blue: 0.22)
        context.dot(CGPoint(x: led, y: y), radius: 17, red.opacity(0.2))
        context.dot(CGPoint(x: led, y: y), radius: 12, red)
        context.dot(CGPoint(x: led - 4, y: y - 4), radius: 3.2, .white.opacity(0.75))
    }

    private func schematic(_ context: GraphicsContext, _ size: CGSize, y: CGFloat, resistor: CGFloat, led: CGFloat) {
        let ink = Color(cgColor: theme.textPrimary)
        var points = [CGPoint(x: size.width * 0.08, y: y), CGPoint(x: resistor - 24, y: y)]
        for index in 0..<6 {
            points.append(CGPoint(x: resistor - 24 + 8 * (CGFloat(index) + 0.5), y: index.isMultiple(of: 2) ? y - 9 : y + 9))
        }
        points += [CGPoint(x: resistor + 24, y: y), CGPoint(x: led - 9, y: y)]
        context.line(points, ink, width: 1.8)

        context.line(
            [CGPoint(x: led - 9, y: y - 10), CGPoint(x: led + 9, y: y), CGPoint(x: led - 9, y: y + 10), CGPoint(x: led - 9, y: y - 10)],
            ink, width: 1.8
        )
        context.line([CGPoint(x: led + 9, y: y - 10), CGPoint(x: led + 9, y: y + 10)], ink, width: 1.8)
        context.line([CGPoint(x: led + 9, y: y), CGPoint(x: size.width * 0.92, y: y)], ink, width: 1.8)
        // Emitted-light arrows.
        for offset in [0.0, 9] {
            let tip = CGPoint(x: led + 8 + offset, y: y - 23)
            context.line([CGPoint(x: tip.x - 8, y: tip.y + 8), tip], ink, width: 1.2)
            context.line([CGPoint(x: tip.x - 4, y: tip.y), tip, CGPoint(x: tip.x, y: tip.y + 4)], ink, width: 1.2)
        }
    }
}
