import AppKit

/// One block of a Markdown reply.
enum MarkdownBlock: Equatable {
    case paragraph(String)
    case heading(Int, String)
    case item(depth: Int, marker: String, text: String)
    case quote(String)
    case table(header: [String], alignments: [NSTextAlignment], rows: [[String]])
    case rule
    case code(language: String, text: String, closed: Bool)
}

/// The Markdown that chat replies use. Safe on half-written text: an open code fence is a code
/// block that is still growing.
enum Markdown {
    static func blocks(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            index += 1

            if let fence = fence(trimmed) {
                flush()
                let indent = line.prefix { $0 == " " }.count
                var code: [String] = []
                var closed = false
                while index < lines.count {
                    let next = lines[index]
                    index += 1
                    let end = next.trimmingCharacters(in: .whitespaces)
                    if end.hasPrefix(fence.marks), end.allSatisfy({ $0 == fence.marks.first }) {
                        closed = true
                        break
                    }
                    code.append(String(next.dropFirst(min(indent, next.prefix { $0 == " " }.count))))
                }
                blocks.append(.code(language: fence.language, text: code.joined(separator: "\n"), closed: closed))
            } else if trimmed.isEmpty {
                flush()
            } else if trimmed.first == "#", let match = trimmed.wholeMatch(of: /(#{1,6})\s+(.*?)(\s+#+)?/) {
                flush()
                blocks.append(.heading(match.1.count, String(match.2)))
            } else if trimmed.allSatisfy({ "*-_ ".contains($0) }),
                      trimmed.wholeMatch(of: /(\*\s*){3,}|(-\s*){3,}|(_\s*){3,}/) != nil {
                flush()
                blocks.append(.rule)
            } else if trimmed.contains("|"), index < lines.count, let alignments = alignments(lines[index]) {
                flush()
                let header = cells(trimmed)
                index += 1
                var rows: [[String]] = []
                while index < lines.count, lines[index].contains("|") {
                    rows.append(cells(lines[index]))
                    index += 1
                }
                let width = header.count
                func fitted(_ row: [String]) -> [String] {
                    Array((row + Array(repeating: "", count: width)).prefix(width))
                }
                blocks.append(.table(
                    header: header,
                    alignments: (0..<width).map { $0 < alignments.count ? alignments[$0] : .natural },
                    rows: rows.map(fitted)
                ))
            } else if let first = trimmed.first, "-*+0123456789".contains(first),
                      let match = line.wholeMatch(of: /(\s*)([-*+]|\d{1,9}[.)])\s+(.*)/) {
                flush()
                var marker = String(match.2)
                var body = String(match.3)
                if marker.count == 1, !(marker.first?.isNumber ?? false) { marker = "•" }
                if body.hasPrefix("[ ] ") { marker = "☐"; body.removeFirst(4) }
                if body.lowercased().hasPrefix("[x] ") { marker = "☑"; body.removeFirst(4) }
                blocks.append(.item(depth: min(match.1.count / 2, 4), marker: marker, text: body))
            } else if trimmed.hasPrefix(">") {
                flush()
                let body = String(trimmed.drop { $0 == ">" }).trimmingCharacters(in: .whitespaces)
                if case .quote(let previous) = blocks.last {
                    blocks[blocks.count - 1] = .quote(previous + "\n" + body)
                } else {
                    blocks.append(.quote(body))
                }
            } else if paragraph.isEmpty, line.hasPrefix("  "), case .item(let depth, let marker, let text) = blocks.last {
                blocks[blocks.count - 1] = .item(depth: depth, marker: marker, text: text + "\n" + trimmed)
            } else {
                paragraph.append(trimmed)
            }
        }
        flush()
        return blocks
    }

    private static func fence(_ line: String) -> (marks: String, language: String)? {
        guard let first = line.first, first == "`" || first == "~" else { return nil }
        let marks = String(line.prefix { $0 == first })
        guard marks.count >= 3 else { return nil }
        let info = line.dropFirst(marks.count).trimmingCharacters(in: .whitespaces)
        // ``` inside a line of prose is not a fence.
        guard !info.contains("`") else { return nil }
        return (marks, info.components(separatedBy: " ").first ?? "")
    }

    private static func cells(_ line: String) -> [String] {
        var row = line.trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|"), !row.hasSuffix("\\|") { row.removeLast() }
        var cells = [""]
        var escaped = false
        var inCode = false
        for character in row {
            if escaped {
                if character != "|" { cells[cells.count - 1].append("\\") }
                cells[cells.count - 1].append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|", !inCode {
                cells.append("")
            } else {
                if character == "`" { inCode.toggle() }
                cells[cells.count - 1].append(character)
            }
        }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func alignments(_ line: String) -> [NSTextAlignment]? {
        guard line.contains("-"), line.contains("|") else { return nil }
        let cells = cells(line)
        guard cells.allSatisfy({ $0.wholeMatch(of: /:?-+:?/) != nil }) else { return nil }
        return cells.map { cell in
            switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): .center
            case (false, true): .right
            default: .natural
            }
        }
    }

    // MARK: - Attributed text

    static let bodySize = StudioMetrics.bodySize

    /// Everything but code blocks, as one run of selectable text.
    @MainActor static func attributed(_ blocks: [MarkdownBlock]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            if index > 0 { result.append(NSAttributedString(string: "\n")) }
            let spacing: CGFloat = index == blocks.count - 1 ? 0 : 6
            switch block {
            case .paragraph(let text):
                result.append(line(text, style: style(spacing: spacing)))
            case .heading(let level, let text):
                let style = style(spacing: 4)
                style.paragraphSpacingBefore = index == 0 ? 0 : 6
                let size = bodySize + CGFloat(max(0, 4 - level)) * 1.5
                result.append(line(text, font: .systemFont(ofSize: size, weight: .semibold), style: style))
            case .item(let depth, let marker, let text):
                let isLast = index == blocks.count - 1
                if case .item = isLast ? nil : blocks[index + 1] {
                    result.append(item(depth: depth, marker: marker, text: text, spacing: 2))
                } else {
                    result.append(item(depth: depth, marker: marker, text: text, spacing: spacing))
                }
            case .quote(let text):
                let style = style(spacing: spacing)
                style.firstLineHeadIndent = 10
                style.headIndent = 10
                result.append(line(text, color: .secondaryLabelColor, style: style))
            case .rule:
                result.append(line("────────", color: .tertiaryLabelColor, style: style(spacing: spacing)))
            case .table(let header, let alignments, let rows):
                result.append(table(header: header, alignments: alignments, rows: rows))
            case .code(_, let text, _):
                result.append(NSAttributedString(string: text, attributes: codeAttributes))
            }
        }
        return result
    }

    static var codeAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedSystemFont(ofSize: bodySize - 1, weight: .regular),
         .foregroundColor: NSColor.labelColor]
    }

    private static func style(spacing: CGFloat) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 1.5
        style.paragraphSpacing = spacing
        return style
    }

    @MainActor private static func line(
        _ text: String, font: NSFont = .systemFont(ofSize: bodySize), color: NSColor = .labelColor,
        style: NSParagraphStyle
    ) -> NSAttributedString {
        // Line breaks inside a block must not take the paragraph spacing.
        let result = NSMutableAttributedString(attributedString: inline(
            text.replacingOccurrences(of: "\n", with: "\u{2028}"), font: font, color: color))
        result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: result.length))
        return result
    }

    @MainActor private static func item(depth: Int, marker: String, text: String, spacing: CGFloat) -> NSAttributedString {
        let style = style(spacing: spacing)
        let start = CGFloat(depth) * 14
        let indent = start + max(14, CGFloat(marker.count) * 7 + 6)
        style.firstLineHeadIndent = start
        style.headIndent = indent
        style.tabStops = [NSTextTab(textAlignment: .natural, location: indent)]
        return line(marker + "\t" + text, style: style)
    }

    @MainActor private static func table(header: [String], alignments: [NSTextAlignment], rows: [[String]]) -> NSAttributedString {
        let table = NSTextTable()
        table.numberOfColumns = header.count
        table.collapsesBorders = true
        let result = NSMutableAttributedString()
        for (row, cells) in ([header] + rows).enumerated() {
            for (column, text) in cells.enumerated() {
                let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1,
                                             startingColumn: column, columnSpan: 1)
                block.setWidth(0.5, type: .absoluteValueType, for: .border)
                block.setWidth(4, type: .absoluteValueType, for: .padding)
                block.setBorderColor(.separatorColor)
                // Keeps the outer border inside the text view.
                if column == cells.count - 1 {
                    block.setWidth(1, type: .absoluteValueType, for: .margin, edge: .maxX)
                }
                if row == 0 { block.backgroundColor = .quaternarySystemFill }
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                style.alignment = alignments[column]
                let font = NSFont.systemFont(ofSize: bodySize - 1, weight: row == 0 ? .semibold : .regular)
                let cell = NSMutableAttributedString(attributedString: inline(text, font: font, color: .labelColor))
                cell.append(NSAttributedString(string: "\n", attributes: [.font: font]))
                cell.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: cell.length))
                result.append(cell)
            }
        }
        return result
    }

    /// Parsed lines, so a growing reply only pays for what is new.
    @MainActor private static let parsedLines = NSCache<NSString, NSAttributedString>()

    /// Bold, italic, code, strikethrough and links.
    @MainActor static func inline(_ text: String, font: NSFont, color: NSColor) -> NSAttributedString {
        let key = "\(font.fontName) \(font.pointSize) \(color.description)\n\(text)" as NSString
        if let parsed = parsedLines.object(forKey: key) { return parsed }
        let parsed = parse(text, font: font, color: color)
        parsedLines.setObject(parsed, forKey: key)
        return parsed
    }

    private static func parse(_ text: String, font: NSFont, color: NSColor) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: text, options: options) else {
            return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        }
        let result = NSMutableAttributedString()
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            var face = font
            if intent.contains(.code) {
                face = .monospacedSystemFont(ofSize: font.pointSize - 0.5, weight: .regular)
            }
            var traits: NSFontDescriptor.SymbolicTraits = []
            if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
            if intent.contains(.emphasized) { traits.insert(.italic) }
            if !traits.isEmpty {
                let descriptor = face.fontDescriptor.withSymbolicTraits(face.fontDescriptor.symbolicTraits.union(traits))
                face = NSFont(descriptor: descriptor, size: face.pointSize) ?? face
            }
            var attributes: [NSAttributedString.Key: Any] = [.font: face, .foregroundColor: color]
            if intent.contains(.code) { attributes[.backgroundColor] = NSColor.quaternarySystemFill }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link, opens(link) { attributes[.link] = link }
            result.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
        }
        linkBareAddresses(result)
        return result
    }

    /// Replies come from a model, so only ordinary web and mail links are live.
    static func opens(_ url: URL) -> Bool {
        ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
    }

    private static func linkBareAddresses(_ text: NSMutableAttributedString) {
        guard text.string.contains("://"),
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return }
        for match in detector.matches(in: text.string, range: NSRange(location: 0, length: text.length)) {
            guard let url = match.url, opens(url),
                  text.attribute(.link, at: match.range.location, effectiveRange: nil) == nil,
                  text.attribute(.backgroundColor, at: match.range.location, effectiveRange: nil) == nil else { continue }
            text.addAttribute(.link, value: url, range: match.range)
        }
    }
}

