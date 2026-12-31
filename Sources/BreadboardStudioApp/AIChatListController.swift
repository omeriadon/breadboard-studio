import AppKit

/// The popover of saved chats: click to resume one, or delete it.
final class AIChatListController: NSViewController {
    private let store: AIChatStore
    private let current: UUID
    private let onOpen: (UUID) -> Void
    private let list = UI.stack([], .vertical, spacing: 2, insets: NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6))
    private var height: NSLayoutConstraint!

    init(store: AIChatStore, current: UUID, onOpen: @escaping (UUID) -> Void) {
        self.store = store
        self.current = current
        self.onOpen = onOpen
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        let scroll = UI.scroll(list)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.widthAnchor.constraint(equalToConstant: 270).isActive = true
        height = scroll.heightAnchor.constraint(equalToConstant: 40)
        height.isActive = true
        view = scroll
        rebuild()
    }

    private func rebuild() {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var rows: [NSView] = store.chats.map(row)
        if rows.isEmpty { rows = [UI.wrapping("No saved chats", size: 11)] }
        for row in rows {
            list.addArrangedSubview(row)
            UI.fill(row, in: list)
        }
        list.layoutSubtreeIfNeeded()
        height.constant = min(360, list.fittingSize.height)
        preferredContentSize = NSSize(width: 270, height: height.constant)
    }

    private func row(_ chat: AIChat) -> NSView {
        let id = chat.id
        let title = UI.label(chat.title, size: 12)
        let when = chat.updated.formatted(Calendar.current.isDateInToday(chat.updated)
            ? .dateTime.hour().minute() : .dateTime.day().month(.abbreviated))
        let detail = UI.label([when, chat.documentTitle].filter { !$0.isEmpty }.joined(separator: " · "),
                              size: StudioMetrics.captionSize, color: .secondaryLabelColor)
        let text = UI.column([title, detail], spacing: 1, insets: NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 4))

        let open = ActionButton("") { [weak self] in self?.onOpen(id) }
        open.isBordered = false
        open.imagePosition = .noImage
        open.toolTip = chat.title
        open.setAccessibilityLabel("Open chat: \(chat.title)")
        let target = NSView()
        UI.pin(text, to: target)
        UI.pin(open, to: target)

        let delete = ActionButton.icon("trash", label: "Delete Chat", size: 10) { [weak self] in
            self?.store.delete(id)
            self?.rebuild()
        }
        let box = BoxView(fill: id == current ? StudioTheme.accent.withAlphaComponent(0.16) : nil,
                          radius: StudioMetrics.controlRadius)
        let row = UI.stack([target, delete], spacing: 2, insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 4))
        // The title takes all the width the delete button leaves.
        row.distribution = .fill
        UI.pin(row, to: box)
        return box
    }
}
