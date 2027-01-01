import CircuitCanvas
import CircuitCore
import CircuitEngine
import Foundation

struct MCPBridgeError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

/// Carries out the bridge's methods on the live view model. Never shows alerts or activates the app.
@MainActor
struct MCPBridgeRouter {
    /// Looked up on every use, so requests follow whichever document tab is in front.
    private let activeViewModel: () -> StudioViewModel
    var viewModel: StudioViewModel { target ?? activeViewModel() }
    /// The open document with this `bridgeID`, for requests that name one.
    var documentViewModel: (String) -> StudioViewModel? = { _ in nil }
    /// Set for the length of a request that names its document.
    private var target: StudioViewModel?
    /// Called after a change, so the app can put a window on screen behind the others.
    var didChange: () -> Void = {}

    init(viewModel: StudioViewModel) {
        activeViewModel = { viewModel }
    }

    init(activeViewModel: @escaping () -> StudioViewModel) {
        self.activeViewModel = activeViewModel
    }

    private typealias Params = [String: JSONValue]
    private var document: CircuitDocument { viewModel.document }

    /// - Parameter document: a `bridgeID`, for a caller bound to one document.
    func call(_ method: String, _ params: [String: JSONValue], document: String? = nil) throws -> JSONValue {
        var router = self
        if let document {
            let front = activeViewModel()
            guard let named = front.bridgeID == document ? front : documentViewModel(document) else {
                throw MCPBridgeError("The circuit this request was made for has been closed")
            }
            router.target = named
        }
        return try router.perform(method, params)
    }

    private func perform(_ method: String, _ params: [String: JSONValue]) throws -> JSONValue {
        let edited = viewModel
        edited.isApplyingBridgeEdit = true
        defer { edited.isApplyingBridgeEdit = false }
        switch method {
        case "get_circuit_state": return state()
        case "get_circuit_screenshot": return try screenshot()
        case "list_catalog":
            return ComponentCatalog.shared.listing(query: params["query"]?.stringValue,
                                                   category: params["category"]?.stringValue)
        case "add_breadboard": return try changed(addBreadboard(params))
        case "add_component": return try changed(addComponent(params))
        case "update_component": return try changed(updateComponent(params))
        case "remove_items": return try changed(removeItems(params))
        case "connect_wire": return try changed(connectWire(params))
        case "set_simulate_mode": return try changed(setSimulateMode(params))
        case "run_erc_lint": return lint()
        case "undo": return try changed(undo())
        case "run_analysis": return try analysis(params)
        case "get_pcb_state": return pcbState()
        case "export_gerber": return try gerber()
        case "load_template": return try loadTemplate(params)
        case "import_spice": return try changed(importSPICE(params))
        default: throw MCPBridgeError("Unknown method “\(method)”")
        }
    }

    private func changed(_ result: JSONValue) -> JSONValue {
        didChange()
        return result
    }

    // MARK: - Reading

    private func state() -> JSONValue {
        let snapshot = viewModel.snapshot
        return [
            "title": .string(document.title),
            "isSimulating": .bool(viewModel.isSimulating),
            "allowFreeFormPlacement": .bool(viewModel.settings.allowFreeFormPlacement),
            "hasUnsavedChanges": .bool(viewModel.hasUnsavedChanges),
            "breadboards": .array(document.breadboards.map(describe)),
            "components": .array(document.components.map(describe)),
            "wires": .array(document.wires.map(describe)),
            "telemetry": telemetry(snapshot),
            "diagnostics": diagnostics(snapshot.diagnostics),
            "bomMarkdown": .string(BOMExporter.exportMarkdown(document: document)),
            "spiceNetlist": .string(SPICEExporter.export(document: document))
        ]
    }

    private func point(_ point: GridPoint) -> JSONValue {
        ["x": .int(point.x), "y": .int(point.y)]
    }

