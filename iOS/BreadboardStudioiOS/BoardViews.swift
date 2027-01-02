import CircuitCanvas
import CircuitCore
import CircuitEngine
import Combine
import SceneKit
import SwiftUI
import UIKit

// MARK: - PCB

/// The board layout: pan, zoom and pick parts.
final class BoardCanvasUIView: UIView, ZoomableCanvas, UIGestureRecognizerDelegate {
    private let model: EditorModel
    private var observers: Set<AnyCancellable> = []
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    private var followsContent = true
    private var shown: CircuitDocument?
    private var copper = PCBCopperModel(document: CircuitDocument())
    private var silkLabels: [PCBSilkLabel] = []
    private var airwires: [RatsnestAirwire] = []
    var visibleFrame: CGRect = .zero {
        didSet { if oldValue != visibleFrame { update() } }
    }

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        isOpaque = true
        contentMode = .redraw
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.allowedScrollTypesMask = .all
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        for gesture in [pan, pinch] as [UIGestureRecognizer] {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
        model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.update() }
            .store(in: &observers)
        model.reveal.sink { [weak self] id in self?.reveal(componentID: id) }.store(in: &observers)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: BoardCanvasUIView, _) in
            view.setNeedsDisplay()
        }
        accessibilityLabel = "PCB layout"
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update() {
        let document = model.boardDocument
        if document != shown {
            shown = document
            copper = PCBCopperModel(document: document)
            silkLabels = PCBSilkscreen.labels(boards: document.pcbBoards, model: copper)
            airwires = PCBSyncEngine.ratsnestReport(document: document).airwires
        }
        fitIfFollowing()
        setNeedsDisplay()
    }

    private var scene: PCBBoardScene {
        PCBBoardScene(
            document: shown ?? CircuitDocument(), copper: copper, silkLabels: silkLabels, airwires: airwires,
            activeLayer: model.boardLayer, zoom: zoom
        )
    }

    private var fitArea: CGRect { clearFrame.insetBy(dx: 16, dy: 16) }

    /// The part of the view no chrome covers.
    private var clearFrame: CGRect {
        var area = bounds.inset(by: safeAreaInsets)
        if window != nil, !visibleFrame.isEmpty {
            let clear = convert(visibleFrame, from: nil).intersection(bounds)
            if !clear.isEmpty { area = clear }
        }
        return area
    }

    private func fitIfFollowing() {
        guard followsContent, let content = scene.bounds else { return }
        let fullArea = fitArea
        guard fullArea.width > 0, fullArea.height > 0, content.width > 0, content.height > 0 else { return }
        let area = CanvasFit.area(for: content.size, in: fullArea, clearOf: clearFrame, limit: 4)
        zoom = max(0.25, min(4, min(area.width / content.width, area.height / content.height)))
        offset = CGPoint(x: area.midX - content.midX * zoom, y: area.midY - content.midY * zoom)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        update()
    }

    func zoomToFit() {
        followsContent = true
        update()
    }

    func zoomBy(_ factor: CGFloat) {
        zoomBy(factor, around: CGPoint(x: fitArea.midX, y: fitArea.midY))
    }

    private func zoomBy(_ factor: CGFloat, around anchor: CGPoint) {
        followsContent = false
        let next = max(0.25, min(20, zoom * factor))
        let scale = next / zoom
        zoom = next
        offset = CGPoint(x: anchor.x - (anchor.x - offset.x) * scale, y: anchor.y - (anchor.y - offset.y) * scale)
        setNeedsDisplay()
    }

    private func reveal(componentID: UUID) {
        guard let placement = shown?.pcbFootprints.first(where: { $0.componentID == componentID }) else { return }
        let point = PCBBoardScene.canvasPoint(placement.positionMM)
        let view = CGPoint(x: point.x * zoom + offset.x, y: point.y * zoom + offset.y)
        guard !fitArea.contains(view) else { return }
        followsContent = false
        offset.x += fitArea.midX - view.x
        offset.y += fitArea.midY - view.y
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let settings = model.settings
        let theme = CanvasTheme(
            isDark: settings.themePreset.forcesDarkAppearance ?? (traitCollection.userInterfaceStyle == .dark),
            accentHex: settings.accentHex,
            themePreset: settings.themePreset,
            gridOpacity: settings.gridOpacity
        )
        ctx.setFillColor(theme.canvasBackground)
        ctx.fill(bounds)
        guard scene.bounds != nil else {
            let text = "No parts on the board" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.preferredFont(forTextStyle: .subheadline),
                .foregroundColor: UIColor.secondaryLabel
            ]
            let size = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: fitArea.midX - size.width / 2, y: fitArea.midY - size.height / 2),
                      withAttributes: attributes)
            return
        }
        ctx.translateBy(x: offset.x, y: offset.y)
        ctx.scaleBy(x: zoom, y: zoom)
        let scene = scene
        ComponentRenderer.withViewZoom(zoom) { scene.draw(in: ctx) }
        scene.drawSelection(components: model.selection.componentIDs, marker: model.boardMarker, theme: theme, in: ctx)
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let location = gesture.location(in: self)
        let point = CGPoint(x: (location.x - offset.x) / zoom, y: (location.y - offset.y) / zoom)
        let millimetres = PCBBoardScene.millimetres(at: point)
        // A finger may miss a pad by a little.
        let reach = Double(PCBBoardScene.millimetres(at: CGPoint(x: 12 / zoom, y: 0)).x)
        let picked = scene.componentID(at: millimetres, reachMM: 0) ?? scene.componentID(at: millimetres, reachMM: reach)
        model.boardMarker = nil
        model.selection = picked.map { CanvasSelection(componentIDs: [$0]) } ?? CanvasSelection()
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        followsContent = false
        let translation = gesture.translation(in: self)
        offset.x += translation.x
        offset.y += translation.y
        gesture.setTranslation(.zero, in: self)
        setNeedsDisplay()
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        zoomBy(gesture.scale, around: gesture.location(in: self))
        gesture.scale = 1
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

