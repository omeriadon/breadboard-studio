import AppKit
import CircuitCanvas
import CircuitCore

/// The `⇧P` popover: pick a supply or ground rail with `1`–`7`, the arrows and Return, or a click.
@MainActor
final class PowerPortPickerController: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private weak var restoreResponder: NSResponder?

    override init() {
        super.init()
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
    }

    func present(
        theme: CanvasTheme,
        relativeTo rect: NSRect,
        of positioningView: NSView,
        restoreResponder: NSResponder?,
        onPick: @escaping (PowerRail) -> Void
    ) {
        if popover.isShown {
            popover.performClose(nil)
        }
        self.restoreResponder = restoreResponder

        let list = PowerPortListView(theme: theme)
        list.onCancel = { [weak self] in self?.popover.performClose(nil) }
        list.onPick = { [weak self] rail in
            self?.popover.performClose(nil)
            onPick(rail)
        }
        let controller = NSViewController()
        controller.view = list
        popover.contentViewController = controller
        popover.contentSize = list.frame.size
        popover.show(relativeTo: rect, of: positioningView, preferredEdge: .maxX)

        DispatchQueue.main.async { [weak list] in
            list?.window?.makeFirstResponder(list)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        let responder = restoreResponder
        restoreResponder = nil
        DispatchQueue.main.async {
            if let view = responder as? NSView, let window = view.window {
                window.makeFirstResponder(view)
            }
        }
    }
}

private final class PowerPortListView: NSView {
    private static let width: CGFloat = 212
    private static let headerHeight: CGFloat = 30
    private static let rowHeight: CGFloat = 46

    var onPick: ((PowerRail) -> Void)?
    var onCancel: (() -> Void)?

    private let theme: CanvasTheme
    private let rails = PowerRail.standard
    private var selected = 0 {
        didSet {
            needsDisplay = true
            if rows.indices.contains(selected) {
                NSAccessibility.post(element: rows[selected], notification: .focusedUIElementChanged)
            }
        }
    }
    private var rows: [NSButton] = []

    init(theme: CanvasTheme) {
        self.theme = theme
        let height = Self.headerHeight + CGFloat(PowerRail.standard.count) * Self.rowHeight + 6
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: height))

        let icon = NSImageView(image: StudioTheme.symbol("bolt.fill", size: 11, weight: .semibold, description: "Power"))
        icon.contentTintColor = .secondaryLabelColor
        icon.frame = NSRect(x: 12, y: 8, width: 14, height: 14)
        addSubview(icon)
        let title = UI.label("Power Port", size: 11.5, weight: .semibold, color: .labelColor)
        title.frame = NSRect(x: 30, y: 7, width: 100, height: 16)
        addSubview(title)
        let hint = UI.label("1–7 · ⏎ · ⎋", size: 9.5, color: .tertiaryLabelColor)
        hint.frame = NSRect(x: Self.width - 82, y: 9, width: 74, height: 13)
        addSubview(hint)

        // Transparent buttons over the drawn rows give clicking and VoiceOver.
        for (index, rail) in rails.enumerated() {
            let row = NSButton(title: "", target: self, action: #selector(clickRow(_:)))
            row.isBordered = false
            row.tag = index
            row.frame = rowRect(index)
            row.refusesFirstResponder = true
            row.setAccessibilityLabel("\(rail.name) power port, key \(index + 1)")
            addSubview(row)
            rows.append(row)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private func rowRect(_ index: Int) -> NSRect {
        NSRect(x: 6, y: Self.headerHeight + CGFloat(index) * Self.rowHeight, width: Self.width - 12, height: Self.rowHeight)
    }

    @objc private func clickRow(_ sender: NSButton) {
        onPick?(rails[sender.tag])
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onCancel?()
        case 36, 76, 49: onPick?(rails[selected])
        case 125: selected = (selected + 1) % rails.count
        case 126: selected = (selected + rails.count - 1) % rails.count
        default:
            if let number = event.charactersIgnoringModifiers.flatMap(Int.init), rails.indices.contains(number - 1) {
                onPick?(rails[number - 1])
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        for (index, rail) in rails.enumerated() {
            let rect = rowRect(index)
            if index == selected {
                StudioTheme.accent.withAlphaComponent(0.16).setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 0, dy: 1), xRadius: 7, yRadius: 7).fill()
            }
            let number = "\(index + 1)" as NSString
            number.draw(
                at: NSPoint(x: rect.minX + 9, y: rect.midY - 7),
                withAttributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            )
            // The schematic symbol exactly as the canvas draws it, centred in the row.
            let port = rail.makePort(at: .zero)
            let bounds = ComponentRenderer.netLabelWorldRect(port)
            ctx.saveGState()
            ctx.translateBy(x: rect.minX + 70, y: rect.midY - bounds.midY)
            ComponentRenderer.drawNetLabel(port, theme: theme, in: ctx)
            ctx.restoreGState()

            let kind: String
            switch rail.kind {
            case .ground: kind = "Ground"
            case .positive: kind = "Supply"
            case .negative: kind = "Negative"
            }
            (kind as NSString).draw(
                at: NSPoint(x: rect.minX + 126, y: rect.midY - 7),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
            )
        }
    }
}
