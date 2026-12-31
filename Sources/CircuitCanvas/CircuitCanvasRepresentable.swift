#if os(macOS)
import AppKit
import CircuitCore
import CircuitEngine
import Combine

/// Imperative controller exposed to AppKit toolbars and menu items to drive zoom, fit, and placement operations.
@MainActor
public final class CanvasController: ObservableObject {
    public weak var canvasView: CircuitCanvasNSView?

    @Published public var zoomPercentage: Int = 100

    /// Set while the main pane shows the board layout; zoom commands go there instead.
    public weak var pcbView: PCBCanvasNSView? {
        didSet {
            guard pcbView !== oldValue else { return }
            report(zoom: pcbView?.zoomPercentage ?? canvasView.map { Int(($0.zoom * 100).rounded()) } ?? 100)
        }
    }

    private func report(zoom percentage: Int) {
        // A turn later: this can be reached while the window is refreshing.
        Task { @MainActor [weak self] in
            if self?.zoomPercentage != percentage { self?.zoomPercentage = percentage }
        }
    }

    public func pcbZoomDidChange(_ zoom: CGFloat) {
        if pcbView != nil { report(zoom: Int((zoom * 100).rounded())) }
    }

    /// Lets the window switch away from the board layout before a part is placed.
    public var onBeginPlacement: (() -> Void)?

    public init() {}

    public func attach(_ view: CircuitCanvasNSView) {
        self.canvasView = view
        let initialPct = Int((view.zoom * 100.0).rounded())
        if zoomPercentage != initialPct {
            zoomPercentage = initialPct
        }
        view.onZoomChange = { [weak self] zoom in
            let pct = Int((zoom * 100.0).rounded())
            Task { @MainActor [weak self] in
                guard let self, self.pcbView == nil, self.zoomPercentage != pct else { return }
                self.zoomPercentage = pct
            }
        }
    }

    public func zoomIn() {
        if let pcbView { return pcbView.zoomBy(factor: 1.25) }
        canvasView?.zoomBy(factor: 1.25)
    }

    public func zoomOut() {
        if let pcbView { return pcbView.zoomBy(factor: 1.0 / 1.25) }
        canvasView?.zoomBy(factor: 1.0 / 1.25)
    }

    public func resetZoom() {
        if let pcbView { return pcbView.resetZoom() }
        canvasView?.resetZoom()
    }

    public func zoomToFit() {
        if let pcbView { return pcbView.zoomToFit() }
        canvasView?.zoomToFitVisibleArea()
    }

    public func centerView() {
        canvasView?.centerContent()
    }

    public func reveal(componentID: UUID) {
        pcbView?.reveal(componentID: componentID)
        canvasView?.reveal(componentID: componentID)
    }

    public func beginInteractivePlacement(part: SavedPart) {
        canvasView?.beginInteractivePlacement(part: part)
    }

    public func beginInteractivePlacement(typeID: String) {
        onBeginPlacement?()
        canvasView?.beginInteractivePlacement(typeID: typeID)
    }

    public func beginInteractiveBreadboardPlacement(kind: BreadboardKind) {
        onBeginPlacement?()
        canvasView?.beginInteractiveBreadboardPlacement(kind: kind)
    }

    public func cancelInteractivePlacement() {
        canvasView?.cancelInteractivePlacement()
    }
}
#endif
