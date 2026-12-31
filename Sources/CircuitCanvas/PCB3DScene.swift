import CircuitCore
import CoreText
import SceneKit
#if os(macOS)
import AppKit
public typealias PCB3DColor = NSColor
private typealias SceneScalar = CGFloat
private typealias PCB3DFont = NSFont
#else
import UIKit
public typealias PCB3DColor = UIColor
private typealias SceneScalar = Float
private typealias PCB3DFont = UIFont
#endif

// The 3D board, shared by the Mac preview window and the iPhone and iPad app.

public enum PCB3DCameraPreset: String, CaseIterable, Sendable {
    case top = "Top"
    case bottom = "Bottom"
    case isometric = "Isometric"

    /// Aims `camera` at a model built by `PCB3DSceneBuilder`, which is centred on the origin.
    @MainActor
    public func place(_ camera: SCNNode, framing model: SCNNode) {
        let (low, high) = model.boundingBox
        let span = Double(max(high.x - low.x, high.z - low.z, 30))
        let distance = span * 1.9
        let position: SCNVector3
        var up = SCNVector3(0, 1, 0)
        switch self {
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
        camera.position = position
        camera.look(at: SCNVector3(0, 0, 0), up: up, localFront: SCNVector3(0, 0, -1))
    }
}

public enum PCB3DMask: String, CaseIterable, Sendable {
    case green = "Classic Green"
    case black = "Matte Black"
    case blue = "Royal Blue"
    case white = "White"
    case red = "Red"

    public init(_ color: PCBSolderMaskColor) {
        switch color {
        case .classicGreen: self = .green
        case .matteBlack: self = .black
        case .midnightBlue, .oshPurple: self = .blue
        case .arcticWhite: self = .white
        case .crimsonRed: self = .red
        }
    }

    public var color: PCB3DColor {
        switch self {
        case .green: return PCB3DColor(red: 0.06, green: 0.38, blue: 0.19, alpha: 1)
        case .black: return PCB3DColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1)
        case .blue: return PCB3DColor(red: 0.07, green: 0.20, blue: 0.55, alpha: 1)
        case .white: return PCB3DColor(red: 0.90, green: 0.91, blue: 0.92, alpha: 1)
        case .red: return PCB3DColor(red: 0.55, green: 0.06, blue: 0.09, alpha: 1)
        }
    }

    public var silkscreen: PCB3DColor {
        self == .white ? PCB3DColor(white: 0.1, alpha: 1) : PCB3DColor(white: 0.96, alpha: 1)
    }
}

/// The parts of a document the 3D board draws.
public struct PCB3DInput: Equatable, Sendable {
    public var boards: [PCBBoardInstance]
    public var footprints: [PCBFootprintPlacement]
    public var traces: [PCBTrace]
    public var vias: [PCBVia]
    public var components: [ComponentInstance]

    public init(_ document: CircuitDocument) {
        boards = document.pcbBoards
        footprints = document.pcbFootprints
        traces = document.pcbTraces
        vias = document.pcbVias
        components = document.components
    }
}

/// Builds the node tree. Units are millimetres; X runs right, Z runs down the board, Y is up.
@MainActor
public enum PCB3DSceneBuilder {
    public static let thickness = 1.6

    /// The camera and lights the preview uses.
    public static func addCameraAndLights(to scene: SCNScene) -> SCNNode {
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 35
        camera.camera?.zNear = 1
        camera.camera?.zFar = 10_000
        scene.rootNode.addChildNode(camera)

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
        return camera
    }

    public static func build(_ document: CircuitDocument, mask: PCB3DMask) -> SCNNode {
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
        for marking in layout.markings {
            addOutline(marking, mask: mask, to: root)
        }
        for label in PCBSilkscreen.labels(boards: document.pcbBoards, model: layout) {
            addLabel(label, mask: mask, to: root)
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
        _ color: PCB3DColor, metalness: CGFloat = 0, roughness: CGFloat = 0.6, glow: PCB3DColor? = nil
    ) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .blinn
        material.diffuse.contents = color
        material.specular.contents = PCB3DColor(white: metalness, alpha: 1)
        material.shininess = 1 - roughness
        if let glow {
            material.emission.contents = glow.withAlphaComponent(0.45)
        }
        return material
    }

