import AppKit

/// A floating sidebar whose corners stay concentric with the window's.
final class SidebarContainerView: NSView {
    private let glass: NSGlassEffectView

    init(_ content: NSView) {
        glass = StudioTheme.glass(content, interactive: false)
        super.init(frame: .zero)
        glass.autoresizingMask = [.width, .height]
        glass.frame = bounds
        addSubview(glass)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var cornerConfiguration: NSViewCornerConfiguration? {
        .uniformCorners(radius: .containerConcentric(StudioTheme.panelRadius))
    }

    override func viewDidChangeEffectiveCornerRadii() {
        super.viewDidChangeEffectiveCornerRadii()
        glass.cornerRadius = effectiveCornerRadii?.topLeft ?? StudioTheme.panelRadius
    }
}
