import AppKit

/// A floating sidebar whose corners stay concentric with the window's, with a compact
/// tab strip over its pages. Hidden pages stay alive.
final class SidebarContainerView: NSView {
    private let glass: NSGlassEffectView
    private let control: NSSegmentedControl
    private var pages: [NSView]
    private var holders: [NSView] = []
    var onSelectPage: ((Int) -> Void)?

    var selectedPage: Int { control.selectedSegment }

    init(_ pages: [(title: String, view: NSView)]) {
        self.pages = pages.map(\.view)
        control = NSSegmentedControl(labels: pages.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
        let content = FlippedView()
        glass = StudioTheme.glass(content, interactive: false)
        super.init(frame: .zero)

        control.selectedSegment = 0
        control.segmentDistribution = .fillEqually
        control.controlSize = .small
        control.target = self
        control.action = #selector(pageChanged)
        control.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(control)
        // Yields while the sidebar is collapsed to zero width.
        let trailing = control.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10)
        trailing.priority = .defaultHigh
        NSLayoutConstraint.activate([
            control.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            control.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            trailing,
        ])

        for (index, page) in self.pages.enumerated() {
            let holder = FlippedView()
            holder.translatesAutoresizingMaskIntoConstraints = false
            holder.isHidden = index != 0
            content.addSubview(holder)
            NSLayoutConstraint.activate([
                holder.topAnchor.constraint(equalTo: control.bottomAnchor, constant: 4),
                holder.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                holder.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                holder.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
            holders.append(holder)
            UI.pin(page, to: holder)
        }

        glass.autoresizingMask = [.width, .height]
        glass.frame = bounds
        addSubview(glass)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Replaces a page's view, e.g. when another document comes to the front.
    func setPage(_ view: NSView, at index: Int) {
        pages[index].removeFromSuperview()
        pages[index] = view
        UI.pin(view, to: holders[index])
    }

    @objc private func pageChanged() {
        for (index, holder) in holders.enumerated() {
            holder.isHidden = index != control.selectedSegment
        }
        onSelectPage?(control.selectedSegment)
    }

    override var cornerConfiguration: NSViewCornerConfiguration? {
        .uniformCorners(radius: .containerConcentric(StudioTheme.panelRadius))
    }

    override func viewDidChangeEffectiveCornerRadii() {
        super.viewDidChangeEffectiveCornerRadii()
        glass.cornerRadius = effectiveCornerRadii?.topLeft ?? StudioTheme.panelRadius
    }
}
