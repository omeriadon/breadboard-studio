import AppKit
import CircuitCore

/// Starter circuits and guided labs.
@MainActor
final class TemplatesSheetController: StudioSheetController {
    private var pages: [NSView] = []

    init(viewModel: StudioViewModel) {
        super.init(size: NSSize(width: 660, height: 500))

        let close = ActionButton("Close") { [weak self] in self?.dismiss() }
        close.keyEquivalent = "\u{1b}"
        let titles = UI.stack([
            UI.label("Starter Templates & Guided Labs", size: 18, weight: .bold),
            UI.label("Open a ready-to-run circuit, or build one step by step.", size: 12.5, color: .secondaryLabelColor),
        ], .vertical, spacing: 3)
        let header = UI.stack([titles, UI.spacer(), close], insets: NSEdgeInsets(top: 18, left: 20, bottom: 10, right: 20))

        let tabs = NSSegmentedControl(labels: ["Templates", "Guided Labs"], trackingMode: .selectOne,
                                      target: self, action: #selector(tabChanged(_:)))
        tabs.selectedSegment = 0
        let tabRow = UI.stack([UI.spacer(), tabs, UI.spacer()], insets: NSEdgeInsets(top: 0, left: 20, bottom: 12, right: 20))
        tabRow.distribution = .equalCentering

        let cards = TemplateLibrary.all.map { template -> NSView in
            let card = TemplateCardView(template: template)
            card.onClick = { [weak self, weak viewModel] in
                if viewModel?.loadTemplate(template) == true { self?.dismiss() }
            }
            return card
        }
        let rows = stride(from: 0, to: cards.count, by: 2).map { start -> NSView in
            var pair = Array(cards[start..<min(start + 2, cards.count)])
            if pair.count == 1 { pair.append(NSView()) }
            let row = UI.stack(pair, spacing: 14, alignment: .height)
            row.distribution = .fillEqually
            row.heightAnchor.constraint(equalToConstant: 156).isActive = true
            return row
        }
        let labs = CircuitLabs.all.map { lab -> NSView in
            labRow(lab) { [weak self, weak viewModel] in
                if viewModel?.startLab(lab) == true { self?.dismiss() }
            }
        }

        let holder = NSView()
        holder.setContentHuggingPriority(.init(1), for: .vertical)
        pages = [(rows, 14), (labs, 10)].map { views, spacing in
            let scroll = UI.scroll(UI.column(views, spacing: CGFloat(spacing),
                                             insets: NSEdgeInsets(top: 16, left: 20, bottom: 20, right: 20)))
            scroll.setContentHuggingPriority(.init(1), for: .vertical)
            scroll.setContentCompressionResistancePriority(.init(1), for: .vertical)
            UI.pin(scroll, to: holder)
            return scroll
        }
        pages[1].isHidden = true
        install(UI.column([header, tabRow, UI.divider(), holder], spacing: 0))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func tabChanged(_ sender: NSSegmentedControl) {
        for (index, page) in pages.enumerated() {
            page.isHidden = index != sender.selectedSegment
        }
    }

    private func labRow(_ lab: CircuitLab, start: @escaping () -> Void) -> NSView {
        let tint: NSColor
        switch lab.difficulty {
        case .beginner:     tint = .systemGreen
        case .intermediate: tint = .systemOrange
        case .advanced:     tint = .systemRed
        }
        let badge = BoxView(fill: tint.withAlphaComponent(0.16), radius: StudioTheme.controlRadius)
        let badgeLabel = UI.label(lab.difficulty.rawValue, size: 10.5, weight: .semibold, color: tint)
        UI.pin(badgeLabel, to: badge, insets: NSEdgeInsets(top: 2, left: 7, bottom: 2, right: 7))
        badge.setContentHuggingPriority(.required, for: .horizontal)

        let button = ActionButton("Start Lab", handler: start)
        button.setAccessibilityLabel("Start Lab: \(lab.title)")
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        let detail = UI.wrapping(lab.description, size: 11.5)
        detail.maximumNumberOfLines = 2
        let text = UI.column([
            UI.stack([UI.label(lab.title, size: 13.5, weight: .semibold), badge, UI.spacer()]),
            detail,
        ], spacing: 4)
        text.setContentHuggingPriority(.init(1), for: .horizontal)

        let box = BoxView(fill: NSColor.labelColor.withAlphaComponent(0.04),
                          stroke: NSColor.labelColor.withAlphaComponent(0.1), radius: StudioTheme.cardRadius)
        UI.pin(UI.stack([text, button], spacing: 14), to: box,
               insets: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
        return box
    }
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
