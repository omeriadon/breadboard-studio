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
                guard let self, self.zoomPercentage != pct else { return }
                self.zoomPercentage = pct
            }
        }
    }

    public func zoomIn() {
        canvasView?.zoomBy(factor: 1.25)
    }

    public func zoomOut() {
        canvasView?.zoomBy(factor: 1.0 / 1.25)
    }

    public func resetZoom() {
        canvasView?.resetZoom()
    }

    public func zoomToFit() {
        canvasView?.zoomToFit()
    }

    public func centerView() {
        canvasView?.centerContent()
    }

    public func reveal(componentID: UUID) {
        canvasView?.reveal(componentID: componentID)
    }

    public func beginInteractivePlacement(typeID: String) {
        canvasView?.beginInteractivePlacement(typeID: typeID)
    }

    public func beginInteractiveBreadboardPlacement(kind: BreadboardKind) {
        canvasView?.beginInteractiveBreadboardPlacement(kind: kind)
    }

    public func cancelInteractivePlacement() {
        canvasView?.cancelInteractivePlacement()
    }
}
#endif