    private static var copper: SCNMaterial { material(PCB3DColor(red: 0.80, green: 0.55, blue: 0.24, alpha: 1), metalness: 0.7, roughness: 0.3) }
    private static var gold: SCNMaterial { material(PCB3DColor(red: 0.90, green: 0.74, blue: 0.30, alpha: 1), metalness: 0.8, roughness: 0.25) }
    private static var silver: SCNMaterial { material(PCB3DColor(white: 0.75, alpha: 1), metalness: 0.8, roughness: 0.3) }
    private static var epoxy: SCNMaterial { material(PCB3DColor(white: 0.09, alpha: 1), metalness: 0.15, roughness: 0.7) }
    private static var hole: SCNMaterial { material(PCB3DColor(white: 0.02, alpha: 1)) }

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
        node.eulerAngles.y = SceneScalar(-atan2(b.y - a.y, b.x - a.x))
        return node
    }

    // MARK: - Board

    private static func addBoard(_ board: PCBBoardInstance, mask: PCB3DMask, to root: SCNNode) {
        let origin = PCBPointMM(board.position)
        let width = Double(board.size.width) * PCBGeometry.millimetresPerGridUnit
        let length = Double(board.size.height) * PCBGeometry.millimetresPerGridUnit
        let centre = PCBPointMM(x: origin.x + width / 2, y: origin.y + length / 2)
        // FR-4 shows at the edges; the mask covers both faces.
        let core = material(PCB3DColor(red: 0.62, green: 0.56, blue: 0.32, alpha: 1), roughness: 0.8)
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

    private static func mixed(_ base: PCB3DColor, _ other: PCB3DColor, fraction: CGFloat) -> PCB3DColor {
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        base.getRed(&r, green: &g, blue: &b, alpha: &a)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return PCB3DColor(
            red: r + (r2 - r) * fraction, green: g + (g2 - g) * fraction, blue: b + (b2 - b) * fraction, alpha: 1)
    }

    private static func addTrace(_ trace: PCBTrace, mask: PCB3DMask, to root: SCNNode) {
        // Copper under mask reads as a lighter, raised line of the mask colour with a copper tint.
        let tint = mixed(mask.color, PCB3DColor(red: 0.85, green: 0.6, blue: 0.25, alpha: 1), fraction: 0.55)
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

    private static func silkY(_ side: PCBCopperLayer) -> Double {
        // Ink prints over the mask, so it sits above the raised copper of a track.
        (side == .frontCopper ? 1 : -1) * (thickness / 2 + 0.07)
    }

    private static func addOutline(_ marking: PCBPartMarking, mask: PCB3DMask, to root: SCNNode) {
        let ink = material(mask.silkscreen)
        for (a, b) in zip(marking.outline, marking.outline.dropFirst()) {
            root.addChildNode(bar(from: a, to: b, width: PCBSilkscreen.lineWidthMM, height: 0.04, ink, y: silkY(marking.side)))
        }
    }

    /// Lettering is extruded from SF Mono's own outlines, since `SCNText` falls back to a
    /// proportional face for the system fonts. Markup sits where it does in 2D.
    private static func addLabel(_ label: PCBSilkLabel, mask: PCB3DMask, to root: SCNNode) {
        // A 10 pt SF Mono character advances 6 pt.
        let unit = 6 / PCBSilkscreen.advanceMM
        let outline = CGMutablePath()
        var cursor = -PCBSilkscreen.widthMM(of: label.text) / 2
        for run in LabelMarkup.runs(label.text) {
            let size = run.script == .normal ? 1 : PCBSilkscreen.scriptScale
            let font = PCB3DFont.monospacedSystemFont(ofSize: 10 * size, weight: .medium) as CTFont
            let rise = run.script == .superscript ? 0.45 : run.script == .subscripted ? -0.2 : 0
            let baseline = (rise - PCBSilkscreen.capHeightMM / 2) * unit
            for character in run.text {
                var units = Array(String(character).utf16)
                var glyphs = [CGGlyph](repeating: 0, count: units.count)
                if CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count),
                   let glyph = CTFontCreatePathForGlyph(font, glyphs[0], nil) {
                    outline.addPath(glyph, transform: CGAffineTransform(translationX: cursor * unit, y: baseline))
                }
                cursor += PCBSilkscreen.advanceMM * size
            }
        }
        #if os(macOS)
        let path = NSBezierPath(cgPath: outline.normalized())
        #else
        let path = UIBezierPath(cgPath: outline.normalized())
        #endif
        path.flatness = 0.1
        let shape = SCNShape(path: path, extrusionDepth: 0.04 * unit)
        shape.materials = [material(mask.silkscreen)]
        let holder = SCNNode(geometry: shape)
        holder.scale = SCNVector3(1 / unit, 1 / unit, 1 / unit)
        // Laid flat on its face of the board, reading correctly from that side.
        let flat = SCNNode()
        flat.addChildNode(holder)
        flat.eulerAngles = SCNVector3(label.side == .frontCopper ? -Double.pi / 2 : Double.pi / 2, 0, 0)
        if label.isVertical {
            holder.eulerAngles = SCNVector3(0, 0, label.side == .frontCopper ? Double.pi / 2 : -Double.pi / 2)
        }
        flat.position = SCNVector3(label.center.x, silkY(label.side), label.center.y)
        root.addChildNode(flat)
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
                radius: min(0.9, width / 4), height: 0.05, material(PCB3DColor(white: 0.22, alpha: 1)),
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
            let tan = material(PCB3DColor(red: 0.80, green: 0.66, blue: 0.45, alpha: 1))
            group.addChildNode(lying(radius: 1.2, length: length, typeID.contains("diode") ? epoxy : tan, at: middle, y: 1.5))
            let bands: [PCB3DColor] = typeID.contains("diode") ? [.lightGray] : [.brown, .black, .red, .systemYellow]
            for (index, band) in bands.enumerated() {
                let x = (minX + maxX) / 2 - length * 0.3 + length * 0.18 * Double(index)
                group.addChildNode(lying(radius: 1.23, length: 0.35, material(band), at: local(x, (minY + maxY) / 2), y: 1.5))
            }
            group.addChildNode(lying(radius: 0.3, length: spanX, silver, at: middle, y: 1.5))
            legs(height: 1.5)
        } else if id == "RADIAL-5MM" {
            let sleeve = material(PCB3DColor(red: 0.10, green: 0.18, blue: 0.42, alpha: 1), metalness: 0.3, roughness: 0.4)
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
            let blue = material(PCB3DColor(red: 0.14, green: 0.32, blue: 0.62, alpha: 1))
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
        holder.eulerAngles.y = SceneScalar(-placement.rotationDegrees * .pi / 180)
        if placement.side == .backCopper {
            group.scale.y = -1
        }
        group.position.y = SceneScalar((placement.side == .frontCopper ? 1 : -1) * thickness / 2)
        return holder
    }

    private static func ledColor(_ typeID: String) -> PCB3DColor {
        switch typeID.hasPrefix("led_") ? String(typeID.dropFirst(4)).lowercased() : "red" {
        case "green": return PCB3DColor(red: 0.20, green: 0.86, blue: 0.36, alpha: 1)
        case "blue": return PCB3DColor(red: 0.14, green: 0.56, blue: 1, alpha: 1)
        case "yellow": return PCB3DColor(red: 1, green: 0.84, blue: 0.16, alpha: 1)
        case "white": return PCB3DColor(red: 0.94, green: 0.96, blue: 1, alpha: 1)
        default: return PCB3DColor(red: 1, green: 0.24, blue: 0.22, alpha: 1)
        }
    }
}
