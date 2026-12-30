import AppKit

/// The title chevron's popover: rename, move and reveal the current document.
@MainActor
final class DocumentPopoverController: NSViewController, NSPopoverDelegate {
    private static let width: CGFloat = 300

    private let viewModel: StudioViewModel
    private let popover = NSPopover()
    private let nameField = NSTextField()

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(relativeTo item: NSToolbarItem) {
        viewModel.syncFileLocation()
        popover.contentViewController = self
        popover.behavior = .transient
        popover.delegate = self
        popover.show(relativeTo: item)
        view.window?.makeFirstResponder(nameField)
    }

    func close() {
        popover.performClose(nil)
    }

    /// The popover retains its content controller, which retains the popover.
    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
    }

    override func loadView() {
        let url = viewModel.currentFileURL

        nameField.stringValue = viewModel.documentDisplayName
        nameField.placeholderString = "Name"
        nameField.font = .systemFont(ofSize: StudioMetrics.bodySize)
        nameField.cell?.sendsActionOnEndEditing = false
        nameField.cell?.usesSingleLineMode = true
        nameField.cell?.isScrollable = true
        nameField.target = self
        nameField.action = #selector(commit)
        nameField.setAccessibilityLabel("Name")

        let folder = url?.deletingLastPathComponent()
        let folderLabel = UI.label(
            folder.map { FileManager.default.displayName(atPath: $0.path) } ?? "Unsaved",
            size: StudioMetrics.bodySize
        )
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.toolTip = folder?.path
        let move = ActionButton("Move…", symbol: "folder") { [weak self] in self?.move() }

        let reveal = ActionButton("Reveal in Finder", symbol: "magnifyingglass") { [weak self] in self?.reveal() }
        reveal.isEnabled = url != nil
        let rename = ActionButton("Rename") { [weak self] in self?.commit() }

        let content = UI.column([
            row("Name", [nameField]),
            row("Where", [folderLabel, UI.spacer(), move]),
            UI.divider(),
            UI.stack([reveal, UI.spacer(), rename], spacing: StudioMetrics.spaceMD),
        ], spacing: StudioMetrics.spaceMD, insets: StudioMetrics.cardInsets)

        let container = NSView()
        UI.pin(content, to: container)
        container.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        view = container
    }

    private func row(_ title: String, _ views: [NSView]) -> NSStackView {
        let label = UI.label(title, size: StudioMetrics.bodySize, color: .secondaryLabelColor)
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 44).isActive = true
        return UI.stack([label] + views, spacing: StudioMetrics.spaceMD)
    }

    @objc private func commit() {
        let name = nameField.stringValue
        // Closed first so an error alert is not fighting a transient popover.
        close()
        viewModel.renameDocument(to: name)
    }

    private func move() {
        close()
        viewModel.chooseFolderAndMoveDocument()
    }

    private func reveal() {
        close()
        if let url = viewModel.syncFileLocation() {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}
