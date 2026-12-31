import AppKit

/// The one segmented control of the studio: the glass capsule used at the top of the sidebars.
/// Segments show a symbol, a title or both.
final class GlassSegmentedControl: NSSegmentedControl {
    struct Segment {
        var title: String?
        var symbol: String?
        var toolTip: String?

        init(_ title: String? = nil, symbol: String? = nil, toolTip: String? = nil) {
            self.title = title
            self.symbol = symbol
            self.toolTip = toolTip
        }
    }

    /// Called when the user picks a segment. Setting `selectedSegment` does not call it.
    var onSelect: ((Int) -> Void)?

    init(_ segments: [Segment], controlSize: NSControl.ControlSize = .regular, fillsEqually: Bool = true) {
        super.init(frame: .zero)
        segmentCount = segments.count
        trackingMode = .selectOne
        segmentStyle = .automatic
        segmentDistribution = fillsEqually ? .fillEqually : .fit
        self.controlSize = controlSize
        font = .systemFont(ofSize: NSFont.systemFontSize(for: controlSize))
        selectedSegmentBezelColor = nil
        if #available(macOS 26.0, *) {
            borderShape = .capsule
        }
        if #available(macOS 27.0, *) {
            role = .tabs
        }
        for (index, segment) in segments.enumerated() {
            if let symbol = segment.symbol {
                let size: CGFloat = controlSize == .regular ? 13 : 11
                setImage(StudioTheme.symbol(symbol, size: size, weight: .medium, description: segment.title ?? segment.toolTip),
                         forSegment: index)
                if segment.title != nil { setImageScaling(.scaleProportionallyDown, forSegment: index) }
            }
            setLabel(segment.title ?? "", forSegment: index)
            if let toolTip = segment.toolTip { setToolTip(toolTip, forSegment: index) }
        }
        selectedSegment = 0
        target = self
        action = #selector(choose)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func choose() {
        guard selectedSegment >= 0 else { return }
        onSelect?(selectedSegment)
    }
}
