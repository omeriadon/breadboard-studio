import AppKit
import CircuitCore
import Combine

/// Top-left origin, so manual layout reads top to bottom.
class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A rounded, optionally filled and stroked backing that follows appearance changes.
class BoxView: FlippedView {
    var fill: NSColor? { didSet { needsDisplay = true } }
    var stroke: NSColor? { didSet { needsDisplay = true } }
    var strokeWidth: CGFloat = 1
    var radius: CGFloat = StudioTheme.controlRadius

    convenience init(fill: NSColor?, stroke: NSColor? = nil, radius: CGFloat = StudioTheme.controlRadius) {
        self.init(frame: .zero)
        self.fill = fill
        self.stroke = stroke
        self.radius = radius
    }

    override func draw(_ dirtyRect: NSRect) {
        let inset = stroke == nil ? 0 : strokeWidth / 2
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: radius, yRadius: radius)
        if let fill {
            fill.setFill()
            path.fill()
        }
        if let stroke {
            stroke.setStroke()
            path.lineWidth = strokeWidth
            path.stroke()
        }
    }
}

/// A button that runs a closure.
class ActionButton: NSButton {
    var handler: (() -> Void)?

    convenience init(_ title: String, symbol: String? = nil, handler: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        bezelStyle = .push
        setButtonType(.momentaryPushIn)
        if let symbol {
            image = StudioTheme.symbol(symbol, size: 11, description: title)
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
            imageHugsTitle = true
        }
        self.handler = handler
        target = self
        action = #selector(fire)
    }

    /// Borderless icon button with a hover-free, compact hit area.
    static func icon(_ symbol: String, label: String, size: CGFloat = 12, handler: @escaping () -> Void) -> ActionButton {
        let button = ActionButton("", symbol: nil, handler: handler)
        button.image = StudioTheme.symbol(symbol, size: size, description: label)
        button.imagePosition = .imageOnly
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: StudioMetrics.iconButtonWidth).isActive = true
        button.heightAnchor.constraint(equalToConstant: StudioMetrics.iconButtonHeight).isActive = true
        return button
    }

    @objc private func fire() { handler?() }
}

final class ActionSwitch: NSSwitch {
    var handler: ((Bool) -> Void)?

    convenience init(isOn: Bool, handler: @escaping (Bool) -> Void) {
        self.init(frame: .zero)
        state = isOn ? .on : .off
        controlSize = .mini
        self.handler = handler
        target = self
        action = #selector(fire)
    }

    @objc private func fire() { handler?(state == .on) }
}

final class ActionCheckbox: NSButton {
    var handler: ((Bool) -> Void)?

    convenience init(_ title: String, isOn: Bool, handler: @escaping (Bool) -> Void) {
        self.init(frame: .zero)
        setButtonType(.switch)
        self.title = title
        state = isOn ? .on : .off
        self.handler = handler
        target = self
        action = #selector(fire)
    }

    @objc private func fire() { handler?(state == .on) }
}

/// Pop-up over a fixed list of values.
final class ChoicePopUp<Value: Equatable>: NSPopUpButton {
    private var values: [Value] = []
    private var handler: ((Value) -> Void)?

    convenience init(_ values: [Value], selected: Value, title: (Value) -> String, handler: @escaping (Value) -> Void) {
        self.init(frame: .zero, pullsDown: false)
        self.values = values
        self.handler = handler
        // Items are added to the menu directly so equal titles are not merged.
        for value in values {
            menu?.addItem(NSMenuItem(title: title(value), action: nil, keyEquivalent: ""))
        }
        select(selected)
        target = self
        action = #selector(fire)
    }

    func select(_ value: Value) {
        if let index = values.firstIndex(of: value) { selectItem(at: index) }
    }

    @objc private func fire() {
        guard values.indices.contains(indexOfSelectedItem) else { return }
        handler?(values[indexOfSelectedItem])
    }
}

final class ActionSlider: NSSlider {
    var onBegin: (() -> Void)?
    var onChange: ((Double) -> Void)?
    var onEnd: (() -> Void)?
    private(set) var isTracking = false

    convenience init(value: Double, range: ClosedRange<Double>, onChange: @escaping (Double) -> Void) {
        self.init(frame: .zero)
        minValue = range.lowerBound
        maxValue = range.upperBound
        doubleValue = value
        controlSize = .small
        trackFillColor = StudioTheme.accent
        self.onChange = onChange
        target = self
        action = #selector(fire)
    }

    override func mouseDown(with event: NSEvent) {
        isTracking = true
        onBegin?()
        super.mouseDown(with: event)
        isTracking = false
        onEnd?()
    }

    @objc private func fire() { onChange?(doubleValue) }
}

final class ActionStepper: NSStepper {
    private var handler: ((Double) -> Void)?

    convenience init(value: Double, range: ClosedRange<Double>, step: Double, handler: @escaping (Double) -> Void) {
        self.init(frame: .zero)
        minValue = range.lowerBound
        maxValue = range.upperBound
        increment = step
        valueWraps = false
        doubleValue = value
        controlSize = .small
        self.handler = handler
        target = self
        action = #selector(fire)
    }

    @objc private func fire() { handler?(doubleValue) }
}

/// Text field that commits on Return or when focus leaves; Esc restores the committed value.
final class CommitField: NSTextField, NSTextFieldDelegate {
    private var committed = ""
    var onCommit: ((String) -> Void)?
    var onEdit: ((String) -> Void)?

