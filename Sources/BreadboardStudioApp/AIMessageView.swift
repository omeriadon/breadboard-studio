import AppKit
import CircuitEngine

/// One tool the assistant used: its name and state, with the input and result one click away.
final class AIToolCallView: BoxView {
    private static let shownLimit = 4_000

    private let icon = NSImageView()
    private let spinner = NSProgressIndicator()
    private let title = UI.label("", size: 11, weight: .medium)
    private let chevron = NSImageView()
    private let details = UI.stack([], .vertical, spacing: 3, insets: NSEdgeInsets(top: 0, left: 8, bottom: 6, right: 8))
    private(set) var call: AIToolCall?
    private(set) var isExpanded = false
    var onResize: (() -> Void)?

    init() {
        super.init(frame: .zero)
        fill = .quaternarySystemFill
        radius = StudioMetrics.controlRadius
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let state = NSView()
        for view in [icon, spinner] {
            view.translatesAutoresizingMaskIntoConstraints = false
            state.addSubview(view)
            view.centerXAnchor.constraint(equalTo: state.centerXAnchor).isActive = true
            view.centerYAnchor.constraint(equalTo: state.centerYAnchor).isActive = true
        }
        state.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            state.widthAnchor.constraint(equalToConstant: 14),
            state.heightAnchor.constraint(equalToConstant: 14),
            spinner.widthAnchor.constraint(equalToConstant: 12),
            spinner.heightAnchor.constraint(equalToConstant: 12),
        ])
        chevron.contentTintColor = .tertiaryLabelColor
        let row = UI.stack([state, title, UI.spacer(), chevron], spacing: 6,
                           insets: NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8))
        let header = ActionButton("") { [weak self] in self?.toggle() }
        header.isBordered = false
        header.imagePosition = .noImage
        let top = NSView()
        UI.pin(row, to: top)
        UI.pin(header, to: top)
        details.isHidden = true
        UI.pin(UI.column([top, details], spacing: 0), to: self)
        self.header = header
    }

    private weak var header: NSButton?

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ call: AIToolCall) {
        guard call != self.call else { return }
        self.call = call
        title.stringValue = call.title
        let running = call.state == .running
        if running { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        icon.isHidden = running
        icon.image = StudioTheme.symbol(call.state == .failed ? "xmark.circle.fill" : "checkmark.circle.fill", size: 11)
        icon.contentTintColor = call.state == .failed ? .systemRed : .secondaryLabelColor
        let state = running ? "running" : call.state == .failed ? "failed" : "done"
        header?.setAccessibilityLabel("\(call.title), \(state)")
        header?.toolTip = state.capitalized
        updateChevron()
        if isExpanded { rebuildDetails() }
    }

    func toggle() {
        isExpanded.toggle()
        details.isHidden = !isExpanded
        updateChevron()
        if isExpanded { rebuildDetails() }
        onResize?()
    }

    private func updateChevron() {
        chevron.image = StudioTheme.symbol(isExpanded ? "chevron.down" : "chevron.right", size: 9)
    }

    private func rebuildDetails() {
        details.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let call else { return }
        let sections = [("Input", call.input.isEmpty ? "None" : call.input),
                        ("Result", call.result.isEmpty ? (call.state == .running ? "Waiting…" : "None") : call.result)]
        for (name, value) in sections {
            let label = UI.label(name, size: StudioMetrics.captionSize, weight: .semibold, color: .secondaryLabelColor)
            let text = MarkdownTextView()
            var shown = value
            if shown.count > Self.shownLimit { shown = String(shown.prefix(Self.shownLimit)) + "\n…" }
            text.show(NSAttributedString(string: shown, attributes: Markdown.codeAttributes))
            for view in [label, text] as [NSView] {
                details.addArrangedSubview(view)
                UI.fill(view, in: details)
            }
        }
    }
}

/// One message of the conversation. Updated in place while a reply arrives.
final class AIMessageView: BoxView {
    enum Item: Equatable {
        case prose([MarkdownBlock])
        case code(language: String, text: String)
        case tool(AIToolCall)
        case note(String, isError: Bool)
    }

    private let column = UI.stack([], .vertical, spacing: 6)
    private let name: NSTextField
    private let isUser: Bool
    private var items: [Item] = []
    /// What `items` was last built from.
    private var shown: (parts: [AIPart], text: String, applied: AICircuitActionReport?, note: String?, streaming: Bool)?
    private var copyText = ""
    private let footer = UI.stack([], .vertical, spacing: 4)
    /// A tool row opened or closed.
    var onResize: (() -> Void)?

