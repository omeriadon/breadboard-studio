import AppKit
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
    private let camera = SCNNode()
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
        window.title = "3D PCB Preview — \(viewModel.documentDisplayName)"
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

        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 35
        camera.camera?.zNear = 1
        camera.camera?.zFar = 10_000
        scene.rootNode.addChildNode(camera)
        sceneView.pointOfView = camera

        func light(_ type: SCNLight.LightType, _ intensity: CGFloat, at position: SCNVector3) {
            let node = SCNNode()
            node.light = SCNLight()
            node.light?.type = type
            node.light?.intensity = intensity
            node.position = position
            node.look(at: SCNVector3(0, 0, 0))
            scene.rootNode.addChildNode(node)
        }
        light(.ambient, 450, at: SCNVector3(0, 100, 0))
        light(.directional, 750, at: SCNVector3(60, 120, 80))
        light(.directional, 350, at: SCNVector3(-80, -100, -40))

        let presets = PCB3DCameraPreset.allCases.map { preset in
            ActionButton(preset.rawValue) { [weak self] in self?.moveCamera(to: preset) }
        }
        maskPicker.addItems(withTitles: PCB3DMask.allCases.map(\.rawValue))
        maskPicker.target = self
        maskPicker.action = #selector(pickMask)
        maskPicker.toolTip = "Solder mask finish"

        let bar = UI.stack(
            presets + [UI.spacer(), UI.label("Solder Mask", size: 11, color: .secondaryLabelColor), maskPicker],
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
        let (low, high) = model.boundingBox
        let span = CGFloat(max(high.x - low.x, high.z - low.z, 30))
        let distance = span * 1.9
        let position: SCNVector3
        var up = SCNVector3(0, 1, 0)
        switch preset {
        case .top:
            position = SCNVector3(0, distance, 0)
            up = SCNVector3(0, 0, -1)
        case .bottom:
            position = SCNVector3(0, -distance, 0)
            up = SCNVector3(0, 0, 1)
        case .isometric:
            let axis = distance / 3.0.squareRoot()
            position = SCNVector3(axis, axis, axis)
        }
        sceneView.defaultCameraController.stopInertia()
        sceneView.pointOfView = camera
        camera.position = position
        camera.look(at: SCNVector3(0, 0, 0), up: up, localFront: SCNVector3(0, 0, -1))
        sceneView.defaultCameraController.target = SCNVector3(0, 0, 0)
    }
}

enum PCB3DCameraPreset: String, CaseIterable {
    case top = "Top"
    case bottom = "Bottom"
    case isometric = "Isometric"
}

enum PCB3DMask: String, CaseIterable {
    case green = "Classic Green"
    case black = "Matte Black"
    case blue = "Royal Blue"
    case white = "White"
    case red = "Red"

    init(_ color: PCBSolderMaskColor) {
        switch color {
        case .classicGreen: self = .green
        case .matteBlack: self = .black
        case .midnightBlue, .oshPurple: self = .blue
        case .arcticWhite: self = .white
        case .crimsonRed: self = .red
        }
    }

    var color: NSColor {
        switch self {
        case .green: return NSColor(red: 0.06, green: 0.38, blue: 0.19, alpha: 1)
        case .black: return NSColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1)
        case .blue: return NSColor(red: 0.07, green: 0.20, blue: 0.55, alpha: 1)
        case .white: return NSColor(red: 0.90, green: 0.91, blue: 0.92, alpha: 1)
        case .red: return NSColor(red: 0.55, green: 0.06, blue: 0.09, alpha: 1)
        }
    }

    var silkscreen: NSColor {
        self == .white ? NSColor(white: 0.1, alpha: 1) : NSColor(white: 0.96, alpha: 1)
    }
}

/// The parts of a document the 3D board draws.
struct PCB3DInput: Equatable {
    var boards: [PCBBoardInstance]
    var footprints: [PCBFootprintPlacement]
    var traces: [PCBTrace]
    var vias: [PCBVia]
    var components: [ComponentInstance]

    init(_ document: CircuitDocument) {
        boards = document.pcbBoards
        footprints = document.pcbFootprints
        traces = document.pcbTraces
        vias = document.pcbVias
        components = document.components
    }
}