    private func describe(_ board: BreadboardInstance) -> JSONValue {
        ["id": .string(board.id.uuidString), "label": .string(board.label), "kind": .string(board.kind.rawValue),
         "position": point(board.position),
         "size": ["width": .int(board.spec.gridSize.width), "height": .int(board.spec.gridSize.height)]]
    }

    private func pins(of component: ComponentInstance) -> JSONValue {
        let pins = document.descriptor(for: component.typeID)?.pins ?? []
        return .array(pins.map { pin in
            ["id": .string(pin.id), "label": .string(pin.label),
             "position": point(component.worldPosition(for: pin))]
        })
    }

    private func describe(_ component: ComponentInstance) -> JSONValue {
        ["id": .string(component.id.uuidString), "typeID": .string(component.typeID),
         "label": .string(component.label), "position": point(component.position),
         "rotation": .int(component.rotation.rawValue),
         "properties": .object(component.properties.mapValues(\.json)),
         "pins": pins(of: component)]
    }

    private func describe(_ endpoint: PinEndpoint) -> JSONValue {
        switch endpoint {
        case .componentPin(let componentID, let pinID):
            return ["type": "componentPin", "componentID": .string(componentID.uuidString), "pinID": .string(pinID)]
        case .breadboardHole(let breadboardID, let holeID):
            return ["type": "breadboardHole", "breadboardID": .string(breadboardID.uuidString), "holeID": .string(holeID)]
        case .gridJunction(let position):
            return ["type": "gridJunction", "x": .int(position.x), "y": .int(position.y)]
        }
    }

    private func describe(_ wire: Wire) -> JSONValue {
        ["id": .string(wire.id.uuidString), "start": describe(wire.start), "end": describe(wire.end),
         "color": .string(wire.color.rawValue), "routingStyle": .string(wire.routingStyle.rawValue),
         "label": .string(wire.label)]
    }

    private func telemetry(_ snapshot: SimulationSnapshot) -> JSONValue {
        let nodes = snapshot.nodeVoltages
            .sorted { ($0.key.y, $0.key.x) < ($1.key.y, $1.key.x) }
            .map { JSONValue.object(["x": .int($0.key.x), "y": .int($0.key.y), "voltage": .number($0.value)]) }
        var parts: [String: JSONValue] = [:]
        for (id, reading) in snapshot.componentTelemetry {
            parts[id.uuidString] = [
                "label": .string(document.component(id: id)?.label ?? ""),
                "voltageDrop": .number(reading.voltageDrop),
                "current": .number(reading.current),
                "power": .number(reading.power),
                "brightness": .number(reading.brightness),
                "isOvercurrent": .bool(reading.isOvercurrent),
                "isBlown": .bool(reading.isBlown),
                "isActive": .bool(reading.isActive),
                "pinVoltages": .object(reading.pinVoltages.mapValues { .number($0) })
            ]
        }
        return ["time": .number(snapshot.time), "isConverged": .bool(snapshot.isConverged),
                "totalPowerWatts": .number(snapshot.totalPowerWatts),
                "nodeVoltages": .array(nodes), "components": .object(parts)]
    }

    private func diagnostics(_ items: [SimulationDiagnostic]) -> JSONValue {
        .array(items.map { item in
            ["severity": .string(item.severity.rawValue), "message": .string(item.message),
             "componentID": item.componentID.map { .string($0.uuidString) } ?? .null]
        })
    }

    private func lint() -> JSONValue {
        // A running simulation already carries the solver's and the linter's findings for its current state.
        var found = viewModel.snapshot.diagnostics
        if !viewModel.isSimulating {
            let solved = CircuitSimulator().solveDC(document: document)
            found = solved.diagnostics
            var seen = Set(found.map(\.message))
            found += CircuitLinter.lint(document: document, snapshot: solved).filter { seen.insert($0.message).inserted }
        }
        return ["issueCount": .int(found.filter { $0.severity != .info }.count), "diagnostics": diagnostics(found)]
    }