struct BoardCanvasView: UIViewRepresentable {
    let model: EditorModel
    let handle: CanvasHandle

    func makeUIView(context: Context) -> BoardCanvasUIView {
        let view = BoardCanvasUIView(model: model)
        handle.register(view)
        return view
    }

    func updateUIView(_ view: BoardCanvasUIView, context: Context) {
        view.update()
    }
}

/// The copper layer and the board actions, floating over the PCB view.
struct BoardControls: View {
    @ObservedObject var model: EditorModel
    @State private var confirmsArrange = false

    var body: some View {
        // Every action is on screen: side by side where they fit, and otherwise in two rows.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                layerPicker
                actions
            }
            VStack(alignment: .leading, spacing: 4) {
                actions
                layerPicker
            }
        }
        .confirmationDialog("Arrange parts and remove all tracks?", isPresented: $confirmsArrange, titleVisibility: .visible) {
            Button("Arrange", role: .destructive) { model.arrangeBoardParts() }
        } message: {
            Text("Existing tracks and vias would no longer meet their pads.")
        }
    }

    private var layerPicker: some View {
        GlassSegmented(
            label: "Copper layer",
            segments: [.init(value: PCBCopperLayer.frontCopper, title: "Front"),
                       .init(value: .backCopper, title: "Back")],
            selection: $model.boardLayer
        )
        .fixedSize(horizontal: true, vertical: false)
    }

    private var actions: some View {
        HStack(spacing: 0) {
            if model.canEdit {
                PanelButton(
                    title: model.isAutoRouting ? "Cancel Auto-Route" : "Auto-Route",
                    symbol: model.isAutoRouting ? "stop.circle" : "point.topleft.down.to.point.bottomright.curvepath",
                    isOn: model.isAutoRouting
                ) {
                    model.toggleAutoRoute()
                }
                PanelButton(title: "Update from Circuit", symbol: "arrow.triangle.2.circlepath") {
                    model.updateBoardFromCircuit()
                }
            }
            PanelButton(title: "Check Board", symbol: "checkmark.circle") { model.boardResults = .check }
            if model.canEdit {
                PanelButton(title: "Arrange Parts", symbol: "square.grid.2x2") {
                    if model.document.pcbTraces.isEmpty, model.document.pcbVias.isEmpty {
                        model.arrangeBoardParts()
                    } else {
                        confirmsArrange = true
                    }
                }
                PanelButton(title: "Fit Board to Parts", symbol: "arrow.down.right.and.arrow.up.left") {
                    model.fitBoardOutline()
                }
            }
        }
        .glassChrome(Capsule(), trimming: .vertical)
    }
}

/// The board check, or what the last action did.
struct BoardResultsView: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        let results = model.boardResults
        let problems = results == .check ? PCBDRCEngine.problems(document: model.boardDocument) : []
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(title: title(results, problems: problems.count), symbol: "checkmark.circle") {
                model.boardResults = nil
                model.boardMarker = nil
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch results {
                    case .check:
                        if problems.isEmpty {
                            Text("No problems found").font(.subheadline)
                        }
                        ForEach(problems) { problem in
                            Button {
                                model.showProblem(problem)
                            } label: {
                                Label(problem.message, systemImage: "exclamationmark.triangle")
                                    .font(.subheadline)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, minHeight: StudioUI.touch, alignment: .leading)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    case .changes(let changes):
                        ForEach(changes, id: \.self) { Text($0).font(.subheadline).padding(.vertical, 4) }
                    case .message(let message):
                        Text(message).font(.subheadline)
                    case nil:
                        EmptyView()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 12)
    }

    private func title(_ results: BoardResults?, problems: Int) -> String {
        switch results {
        case .check: problems == 0 ? "Board Check" : "\(problems) Problem\(problems == 1 ? "" : "s")"
        case .changes: "Updated from Circuit"
        default: "Board"
        }
    }
}