/// Builds the node tree. Units are millimetres; X runs right, Z runs down the board, Y is up.
@MainActor
enum PCB3DSceneBuilder {
    static let thickness = 1.6

    static func build(_ document: CircuitDocument, mask: PCB3DMask) -> SCNNode {
        let root = SCNNode()
        let layout = PCBCopperModel(document: document)
        for board in document.pcbBoards {
            addBoard(board, mask: mask, to: root)
        }
        for trace in document.pcbTraces {
            addTrace(trace, mask: mask, to: root)
        }
        for via in document.pcbVias {
            let centre = PCBPointMM(via.position)
            root.addChildNode(cylinder(radius: via.outerDiameterMM / 2, height: thickness + 0.12, copper, at: centre, y: 0))
            root.addChildNode(cylinder(radius: via.drillMM / 2, height: thickness + 0.16, hole, at: centre, y: 0))
        }
        for pad in layout.pads {
            addPad(pad, to: root)
        }
        let boardTops = document.pcbBoards.map { PCBPointMM($0.position).y }
        for marking in layout.markings {
            addSilkscreen(marking, mask: mask, boardTops: boardTops, to: root)
        }
        for placement in document.pcbFootprints {
            let component = document.component(id: placement.componentID)
            root.addChildNode(body(of: placement, typeID: component?.typeID ?? ""))
        }

        // Centred on the origin, so the camera orbits the board.
        let points = document.pcbBoards.flatMap { board in
            [PCBPointMM(board.position), PCBPointMM(board.position + GridPoint(x: board.size.width, y: board.size.height))]
        } + layout.pads.map(\.center)
        if let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
           let minY = points.map(\.y).min(), let maxY = points.map(\.y).max() {
            root.position = SCNVector3(-(minX + maxX) / 2, 0, -(minY + maxY) / 2)
        }
        return root
    }

    // MARK: - Materials