    private func pcbState() -> JSONValue {
        let problems = PCBDRCEngine.problems(
            document: document,
            minClearanceMM: viewModel.settings.pcbRules.clearanceMM
        )
        return [
            "boards": .array(document.pcbBoards.map { board in
                ["id": .string(board.id.uuidString), "label": .string(board.label),
                 "position": point(board.position),
                 "size": ["width": .int(board.size.width), "height": .int(board.size.height)],
                 "hasGroundPlane": .bool(board.hasGroundPlane)]
            }),
            "footprints": .array(document.pcbFootprints.map { footprint in
                ["componentID": .string(footprint.componentID.uuidString),
                 "reference": .string(footprint.reference), "value": .string(footprint.value),
                 "footprintID": .string(footprint.footprintID),
                 "xMM": .number(footprint.positionMM.x), "yMM": .number(footprint.positionMM.y),
                 "rotationDegrees": .number(footprint.rotationDegrees),
                 "side": .string(footprint.side.rawValue)]
            }),
            "tracks": .array(document.pcbTraces.map { trace in
                ["id": .string(trace.id.uuidString), "layer": .string(trace.layer.rawValue),
                 "widthMM": .number(trace.widthMM), "net": .string(trace.netName),
                 "points": .array(trace.points.map(point))]
            }),
            "vias": .array(document.pcbVias.map { via in
                ["id": .string(via.id.uuidString), "position": point(via.position),
                 "drillMM": .number(via.drillMM), "outerDiameterMM": .number(via.outerDiameterMM)]
            }),
            "problems": .array(problems.map { problem in
                ["severity": .string(problem.severity.rawValue), "message": .string(problem.message),
                 "componentID": problem.componentID.map { .string($0.uuidString) } ?? .null]
            })
        ]
    }

    private func gerber() throws -> JSONValue {
        guard !document.pcbBoards.isEmpty else {
            throw MCPBridgeError("The circuit has no PCB yet")
        }
        let package = GerberExporter.export(document: document)
        return ["files": [
            "GTL": .string(package.frontCopperGTL),
            "GBL": .string(package.backCopperGBL),
            "GTS": .string(package.topSolderMaskGTS),
            "GBS": .string(package.bottomSolderMaskGBS),
            "GTO": .string(package.frontSilkscreenGTO),
            "GKO": .string(package.boardOutlineGM1),
            "DRL": .string(package.excellonDrillDRL)
        ]]
    }

    // MARK: - Analysis

    private func analysis(_ params: Params) throws -> JSONValue {
        switch params["kind"]?.stringValue {
        case "dc":
            let solved = CircuitSimulator().solveDC(document: document)
            return ["telemetry": telemetry(solved), "diagnostics": diagnostics(solved.diagnostics)]
        case "ac":
            return try frequencyAnalysis(params)
        case "transient":
            return try transientAnalysis(params)
        default:
            throw MCPBridgeError("“kind” must be dc, ac or transient")
        }
    }

    private func part(_ params: Params, _ key: String) throws -> ComponentInstance {
        guard let reference = params[key]?.stringValue else {
            throw MCPBridgeError("Missing “\(key)”")
        }
        return try component(reference)
    }

