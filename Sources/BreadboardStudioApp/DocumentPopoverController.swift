import AppKit

/// The title chevron's popover: rename, move and reveal the current document.
@MainActor
final class DocumentPopoverController: NSViewController, NSPopoverDelegate, NSTextFieldDelegate {
    private static let width: CGFloat = 250

    private let viewModel: StudioViewModel
    private let popover = NSPopover()
    private let nameField = NSTextField()
    private var originalName = ""
    /// Set once the typed name has been committed or discarded.
    private var isFinished = false

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Points out of `anchor`, below it.
    func show(relativeTo rect: NSRect, of anchor: NSView) {
        viewModel.syncFileLocation()
        popover.contentViewController = self
        popover.behavior = .transient
        popover.delegate = self
        popover.show(relativeTo: rect, of: anchor, preferredEdge: anchor.isFlipped ? .maxY : .minY)
        view.window?.makeFirstResponder(nameField)
    }

    func close() {
        popover.performClose(nil)
    }

    /// Clicking away keeps a changed name. The popover also retains its content controller,
    /// which retains the popover.
    func popoverDidClose(_ notification: Notification) {
        commitIfChanged()
        popover.contentViewController = nil
    }

    override func loadView() {
        let url = viewModel.currentFileURL

        originalName = viewModel.documentDisplayName
        nameField.stringValue = originalName
        nameField.placeholderString = "Circuit Name"
        nameField.bezelStyle = .roundedBezel
        nameField.font = .systemFont(ofSize: StudioMetrics.bodySize)
        nameField.cell?.usesSingleLineMode = true
        nameField.cell?.isScrollable = true
        nameField.delegate = self
        nameField.setAccessibilityLabel("Circuit Name")

        let folder = url?.deletingLastPathComponent()
        let icon = UI.image("folder")
        let folderLabel = UI.label(
            folder.map { FileManager.default.displayName(atPath: $0.path) } ?? "Unsaved",
            size: StudioMetrics.compactBodySize,
            color: .secondaryLabelColor
        )
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.toolTip = folder?.path
        let move = ActionButton("Move…") { [weak self] in self?.move() }
        move.controlSize = .small
        let reveal = ActionButton.icon("arrow.up.right.square", label: "Reveal in Finder") { [weak self] in
            self?.reveal()
        }
        reveal.isHidden = url == nil

        let content = UI.column([
            nameField,
            UI.stack([icon, folderLabel, UI.spacer(), move, reveal], spacing: StudioMetrics.spaceSM),
        ], spacing: StudioMetrics.spaceMD, insets: StudioMetrics.cardInsets)

        let container = NSView()
        UI.pin(content, to: container)
        container.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        view = container
    }

    // MARK: - Name field

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            commit()
        case #selector(NSResponder.cancelOperation(_:)):
            cancelOperation(nil)
        default:
            return false
        }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        commitIfChanged()
    }

    /// Esc discards the typed name.
    override func cancelOperation(_ sender: Any?) {
        isFinished = true
        close()
    }

    // MARK: - Actions

    private func commit() {
        guard !isFinished else { return }
        isFinished = true
        let name = nameField.stringValue
        // Closed first so an error alert is not fighting a transient popover.
        close()
        // An untouched field must not undo a rename made elsewhere while the popover was open.
        if name != originalName { viewModel.renameDocument(to: name) }
    }

    /// Commits when focus leaves or the popover goes away. A cleared field is left alone.
    private func commitIfChanged() {
        let name = nameField.stringValue
        guard name != originalName,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        commit()
    }

    private func move() {
        commitIfChanged()
        close()
        viewModel.chooseFolderAndMoveDocument()
    }

    private func reveal() {
        commitIfChanged()
        close()
        if let url = viewModel.syncFileLocation() {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}
