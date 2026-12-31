import CircuitCore
import CircuitEngine
import Foundation
import Testing

/// Every template as the board view would first show it, then auto-routed.
private func board(_ template: CircuitTemplate) -> CircuitDocument {
    var document = template.build()
    PCBSyncEngine.prepareBoard(document: &document)
    return document
}

private func routed(_ document: CircuitDocument) throws -> (document: CircuitDocument, unrouted: [String]) {
    let attempt = PCBAutoRouter.route(document: document, isCancelled: { false })
    let result = try #require(attempt)
    var updated = document
    updated.pcbTraces += result.traces
    updated.pcbVias += result.vias
    return (updated, result.unrouted.map { "\($0.netName): \($0.from.reference) to \($0.to.reference)" })
}

/// Pairs of copper items on different nets that touch on a layer, worked out without the DRC.
private func shorts(_ document: CircuitDocument) -> [String] {
    var items: [(net: String, shape: PCBShape, layers: [PCBCopperLayer], name: String)] = []
    for (index, pad) in PCBCopperModel(document: document).pads.enumerated() {
        let net = document.pcbFootprints.first { $0.componentID == pad.componentID }?
            .pads.first { $0.number == pad.number }?.netName ?? ""
        items.append((net.isEmpty ? "pad \(index)" : net, pad.copper, pad.layers, "\(pad.reference).\(pad.number)"))
    }
    for trace in document.pcbTraces {
        let points = trace.pointsMM
        for (a, b) in zip(points, points.dropFirst()) {
            items.append((trace.netName, .capsule(a, b, radius: trace.widthMM / 2), [trace.layer], "track \(trace.netName)"))
        }
    }
    for via in document.pcbVias {
        // A via belongs to the tracks that end on it.
        let centre = PCBPointMM(via.position)
        let net = document.pcbTraces.first { $0.pointsMM.contains { $0.distance(to: centre) < 0.01 } }?.netName
        items.append((net ?? "loose via", .circle(centre, diameter: via.outerDiameterMM), PCBCopperLayer.allCases, "via"))
    }
    var found: [String] = []
    for (index, a) in items.enumerated() {
        for b in items.dropFirst(index + 1)
        where a.net != b.net && a.layers.contains(where: b.layers.contains) && a.shape.gap(to: b.shape) < 0.2 - 1e-6 {
            found.append("\(a.name) / \(b.name)")
        }
    }
    return found
}

private typealias Box = (minX: Double, minY: Double, maxX: Double, maxY: Double)

private func box(_ points: [PCBPointMM]) -> Box {
    (points.map(\.x).min()!, points.map(\.y).min()!, points.map(\.x).max()!, points.map(\.y).max()!)
}

private func overlap(_ a: Box, _ b: Box) -> Bool {
    a.minX < b.maxX - 0.01 && b.minX < a.maxX - 0.01 && a.minY < b.maxY - 0.01 && b.minY < a.maxY - 0.01
}

@Suite("PCB layout")
struct PCBLayoutTests {
    @Test(arguments: TemplateLibrary.all.map(\.id))
    func templateRoutesCompletelyAndCleanly(id: String) throws {
        let template = try #require(TemplateLibrary.all.first { $0.id == id })
        let start = board(template)
        let (document, unrouted) = try routed(start)
        // Anything the router cannot do belongs here by name.
        #expect(unrouted == [])
        #expect(shorts(document) == [])
        #expect(PCBDRCEngine.check(document: document).map(\.message) == [])
    }