    convenience init(_ value: String, placeholder: String = "", onCommit: ((String) -> Void)? = nil) {
        self.init(frame: .zero)
        stringValue = value
        committed = value
        placeholderString = placeholder
        self.onCommit = onCommit
        isEditable = true
        isSelectable = true
        isBezeled = true
        bezelStyle = .roundedBezel
        controlSize = .small
        font = .systemFont(ofSize: 11)
        lineBreakMode = .byTruncatingTail
        cell?.isScrollable = true
        cell?.wraps = false
        delegate = self
        setAccessibilityLabel(placeholder)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    /// Updates the shown value without clobbering what the user is typing.
    func refresh(_ value: String) {
        committed = value
        if currentEditor() == nil { stringValue = value }
    }

    func commit() {
        guard stringValue != committed else { return }
        committed = stringValue
        onCommit?(stringValue)
    }

    func controlTextDidChange(_ notification: Notification) {
        onEdit?(stringValue)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        commit()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        stringValue = committed
        window?.makeFirstResponder(nil)
        return true
    }
}

@MainActor
enum UI {
    static func label(
        _ text: String,
        size: CGFloat = 11,
        weight: NSFont.Weight = .regular,
        color: NSColor = .labelColor,
        mono: Bool = false,
        digits: Bool = false
    ) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = mono ? .monospacedSystemFont(ofSize: size, weight: weight)
            : digits ? .monospacedDigitSystemFont(ofSize: size, weight: weight)
            : .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.cell?.truncatesLastVisibleLine = true
        return field
    }

    /// Shows a name with its superscripts and subscripts, as the canvas draws it.
    static func setMarkup(_ text: String, on field: NSTextField) {
        let runs = LabelMarkup.runs(text)
        guard runs.contains(where: { $0.script != .normal }), let font = field.font else {
            field.stringValue = LabelMarkup.plainText(text)
            return
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = field.alignment
        paragraph.lineBreakMode = field.lineBreakMode
        let result = NSMutableAttributedString()
        for run in runs {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: field.textColor ?? .labelColor,
                .paragraphStyle: paragraph,
            ]
            if run.script != .normal {
                attributes[.font] = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * 0.72) ?? font
                attributes[.baselineOffset] = font.pointSize * (run.script == .superscript ? 0.36 : -0.18)
            }
            result.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        field.attributedStringValue = result
    }

    static func wrapping(_ text: String, size: CGFloat = 10.5, color: NSColor = .secondaryLabelColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size)
        field.textColor = color
        field.isSelectable = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    static func sectionHeader(_ title: String, detail: String? = nil) -> NSStackView {
        let heading = label(title.uppercased(), size: StudioMetrics.sectionHeaderSize, weight: .semibold, color: .secondaryLabelColor)
        var views: [NSView] = [heading, spacer()]
        if let detail {
            views.append(label(detail, size: StudioMetrics.captionSize, color: .tertiaryLabelColor, digits: true))
        }
        return stack(views, spacing: StudioMetrics.spaceSM)
    }

    static func image(_ symbol: String, size: CGFloat = StudioMetrics.controlIconSize, color: NSColor = .secondaryLabelColor, weight: NSFont.Weight = .medium) -> NSImageView {
        let view = NSImageView(image: StudioTheme.symbol(symbol, size: size, weight: weight))
        view.contentTintColor = color
        view.setContentHuggingPriority(.required, for: .horizontal)
        return view
    }

    static func stack(
        _ views: [NSView],
        _ orientation: NSUserInterfaceLayoutOrientation = .horizontal,
        spacing: CGFloat = 8,
        alignment: NSLayoutConstraint.Attribute? = nil,
        insets: NSEdgeInsets = NSEdgeInsetsZero
    ) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = orientation
        stack.spacing = spacing
        stack.alignment = alignment ?? (orientation == .horizontal ? .centerY : .leading)
        stack.edgeInsets = insets
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setHuggingPriority(.defaultLow, for: .horizontal)
        return stack
    }

    /// Vertical stack whose arranged views all span its width.
    static func column(_ views: [NSView], spacing: CGFloat = 8, insets: NSEdgeInsets = NSEdgeInsetsZero) -> NSStackView {
        let stack = stack(views, .vertical, spacing: spacing, insets: insets)
        for view in views { fill(view, in: stack) }
        return stack
    }

    static func fill(_ view: NSView, in stack: NSStackView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(
            equalTo: stack.widthAnchor,
            constant: -(stack.edgeInsets.left + stack.edgeInsets.right)
        ).isActive = true
    }

    static func spacer() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.init(1), for: .horizontal)
        view.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        return view
    }

    static func divider() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    static func pin(_ view: NSView, to container: NSView, insets: NSEdgeInsets = NSEdgeInsetsZero) {
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: container.topAnchor, constant: insets.top),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: insets.left),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -insets.right),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -insets.bottom),
        ])
    }

    /// A vertically scrolling, transparent scroll view whose document tracks its width.
    static func scroll(_ document: NSView) -> NSScrollView {
        let scroll = EdgeScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let holder = FlippedView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        pin(document, to: holder)
        scroll.documentView = holder
        NSLayoutConstraint.activate([
            holder.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            holder.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            holder.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        return scroll
    }
}

/// Coalesces change notifications from the model into one refresh per run loop turn.
@MainActor
final class Coalescer {
    private var scheduled = false
    private var cancellables: Set<AnyCancellable> = []
    private let refresh: () -> Void

    init(_ publishers: [ObservableObjectPublisher], refresh: @escaping () -> Void) {
        self.refresh = refresh
        for publisher in publishers {
            publisher.sink { [weak self] in
                MainActor.assumeIsolated { self?.schedule() }
            }
            .store(in: &cancellables)
        }
    }

    func schedule() {
        guard !scheduled else { return }
        scheduled = true
        // `objectWillChange` fires before the value lands. The common mode keeps panels
        // live while a slider or divider is being tracked.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scheduled = false
                self.refresh()
            }
        }
    }
}
