import AppKit
import CircuitCore

/// The left sidebar's saved parts: click or drag to place, rename in place, delete.
@MainActor
final class SavedPartsPanelView: FlippedView, ScrollEdgeExtending {
    private let store: SavedPartsStore
    private let viewModel: () -> StudioViewModel
    private let search = NSSearchField()
    private let list = UI.stack([], .vertical, spacing: 2,
                                insets: NSEdgeInsets(top: 4, left: 8, bottom: 8, right: 8))
    private let empty = UI.wrapping("Right-click a part on the board and choose Save Part.", size: 11.5)
    private var scroll: NSScrollView!
    private(set) var rows: [SavedPartRowView] = []
    private var shown: [SavedPart]?

    init(store: SavedPartsStore, viewModel: @escaping () -> StudioViewModel) {
        self.store = store
        self.viewModel = viewModel
        super.init(frame: .zero)

        search.placeholderString = "Search saved parts"
        search.controlSize = .regular
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged)
        search.setAccessibilityLabel("Search saved parts")

        let title = UI.label("Saved Parts", size: StudioMetrics.panelTitleSize, weight: .semibold)
        let top = UI.column([title, search], spacing: StudioMetrics.spaceMD,
                            insets: NSEdgeInsets(top: StudioMetrics.panelVertical, left: StudioMetrics.panelHorizontal,
                                                 bottom: StudioMetrics.panelVertical, right: StudioMetrics.panelHorizontal))
        scroll = UI.scroll(list)
        UI.pin(ScrollEdgeBarsView(scroll: scroll, top: top), to: self)

        empty.alignment = .center
        empty.translatesAutoresizingMaskIntoConstraints = false
        addSubview(empty)
        NSLayoutConstraint.activate([
            empty.centerYAnchor.constraint(equalTo: centerYAnchor),
            empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: StudioMetrics.spaceXL),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -StudioMetrics.spaceXL),
        ])
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func searchChanged() { update() }

    func update() {
        let query = search.stringValue.trimmingCharacters(in: .whitespaces)
        let parts = store.parts.filter {
            query.isEmpty || $0.name.localizedStandardContains(query) || subtitle(for: $0).localizedStandardContains(query)
        }
        empty.isHidden = !parts.isEmpty
        if !store.parts.isEmpty { empty.stringValue = "No matches" }
        else { empty.stringValue = "Right-click a part on the board and choose Save Part." }
        guard parts != shown else { return }
        shown = parts

        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        rows = parts.map(makeRow)
        for row in rows {
            list.addArrangedSubview(row)
            UI.fill(row, in: list)
        }
    }

    /// Starts editing a row's name, e.g. right after the part was saved.
    func beginRenaming(_ id: UUID) {
        search.stringValue = ""
        update()
        layoutSubtreeIfNeeded()
        guard let row = rows.first(where: { $0.part.id == id }) else { return }
        row.scrollToVisible(row.bounds)
        row.beginRenaming()
    }

    private func subtitle(for part: SavedPart) -> String {
        guard let descriptor = part.installingDefinitions(in: viewModel().document).descriptor(for: part.typeID) else {
            return "Unknown part"
        }
        let value = descriptor.valueText(for: part.template)
        return value.isEmpty ? descriptor.displayName : "\(descriptor.displayName) · \(value)"
    }

    private func makeRow(_ part: SavedPart) -> SavedPartRowView {
        let descriptor = part.installingDefinitions(in: viewModel().document).descriptor(for: part.typeID)
        let row = SavedPartRowView(part: part, subtitle: subtitle(for: part), kind: descriptor?.symbolKind)
        row.onClick = { [weak self] in self?.viewModel().placeSavedPart(part) }
        row.onRename = { [weak self] name in
            self?.store.rename(id: part.id, to: name)
            // Rebuilds even when the name was rejected, so the field shows the stored one.
            self?.shown = nil
            self?.update()
        }
        row.onDelete = { [weak self] in
            self?.store.delete(id: part.id)
            self?.update()
        }
        return row
    }
}

/// One saved part. A click places it; a drag carries its settings to the canvas.
final class SavedPartRowView: HoverRowView, NSDraggingSource, NSTextFieldDelegate {
    let part: SavedPart
    var onRename: ((String) -> Void)?
    var onDelete: (() -> Void)?

