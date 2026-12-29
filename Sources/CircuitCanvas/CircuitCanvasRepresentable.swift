import AppKit
import CircuitCore
import CircuitEngine
import SwiftUI

/// Imperative controller exposed to SwiftUI toolbars and menu items to drive zoom & fit operations.
public final class CanvasController: ObservableObject {
    weak var canvasView: CircuitCanvasNSView?

    @Published public var zoomPercentage: Int = 100

    public init() {}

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
}

/// SwiftUI bridge wrapping the high-performance AppKit `CircuitCanvasNSView`.
public struct CircuitCanvasRepresentable: NSViewRepresentable {
    public var document: CircuitDocument
    public var snapshot: SimulationSnapshot
    public var tool: CanvasTool
    public var selection: CanvasSelection
    public var displayOptions: CanvasDisplayOptions
    public var callbacks: CanvasInteractionCallbacks
    public var controller: CanvasController?
    public var isSimulating: Bool

    public init(
        document: CircuitDocument,
        snapshot: SimulationSnapshot,
        tool: CanvasTool,
        selection: CanvasSelection,
        displayOptions: CanvasDisplayOptions,
        callbacks: CanvasInteractionCallbacks,
        controller: CanvasController? = nil,
        isSimulating: Bool = false
    ) {
        self.document = document
        self.snapshot = snapshot
        self.tool = tool
        self.selection = selection
        self.displayOptions = displayOptions
        self.callbacks = callbacks
        self.controller = controller
        self.isSimulating = isSimulating
    }

    public func makeNSView(context: Context) -> CircuitCanvasNSView {
        let view = CircuitCanvasNSView(frame: .zero)
        controller?.canvasView = view
        view.onZoomChange = { [weak controller] zoom in
            let pct = Int((zoom * 100.0).rounded())
            if controller?.zoomPercentage != pct {
                DispatchQueue.main.async {
                    controller?.zoomPercentage = pct
                }
            }
        }
        view.document = document
        view.snapshot = snapshot
        view.tool = tool
        view.selection = selection
        var effectiveOptions = displayOptions
        if isSimulating {
            effectiveOptions.isSimulating = true
        }
        view.displayOptions = effectiveOptions
        view.callbacks = callbacks
        view.isSimulating = effectiveOptions.isSimulating
        DispatchQueue.main.async {
            view.zoomToFit(animated: false)
        }
        return view
    }

    public func updateNSView(_ nsView: CircuitCanvasNSView, context: Context) {
        controller?.canvasView = nsView
        nsView.callbacks = callbacks
        if nsView.tool != tool {
            nsView.tool = tool
        }
        var effectiveOptions = displayOptions
        if isSimulating {
            effectiveOptions.isSimulating = true
        }
        if nsView.displayOptions != effectiveOptions {
            nsView.displayOptions = effectiveOptions
        }
        if nsView.isSimulating != effectiveOptions.isSimulating {
            nsView.isSimulating = effectiveOptions.isSimulating
        }
        if nsView.document != document {
            nsView.document = document
        }
        if nsView.selection != selection {
            nsView.selection = selection
        }
        nsView.snapshot = snapshot
    }
}