    private func frequencyAnalysis(_ params: Params) throws -> JSONValue {
        let source = try part(params, "source")
        let probe = try part(params, "probe")
        let start = params["startHz"]?.doubleValue ?? 1
        let end = params["endHz"]?.doubleValue ?? 100_000
        let perDecade = try integer(params, "pointsPerDecade") ?? 10
        guard start >= 1e-3, end > start, end <= 1e9, (1...50).contains(perDecade) else {
            throw MCPBridgeError("Use 0.001 ≤ startHz < endHz ≤ 1e9 and 1 to 50 points per decade")
        }
        let result = CircuitAnalyzer.runFrequencySweep(
            document: document,
            sourceComponentID: source.id,
            startHz: start,
            endHz: end,
            pointsPerDecade: perDecade,
            probeComponentID: probe.id
        )
        guard !result.points.isEmpty else {
            throw MCPBridgeError("The circuit couldn’t be solved for that source and probe")
        }
        return [
            "cutoffHz": result.cutoffHz.map { .number($0) } ?? .null,
            "points": .array(result.points.map { sample in
                ["frequencyHz": .number(sample.frequencyHz), "gainDB": .number(sample.gainDB),
                 "phaseDegrees": .number(sample.phaseDegrees)]
            })
        ]
    }

    private func transientAnalysis(_ params: Params) throws -> JSONValue {
        let probe = try part(params, "probe")
        guard let duration = params["duration"]?.doubleValue, duration > 0, duration <= 3600 else {
            throw MCPBridgeError("“duration” must be between 0 and 3600 seconds")
        }
        let timeStep = params["timeStep"]?.doubleValue ?? duration / 200
        guard timeStep > 0, timeStep <= duration, duration / timeStep <= 20_000 else {
            throw MCPBridgeError("“timeStep” must be positive and give at most 20000 steps")
        }
        let simulator = CircuitSimulator()
        let steps = Int((duration / timeStep).rounded())
        let stride = max(1, steps / 500)
        var samples: [JSONValue] = []
        for step in 1...max(1, steps) {
            let snapshot = simulator.step(document: document, dt: timeStep)
            guard step % stride == 0 || step == steps else {
                continue
            }
            let reading = snapshot.componentTelemetry[probe.id]
            samples.append(["time": .number(snapshot.time),
                            "voltage": .number(reading?.voltageDrop ?? 0),
                            "current": .number(reading?.current ?? 0)])
        }
        return ["samples": .array(samples)]
    }

    private func screenshot() throws -> JSONValue {
        guard let png = CircuitExporter.exportPNG(
            document: document, snapshot: viewModel.snapshot, scale: 2.0,
            wiring: viewModel.displayOptions.wireAppearance, wireWidth: viewModel.displayOptions.wireThickness
        ) else {
            throw MCPBridgeError("Could not render the circuit")
        }
        return ["mimeType": "image/png", "base64": .string(png.base64EncodedString())]
    }

    // MARK: - Parameters

    private func integer(_ params: Params, _ key: String) throws -> Int? {
        guard let value = params[key], value != .null else { return nil }
        guard let number = value.doubleValue, let result = Int(exactly: number), abs(result) <= 100_000 else {
            throw MCPBridgeError("“\(key)” must be a whole number of grid units")
        }
        return result
    }

    private func position(_ params: Params) throws -> GridPoint? {
        switch (try integer(params, "x"), try integer(params, "y")) {
        case let (x?, y?): return GridPoint(x: x, y: y)
        case (nil, nil): return nil
        default: throw MCPBridgeError("Provide both “x” and “y”, or neither")
        }
    }

    private func rotation(_ params: Params) throws -> Rotation? {
        guard let degrees = try integer(params, "rotation") else { return nil }
        guard let rotation = Rotation(rawValue: ((degrees % 360) + 360) % 360) else {
            throw MCPBridgeError("“rotation” must be 0, 90, 180 or 270")
        }
        return rotation
    }