    private let thumbnail = SchematicThumbnailImageView()
    private let nameField = NSTextField(labelWithString: "")
    private let subtitleLabel: NSTextField
    private lazy var more: ActionButton = ActionButton.icon("ellipsis", label: "Rename or Delete") { [weak self] in
        guard let self else { return }
        makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.maxY), in: more)
    }
    private var downPoint: NSPoint?
    private var dragging = false
    private var isRenaming = false

    override var isHovered: Bool {
        didSet { more.alphaValue = isHovered ? 1 : 0 }
    }

    init(part: SavedPart, subtitle: String, kind: SymbolKind?) {
        self.part = part
        subtitleLabel = UI.label(subtitle, size: 10.5, color: .secondaryLabelColor)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        if let kind { thumbnail.subject = .component(typeID: part.typeID, kind: kind) }

        nameField.stringValue = part.name
        nameField.font = .systemFont(ofSize: 12, weight: .semibold)
        nameField.lineBreakMode = .byTruncatingTail
        nameField.delegate = self
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        more.alphaValue = 0

        let text = UI.column([nameField, subtitleLabel], spacing: 1)
        text.setHuggingPriority(.init(1), for: .horizontal)
        thumbnail.translatesAutoresizingMaskIntoConstraints = false
        let content = UI.stack([thumbnail, text, more], spacing: 6,
                               insets: NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4))
        content.distribution = .fill
        NSLayoutConstraint.activate([
            thumbnail.widthAnchor.constraint(equalToConstant: SchematicThumbnailRenderer.displaySize.width),
            thumbnail.heightAnchor.constraint(equalToConstant: SchematicThumbnailRenderer.displaySize.height),
        ])
        UI.pin(content, to: self)
        toolTip = "Click or drag onto the canvas."
        setAccessibilityLabel("Add \(part.name)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// While renaming, clicks in the name move the insertion point instead of placing.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if isRenaming, let parent = nameField.superview {
            let local = parent.convert(point, from: superview)
            if nameField.frame.contains(local), let hit = nameField.hitTest(local) { return hit }
        }
        return super.hitTest(point)
    }

    // MARK: - Rename and Delete

    func beginRenaming() {
        isRenaming = true
        nameField.isEditable = true
        nameField.cell?.isScrollable = true
        nameField.isSelectable = true
        window?.makeFirstResponder(nameField)
        nameField.currentEditor()?.selectAll(nil)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard isRenaming else { return }
        isRenaming = false
        nameField.isEditable = false
        nameField.cell?.isScrollable = false
        nameField.lineBreakMode = .byTruncatingTail
        nameField.isSelectable = false
        let name = nameField.stringValue
        // A turn later: renaming replaces this row, which is still handling the event.
        DispatchQueue.main.async { [onRename] in onRename?(name) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            nameField.stringValue = part.name
            window?.makeFirstResponder(nil)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            window?.makeFirstResponder(nil)
            return true
        default:
            return false
        }
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Rename", action: #selector(renameFromMenu), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Delete", action: #selector(deleteFromMenu), keyEquivalent: "").target = self
        return menu
    }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }

    // The sidebar swallows right clicks, so the row shows its menu itself.
    override func rightMouseDown(with event: NSEvent) {
        NSMenu.popUpContextMenu(makeMenu(), with: event, for: self)
    }

    @objc private func renameFromMenu() { beginRenaming() }
    @objc private func deleteFromMenu() { onDelete?() }

    // MARK: - Drag

    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        dragging = false
    }

    override func mouseUp(with event: NSEvent) {
        if !dragging, !isRenaming { super.mouseUp(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, !isRenaming, let downPoint,
              hypot(event.locationInWindow.x - downPoint.x, event.locationInWindow.y - downPoint.y) > 4 else { return }
        dragging = true
        let pasteboard = NSPasteboardItem()
        pasteboard.setString(part.dragPayload, forType: .string)
        let drag = NSDraggingItem(pasteboardWriter: pasteboard)
        // A 1×1 clear image, so nothing hides the canvas's centred preview.
        let clear = NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true }
        drag.setDraggingFrame(NSRect(origin: convert(event.locationInWindow, from: nil), size: clear.size), contents: clear)
        let session = beginDraggingSession(with: [drag], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .copy : []
    }
}
