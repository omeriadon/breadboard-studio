import AppKit
import CircuitCore

/// The right sidebar's SPICE netlist, with copy and save.
@MainActor
final class NetlistPanelView: FlippedView, ScrollEdgeExtending {
    private let viewModel: () -> StudioViewModel
    private let textView = NSTextView(frame: .zero)
    private var shownDocument: CircuitDocument?

    init(viewModel: @escaping () -> StudioViewModel) {
        self.viewModel = viewModel
        super.init(frame: .zero)

        textView.isEditable = false
        textView.drawsBackground = false
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 8, height: 4)
        // Netlist lines never wrap.
        let unbounded = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.maxSize = unbounded
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.size = unbounded
        textView.setAccessibilityLabel("SPICE netlist")

        let scroll = EdgeScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        let header = UI.stack(
            [UI.label("SPICE Netlist", size: StudioMetrics.panelTitleSize, weight: .semibold), UI.spacer()],
            insets: NSEdgeInsets(top: StudioMetrics.panelVertical, left: StudioMetrics.panelHorizontal,
                                 bottom: StudioMetrics.panelVertical, right: StudioMetrics.panelHorizontal)
        )
        let copy = ActionButton("Copy") { [viewModel] in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(SPICEExporter.export(document: viewModel().document), forType: .string)
            viewModel().showToast("Copied netlist")
        }
        let save = ActionButton("Save .cir…") { [viewModel] in viewModel().exportSPICE() }
        for button in [copy, save] {
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        }
        let footer = UI.stack([copy, save], spacing: 8, insets: NSEdgeInsets(
            top: StudioMetrics.spaceMD, left: StudioMetrics.panelHorizontal,
            bottom: StudioMetrics.panelVertical, right: StudioMetrics.panelHorizontal
        ))
        footer.distribution = .fillEqually

        UI.pin(ScrollEdgeBarsView(scroll: scroll, top: header, bottom: footer), to: self)
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update() {
        let document = viewModel().document
        guard document != shownDocument else { return }
        shownDocument = document
        textView.string = SPICEExporter.export(document: document)
        textView.sizeToFit()
    }
}