    private func choice<T: RawRepresentable & CaseIterable>(_ params: Params, _ key: String, _ type: T.Type) throws -> T?
    where T.RawValue == String {
        guard let raw = params[key]?.stringValue else { return nil }
        guard let found = T.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(raw) == .orderedSame }) else {
            throw MCPBridgeError("“\(key)” must be one of: \(T.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return found
    }

    /// Components are addressed by ID or label.
    private func component(_ reference: String) throws -> ComponentInstance {
        guard let found = document.components.first(where: { $0.id.uuidString == reference.uppercased() })
                ?? document.components.first(where: { $0.label == reference }) else {
            throw MCPBridgeError("No component “\(reference)”")
        }
        return found
    }

    private func board(_ reference: String) throws -> BreadboardInstance {
        guard let found = document.breadboards.first(where: { $0.id.uuidString == reference.uppercased() })
                ?? document.breadboards.first(where: { $0.label == reference }) else {
            throw MCPBridgeError("No breadboard “\(reference)”")
        }
        return found
    }

    private func properties(_ params: Params, for descriptor: ComponentDescriptor) throws -> [String: PropertyValue] {
        guard let given = params["properties"], given != .null else { return [:] }
        guard let object = given.objectValue else { throw MCPBridgeError("“properties” must be an object") }
        var result: [String: PropertyValue] = [:]
        for (key, value) in object {
            let expected = descriptor.properties.first { $0.key == key }?.defaultValue
            switch (expected, value) {
            case (.int, .number(let number)):
                guard let whole = Int(exactly: number) else { throw MCPBridgeError("“\(key)” must be a whole number") }
                result[key] = .int(whole)
            case (.double, .number(let number)):
                result[key] = .double(number)
            case (nil, .number(let number)):
                result[key] = Int(exactly: number).map { .int($0) } ?? .double(number)
            case (.bool, .bool(let flag)), (nil, .bool(let flag)):
                result[key] = .bool(flag)
            case (.string, .string(let text)), (nil, .string(let text)):
                result[key] = .string(text)
            default:
                throw MCPBridgeError("Wrong type of value for property “\(key)”")
            }
        }
        return result
    }

    private func summary(_ component: ComponentInstance) -> JSONValue {
        ["id": .string(component.id.uuidString), "label": .string(component.label), "pins": pins(of: component)]
    }

    // MARK: - Editing

    private func addBreadboard(_ params: Params) throws -> JSONValue {
        let kind = try choice(params, "kind", BreadboardKind.self) ?? .half400
        let label = params["label"]?.stringValue ?? document.nextBreadboardLabel()
        let isCustom = kind == .custom
        var board = BreadboardInstance(
            kind: kind,
            label: label,
            position: .zero,
            colorTheme: viewModel.settings.breadboardFinish,
            customColumns: isCustom ? try integer(params, "customColumns") : nil,
            customHasTopPowerRails: isCustom ? params["hasTopPowerRails"]?.boolValue : nil,
            customHasBottomPowerRails: isCustom ? params["hasBottomPowerRails"]?.boolValue : nil,
            customHasTerminalStrips: isCustom ? params["hasTerminalStrips"]?.boolValue : nil
        )
        board.position = try position(params) ?? viewModel.freePosition(for: board.spec.gridSize)
        var updated = document
        updated.breadboards.append(board)
        viewModel.applyDocumentChange(updated)
        return ["id": .string(board.id.uuidString), "label": .string(board.label), "position": point(board.position)]
    }

    private func addComponent(_ params: Params) throws -> JSONValue {
        guard let typeID = params["typeID"]?.stringValue, let descriptor = document.descriptor(for: typeID) else {
            throw MCPBridgeError("Unknown or missing “typeID”; see list_catalog")
        }
        let given = try properties(params, for: descriptor)
        let instance = ComponentInstance(
            typeID: typeID,
            label: params["label"]?.stringValue ?? document.nextLabel(forPrefix: descriptor.shortPrefix),
            position: try position(params) ?? viewModel.freePosition(for: descriptor),
            rotation: try rotation(params) ?? .deg0,
            properties: descriptor.defaultPropertyMap.merging(given) { _, new in new }
        )
        var updated = document
        updated.components.append(instance)
        viewModel.applyDocumentChange(updated)
        return summary(instance)
    }

    private func updateComponent(_ params: Params) throws -> JSONValue {
        let reference = params["id"]?.stringValue
        guard let key = reference ?? params["label"]?.stringValue else {
            throw MCPBridgeError("Provide the component's “id” or “label”")
        }
        var instance = try component(key)
        guard let descriptor = document.descriptor(for: instance.typeID) else {
            throw MCPBridgeError("Unknown component type “\(instance.typeID)”")
        }
        // With an `id`, `label` renames; on its own it only identifies the part.
        if reference != nil, let label = params["label"]?.stringValue, !label.isEmpty { instance.label = label }
        let x = try integer(params, "x"), y = try integer(params, "y")
        instance.position = GridPoint(x: x ?? instance.position.x, y: y ?? instance.position.y)
        if let rotation = try rotation(params) { instance.rotation = rotation }
        instance.properties.merge(try properties(params, for: descriptor)) { _, new in new }
        var updated = document
        if let index = updated.components.firstIndex(where: { $0.id == instance.id }) {
            updated.components[index] = instance
        }
        viewModel.applyDocumentChange(updated)
        return summary(instance)
    }

    private func references(_ params: Params, _ key: String) throws -> [String] {
        guard let value = params[key], value != .null else { return [] }
        guard let items = value.arrayValue, items.allSatisfy({ $0.stringValue != nil }) else {
            throw MCPBridgeError("“\(key)” must be an array of strings")
        }
        return items.compactMap(\.stringValue)
    }

    private func removeItems(_ params: Params) throws -> JSONValue {
        // Everything is looked up first, so a bad reference removes nothing.
        let components = Set(try references(params, "componentIDs").map { try component($0).id })
        let boards = Set(try references(params, "breadboardIDs").map { try board($0).id })
        let wires = Set(try references(params, "wireIDs").map { reference in
            guard let wire = document.wires.first(where: { $0.id.uuidString == reference.uppercased() }) else {
                throw MCPBridgeError("No wire “\(reference)”")
            }
            return wire.id
        })
        var updated = document
        updated.removeWires(ids: wires)
        updated.removeComponents(ids: components)
        updated.removeBreadboards(ids: boards)
        let removedWires = document.wires.count - updated.wires.count
        viewModel.selection.componentIDs.subtract(components)
        viewModel.selection.breadboardIDs.subtract(boards)
        viewModel.selection.wireIDs.formIntersection(updated.wires.map(\.id))
        viewModel.applyDocumentChange(updated)
        return ["removedComponents": .int(components.count), "removedBreadboards": .int(boards.count),
                "removedWires": .int(removedWires)]
    }

    private func endpoint(_ params: Params, _ key: String) throws -> PinEndpoint {
        guard let object = params[key]?.objectValue, let type = object["type"]?.stringValue else {
            throw MCPBridgeError("“\(key)” must be an endpoint object with a “type”")
        }
        let result: PinEndpoint
        switch type {
        case "componentPin":
            guard let reference = object["componentID"]?.stringValue, let pin = object["pinID"]?.stringValue else {
                throw MCPBridgeError("“\(key)” needs “componentID” and “pinID”")
            }
            result = .componentPin(componentID: try component(reference).id, pinID: pin)
        case "breadboardHole":
            guard let reference = object["breadboardID"]?.stringValue, let hole = object["holeID"]?.stringValue else {
                throw MCPBridgeError("“\(key)” needs “breadboardID” and “holeID”")
            }
            result = .breadboardHole(breadboardID: try board(reference).id, holeID: hole)
        case "gridJunction":
            guard let position = try position(object) else { throw MCPBridgeError("“\(key)” needs “x” and “y”") }
            result = .gridJunction(position)
        default:
            throw MCPBridgeError("“\(key)” type must be componentPin, breadboardHole or gridJunction")
        }
        guard document.worldPosition(for: result) != nil else {
            throw MCPBridgeError("“\(key)” names a pin or hole that does not exist")
        }
        return result
    }

    private func connectWire(_ params: Params) throws -> JSONValue {
        let start = try endpoint(params, "start"), end = try endpoint(params, "end")
        guard start != end else { throw MCPBridgeError("A wire needs two different endpoints") }
        let wire = Wire(
            start: start,
            end: end,
            color: try choice(params, "color", WireColor.self) ?? viewModel.settings.wireColor,
            routingStyle: try choice(params, "routingStyle", WireRoutingStyle.self) ?? viewModel.settings.wireRoutingStyle
        )
        var updated = document
        updated.wires.append(wire)
        viewModel.applyDocumentChange(updated)
        return ["id": .string(wire.id.uuidString)]
    }

    private func setSimulateMode(_ params: Params) throws -> JSONValue {
        guard let enabled = params["enabled"]?.boolValue else { throw MCPBridgeError("“enabled” must be true or false") }
        viewModel.setSimulating(enabled, announce: false)
        return ["isSimulating": .bool(viewModel.isSimulating), "telemetry": telemetry(viewModel.snapshot),
                "diagnostics": diagnostics(viewModel.snapshot.diagnostics)]
    }

    // MARK: - Replacing the Document

    /// The app would ask before discarding work; the bridge requires the caller to say so instead.
    private func requireDiscardable(_ params: Params) throws {
        guard !viewModel.hasUnsavedChanges || params["discardUnsavedChanges"]?.boolValue == true else {
            throw MCPBridgeError("The open circuit has unsaved changes. Pass discardUnsavedChanges: true to replace it.")
        }
    }

    private func undo() throws -> JSONValue {
        guard viewModel.canUndo else {
            throw MCPBridgeError("There is nothing to undo")
        }
        viewModel.undo()
        return ["canUndo": .bool(viewModel.canUndo), "canRedo": .bool(viewModel.canRedo),
                "componentCount": .int(document.components.count),
                "wireCount": .int(document.wires.count)]
    }

    private func loadTemplate(_ params: Params) throws -> JSONValue {
        guard let id = params["templateID"]?.stringValue else {
            return ["templates": .array(TemplateLibrary.all.map {
                ["templateID": .string($0.id), "title": .string($0.title), "subtitle": .string($0.subtitle),
                 "category": .string($0.category)]
            })]
        }
        guard let template = TemplateLibrary.all.first(where: { $0.id == id }) else {
            throw MCPBridgeError("No template “\(id)”. Omit templateID to list them.")
        }
        try requireDiscardable(params)
        var loaded = template.build()
        StudioViewModel.applyFinish(viewModel.settings.breadboardFinish, to: &loaded)
        loaded.resolvedUnits = viewModel.settings.newDocumentUnits
        viewModel.replaceDocument(loaded, url: nil)
        viewModel.scheduleZoomToFit()
        return changed(["loaded": .string(id), "title": .string(loaded.title)])
    }

    private func importSPICE(_ params: Params) throws -> JSONValue {
        guard let netlist = params["netlist"]?.stringValue else { throw MCPBridgeError("Missing “netlist”") }
        switch SPICESubcircuitEngine.load(netlist, title: params["title"]?.stringValue ?? "Imported Netlist") {
        case .nothing(let warnings):
            throw MCPBridgeError("Nothing to import. " + warnings.prefix(12).joined(separator: " "))
        case .circuit(let document, let warnings):
            try requireDiscardable(params)
            viewModel.replaceDocument(document, url: nil, isSaved: false)
            viewModel.scheduleZoomToFit()
            return ["componentCount": .int(document.components.count),
                    "wireCount": .int(document.wires.count),
                    "warnings": .array(warnings.map { .string($0) })]
        case .parts(let definitions, let warnings):
            viewModel.addImportedParts(definitions)
            return ["addedParts": .array(definitions.map { ["typeID": .string($0.typeID), "name": .string($0.name)] }),
                    "warnings": .array(warnings.map { .string($0) })]
        }
    }
}
