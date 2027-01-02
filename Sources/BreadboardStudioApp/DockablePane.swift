import AppKit

/// The top bar every pane shares: title, the pane's own controls, then window buttons.
/// Minimised, it is the whole pane: title and a plus button.
final class PaneHeaderView: FlippedView {
    static let height = StudioMetrics.paneHeaderHeight

    /// Screen locations of a drag on the bar. `nil` makes the bar fixed.
    var onDragBegan: ((NSPoint) -> Void)?
    var onDragMoved: ((NSPoint) -> Void)?
    var onDragEnded: ((NSPoint) -> Void)?

    var onMinimise: (() -> Void)?
    var onRestore: (() -> Void)?
    var onClose: (() -> Void)?
    /// Moves the pane out into its own window, or back.
    var onToggleFloating: (() -> Void)? {
        didSet { apply() }
    }

    /// Off for a panel that can only be closed.
    var canMinimise = true { didSet { apply() } }
    var isMinimised = false { didSet { if isMinimised != oldValue { apply() } } }
    var isFloating = false { didSet { if isFloating != oldValue { apply() } } }
    /// Off where the bar is too narrow for the title beside the pane's own controls.
    var showsTitle = true { didSet { titleLabel.isHidden = !showsTitle } }

    private let title: String
    private let titleLabel: NSTextField
    private let accessoryStack = UI.stack([], spacing: 8)
    private var minimiseButton: ActionButton!
    private var floatButton: ActionButton!
    private var restoreButton: ActionButton!
    private var closeButton: ActionButton!

    init(title: String, symbol: String? = nil) {
        self.title = title
        titleLabel = UI.label(title, size: StudioMetrics.compactBodySize + 1, weight: .semibold)
        super.init(frame: .zero)
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        floatButton = ActionButton.icon("macwindow.on.rectangle", label: "Open in Window", size: 11) { [weak self] in
            self?.onToggleFloating?()
        }
        minimiseButton = ActionButton.icon("minus", label: "Minimise \(title)", size: 11) { [weak self] in self?.onMinimise?() }
        restoreButton = ActionButton.icon("plus", label: "Restore \(title)", size: 11) { [weak self] in self?.onRestore?() }
        closeButton = ActionButton.icon("xmark", label: "Close \(title)", size: 10) { [weak self] in self?.onClose?() }

        let icon = symbol.map { [UI.image($0, size: 12, color: .labelColor)] } ?? []
        let row = UI.stack(
            icon + [titleLabel, accessoryStack, UI.spacer(), floatButton, minimiseButton, restoreButton, closeButton],
            spacing: 6, insets: NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 10)
        )
        row.detachesHiddenViews = true
        UI.pin(row, to: self)
        let height = heightAnchor.constraint(equalToConstant: Self.height)
        height.priority = .defaultHigh
        height.isActive = true
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setAccessories(_ views: [NSView]) {
        accessoryStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        views.forEach(accessoryStack.addArrangedSubview)
    }