// MARK: - 3D

/// The board in 3D, built by the same code as the Mac's preview.
struct Board3DView: View {
    @ObservedObject var model: EditorModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let document = model.boardDocument
        Board3DSceneView(
            isDark: colorScheme == .dark,
            input: PCB3DInput(document), document: document, mask: model.boardMask,
            preset: model.cameraPreset, resets: model.cameraResets
        )
    }
}

/// What lies behind the 3D board. It follows the appearance, so that the title and the glass over
/// it stay readable.
struct Board3DBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Color(uiColor: Self.color(isDark: colorScheme == .dark))
    }

    static func color(isDark: Bool) -> UIColor {
        isDark ? UIColor(white: 0.12, alpha: 1) : UIColor(white: 0.88, alpha: 1)
    }
}

/// Camera and solder mask buttons for the 3D view.
struct Board3DControls: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        HStack(spacing: 8) {
            GlassSegmented(
                label: "Camera",
                segments: PCB3DCameraPreset.allCases.map {
                    .init(value: $0, title: $0 == .isometric ? "Angled" : $0.rawValue)
                },
                selection: Binding(get: { model.cameraPreset }, set: { model.aimCamera($0) })
            )
            .fixedSize(horizontal: true, vertical: false)
            Menu {
                Picker("Solder Mask", selection: Binding(get: { model.boardMask }, set: { model.solderMask = $0 })) {
                    ForEach(PCB3DMask.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            } label: {
                Image(systemName: "paintpalette")
                    .frame(width: StudioUI.touch, height: StudioUI.touch)
                    .contentShape(.circle)
            }
            .tint(.primary)
            .glassChrome(Circle(), trimming: .all)
            .accessibilityLabel("Solder Mask")
        }
    }
}

/// Says when its size changes, because the camera is aimed for a tall or a wide view.
private final class Board3DSCNView: SCNView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

private struct Board3DSceneView: UIViewRepresentable {
    let isDark: Bool
    let input: PCB3DInput
    let document: CircuitDocument
    let mask: PCB3DMask
    let preset: PCB3DCameraPreset
    /// Changes when a camera button is pressed, even the current one.
    let resets: Int

    final class Coordinator {
        let scene = SCNScene()
        var camera = SCNNode()
        var model = SCNNode()
        var shown: (input: PCB3DInput, mask: PCB3DMask)?
        var aimed: (preset: PCB3DCameraPreset, resets: Int, portrait: Bool)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Board3DSCNView {
        let view = Board3DSCNView()
        let coordinator = context.coordinator
        view.scene = coordinator.scene
        view.allowsCameraControl = true
        view.antialiasingMode = .multisampling4X
        coordinator.camera = PCB3DSceneBuilder.addCameraAndLights(to: coordinator.scene)
        view.pointOfView = coordinator.camera
        view.accessibilityLabel = "3D board"
        return view
    }

    func updateUIView(_ view: Board3DSCNView, context: Context) {
        let coordinator = context.coordinator
        view.backgroundColor = Board3DBackdrop.color(isDark: isDark)
        if coordinator.shown?.input != input || coordinator.shown?.mask != mask {
            coordinator.shown = (input, mask)
            coordinator.model.removeFromParentNode()
            coordinator.model = PCB3DSceneBuilder.build(document, mask: mask)
            coordinator.scene.rootNode.addChildNode(coordinator.model)
        }
        aim(view, coordinator)
        view.onLayout = { [weak view, weak coordinator] in
            guard let view, let coordinator else { return }
            aim(view, coordinator)
        }
    }

    /// Rebuilding leaves the camera where the person put it.
    private func aim(_ view: SCNView, _ coordinator: Coordinator) {
        let size = view.bounds.size
        let portrait = size.width > 0 ? size.height > size.width : UIScreen.main.bounds.height > UIScreen.main.bounds.width
        if let aimed = coordinator.aimed, aimed == (preset, resets, portrait) { return }
        coordinator.aimed = (preset, resets, portrait)
        view.defaultCameraController.stopInertia()
        view.pointOfView = coordinator.camera
        // The field of view follows the narrower side, so the whole board fits.
        coordinator.camera.camera?.projectionDirection = portrait ? .horizontal : .vertical
        preset.place(coordinator.camera, framing: coordinator.model)
        if portrait {
            // A margin, so the board's near corner stays clear of the screen edge.
            let place = coordinator.camera.position
            coordinator.camera.position = SCNVector3(place.x * 1.15, place.y * 1.15, place.z * 1.15)
        }
        view.defaultCameraController.target = SCNVector3(0, 0, 0)
    }
}
