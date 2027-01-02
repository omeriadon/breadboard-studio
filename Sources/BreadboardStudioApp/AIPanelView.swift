import AppKit
import CircuitCore
import CircuitEngine

/// The "AI" tab of the right sidebar: one chat at a time, saved as it goes.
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
    private let store: AIChatStore
    private var chat: AIChat
    private var request: Task<Void, Never>?
    /// The reply being received, which is the last message of `chat` while a request runs.
    private var transcript = AITranscript()
    private var liveID: UUID?
    private var renderScheduled = false
    private var messageViews: [UUID: AIMessageView] = [:]
    private var loadingFiles = 0
    /// Bumped when the chat changes so files still loading are dropped.
    private var session = 0

    private let providerBadge = UI.label("", size: 10, weight: .semibold, color: .labelColor)
    private let modelLabel = UI.label("", size: 10.5, color: .studioSecondary)
    private let setupLabel = UI.wrapping("", size: 11)
    /// Drops an out-of-date binary check when settings change again.
    private var statusCheck: Task<Void, Never>?
    private var chatButton: ActionButton!
    private var newButton: ActionButton!
    private var chatList: NSPopover?
    private static let live = NSHashTable<AIPanelView>.weakObjects()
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
         onOpenSettings: (() -> Void)? = nil, store: AIChatStore = .shared) {
        self.store = store
        // The latest chat, unless another window already has it open: two panels writing one chat
        // would overwrite each other's replies.
        let latest = store.chats.first
        let isOpen = Self.live.allObjects.contains { $0.chat.id == latest?.id }
        chat = (isOpen ? nil : latest) ?? AIChat()
        self.circuitContextProvider = circuitContextProvider
        self.viewModelProvider = viewModelProvider
        self.onOpenSettings = onOpenSettings
        super.init(frame: .zero)
        Self.live.add(self)
        build()
        registerForDraggedTypes([.fileURL])
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: AISettings.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(chatsChanged), name: AIChatStore.didChange, object: store)
        NotificationCenter.default.addObserver(self, selector: #selector(appWillTerminate),
                                               name: NSApplication.willTerminateNotification, object: nil)
        refreshSettings()
        refreshControls()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - Layout

    private func build() {
        chatButton = ActionButton("New Chat", symbol: "chevron.down") { [weak self] in self?.showChatList() }
        chatButton.isBordered = false
        chatButton.imagePosition = .imageTrailing
        chatButton.alignment = .left
        chatButton.font = .systemFont(ofSize: StudioMetrics.panelTitleSize, weight: .bold)
        (chatButton.cell as? NSButtonCell)?.lineBreakMode = .byTruncatingTail
        chatButton.setContentCompressionResistancePriority(.init(2), for: .horizontal)
        chatButton.toolTip = "Recent chats"
        newButton = ActionButton.icon("plus", label: "New Chat") { [weak self] in self?.newChat() }

        let badge = BoxView(fill: StudioTheme.accent.withAlphaComponent(0.16), radius: StudioMetrics.controlRadius)
        UI.pin(providerBadge, to: badge, insets: NSEdgeInsets(top: 1, left: 6, bottom: 1, right: 6))
        // The provider's name is never cut short; the model gives way instead.
        providerBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        badge.setContentHuggingPriority(.required, for: .horizontal)
        modelLabel.lineBreakMode = .byTruncatingTail
        modelLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        let titles = UI.column([UI.stack([chatButton, UI.spacer(), newButton], spacing: 4),
                                UI.stack([badge, modelLabel, UI.spacer()], spacing: 5)], spacing: 2)
        let header = UI.column([titles], insets: NSEdgeInsets(top: 4, left: StudioMetrics.panelHorizontal,
                                                              bottom: 4, right: StudioMetrics.spaceMD))
        header.heightAnchor.constraint(greaterThanOrEqualToConstant: StudioMetrics.panelHeaderHeight).isActive = true

        let link = ActionButton("Open AI Settings") { [weak self] in
            LuminareSettingsView.requestAITab()
            self?.onOpenSettings?()
        }
        link.isBordered = false
        link.contentTintColor = StudioTheme.accent
        link.controlSize = .small
        // A card of its own, so messages scrolling up behind the top bar don't show through the notice.
        let notice = BoxView(fill: .windowBackgroundColor, stroke: StudioMetrics.cardStrokeColor, radius: StudioMetrics.cardRadius)
        UI.pin(UI.stack([setupLabel, link], .vertical, spacing: 4), to: notice,
               insets: NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10))
        setupBanner = UI.column([notice], insets: NSEdgeInsets(
            top: StudioMetrics.spaceXS, left: StudioMetrics.panelHorizontal,
            bottom: StudioMetrics.spaceSM, right: StudioMetrics.panelHorizontal
        ))

        scroll = UI.scroll(messageStack)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinnerRow = UI.stack([spinner, UI.label("Thinking…", color: .studioSecondary), UI.spacer()])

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
            [pillScroll],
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
        showModel(settings)
        setupBanner.isHidden = true
        statusCheck?.cancel()
        statusCheck = Task { [weak self] in
            if !settings.model.isEmpty,
               !AIModelCatalog.known(settings.provider).contains(where: { $0.id == settings.model }),
               await AIModelCatalog.load(settings) != nil {
                self?.showModel(settings)
            }
            guard settings.provider.isCLI else { return }
            let path = await Task.detached { CLIDiscovery.locate(settings.provider, customPath: settings.cliPath) }.value
            guard let self, !Task.isCancelled else { return }
            setupLabel.stringValue = AIChatError.cliNotFound(settings.provider, customPath: settings.cliPath)
                .errorDescription ?? ""
            setupBanner.isHidden = path != nil
        }
    }

    private func showModel(_ settings: AISettings) {
        let option = AIModelCatalog.known(settings.provider).first { $0.id == settings.model }
        var text = settings.model.isEmpty ? "Default model" : option?.name ?? settings.model
        if !settings.effort.isEmpty { text += " · " + AIModelCatalog.title(effort: settings.effort) }
        modelLabel.stringValue = text
        modelLabel.toolTip = "\(settings.provider.displayName) · \(text)"
    }

    private func refreshControls() {
        let busy = request != nil
        let hasText = !composer.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        sendButton.title = busy ? "Stop" : "Send"
        sendButton.isEnabled = busy || (loadingFiles == 0 && (hasText || !chat.attachments.isEmpty))
        chatButton.title = chat.title.isEmpty ? "New Chat" : chat.title
        // Leaving a chat would orphan its running reply.
        chatButton.isEnabled = !busy
        newButton.isEnabled = !busy && (!chat.messages.isEmpty || !chat.attachments.isEmpty || loadingFiles > 0)
    }

    private func show(error: String?) {
        errorLabel.stringValue = error ?? ""
        errorBanner.isHidden = error == nil
    }

    // MARK: - Chats

    private func showChatList() {
        chatList?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = AIChatListController(store: store, current: chat.id) { [weak self] id in
            guard let self, let chat = store.chat(id) else { return }
            chatList?.close()
            show(chat: chat)
        }
        chatList = popover
        popover.show(relativeTo: chatButton.bounds, of: chatButton, preferredEdge: .minY)
    }

    private func newChat() {
        show(chat: AIChat())
        window?.makeFirstResponder(composer)
    }

    func show(chat: AIChat) {
        guard request == nil else { return }
        self.chat = chat
        session += 1
        loadingFiles = 0
        undoTargets = [:]
        messageViews = [:]
        show(error: nil)
        rebuildMessages()
        rebuildPills()
        refreshControls()
        scrollToEnd()
    }

    /// Another window saved or deleted a chat.
    @objc private func chatsChanged() {
        guard request == nil else { return }
        if let saved = store.chat(chat.id) {
            if saved.updated > chat.updated { show(chat: saved) }
        } else if !chat.messages.isEmpty {
            show(chat: AIChat())
        }
    }

    @objc private func appWillTerminate() {
        if request != nil { stop() }
        AIProcess.stopAll()
    }

    private func save() {
        chat.updated = Date()
        let merged = store.save(chat)
        // Another window may have added to this chat in the meantime.
        let changed = merged.messages.map(\.id) != chat.messages.map(\.id)
        chat = merged
        if changed { rebuildMessages() }
    }

    // MARK: - Sending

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
        guard !draft.isEmpty || !chat.attachments.isEmpty else { return }
        let settings = AISettings.load()
        let text = draft.isEmpty ? "Please look at the attached files." : draft
        chat.messages.append(AIMessage(role: .user, text: text))
        if chat.title.isEmpty { chat.title = AIChat.title(for: text) }
        composer.string = ""
        composer.needsDisplay = true
        show(error: nil)

        let history = chat.messages
        let files = chat.attachments
        let context = settings.includeCircuitContext ? circuitContextProvider?() : nil
        let target = viewModelProvider?()
        target?.beginAIRequest()
        requestTarget = target
        let document = target?.document ?? CircuitDocument()
        if settings.includeCircuitContext {
            chat.documentTitle = document.title
        }
        save()

        let reply = AIMessage(role: .assistant, text: "")
        chat.messages.append(reply)
        liveID = reply.id
        transcript = AITranscript()
        // The tools can read the circuit, so they go too when it is not to be shared.
        let shared: CircuitDocument? = settings.includeCircuitContext ? document : nil
        let mcp = settings.includeCircuitContext ? AIMCPServer.current(document: target?.bridgeID) : nil
        request = Task { [weak self, weak target, client] in
            do {
                try await client.send(messages: history, attachments: files, circuitContext: context,
                                      settings: settings, document: shared, mcp: mcp) { event in
                    self?.receive(event, for: reply.id)
                }
                guard !Task.isCancelled else { return }
                self?.finish(on: target)
            } catch {
                guard !Task.isCancelled else { return }
                self?.end(note: "Reply failed", error: error.localizedDescription, draft: draft)
            }
        }
        rebuildMessages()
        refreshControls()
        scrollToEnd()
    }

    private func receive(_ event: AIStreamEvent, for id: UUID) {
        guard id == liveID else { return }
        transcript.apply(event)
        guard !renderScheduled else { return }
        renderScheduled = true
        // Redrawn at most twenty times a second, however fast the reply comes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated { self?.renderLive() }
        }
    }

    private func renderLive() {
        renderScheduled = false
        guard request != nil, let index = liveIndex else { return }
        chat.messages[index].parts = transcript.parts
        chat.messages[index].text = transcript.text
        rebuildMessages()
    }

    private var liveIndex: Int? { chat.messages.lastIndex { $0.id == liveID } }

    private func finish(on target: StudioViewModel?) {
        guard let index = liveIndex else { return }
        request = nil
        requestTarget = nil
        liveID = nil
        transcript.close(note: "No result was reported.")
        var message = chat.messages[index]
        message.parts = transcript.parts
        message.text = transcript.text
        let outcome = target?.finishAIRequest(reply: message.text)
        message.applied = outcome?.report
        if let outcome, !outcome.report.summary.isEmpty {
            undoTargets[message.id] = (target, outcome.result)
        }
        chat.messages[index] = message
        save()
        rebuildMessages()
        refreshControls()
    }

    /// For the window closing: nothing is left running for a document that has gone.
    func cancelRequest() {
        if request != nil { stop() }
    }

    private func stop() {
        request?.cancel()
        let draft = chat.messages.last { $0.role == .user }?.text ?? ""
        end(note: "Stopped", error: nil, draft: draft)
    }

    /// A reply that was stopped or failed. What arrived is kept; if nothing did, the message goes
    /// back into the composer to be retried.
    private func end(note: String, error: String?, draft: String) {
        guard let index = liveIndex else { return }
        request = nil
        liveID = nil
        // Edits already made through the tools are still grouped for undo.
        let target = requestTarget
        let outcome = target?.finishAIRequest(reply: "")
        requestTarget = nil
        transcript.close(note: note)
        if transcript.isEmpty, outcome == nil {
            var removed: Set<UUID> = [chat.messages.remove(at: index).id]
            // The question this reply was for, which sits just above it.
            if index > 0, chat.messages[index - 1].role == .user {
                removed.insert(chat.messages.remove(at: index - 1).id)
            }
            if composer.string.isEmpty { composer.string = draft }
            if chat.messages.isEmpty { chat.title = "" }
            store.remove(messages: removed, from: chat.id)
        } else {
            chat.messages[index].parts = transcript.parts
            chat.messages[index].text = transcript.text
            chat.messages[index].applied = outcome?.report
            chat.messages[index].note = note
            if let outcome, !outcome.report.summary.isEmpty {
                undoTargets[chat.messages[index].id] = (target, outcome.result)
            }
        }
        save()
        show(error: error)
        rebuildMessages()
        refreshControls()
    }

    // MARK: - Conversation

    /// Brings the views up to date, reusing those already there. Follows the end of the chat
    /// only while the user is looking at it.
    private func rebuildMessages() {
        let follow = isAtEnd
        var rows: [NSView] = chat.messages.map { message in
            let view = messageViews[message.id] ?? AIMessageView(role: message.role)
            view.onResize = { [weak self] in self?.messageStack.needsLayout = true }
            messageViews[message.id] = view
            view.show(message, streaming: message.id == liveID, extras: actionRows(for: message))
            return view
        }
        let waiting = request != nil && (transcript.parts.last.map { part in
            if case .tool(let call) = part { call.state != .running } else { false }
        } ?? true)
        if waiting {
            rows.append(spinnerRow)
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
        if rows.isEmpty { rows = [emptyLabel] }
        if rows != messageStack.arrangedSubviews {
            messageStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for row in rows {
                messageStack.addArrangedSubview(row)
                UI.fill(row, in: messageStack)
            }
        }
        if follow { scrollToEnd() }
    }

    private var endOffset: CGFloat {
        guard let document = scroll.documentView else { return 0 }
        let insets = scroll.contentInsets
        return max(-insets.top, document.bounds.height + insets.bottom - scroll.contentView.bounds.height)
    }

    private var isAtEnd: Bool { scroll.contentView.bounds.minY >= endOffset - 24 }

    private func scrollToEnd() {
        layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: endOffset))
        scroll.reflectScrolledClipView(scroll.contentView)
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
                    self.chat.attachments.append(attachment)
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
        for attachment in chat.attachments {
            pillStack.addArrangedSubview(pill(attachment))
        }
        attachmentArea.isHidden = chat.attachments.isEmpty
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
            chat.attachments.removeAll { $0.id == id }
            store.remove(attachment: id, from: chat.id)
            if !chat.messages.isEmpty { save() }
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