    init(role: AIMessage.Role) {
        isUser = role == .user
        name = UI.label(role == .user ? "You" : "Assistant", size: 10, weight: .semibold, color: .secondaryLabelColor)
        super.init(frame: .zero)
        fill = isUser ? StudioTheme.accent.withAlphaComponent(0.14) : nil
        radius = StudioMetrics.paneRadius
        let copy = ActionButton.icon("doc.on.doc", label: "Copy Message", size: 10) { [weak self] in
            guard let self else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(copyText, forType: .string)
        }
        let title = UI.stack([name, UI.spacer(), copy])
        let side: CGFloat = isUser ? 10 : 2
        UI.pin(UI.column([title, column, footer], spacing: 4), to: self,
               insets: NSEdgeInsets(top: 2, left: side, bottom: isUser ? 8 : 2, right: isUser ? 6 : 0))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// `extras` are the rows under the reply, such as the applied-changes chip.
    func show(_ message: AIMessage, streaming: Bool, extras: [NSView]) {
        showFooter(extras)
        if let shown, shown.streaming == streaming, shown.text == message.text, shown.parts == message.parts,
           shown.applied == message.applied, shown.note == message.note { return }
        shown = (message.parts, message.text, message.applied, message.note, streaming)
        let items = Self.items(for: message, streaming: streaming)
        copyText = message.role == .user ? message.text : AICircuitActionExecutor.split(message.text).text
        for (index, item) in items.enumerated() {
            if index < self.items.count, self.items[index] == item { continue }
            let existing = index < column.arrangedSubviews.count ? column.arrangedSubviews[index] : nil
            if let existing, update(existing, with: item) { continue }
            existing?.removeFromSuperview()
            let view = makeView(item)
            _ = update(view, with: item)
            column.insertArrangedSubview(view, at: min(index, column.arrangedSubviews.count))
            UI.fill(view, in: column)
        }
        while column.arrangedSubviews.count > items.count { column.arrangedSubviews.last?.removeFromSuperview() }
        self.items = items
        column.isHidden = items.isEmpty
    }

    private func showFooter(_ extras: [NSView]) {
        footer.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for view in extras {
            footer.addArrangedSubview(view)
            UI.fill(view, in: footer)
        }
        footer.isHidden = extras.isEmpty
    }

    private func makeView(_ item: Item) -> NSView {
        switch item {
        case .prose: return MarkdownTextView()
        case .code: return CodeBlockView()
        case .note: return UI.wrapping("", size: 11)
        case .tool:
            let view = AIToolCallView()
            view.onResize = { [weak self] in self?.onResize?() }
            return view
        }
    }

    private func update(_ view: NSView, with item: Item) -> Bool {
        switch item {
        case .prose(let blocks):
            guard let view = view as? MarkdownTextView else { return false }
            view.show(Markdown.attributed(blocks))
        case .code(let language, let text):
            guard let view = view as? CodeBlockView else { return false }
            view.show(language: language, code: text)
        case .tool(let call):
            guard let view = view as? AIToolCallView else { return false }
            view.show(call)
        case .note(let text, let isError):
            guard let view = view as? NSTextField else { return false }
            view.stringValue = text
            view.textColor = isError ? .systemRed : .secondaryLabelColor
            view.isSelectable = true
        }
        return true
    }

    /// The message in the order it happened: text, code, tools and circuit changes.
    static func items(for message: AIMessage, streaming: Bool) -> [Item] {
        guard message.role == .assistant else {
            return [.prose([.paragraph(message.text)])]
        }
        var items: [Item] = []
        var changes = 0
        let parts = message.parts.isEmpty && !message.text.isEmpty ? [.text(message.text)] : message.parts
        for part in parts {
            switch part {
            case .tool(let call):
                items.append(.tool(call))
            case .text(let text):
                var prose: [MarkdownBlock] = []
                func flush() {
                    if !prose.isEmpty { items.append(.prose(prose)) }
                    prose = []
                }
                for block in Markdown.blocks(text) {
                    guard case .code(let language, let code, let closed) = block else {
                        prose.append(block)
                        continue
                    }
                    flush()
                    if language == AICircuitActionExecutor.blockLanguage {
                        changes += 1
                        items.append(.tool(circuitChange(changes, code, closed: closed,
                                                         message: message, streaming: streaming)))
                    } else {
                        items.append(.code(language: language, text: code))
                    }
                }
                flush()
            }
        }
        if let note = message.note { items.append(.note(note, isError: false)) }
        return items
    }

    /// An action block is how the assistant edits without tools, so it is shown as one.
    private static func circuitChange(
        _ number: Int, _ input: String, closed: Bool, message: AIMessage, streaming: Bool
    ) -> AIToolCall {
        var call = AIToolCall(id: "changes-\(number)", name: "circuit_changes", input: input)
        guard !streaming else { return call }
        if let report = message.applied, closed {
            call.state = report.errors.isEmpty ? .done : .failed
            call.result = ([report.summary.isEmpty ? "No changes" : report.summary] + report.errors)
                .joined(separator: "\n")
        } else {
            call.state = .failed
            call.result = "Not applied"
        }
        return call
    }
}