    @Test(arguments: TemplateLibrary.all.map(\.id))
    func placementKeepsPartsApartOnAFittedBoard(id: String) throws {
        let document = board(try #require(TemplateLibrary.all.first { $0.id == id }))
        guard let outline = document.pcbBoards.first else { return }
        let parts = document.pcbFootprints.map { (name: $0.reference, box: box($0.courtyard())) }
        for (index, a) in parts.enumerated() {
            for b in parts.dropFirst(index + 1) {
                #expect(!overlap(a.box, b.box), "\(a.name) overlaps \(b.name)")
            }
        }
        // No more than three grid units of bare edge on any side.
        if !parts.isEmpty {
            let origin = PCBPointMM(outline.position)
            let end = PCBPointMM(outline.position + GridPoint(x: outline.size.width, y: outline.size.height))
            if outline.size.width > 8 {
                #expect(parts.map(\.box.minX).min()! - origin.x < 3.5 * 2.54)
                #expect(end.x - parts.map(\.box.maxX).max()! < 3.5 * 2.54)
            }
        }
    }

    @Test(arguments: TemplateLibrary.all.map(\.id))
    func labelsCoverNothing(id: String) throws {
        let document = board(try #require(TemplateLibrary.all.first { $0.id == id }))
        let model = PCBCopperModel(document: document)
        let labels = PCBSilkscreen.labels(boards: document.pcbBoards, model: model)
        #expect(labels.count == model.markings.count, "A part went unnamed")
        let boxes = labels.map { label -> Box in
            (label.center.x - label.widthMM / 2, label.center.y - label.heightMM / 2,
             label.center.x + label.widthMM / 2, label.center.y + label.heightMM / 2)
        }
        for (index, label) in labels.enumerated() {
            for (other, against) in boxes.enumerated() where other > index {
                #expect(!overlap(boxes[index], against), "\(label.text) covers \(labels[other].text)")
            }
            for pad in model.pads {
                let copper: Box = (pad.center.x - pad.halfWidthMM, pad.center.y - pad.halfHeightMM,
                                   pad.center.x + pad.halfWidthMM, pad.center.y + pad.halfHeightMM)
                #expect(!overlap(boxes[index], copper), "\(label.text) covers a pad of \(pad.reference)")
            }
            for marking in model.markings where marking.componentID != label.componentID {
                #expect(!overlap(boxes[index], box(marking.outline)), "\(label.text) covers \(marking.reference)")
            }
            // What gets plotted stays inside the room the label was given.
            for point in PCBSilkscreen.strokes(for: label).joined() {
                #expect(point.x >= boxes[index].minX - 0.01 && point.x <= boxes[index].maxX + 0.01)
                #expect(point.y >= boxes[index].minY - 0.01 && point.y <= boxes[index].maxY + 0.01)
            }
        }
    }

    @Test func airwiresFormAMinimumSpanningTree() throws {
        let pins = ComponentCatalog.shared.descriptor(for: "resistor")!.pins
        let parts = (1...4).map { ComponentInstance(typeID: "resistor", label: "R\($0)", position: GridPoint(x: $0 * 10, y: 0)) }
        // Wired as a star from the last part, which a spanning tree should not copy.
        let wires = parts.dropLast().map {
            Wire(start: .componentPin(componentID: parts[3].id, pinID: pins[0].id),
                 end: .componentPin(componentID: $0.id, pinID: pins[0].id))
        }
        var document = CircuitDocument(components: parts, wires: wires)
        PCBSyncEngine.smartSync(document: &document)
        for (index, part) in parts.enumerated() {
            PCBEditing.moveFootprint(componentID: part.id, to: PCBPointMM(x: 0, y: Double(index) * 10), in: &document)
        }
        let airwires = PCBSyncEngine.computeRatsnest(document: document)
        #expect(airwires.count == 3)
        // Neighbours in the column, 10 mm apart.
        #expect(abs(airwires.map(\.lengthMM).reduce(0, +) - 30) < 0.001)
    }

    private func twoResistors() -> CircuitDocument {
        let pins = ComponentCatalog.shared.descriptor(for: "resistor")!.pins
        let a = ComponentInstance(typeID: "resistor", label: "R1", position: .zero)
        let b = ComponentInstance(typeID: "resistor", label: "R2", position: GridPoint(x: 10, y: 0))
        var document = CircuitDocument(components: [a, b], wires: [Wire(
            start: .componentPin(componentID: a.id, pinID: pins[1].id),
            end: .componentPin(componentID: b.id, pinID: pins[0].id)
        )])
        document.pcbBoards = [PCBBoardInstance(label: "PCB1", position: .zero, size: GridSize(width: 20, height: 10), mountingHoles: false)]
        PCBSyncEngine.smartSync(document: &document)
        PCBEditing.moveFootprint(componentID: a.id, to: PCBPointMM(x: 5.08, y: 7.62), in: &document)
        PCBEditing.moveFootprint(componentID: b.id, to: PCBPointMM(x: 35.56, y: 7.62), in: &document)
        return document
    }

    @Test func whatCannotBeRoutedStaysAnAirwireAndHandCopperStaysPut() throws {
        var document = twoResistors()
        // A hand-drawn wall on both layers, edge to edge.
        document.pcbTraces = PCBCopperLayer.allCases.map {
            PCBTrace(layer: $0, points: [GridPoint(x: 10, y: 0), GridPoint(x: 10, y: 10)], netName: "WALL")
        }
        let wall = document.pcbTraces
        let attempt = PCBAutoRouter.route(document: document, isCancelled: { false })
        let result = try #require(attempt)
        #expect(result.unrouted.count == 1)
        #expect(result.routedCount == 0)
        #expect(result.traces.isEmpty)
        #expect(document.pcbTraces == wall)
    }

    @Test func aWallOnOneLayerIsPassedThroughVias() throws {
        var document = twoResistors()
        document.pcbTraces = [PCBTrace(layer: .frontCopper, points: [GridPoint(x: 10, y: 0), GridPoint(x: 10, y: 10)], netName: "WALL")]
        let (result, unrouted) = try routed(document)
        #expect(unrouted == [])
        // Pads are through-hole, so the bottom layer alone does it.
        #expect(result.pcbTraces.dropFirst().allSatisfy { $0.layer == .backCopper })
        #expect(shorts(result) == [])
    }

    @Test func offGridAndSurfaceMountPadsRouteCleanly() throws {
        var document = twoResistors()
        for index in document.pcbFootprints.indices {
            document.pcbFootprints[index].footprintID = "0805"
            let descriptor = ComponentCatalog.shared.descriptor(for: "resistor")!
            var pads = PCBFootprintLibrary.pads(footprintID: "0805", descriptor: descriptor)
            for pad in pads.indices {
                pads[pad].netName = document.pcbFootprints[index].pads.first { $0.pinID == pads[pad].pinID }?.netName ?? ""
            }
            document.pcbFootprints[index].pads = pads
        }
        let (result, unrouted) = try routed(document)
        #expect(unrouted == [])
        #expect(shorts(result) == [])
        #expect(PCBDRCEngine.check(document: result).allSatisfy { $0.severity != .error })
    }

    @Test func routingStopsWhenCancelled() {
        let result = PCBAutoRouter.route(document: twoResistors(), isCancelled: { true })
        #expect(result == nil)
    }

    @Test func tracksRunStraightOrAtFortyFiveDegrees() throws {
        let (document, _) = try routed(board(try #require(TemplateLibrary.all.first { $0.id == "l293d_h_bridge" })))
        for trace in document.pcbTraces {
            for (a, b) in zip(trace.pointsMM, trace.pointsMM.dropFirst()) {
                let dx = abs(b.x - a.x)
                let dy = abs(b.y - a.y)
                #expect(dx < 1e-6 || dy < 1e-6 || abs(dx - dy) < 1e-6, "\(trace.netName) runs at an odd angle")
            }
        }
    }
}