    private func apply() {
        accessoryStack.isHidden = isMinimised
        floatButton.isHidden = isMinimised || onToggleFloating == nil
        minimiseButton.isHidden = isMinimised || !canMinimise
        restoreButton.isHidden = !isMinimised
        closeButton.isHidden = isMinimised
        let label = isFloating ? "Dock in Main Window" : "Open in Window"
        floatButton.image = StudioTheme.symbol(isFloating ? "dock.rectangle" : "macwindow.on.rectangle", size: 11, description: label)
        floatButton.toolTip = label
        floatButton.setAccessibilityLabel(label)
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            menu.addItem(NSMenuItem(title: title, action: action, keyEquivalent: ""))
            menu.items.last?.target = self
        }
        if onToggleFloating != nil { add(isFloating ? "Dock in Main Window" : "Open in Window", #selector(menuFloat)) }
        if canMinimise { add(isMinimised ? "Restore" : "Minimise", #selector(menuMinimise)) }
        add("Close", #selector(menuClose))
        return menu
    }

    @objc private func menuFloat() { onToggleFloating?() }
    @objc private func menuMinimise() { isMinimised ? onRestore?() : onMinimise?() }
    @objc private func menuClose() { onClose?() }

    override func mouseDown(with event: NSEvent) {
        guard let onDragBegan, let window else { return super.mouseDown(with: event) }
        onDragBegan(window.convertPoint(toScreen: event.locationInWindow))
        // Tracked here rather than through `mouseDragged`, as the pane can change windows mid-drag.
        while let next = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture,
                                         inMode: .eventTracking, dequeue: true) {
            if next.type == .leftMouseUp {
                onDragEnded?(NSEvent.mouseLocation)
                break
            }
            onDragMoved?(NSEvent.mouseLocation)
        }
    }
}

/// The window of a torn-off pane: borderless, so its top bar is the pane's own.
private final class PaneWindow: NSPanel {
    var onClose: (() -> Void)?

    init(contentRect: NSRect, resizable: Bool) {
        super.init(contentRect: contentRect,
                   styleMask: resizable ? [.borderless, .resizable] : [.borderless],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = false
        // Clicking a button must not pull the keyboard away from the canvas.
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isExcludedFromWindowsMenu = false
    }

    override var canBecomeKey: Bool { true }
    override func performClose(_ sender: Any?) { onClose?() }
}

/// A pane that docks anywhere over the canvas, snaps to its edges, minimises to a bar, or lives in
/// a window of its own. Its views are built once per document and move between the two places.
@MainActor
final class DockablePane: NSObject, NSWindowDelegate {
    struct Metrics {
        /// The size while docked away from the bottom, and a new window's size.
        var size: () -> CGSize
        /// Docked along the bottom edge (not in a corner), the pane takes the whole width.
        var spansBottom = false
        var isResizable = false
        var minimumSize = CGSize(width: 240, height: 120)
    }

    let title: String
    let header: PaneHeaderView
    /// Header above content; this is what moves between the glass surface and the window.
    let body = FlippedView()
    /// The floating surface inside the main window.
    let surface: any GlassSurface

    private(set) var state: PaneState {
        didSet { if state != oldValue { save() } }
    }
    private let key: String
    private let defaults: UserDefaults
    private let metrics: Metrics
    private let content = NSView()
    private let divider = UI.divider()
    private var window: PaneWindow?
    private var drag: (start: NSPoint, offset: CGSize, moved: Bool)?

    /// The room docked panes may use, in the coordinates of the surface's superview.
    var dockArea: () -> CGRect = { .zero }
    /// The main window, while it can take a docked pane.
    var mainWindow: () -> NSWindow? = { nil }
    /// The pane moved, resized or changed state; lay out again.
    var onChange: (() -> Void)?

    /// Whether the user has the pane open at all.
    var isShown = false {
        didSet { if isShown != oldValue { sync() } }
    }
    /// Set while the main window is closed, so no pane is left behind on its own.
    var isSuspended = false {
        didSet { if isSuspended != oldValue { sync() } }
    }

    var isFloating: Bool { state.isFloating }
    var isMinimised: Bool { state.isMinimised }
    var floatingWindow: NSWindow? { window }
    var isFloatingVisible: Bool { window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false }

    init(id: String, title: String, symbol: String? = nil, initialPosition: PanePosition,
         metrics: Metrics, defaults: UserDefaults = .standard, onClose: @escaping () -> Void) {
        self.title = title
        key = "studio.pane.\(id)"
        self.defaults = defaults
        self.metrics = metrics
        state = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(PaneState.self, from: $0) }
            ?? PaneState(position: initialPosition)
        header = PaneHeaderView(title: title, symbol: symbol)
        surface = StudioTheme.glass(FlippedView())
        super.init()

        UI.pin(UI.column([header, divider, content], spacing: 0), to: body)
        content.setContentHuggingPriority(.init(1), for: .vertical)
        body.wantsLayer = true
        body.layer?.cornerRadius = StudioMetrics.paneRadius
        body.layer?.masksToBounds = true

        header.onClose = onClose
        header.onMinimise = { [weak self] in self?.setMinimised(true) }
        header.onRestore = { [weak self] in self?.setMinimised(false) }
        header.onToggleFloating = { [weak self] in
            guard let self else { return }
            setFloating(!state.isFloating)
        }
        header.onDragBegan = { [weak self] in self?.beginDrag(at: $0) }
        header.onDragMoved = { [weak self] in self?.drag(to: $0) }
        header.onDragEnded = { [weak self] in self?.endDrag(at: $0) }

        surface.isHidden = true
        applyState()
        sync()
    }

    /// Takes the place another document's pane of the same kind is in, so switching tabs
    /// doesn't move it.
    func adopt(_ other: DockablePane) {
        guard other.state != state else { return }
        state = other.state
        applyState()
        sync()
        resizeWindow()
    }

    /// Replaces the pane's views, e.g. when another document comes to the front.
    func setContent(_ view: NSView?, accessories: [NSView] = []) {
        content.subviews.forEach { $0.removeFromSuperview() }
        header.setAccessories(accessories)
        if let view { UI.pin(view, to: content) }
    }

    func setMinimised(_ minimised: Bool) {
        guard minimised != state.isMinimised else { return }
        rememberWindowFrame()
        state.isMinimised = minimised
        state.minimisedPosition = nil
        applyState()
        resizeWindow()
        onChange?()
    }

    /// The button and menu route between the main window and a window of its own.
    func setFloating(_ floating: Bool) {
        guard floating != state.isFloating else { return }
        if floating {
            state.isFloating = true
        } else {
            rememberWindowFrame()
            state.isFloating = false
        }
        applyState()
        sync()
        onChange?()
    }

    // MARK: - Docked layout

    private var barSize: CGSize {
        header.layoutSubtreeIfNeeded()
        return CGSize(width: max(150, header.fittingSize.width), height: PaneHeaderView.height)
    }

    /// The frame of the docked surface.
    func dockedFrame(in area: CGRect) -> CGRect {
        let size = metrics.size()
        var frame = PaneGeometry.frame(state.position, size: size, in: area)
        if spans {
            frame = CGRect(x: area.minX, y: area.maxY - frame.height, width: area.width, height: frame.height)
        }
        guard state.isMinimised else { return frame }
        let bar = barSize
        let position = state.minimisedPosition ?? PaneGeometry.minimisedPosition(of: frame, barSize: bar, in: area)
        return PaneGeometry.frame(position, size: bar, in: area)
    }

    private var spans: Bool {
        metrics.spansBottom && state.position.y >= 1 && state.position.x > 0 && state.position.x < 1
    }

    /// How much of the bottom of `area` this pane takes away from the canvas and other panes.
    func bottomCoverage(in area: CGRect) -> CGFloat {
        guard isShown, !state.isFloating, !state.isMinimised, spans else { return 0 }
        return dockedFrame(in: area).height
    }

    // MARK: - Dragging

    /// The pane's top left corner on screen.
    private var screenTopLeft: NSPoint? {
        if state.isFloating, let window { return NSPoint(x: window.frame.minX, y: window.frame.maxY) }
        guard let host = surface.superview, let window = host.window else { return nil }
        let rect = window.convertToScreen(host.convert(surface.frame, to: nil))
        return NSPoint(x: rect.minX, y: rect.maxY)
    }

    func beginDrag(at point: NSPoint) {
        guard let corner = screenTopLeft else { return }
        drag = (point, CGSize(width: point.x - corner.x, height: corner.y - point.y), false)
    }

    func drag(to point: NSPoint) {
        guard var current = drag else { return }
        if !current.moved, hypot(point.x - current.start.x, point.y - current.start.y) < 3 { return }
        current.moved = true
        if !state.isFloating, let main = mainWindow(), !main.frame.contains(point) {
            // Torn off: carry on dragging the new window.
            let width = state.isMinimised ? barSize.width : metrics.size().width
            current.offset.width = min(current.offset.width, max(0, width - 40))
            state.isFloating = true
            applyState()
            sync(topLeft: NSPoint(x: point.x - current.offset.width, y: point.y + current.offset.height))
            onChange?()
        }
        drag = current
        if state.isFloating {
            window?.setFrameTopLeftPoint(NSPoint(x: point.x - current.offset.width, y: point.y + current.offset.height))
        } else {
            place(topLeft: NSPoint(x: point.x - current.offset.width, y: point.y + current.offset.height))
        }
    }

    func endDrag(at point: NSPoint) {
        guard let finished = drag else { return }
        drag = nil
        guard finished.moved, state.isFloating else { return }
        if let main = mainWindow(), main.frame.contains(point) {
            rememberWindowFrame()
            state.isFloating = false
            applyState()
            sync()
            place(topLeft: NSPoint(x: point.x - finished.offset.width, y: point.y + finished.offset.height))
        } else {
            rememberWindowFrame()
        }
        onChange?()
    }

    private func place(topLeft: NSPoint) {
        guard let host = surface.superview, let window = host.window else { return }
        let origin = host.convert(window.convertPoint(fromScreen: topLeft), from: nil)
        let area = dockArea()
        if state.isMinimised {
            state.minimisedPosition = PaneGeometry.position(of: origin, size: barSize, in: area)
        } else {
            state.position = PaneGeometry.position(of: origin, size: metrics.size(), in: area)
        }
        onChange?()
    }

    // MARK: - Docked / floating

    private func applyState() {
        header.isMinimised = state.isMinimised
        header.isFloating = state.isFloating
        content.isHidden = state.isMinimised
        divider.isHidden = state.isMinimised
    }

    /// Puts the body where the state says it belongs and shows or hides it.
    private func sync(topLeft: NSPoint? = nil) {
        let visible = isShown && !isSuspended
        // Hidden views keep their monitors and timers off.
        body.isHidden = !visible
        if state.isFloating {
            surface.isHidden = true
            if visible {
                let window = window ?? makeWindow(topLeft: topLeft)
                if window.contentView?.subviews.contains(body) != true {
                    surface.contentView = FlippedView()
                    if let backing = window.contentView { UI.pin(body, to: backing) }
                }
                window.orderFront(nil)
            } else {
                window?.orderOut(nil)
            }
        } else {
            if let window {
                self.window = nil
                window.delegate = nil
                body.removeFromSuperview()
                window.orderOut(nil)
            }
            if surface.contentView !== body {
                body.translatesAutoresizingMaskIntoConstraints = true
                surface.contentView = body
            }
            surface.isHidden = !visible
        }
    }

    private func makeWindow(topLeft: NSPoint?) -> PaneWindow {
        let screens = NSScreen.screens.map(\.visibleFrame)
        var frame = state.windowFrame ?? defaultWindowFrame()
        if let topLeft { frame.origin = CGPoint(x: topLeft.x, y: topLeft.y - frame.height) }
        if state.isMinimised {
            let bar = barSize
            frame = CGRect(x: frame.minX, y: frame.maxY - bar.height, width: bar.width, height: bar.height)
        } else if !metrics.isResizable {
            let size = metrics.size()
            frame = CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
        }
        frame = PaneGeometry.onScreen(frame, screens: screens)

        let window = PaneWindow(contentRect: frame, resizable: metrics.isResizable)
        window.title = title
        window.onClose = header.onClose
        window.delegate = self
        let backing = BoxView(fill: .windowBackgroundColor, radius: StudioMetrics.paneRadius)
        window.contentView = backing
        applyLimits(to: window)
        window.setFrame(frame, display: false)
        self.window = window
        return window
    }

    private func defaultWindowFrame() -> CGRect {
        let size = metrics.size()
        let main = mainWindow()?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        return CGRect(x: main.minX + 80, y: main.minY + 80, width: size.width, height: size.height)
    }

    private func applyLimits(to window: NSWindow) {
        guard metrics.isResizable else { return }
        window.contentMinSize = state.isMinimised ? .zero : metrics.minimumSize
    }

    /// Matches the window to the content: after minimising, restoring or a change of height.
    func resizeWindow() {
        guard state.isFloating, let window else { return }
        applyLimits(to: window)
        var size: CGSize
        if state.isMinimised {
            size = barSize
        } else if metrics.isResizable {
            guard window.frame.height <= PaneHeaderView.height else { return }
            size = state.windowFrame?.size ?? metrics.size()
        } else {
            size = metrics.size()
        }
        guard size != window.frame.size else { return }
        let top = window.frame.maxY
        window.setFrame(CGRect(x: window.frame.minX, y: top - size.height, width: size.width, height: size.height),
                        display: true)
    }

    private func rememberWindowFrame() {
        guard state.isFloating, let window else { return }
        if !state.isMinimised {
            state.windowFrame = window.frame
        } else if var frame = state.windowFrame {
            // Keep the full size, at the bar's new place.
            frame.origin = CGPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
            state.windowFrame = frame
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: key) }
    }

    // MARK: - NSWindowDelegate

    func windowDidEndLiveResize(_ notification: Notification) { rememberWindowFrame() }
    func windowDidMove(_ notification: Notification) {
        if drag == nil { rememberWindowFrame() }
    }
    func windowDidChangeOcclusionState(_ notification: Notification) { onChange?() }
}
