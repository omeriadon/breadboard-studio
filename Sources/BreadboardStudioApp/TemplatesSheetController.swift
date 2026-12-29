import AppKit
import CircuitCore

/// Two-column gallery of starter circuits.
@MainActor
final class TemplatesSheetController: StudioSheetController {
    init(viewModel: StudioViewModel) {
        super.init(size: NSSize(width: 660, height: 480))

        let close = ActionButton("Close") { [weak self] in self?.dismiss() }
        close.keyEquivalent = "\u{1b}"
        let titles = UI.stack([
            UI.label("Starter Templates", size: 18, weight: .bold),
            UI.label("Open a ready-to-run interactive breadboard or analog circuit immediately.", size: 12.5, color: .secondaryLabelColor),
        ], .vertical, spacing: 3)
        let header = UI.stack([titles, UI.spacer(), close], insets: NSEdgeInsets(top: 18, left: 20, bottom: 14, right: 20))

        let cards = TemplateLibrary.all.map { template -> TemplateCardView in
            let card = TemplateCardView(template: template)
            card.onClick = { [weak self, weak viewModel] in
                if viewModel?.loadTemplate(template) == true { self?.dismiss() }
            }
            return card
        }
        let rows = stride(from: 0, to: cards.count, by: 2).map { start -> NSView in
            var pair: [NSView] = Array(cards[start..<min(start + 2, cards.count)])
            if pair.count == 1 { pair.append(NSView()) }
            let row = UI.stack(pair, spacing: 14, alignment: .height)
            row.distribution = .fillEqually
            row.heightAnchor.constraint(equalToConstant: 156).isActive = true
            return row
        }
        let grid = UI.column(rows, spacing: 14, insets: NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20))
        let scroll = UI.scroll(grid)
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        scroll.setContentCompressionResistancePriority(.init(1), for: .vertical)
        install(UI.column([header, UI.divider(), scroll], spacing: 0))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

private final class TemplateCardView: HoverRowView {
    init(template: CircuitTemplate) {
        super.init(frame: .zero)

        let symbol: String
        switch template.id {
        case "breadboard_led":          symbol = "lightbulb.led.fill"
        case "raspberry_pi_breadboard": symbol = "memorychip.fill"
        case "rc_charging":             symbol = "waveform.path.ecg"
        case "voltage_divider":         symbol = "dial.medium.fill"
        case "npn_transistor_switch":   symbol = "cpu"
        default:                        symbol = "square.grid.3x3.fill"
        }
        let tint: NSColor
        switch template.category {
        case "Boards":         tint = .systemGreen
        case "Analog":         tint = StudioTheme.accent
        case "Semiconductors": tint = .systemPurple
        default:               tint = .systemOrange
        }

        let top = UI.stack([
            UI.image(symbol, size: 22, color: tint, weight: .semibold), UI.spacer(),
            UI.label(template.category.uppercased(), size: 9.5, weight: .bold, color: tint),
        ])
        let subtitle = UI.wrapping(template.subtitle, size: 11.5)
        subtitle.maximumNumberOfLines = 3
        let filler = NSView()
        filler.setContentHuggingPriority(.init(1), for: .vertical)
        let open = UI.label("Open Circuit →", size: 11.5, weight: .semibold, color: StudioTheme.accent)
        open.alignment = .right
        UI.pin(
            UI.column([top, UI.label(template.title, size: 14, weight: .semibold), subtitle, filler, open], spacing: 8),
            to: self,
            insets: NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        )
        setAccessibilityLabel("Open \(template.title). \(template.subtitle)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: StudioTheme.cardRadius, yRadius: StudioTheme.cardRadius)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        (isHovered ? StudioTheme.accent : NSColor.labelColor.withAlphaComponent(0.1)).setStroke()
        path.lineWidth = isHovered ? 1.8 : 1
        path.stroke()
    }
}