// MARK: - Views

/// Read-only, selectable text that is as tall as its content at whatever width it is given.
final class MarkdownTextView: NSTextView, NSTextViewDelegate {
    private var laidOutWidth: CGFloat = -1
    private let wraps: Bool

    init(wraps: Bool = true) {
        self.wraps = wraps
        // TextKit 1, which draws text tables.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: wraps ? 200 : 1e6, height: 1e7))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = wraps
        layout.addTextContainer(container)
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: 10), textContainer: container)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        textContainerInset = .zero
        isVerticallyResizable = false
        isHorizontallyResizable = false
        linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        delegate = self
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Rewrites only from the first paragraph that changed, so a selection above it stays put
    /// while a reply is still arriving.
    func show(_ text: NSAttributedString) {
        guard let storage = textStorage, !storage.isEqual(to: text) else { return }
        let old = storage.string as NSString
        let new = text.string as NSString
        var common = 0
        while common < min(old.length, new.length), old.character(at: common) == new.character(at: common) { common += 1 }
        var start = new.paragraphRange(for: NSRange(location: common, length: 0)).location
        let head = NSRange(location: 0, length: start)
        if start > 0, !storage.attributedSubstring(from: head).isEqual(to: text.attributedSubstring(from: head)) { start = 0 }
        storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start),
                                  with: text.attributedSubstring(from: NSRange(location: start, length: text.length - start)))
        invalidateIntrinsicContentSize()
    }

    var usedSize: NSSize {
        guard let layoutManager, let textContainer else { return .zero }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        // Text ending in a newline, as a table does, would otherwise leave a blank line below.
        let trailing = layoutManager.extraLineFragmentRect.height
        return NSSize(width: ceil(used.maxX), height: ceil(used.maxY - trailing))
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: usedSize.height)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard wraps, newSize.width != laidOutWidth else { return }
        laidOutWidth = newSize.width
        invalidateIntrinsicContentSize()
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url = link as? URL ?? (link as? String).flatMap(URL.init(string:))
        // True means handled, so anything else is swallowed.
        guard let url, Markdown.opens(url) else { return true }
        NSWorkspace.shared.open(url)
        return true
    }
}

