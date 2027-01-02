import AppKit
import CircuitCanvas
import CircuitCore
import SceneKit

/// A SceneKit rendering of the board, its copper and rough models of the parts on it.
@MainActor
final class PCB3DPreviewWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [ObjectIdentifier: PCB3DPreviewWindowController] = [:]

    static func present(viewModel: StudioViewModel) {
        viewModel.preparePCB()
        let key = ObjectIdentifier(viewModel)
        let controller = open[key] ?? PCB3DPreviewWindowController(viewModel: viewModel)
        open[key] = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    private let viewModel: StudioViewModel
    private let sceneView = SCNView()
    private let scene = SCNScene()
    private var camera = SCNNode()
    private let maskPicker = NSPopUpButton()
    private var model = SCNNode()
    private var observer: Coalescer?
    private var shown: PCB3DInput?
    private var mask: PCB3DMask?

    private init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "3D PCB Preview — \(LabelMarkup.plainText(viewModel.documentDisplayName))"
        window.minSize = NSSize(width: 520, height: 360)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        build()
        window.center()
        refresh()
        moveCamera(to: .isometric)
        observer = Coalescer([viewModel.objectWillChange]) { [weak self] in self?.refresh() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func windowWillClose(_ notification: Notification) {
        observer = nil
        Self.open[ObjectIdentifier(viewModel)] = nil
    }

    private func build() {
        sceneView.scene = scene
        sceneView.allowsCameraControl = true
        sceneView.antialiasingMode = .multisampling4X
        sceneView.backgroundColor = NSColor(white: 0.12, alpha: 1)

        camera = PCB3DSceneBuilder.addCameraAndLights(to: scene)
        sceneView.pointOfView = camera

        let presets = PCB3DCameraPreset.allCases.map { preset in
            ActionButton(preset.rawValue) { [weak self] in self?.moveCamera(to: preset) }
        }
        maskPicker.addItems(withTitles: PCB3DMask.allCases.map(\.rawValue))
        maskPicker.target = self
        maskPicker.action = #selector(pickMask)
        maskPicker.toolTip = "Solder mask finish"

        let bar = UI.stack(
            presets + [UI.spacer(), UI.label("Solder Mask", size: 11, color: .studioSecondary), maskPicker],
            spacing: 8, insets: NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        )
        guard let content = window?.contentView else { return }
        sceneView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(sceneView)
        content.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            sceneView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            sceneView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sceneView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            sceneView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
    }

    @objc private func pickMask() {
        mask = PCB3DMask.allCases[maskPicker.indexOfSelectedItem]
        shown = nil
        refresh()
    }

    /// Rebuilds only when something the board shows has changed, leaving the camera alone.
    private func refresh() {
        let input = PCB3DInput(viewModel.document)
        guard input != shown else { return }
        shown = input
        let finish = mask ?? PCB3DMask(viewModel.document.pcbBoards.first?.solderMask ?? .classicGreen)
        maskPicker.selectItem(at: PCB3DMask.allCases.firstIndex(of: finish) ?? 0)
        model.removeFromParentNode()
        model = PCB3DSceneBuilder.build(viewModel.document, mask: finish)
        scene.rootNode.addChildNode(model)
    }

    private func moveCamera(to preset: PCB3DCameraPreset) {
        sceneView.defaultCameraController.stopInertia()
        sceneView.pointOfView = camera
        preset.place(camera, framing: model)
        sceneView.defaultCameraController.target = SCNVector3(0, 0, 0)
    }
}