    private static func material(
        _ color: NSColor, metalness: CGFloat = 0, roughness: CGFloat = 0.6, glow: NSColor? = nil
    ) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .blinn
        material.diffuse.contents = color
        material.specular.contents = NSColor(white: metalness, alpha: 1)
        material.shininess = 1 - roughness
        if let glow {
            material.emission.contents = glow.withAlphaComponent(0.45)
        }
        return material
    }

    private static var copper: SCNMaterial { material(NSColor(red: 0.80, green: 0.55, blue: 0.24, alpha: 1), metalness: 0.7, roughness: 0.3) }
    private static var gold: SCNMaterial { material(NSColor(red: 0.90, green: 0.74, blue: 0.30, alpha: 1), metalness: 0.8, roughness: 0.25) }
    private static var silver: SCNMaterial { material(NSColor(white: 0.75, alpha: 1), metalness: 0.8, roughness: 0.3) }
    private static var epoxy: SCNMaterial { material(NSColor(white: 0.09, alpha: 1), metalness: 0.15, roughness: 0.7) }
    private static var hole: SCNMaterial { material(NSColor(white: 0.02, alpha: 1)) }

    // MARK: - Primitives

    private static func node(_ geometry: SCNGeometry, _ material: SCNMaterial, at point: PCBPointMM, y: Double) -> SCNNode {
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.position = SCNVector3(point.x, y, point.y)
        return node
    }

    private static func box(
        _ width: Double, _ height: Double, _ length: Double, _ material: SCNMaterial,
        at point: PCBPointMM, y: Double, chamfer: Double = 0
    ) -> SCNNode {
        node(
            SCNBox(width: width, height: height, length: length, chamferRadius: chamfer),
            material, at: point, y: y
        )
    }

    private static func cylinder(
        radius: Double, height: Double, _ material: SCNMaterial, at point: PCBPointMM, y: Double
    ) -> SCNNode {
        node(SCNCylinder(radius: radius, height: height), material, at: point, y: y)
    }

    /// A flat bar from `a` to `b` in the board plane.
    private static func bar(
        from a: PCBPointMM, to b: PCBPointMM, width: Double, height: Double, _ material: SCNMaterial, y: Double
    ) -> SCNNode {
        let middle = PCBPointMM(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let node = box(a.distance(to: b), height, width, material, at: middle, y: y)
        node.eulerAngles.y = CGFloat(-atan2(b.y - a.y, b.x - a.x))
        return node
    }

    // MARK: - Board

    private static func addBoard(_ board: PCBBoardInstance, mask: PCB3DMask, to root: SCNNode) {
        let origin = PCBPointMM(board.position)
        let width = Double(board.size.width) * PCBGeometry.millimetresPerGridUnit
        let length = Double(board.size.height) * PCBGeometry.millimetresPerGridUnit
        let centre = PCBPointMM(x: origin.x + width / 2, y: origin.y + length / 2)
        // FR-4 shows at the edges; the mask covers both faces.
        let core = material(NSColor(red: 0.62, green: 0.56, blue: 0.32, alpha: 1), roughness: 0.8)
        let finish = material(mask.color, metalness: 0.25, roughness: mask == .black ? 0.85 : 0.35)
        let slab = SCNBox(width: width, height: thickness, length: length, chamferRadius: 0)
        // Box faces run front, right, back, left, top, bottom.
        slab.materials = [core, core, core, core, finish, finish]
        let node = SCNNode(geometry: slab)
        node.position = SCNVector3(centre.x, 0, centre.y)
        root.addChildNode(node)

        for point in board.mountingHolePositions.map({ PCBPointMM($0) }) {
            let radius = PCBGeometry.mountingHoleDrillMM / 2
            root.addChildNode(cylinder(radius: radius + 0.9, height: thickness + 0.06, gold, at: point, y: 0))
            root.addChildNode(cylinder(radius: radius, height: thickness + 0.1, hole, at: point, y: 0))
        }
    }

    private static func addTrace(_ trace: PCBTrace, mask: PCB3DMask, to root: SCNNode) {
        // Copper under mask reads as a lighter, raised line of the mask colour with a copper tint.
        let tint = mask.color.blended(withFraction: 0.55, of: NSColor(red: 0.85, green: 0.6, blue: 0.25, alpha: 1)) ?? mask.color
        let surface = material(tint, metalness: 0.55, roughness: 0.35)
        let y = (trace.layer == .frontCopper ? 1 : -1) * (thickness / 2 + 0.03)
        let points = trace.pointsMM
        for (a, b) in zip(points, points.dropFirst()) {
            root.addChildNode(bar(from: a, to: b, width: trace.widthMM, height: 0.06, surface, y: y))
        }
        for point in points {
            root.addChildNode(cylinder(radius: trace.widthMM / 2, height: 0.06, surface, at: point, y: y))
        }
    }

    private static func addPad(_ pad: PCBCopperPad, to root: SCNNode) {
        for layer in pad.layers {
            let y = (layer == .frontCopper ? 1 : -1) * (thickness / 2 + 0.05)
            if pad.shape == .round {
                root.addChildNode(cylinder(radius: pad.halfWidthMM, height: 0.1, gold, at: pad.center, y: y))
            } else {
                root.addChildNode(box(pad.halfWidthMM * 2, 0.1, pad.halfHeightMM * 2, gold, at: pad.center, y: y))
            }
        }
        if pad.drillMM > 0 {
            root.addChildNode(cylinder(radius: pad.drillMM / 2, height: thickness + 0.24, hole, at: pad.center, y: 0))
        }
    }

    private static func addSilkscreen(_ marking: PCBPartMarking, mask: PCB3DMask, boardTops: [Double], to root: SCNNode) {
        let ink = material(mask.silkscreen)
        let side = marking.side == .frontCopper ? 1.0 : -1.0
        let y = side * (thickness / 2 + 0.02)
        for (a, b) in zip(marking.outline, marking.outline.dropFirst()) {
            root.addChildNode(bar(from: a, to: b, width: 0.15, height: 0.04, ink, y: y))
        }
        guard let minX = marking.outline.map(\.x).min(), let maxX = marking.outline.map(\.x).max(),
              let minY = marking.outline.map(\.y).min(),
              let maxY = marking.outline.map(\.y).max() else { return }
        let text = SCNText(string: marking.reference, extrusionDepth: 0.04)
        text.font = .systemFont(ofSize: 10, weight: .semibold)
        text.flatness = 0.1
        text.materials = [ink]
        let label = SCNNode(geometry: text)
        let (low, high) = label.boundingBox
        // 10 pt glyphs scaled to about 1.6 mm, laid flat just above the outline,
        // or below it when that would hang off the board's top edge.
        let scale = 0.17
        label.pivot = SCNMatrix4MakeTranslation((low.x + high.x) / 2, low.y, 0)
        label.scale = SCNVector3(scale, scale, scale)
        label.eulerAngles = SCNVector3(-side * Double.pi / 2, 0, 0)
        let hangsOff = boardTops.filter { $0 <= minY }.max().map { minY - $0 < 2.2 } ?? false
        label.position = SCNVector3((minX + maxX) / 2, y, hangsOff ? maxY + 1.8 : minY - 0.4)
        root.addChildNode(label)
    }

    // MARK: - Part bodies

    /// A rough model in the footprint's own frame, then turned and placed like the footprint.
    private static func body(of placement: PCBFootprintPlacement, typeID: String) -> SCNNode {
        let group = SCNNode()
        let pads = placement.pads.map(\.offsetMM)
        guard let minX = pads.map(\.x).min(), let maxX = pads.map(\.x).max(),
              let minY = pads.map(\.y).min(), let maxY = pads.map(\.y).max() else { return group }
        let mirrored = placement.side == .backCopper ? -1.0 : 1.0
        func local(_ x: Double, _ y: Double) -> PCBPointMM { PCBPointMM(x: x * mirrored, y: y) }
        let middle = local((minX + maxX) / 2, (minY + maxY) / 2)
        let spanX = maxX - minX
        let spanY = maxY - minY
        let id = placement.footprintID

        /// A horizontal cylinder along X.
        func lying(radius: Double, length: Double, _ material: SCNMaterial, at point: PCBPointMM, y: Double) -> SCNNode {
            let node = cylinder(radius: radius, height: length, material, at: point, y: y)
            node.eulerAngles.z = .pi / 2
            return node
        }
        func legs(height: Double) {
            for pad in pads {
                group.addChildNode(box(0.5, height, 0.5, silver, at: local(pad.x, pad.y), y: height / 2))
            }
        }

        if id.hasPrefix("DIP-") || id == "SOIC-8" {
            let surfaceMount = id == "SOIC-8"
            let height = surfaceMount ? 1.5 : 3.2
            let lift = surfaceMount ? 0.2 : 0.8
            let width = surfaceMount ? 3.9 : max(2, spanX - 1.4)
            let length = spanY + (surfaceMount ? 1.1 : 2.2)
            group.addChildNode(box(width, height, length, epoxy, at: middle, y: lift + height / 2, chamfer: 0.2))
            // Pin 1 end notch.
            group.addChildNode(cylinder(
                radius: min(0.9, width / 4), height: 0.05, material(NSColor(white: 0.22, alpha: 1)),
                at: local((minX + maxX) / 2, minY - (surfaceMount ? 0 : 0.3)), y: lift + height + 0.01
            ))
            for pad in pads {
                let inward = pad.x < (minX + maxX) / 2 ? 1.0 : -1.0
                let reach = abs((minX + maxX) / 2 - pad.x) - width / 2
                group.addChildNode(box(max(0.3, reach), 0.25, 0.5, silver, at: local(pad.x + inward * reach / 2, pad.y), y: lift + 0.6))
                group.addChildNode(box(0.4, lift + 0.6, 0.5, silver, at: local(pad.x, pad.y), y: (lift + 0.6) / 2))
            }
        } else if id == "AXIAL-0.4" {
            let length = max(3, spanX * 0.62)
            let tan = material(NSColor(red: 0.80, green: 0.66, blue: 0.45, alpha: 1))
            group.addChildNode(lying(radius: 1.2, length: length, typeID.contains("diode") ? epoxy : tan, at: middle, y: 1.5))
            let bands: [NSColor] = typeID.contains("diode") ? [.lightGray] : [.brown, .black, .red, .systemYellow]
            for (index, band) in bands.enumerated() {
                let x = (minX + maxX) / 2 - length * 0.3 + length * 0.18 * Double(index)
                group.addChildNode(lying(radius: 1.23, length: 0.35, material(band), at: local(x, (minY + maxY) / 2), y: 1.5))
            }
            group.addChildNode(lying(radius: 0.3, length: spanX, silver, at: middle, y: 1.5))
            legs(height: 1.5)
        } else if id == "RADIAL-5MM" {
            let sleeve = material(NSColor(red: 0.10, green: 0.18, blue: 0.42, alpha: 1), metalness: 0.3, roughness: 0.4)
            group.addChildNode(cylinder(radius: 2.8, height: 6.5, sleeve, at: middle, y: 4))
            group.addChildNode(cylinder(radius: 2.4, height: 0.1, silver, at: middle, y: 7.3))
            legs(height: 0.8)
        } else if id == "LED-5MM" {
            let tint = ledColor(typeID)
            let lens = material(tint.withAlphaComponent(0.85), metalness: 0.4, roughness: 0.1, glow: tint)
            group.addChildNode(cylinder(radius: 2.9, height: 0.8, lens, at: middle, y: 1.4))
            group.addChildNode(cylinder(radius: 2.5, height: 4.2, lens, at: middle, y: 3.9))
            group.addChildNode(node(SCNSphere(radius: 2.5), lens, at: middle, y: 6))
            legs(height: 1.2)
        } else if id.hasPrefix("HEADER-") {
            group.addChildNode(box(spanX + 2.54, 2.5, 2.54, epoxy, at: middle, y: 1.25))
            for pad in pads {
                group.addChildNode(box(0.64, 8.5, 0.64, gold, at: local(pad.x, pad.y), y: 4.25))
            }
        } else if id == "TO-92" {
            group.addChildNode(cylinder(radius: 2.3, height: 4.5, epoxy, at: middle, y: 5))
            legs(height: 3)
        } else if id == "TO-220" {
            group.addChildNode(box(10, 9, 4.5, epoxy, at: middle, y: 8))
            group.addChildNode(box(10, 6, 1.3, silver, at: local((minX + maxX) / 2, -1.8), y: 15))
            legs(height: 3.6)
        } else if id == "BUTTON-6MM" {
            group.addChildNode(box(6, 3.4, 6, epoxy, at: middle, y: 1.8, chamfer: 0.3))
            group.addChildNode(cylinder(radius: 1.7, height: 1.6, silver, at: middle, y: 4.2))
        } else if id == "POT-9MM" {
            let blue = material(NSColor(red: 0.14, green: 0.32, blue: 0.62, alpha: 1))
            group.addChildNode(box(9.5, 5, 9, blue, at: middle, y: 2.8, chamfer: 0.4))
            group.addChildNode(cylinder(radius: 3, height: 6, silver, at: middle, y: 8))
        } else {
            // Chips and small surface-mount parts.
            let height = id == "SOT-23" ? 1.1 : 0.7
            group.addChildNode(box(
                max(1.3, spanX * 0.85), height, max(id == "SOT-23" ? 1.3 : 0.9, spanY * 0.8),
                epoxy, at: middle, y: 0.15 + height / 2
            ))
        }

        let holder = SCNNode()
        holder.addChildNode(group)
        holder.position = SCNVector3(placement.positionMM.x, 0, placement.positionMM.y)
        // Canvas angles are clockwise on screen, which is negative about +Y here.
        holder.eulerAngles.y = CGFloat(-placement.rotationDegrees * .pi / 180)
        if placement.side == .backCopper {
            group.scale.y = -1
        }
        group.position.y = CGFloat((placement.side == .frontCopper ? 1 : -1) * thickness / 2)
        return holder
    }

    private static func ledColor(_ typeID: String) -> NSColor {
        let name = typeID.replacingOccurrences(of: "led_", with: "")
        return typeID.hasPrefix("led_") ? StudioTheme.ledColor(named: name) : StudioTheme.ledColor(named: "red")
    }
}