/// Scrolls sideways for long lines and lets vertical scrolling reach the conversation.
private final class SidewaysScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            super.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
}

/// A code block: its language, a copy button and the code, unwrapped.
final class CodeBlockView: BoxView {
    private let language = UI.label("", size: StudioMetrics.captionSize, color: .secondaryLabelColor)
    private let text = MarkdownTextView(wraps: false)
    private var height: NSLayoutConstraint!
    private(set) var code = ""

    init() {
        super.init(frame: .zero)
        fill = .textBackgroundColor
        stroke = StudioMetrics.cardStrokeColor
        radius = StudioMetrics.cardRadius
        let copy = ActionButton.icon("doc.on.doc", label: "Copy Code", size: 10) { [weak self] in
            guard let self else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
        }
        let header = UI.stack([language, UI.spacer(), copy])
        let scroll = SidewaysScrollView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none
        scroll.documentView = text
        height = scroll.heightAnchor.constraint(equalToConstant: 16)
        height.isActive = true
        UI.pin(UI.column([header, scroll], spacing: 2), to: self,
               insets: NSEdgeInsets(top: 2, left: 8, bottom: 6, right: 4))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(language name: String, code: String) {
        language.stringValue = name
        guard code != self.code else { return }
        self.code = code
        text.show(NSAttributedString(string: code, attributes: Markdown.codeAttributes))
        let size = text.usedSize
        text.setFrameSize(size)
        height.constant = max(16, size.height + 4)
    }
}
