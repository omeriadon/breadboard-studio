import AppKit
import CircuitCore
import CircuitEngine

/// The "AI" tab of the right sidebar. The conversation and its attachments live only in this view.
@MainActor
final class AIPanelView: FlippedView, ScrollEdgeExtending, NSTextViewDelegate {
    var circuitContextProvider: (() -> String)?
    var onOpenSettings: (() -> Void)?
    /// The circuit in front; captured when a message is sent, so the reply edits that one.
    var viewModelProvider: (() -> StudioViewModel?)?

    private weak var requestTarget: StudioViewModel?
    /// What Undo on a reply's chip would revert, and the state it expects to find.
    private var undoTargets: [UUID: (viewModel: StudioViewModel?, result: CircuitDocument)] = [:]
    private let client = AIChatClient()
    private var messages: [AIMessage] = []
    private var attachments: [AIAttachment] = []
    private var request: Task<Void, Never>?
    private var loadingFiles = 0
    /// Bumped by Clear Chat so files still loading are dropped.
    private var session = 0

    private let providerBadge = UI.label("", size: 10, weight: .semibold, color: .labelColor)
    private let modelLabel = UI.label("", size: 10.5, color: .secondaryLabelColor)
    private let setupLabel = UI.wrapping("", size: 11)
    /// Drops an out-of-date binary check when settings change again.
    private var statusCheck: Task<Void, Never>?
    private var clearButton: ActionButton!
    private var setupBanner: NSView!
    private let messageStack = UI.stack([], .vertical, spacing: 10, insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10))
    private var scroll: NSScrollView!
    private let emptyLabel = UI.wrapping("Ask about your circuit, or drop files here.", size: 11)
    private let spinner = NSProgressIndicator()
    private var spinnerRow: NSStackView!
    private let errorLabel = UI.wrapping("", size: 11, color: .systemRed)
    private var errorBanner: NSView!
    private let pillStack = UI.stack([], spacing: 6)
    private var attachmentArea: NSStackView!
    private let composer = AIComposerTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
    private var sendButton: ActionButton!

    init(circuitContextProvider: (() -> String)? = nil, viewModelProvider: (() -> StudioViewModel?)? = nil,
         onOpenSettings: (() -> Void)? = nil) {
        self.circuitContextProvider = circuitContextProvider
        self.viewModelProvider = viewModelProvider
        self.onOpenSettings = onOpenSettings
        super.init(frame: .zero)
        build()
        registerForDraggedTypes([.fileURL])
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: AISettings.didChange, object: nil)
        refreshSettings()
        refreshControls()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - Layout

    private func build() {
        clearButton = ActionButton.icon("trash", label: "Clear Chat") { [weak self] in self?.clearChat() }
        let title = UI.label("AI Chat", size: StudioMetrics.panelTitleSize, weight: .bold)
        let badge = BoxView(fill: StudioTheme.accent.withAlphaComponent(0.16), radius: StudioMetrics.controlRadius)
        UI.pin(providerBadge, to: badge, insets: NSEdgeInsets(top: 1, left: 6, bottom: 1, right: 6))
        modelLabel.lineBreakMode = .byTruncatingTail
        modelLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let titles = UI.stack([title, UI.stack([badge, modelLabel], spacing: 5)], .vertical, spacing: 2)
        titles.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = UI.stack([titles, UI.spacer(), clearButton], insets: NSEdgeInsets(top: 0, left: StudioMetrics.panelHorizontal, bottom: 0, right: StudioMetrics.spaceMD))
        header.heightAnchor.constraint(equalToConstant: StudioMetrics.panelHeaderHeight).isActive = true

        let link = ActionButton("Open AI Settings") { [weak self] in
            LuminareSettingsView.requestAITab()
            self?.onOpenSettings?()
        }
        link.isBordered = false
        link.contentTintColor = StudioTheme.accent
        link.controlSize = .small
        setupBanner = UI.stack(
            [setupLabel, link],
            .vertical, spacing: 4, insets: NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        )

        scroll = UI.scroll(messageStack)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinnerRow = UI.stack([spinner, UI.label("Thinking…", color: .secondaryLabelColor), UI.spacer()])

        let dismiss = ActionButton.icon("xmark", label: "Dismiss Error", size: 10) { [weak self] in self?.show(error: nil) }
        errorLabel.isSelectable = true
        let errorRow = UI.stack(
            [errorLabel, dismiss], alignment: .top,
            insets: NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 8)
        )
        errorBanner = errorRow

        let pillScroll = NSScrollView()
        pillScroll.drawsBackground = false
        pillScroll.hasHorizontalScroller = true
        pillScroll.autohidesScrollers = true
        pillScroll.scrollerStyle = .overlay
        pillScroll.verticalScrollElasticity = .none
        pillScroll.documentView = pillStack
        NSLayoutConstraint.activate([
            pillStack.topAnchor.constraint(equalTo: pillScroll.contentView.topAnchor),
            pillStack.leadingAnchor.constraint(equalTo: pillScroll.contentView.leadingAnchor),
            pillStack.bottomAnchor.constraint(equalTo: pillScroll.contentView.bottomAnchor),
            pillScroll.heightAnchor.constraint(equalToConstant: 28),
        ])
        attachmentArea = UI.column(
            [pillScroll, UI.wrapping("Attachments stay in this chat session (not saved in circuit file)", size: StudioMetrics.captionSize)],
            spacing: StudioMetrics.spaceXS, insets: NSEdgeInsets(top: StudioMetrics.spaceSM, left: StudioMetrics.panelHorizontal, bottom: 0, right: StudioMetrics.panelHorizontal)
        )

        composer.configure()
        composer.delegate = self
        composer.onFileDrag = { [weak self] in self?.attach($0) }
        let composerScroll = NSScrollView()
        composerScroll.drawsBackground = false
        composerScroll.hasVerticalScroller = true
        composerScroll.autohidesScrollers = true
        composerScroll.scrollerStyle = .overlay
        composerScroll.documentView = composer
        let box = BoxView(fill: .textBackgroundColor, stroke: StudioMetrics.cardStrokeColor, radius: StudioMetrics.cardRadius)
        UI.pin(composerScroll, to: box, insets: NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4))
        box.heightAnchor.constraint(equalToConstant: 72).isActive = true

        let attachButton = ActionButton("Attach", symbol: "plus") { [weak self] in self?.chooseFiles() }
        attachButton.toolTip = "Attach files of any type"
        attachButton.controlSize = .small
        sendButton = ActionButton("Send") { [weak self] in self?.sendOrStop() }
        sendButton.controlSize = .small
        sendButton.bezelColor = StudioTheme.accent
        let buttons = UI.stack([attachButton, UI.spacer(), sendButton])

        let footer = UI.column([box, buttons], spacing: StudioMetrics.spaceMD,
                               insets: NSEdgeInsets(top: StudioMetrics.spaceMD, left: StudioMetrics.panelHorizontal,
                                                    bottom: StudioMetrics.panelVertical, right: StudioMetrics.panelHorizontal))

        UI.pin(ScrollEdgeBarsView(
            scroll: scroll,
            top: UI.column([header, setupBanner], spacing: 0),
            bottom: UI.column([errorBanner, attachmentArea, footer], spacing: 0)
        ), to: self)

        rebuildMessages()
        rebuildPills()
        show(error: nil)
    }

    // MARK: - State

    @objc private func settingsChanged() {
        refreshSettings()
    }

    private func refreshSettings() {
        let settings = AISettings.load()
        providerBadge.stringValue = settings.provider.shortName
        modelLabel.stringValue = settings.model.isEmpty ? "Default model" : settings.model
        modelLabel.toolTip = "\(settings.provider.displayName) · \(modelLabel.stringValue)"
        setupBanner.isHidden = true
        statusCheck?.cancel()
        guard settings.provider.isCLI else { return }
        statusCheck = Task { [weak self] in
            let path = await Task.detached { CLIDiscovery.locate(settings.provider, customPath: settings.cliPath) }.value
            guard let self, !Task.isCancelled else { return }
            setupLabel.stringValue = AIChatError.cliNotFound(settings.provider, customPath: settings.cliPath)
                .errorDescription ?? ""
            setupBanner.isHidden = path != nil
        }
    }

    private func refreshControls() {
        let busy = request != nil
        let hasText = !composer.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        sendButton.title = busy ? "Stop" : "Send"
        sendButton.isEnabled = busy || (loadingFiles == 0 && (hasText || !attachments.isEmpty))
        clearButton.isEnabled = !messages.isEmpty || !attachments.isEmpty || loadingFiles > 0
    }

    private func show(error: String?) {
        errorLabel.stringValue = error ?? ""
        errorBanner.isHidden = error == nil
    }

    // MARK: - Chat

    private func sendOrStop() {
        if request != nil {
            stop()
        } else {
            send()
        }
    }

    private func send() {
        guard request == nil, loadingFiles == 0 else { return }
        let draft = composer.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty || !attachments.isEmpty else { return }
        let settings = AISettings.load()
        messages.append(AIMessage(role: .user, text: draft.isEmpty ? "Please look at the attached files." : draft))
        composer.string = ""
        show(error: nil)

        let history = messages
        let files = attachments
        let context = circuitContextProvider?()
        let target = viewModelProvider?()
        target?.beginAIRequest()
        requestTarget = target
        let document = target?.document ?? CircuitDocument()
        let mcp = AIMCPServer.current()
        request = Task { [weak self, weak target, client] in
            do {
                let reply = try await client.send(messages: history, attachments: files, circuitContext: context,
                                                  settings: settings, document: document, mcp: mcp)
                guard !Task.isCancelled else { return }
                self?.finish(reply: reply, on: target)
            } catch {
                guard !Task.isCancelled else { return }
                self?.fail(error.localizedDescription, draft: draft)
            }
        }
        rebuildMessages()
        refreshControls()
    }

    private func finish(reply: String, on target: StudioViewModel?) {
        request = nil
        requestTarget = nil
        let outcome = target?.finishAIRequest(reply: reply)
        let message = AIMessage(role: .assistant, text: reply, applied: outcome?.report)
        if let outcome, !outcome.report.summary.isEmpty {
            undoTargets[message.id] = (target, outcome.result)
        }
        messages.append(message)
        rebuildMessages()
        refreshControls()
    }

    /// Takes the unanswered message back into the composer so it can be retried.
    private func fail(_ description: String?, draft: String) {
        request = nil
        endAbandonedRequest()
        if messages.last?.role == .user { messages.removeLast() }
        if composer.string.isEmpty { composer.string = draft }
        show(error: description)
        rebuildMessages()
        refreshControls()
    }

    private func stop() {
        request?.cancel()
        let draft = messages.last?.role == .user ? messages.last?.text ?? "" : ""
        fail(nil, draft: draft)
    }

    /// A stopped or failed request may still have edited through MCP tools; group those for undo.
    private func endAbandonedRequest() {
        _ = requestTarget?.finishAIRequest(reply: "")
        requestTarget = nil
    }

    private func clearChat() {
        request?.cancel()
        request = nil
        endAbandonedRequest()
        session += 1
        loadingFiles = 0
        messages = []
        undoTargets = [:]
        attachments = []
        show(error: nil)
        rebuildMessages()
        rebuildPills()
        refreshControls()
    }

    private func rebuildMessages() {
        messageStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var rows: [NSView] = messages.map(bubble)
        if request != nil {
            rows.append(spinnerRow)
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
        if rows.isEmpty { rows = [emptyLabel] }
        for row in rows {
            messageStack.addArrangedSubview(row)
            UI.fill(row, in: messageStack)
        }
        scrollToLatest()
    }

    /// Shows the start of a new reply, or the end of the chat while waiting for one.
    private func scrollToLatest() {
        layoutSubtreeIfNeeded()
        guard let document = scroll.documentView, let last = messageStack.arrangedSubviews.last else { return }
        let frame = document.convert(last.bounds, from: last)
        let insets = scroll.contentInsets
        let visible = scroll.contentView.bounds.height
        let first = -insets.top
        let bottom = max(first, document.bounds.height + insets.bottom - visible)
        let target = messages.last?.role == .assistant && request == nil
            ? min(bottom, max(first, frame.minY - 10 - insets.top)) : bottom
        scroll.contentView.scroll(to: NSPoint(x: 0, y: target))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func bubble(_ message: AIMessage) -> NSView {
        let isUser = message.role == .user
        var shown = message.text
        if !isUser {
            shown = AICircuitActionExecutor.split(message.text).text
            if shown.isEmpty { shown = message.applied?.summary.isEmpty == false ? "Done." : "No changes were made." }
        }
        let text = UI.wrapping(shown, size: 12, color: .labelColor)
        text.isSelectable = true

        let copy = ActionButton.icon("doc.on.doc", label: "Copy Message", size: 10) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(shown, forType: .string)
        }
        let name = UI.label(isUser ? "You" : "Assistant", size: 10, weight: .semibold, color: .secondaryLabelColor)
        let title = UI.stack([name, UI.spacer(), copy])

        let content = UI.column([title, text] + actionRows(for: message), spacing: 2)
        let box = BoxView(
            fill: isUser ? StudioTheme.accent.withAlphaComponent(0.14) : .quaternarySystemFill,
            radius: 10
        )
        UI.pin(content, to: box, insets: NSEdgeInsets(top: 4, left: 10, bottom: 8, right: 6))
        return box
    }

    /// The "Applied" chip and any actions that failed.
    private func actionRows(for message: AIMessage) -> [NSView] {
        guard let report = message.applied else { return [] }
        var rows: [NSView] = []
        if !report.summary.isEmpty {
            let label = UI.wrapping("Applied: \(report.summary)", size: 11)
            var views: [NSView] = [UI.image("checkmark.circle.fill", size: 11), label]
            if let target = undoTargets[message.id] {
                let undo = ActionButton("Undo") { [weak self] in self?.undo(message.id) }
                undo.controlSize = .small
                undo.isEnabled = target.viewModel?.document == target.result
                undo.toolTip = "Undo everything this reply changed (⌘Z after later edits)"
                views.append(undo)
            }
            let chip = BoxView(fill: StudioTheme.accent.withAlphaComponent(0.16), radius: StudioMetrics.controlRadius)
            UI.pin(UI.stack(views, spacing: 5), to: chip, insets: NSEdgeInsets(top: 3, left: 6, bottom: 3, right: 4))
            rows.append(chip)
        }
        if !report.errors.isEmpty {
            let more = report.errors.count > 6 ? "\n…and \(report.errors.count - 6) more" : ""
            let errors = UI.wrapping("Not applied:\n" + report.errors.prefix(6).joined(separator: "\n") + more,
                                     size: 11, color: .systemRed)
            errors.isSelectable = true
            rows.append(errors)
        }
        return rows
    }

    private func undo(_ id: UUID) {
        guard let target = undoTargets[id], let viewModel = target.viewModel else { return }
        // Undo steps back once, so it is only right while nothing else has changed since.
        if viewModel.document == target.result {
            viewModel.undo()
            undoTargets[id] = nil
        } else {
            viewModel.showToast("The circuit changed since then. Use ⌘Z to undo.")
        }
        rebuildMessages()
    }

    // MARK: - Composer

    func textDidChange(_ notification: Notification) {
        composer.needsDisplay = true
        refreshControls()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
            textView.insertNewlineIgnoringFieldEditor(nil)
        } else {
            send()
        }
        return true
    }

    // MARK: - Attachments

    private func chooseFiles() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Attach"
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                if response == .OK { self?.attach(panel.urls) }
            }
        }
    }

    private func attach(_ urls: [URL]) {
        let session = session
        for url in urls {
            loadingFiles += 1
            Task { [weak self] in
                let result = await Task.detached { Result { try AIAttachment(contentsOf: url) } }.value
                guard let self, session == self.session else { return }
                self.loadingFiles -= 1
                switch result {
                case .success(let attachment):
                    self.attachments.append(attachment)
                    self.rebuildPills()
                case .failure(let error):
                    self.show(error: "Could not attach \(url.lastPathComponent): \(error.localizedDescription)")
                }
                self.refreshControls()
            }
        }
        refreshControls()
    }

    private func rebuildPills() {
        pillStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for attachment in attachments {
            pillStack.addArrangedSubview(pill(attachment))
        }
        attachmentArea.isHidden = attachments.isEmpty
    }

    private func pill(_ attachment: AIAttachment) -> NSView {
        let symbol = switch attachment.content {
        case .image: "photo"
        case .text: "doc.text"
        case .binary: "doc"
        }
        let name = UI.label(attachment.filename, size: 11)
        name.lineBreakMode = .byTruncatingMiddle
        name.widthAnchor.constraint(lessThanOrEqualToConstant: 140).isActive = true
        let id = attachment.id
        let remove = ActionButton.icon("xmark", label: "Remove \(attachment.filename)", size: 9) { [weak self] in
            guard let self else { return }
            attachments.removeAll { $0.id == id }
            rebuildPills()
            refreshControls()
        }
        let row = UI.stack([UI.image(symbol, size: 10), name, remove], spacing: 4)
        let box = BoxView(fill: .quaternarySystemFill, stroke: .separatorColor, radius: 12)
        box.translatesAutoresizingMaskIntoConstraints = false
        box.toolTip = "\(attachment.filename) · \(ByteCountFormatter.string(fromByteCount: Int64(attachment.byteCount), countStyle: .file))"
        UI.pin(row, to: box, insets: NSEdgeInsets(top: 1, left: 8, bottom: 1, right: 2))
        return box
    }

    // MARK: - Drag and drop

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        AIComposerTextView.fileURLs(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = AIComposerTextView.fileURLs(sender)
        attach(urls)
        return !urls.isEmpty
    }
}

