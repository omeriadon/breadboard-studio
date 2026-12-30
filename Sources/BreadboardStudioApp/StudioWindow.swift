import AppKit
import CircuitCanvas

/// Lets a focused canvas or text view keep its bare-letter keys (R rotates the part being
/// placed) instead of the menu claiming them first.
class StudioWindow: NSWindow {
    /// A canvas that ignores the key sends it back up to the window, which must not forward it again.
    private var isForwardingKey = false

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        if !isForwardingKey, event.type == .keyDown, flags.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "r",
           let responder = firstResponder, responder is CircuitCanvasNSView || responder is PCBCanvasNSView || responder is NSTextView {
            isForwardingKey = true
            defer { isForwardingKey = false }
            responder.keyDown(with: event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The document window, with the larger concentric corners. Sheets keep the system's.
final class MainStudioWindow: StudioWindow, ConcentricCornerWindow {
    @objc dynamic var _cornerRadius: CGFloat { WindowCorners.radius }
}

/// Base for the modal sheets presented over the studio window.
@MainActor
class StudioSheetController: NSWindowController {
    var onClose: (() -> Void)?

    init(size: NSSize) {
        let window = StudioWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let content = FlippedView(frame: NSRect(origin: .zero, size: size))
        if #available(macOS 26.0, *) { content.prefersCompactControlSizeMetrics = false }
        window.contentView = content
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Fills the sheet with `view` at a fixed size.
    func install(_ view: NSView) {
        guard let content = window?.contentView else { return }
        UI.pin(view, to: content)
    }

    func present(on parent: NSWindow) {
        guard let window else { return }
        parent.beginSheet(window)
    }

    func dismiss() {
        guard let window, let parent = window.sheetParent else { return }
        parent.endSheet(window)
        onClose?()
    }

    /// Esc closes the sheet.
    @objc func cancel(_ sender: Any?) { dismiss() }
}