/// The message box. File drops become attachments instead of pasted paths.
private final class AIComposerTextView: NSTextView {
    var onFileDrag: (([URL]) -> Void)?

    /// Configured here, not in an initializer, to keep `NSTextView(frame:)`'s text system setup.
    func configure() {
        font = .systemFont(ofSize: 12)
        textColor = .labelColor
        insertionPointColor = .labelColor
        drawsBackground = false
        isRichText = false
        allowsUndo = true
        isVerticallyResizable = true
        autoresizingMask = [.width]
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textContainerInset = NSSize(width: 2, height: 4)
        self.textContainer?.widthTracksTextView = true
        setAccessibilityLabel("Message")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        let origin = NSPoint(x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0), y: textContainerOrigin.y)
        ("Message… (⇧Return for a new line)" as NSString).draw(
            at: origin,
            withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.placeholderTextColor]
        )
    }

    static func fileURLs(_ info: any NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        Self.fileURLs(sender).isEmpty ? super.draggingEntered(sender) : .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        Self.fileURLs(sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        Self.fileURLs(sender).isEmpty ? super.prepareForDragOperation(sender) : true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = Self.fileURLs(sender)
        guard !urls.isEmpty else { return super.performDragOperation(sender) }
        onFileDrag?(urls)
        return true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if let sender, !Self.fileURLs(sender).isEmpty { return }
        super.concludeDragOperation(sender)
    }
}
