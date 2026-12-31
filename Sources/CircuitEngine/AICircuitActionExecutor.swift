import CircuitCore
import Foundation

/// What one batch of AI circuit actions did.
public struct AICircuitActionReport: Sendable, Equatable {
    public var componentsAdded = 0
    public var wiresAdded = 0
    public var netLabelsAdded = 0
    public var breadboardsAdded = 0
    public var componentsUpdated = 0
    public var componentsRemoved = 0
    public var wiresRemoved = 0
    /// One line per action that could not be carried out.
    public var errors: [String] = []

    public init() {}

    /// Adds what changed between two documents, for edits made directly through MCP tools.
    public mutating func countToolEdits(from old: CircuitDocument, to new: CircuitDocument) {
        func difference<T: Identifiable>(_ a: [T], _ b: [T]) -> Int where T.ID == UUID {
            let ids = Set(b.map(\.id))
            return a.filter { !ids.contains($0.id) }.count
        }
        componentsAdded += difference(new.components, old.components)
        wiresAdded += difference(new.wires, old.wires)
        breadboardsAdded += difference(new.breadboards, old.breadboards)
        componentsRemoved += difference(old.components, new.components)
        wiresRemoved += difference(old.wires, new.wires)
        let before = Dictionary(old.components.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        componentsUpdated += new.components.filter { before[$0.id] != nil && before[$0.id] != $0 }.count
    }

    /// For example "+7 parts, +6 wires". Empty when nothing changed.
    public var summary: String {
        func count(_ sign: String, _ number: Int, _ noun: String) -> String? {
            number == 0 ? nil : "\(sign)\(number) \(noun)\(number == 1 ? "" : "s")"
        }
        return [
            count("+", breadboardsAdded, "breadboard"),
            count("+", componentsAdded, "part"),
            count("+", wiresAdded, "wire"),
            count("+", netLabelsAdded, "net label"),
            componentsUpdated == 0 ? nil : "\(componentsUpdated) updated",
            count("−", componentsRemoved, "part"),
            count("−", wiresRemoved, "wire")
        ].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Turns the ```` ```breadboard-actions ```` blocks in an AI reply into changes to a document.
///
/// Works on a copy of the document, so the caller records the whole batch as one undo step.
/// An action that cannot be carried out is skipped and reported; the others still apply.
public struct AICircuitActionExecutor: Sendable {
    public static let blockLanguage = "breadboard-actions"
    private static let actionLimit = 500
    private static let coordinateLimit = 100_000.0

    public var wireColor: WireColor
    public var routingStyle: WireRoutingStyle
    public var breadboardFinish: String?

    public init(wireColor: WireColor = .green, routingStyle: WireRoutingStyle = .orthogonal,
                breadboardFinish: String? = nil) {
        self.wireColor = wireColor
        self.routingStyle = routingStyle
        self.breadboardFinish = breadboardFinish
    }

    // MARK: - Reading a reply

    public struct Reply: Sendable, Equatable {
        /// The reply without its action blocks.
        public var text: String
        public var blocks: [String]
        /// A block was opened and never closed, so the reply was cut off.
        public var isTruncated: Bool
    }

    public static func split(_ reply: String) -> Reply {
        var prose: [Substring] = []
        var blocks: [String] = []
        var block: [Substring]?
        for line in reply.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let lines = block {
                if trimmed.hasPrefix("```") {
                    blocks.append(lines.joined(separator: "\n"))
                    block = nil
                } else {
                    block?.append(line)
                }
            } else if trimmed.hasPrefix("```"),
                      trimmed.drop(while: { $0 == "`" }).trimmingCharacters(in: .whitespaces) == blockLanguage {
                block = []
            } else {
                prose.append(line)
            }
        }
        let text = prose.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return Reply(text: text, blocks: blocks, isTruncated: block != nil)
    }

    /// Applies every action block in `reply`. `nil` when the reply asks for no changes.
    public func apply(reply: String, to document: CircuitDocument) -> (document: CircuitDocument, report: AICircuitActionReport)? {
        let parsed = Self.split(reply)
        guard !parsed.blocks.isEmpty || parsed.isTruncated else { return nil }
        var batch = Batch(document: document, settings: self)
        if parsed.isTruncated {
            batch.report.errors.append("The action block was cut off, so it was not applied.")
        }
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        var actions: [JSONValue] = []
        for block in parsed.blocks {
            guard let json = try? decoder.decode(JSONValue.self, from: Data(block.utf8)),
                  let list = json.arrayValue ?? json["actions"]?.arrayValue else {
                batch.report.errors.append("An action block was not a valid JSON list of actions.")
                continue
            }
            actions += list
        }
        if actions.count > Self.actionLimit {
            batch.report.errors.append("Only the first \(Self.actionLimit) actions were applied.")
        }
        for (index, action) in actions.prefix(Self.actionLimit).enumerated() {
            do {
                try batch.run(action)
            } catch {
                let name = action["op"]?.stringValue ?? "action"
                batch.report.errors.append("#\(index + 1) \(name): \(error.localizedDescription)")
            }
        }
        return (batch.document, batch.report)
    }

    // MARK: - Names

    private static func normalized(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static let typeAliases: [String: String] = {
        let groups: [String: [String]] = [
            "diode": ["1n4001", "1n4004", "1n4007", "1n4148", "1n5408", "rectifierdiode", "rectifier", "silicondiode"],
            "function_generator": ["acsource", "acvoltagesource", "acsupply", "vac", "sinesource", "sinegenerator",
                                   "signalgenerator", "signalsource", "acpower", "acinput"],
            "dc_voltage_source": ["voltagesource", "dcsource", "dcsupply", "powersupply", "vdc", "dcpowersupply"],
            "battery_9v": ["battery", "9vbattery"],
            "ground": ["gnd", "earth"],
            "capacitor_ceramic": ["capacitor", "cap", "ceramiccapacitor"],
            "capacitor_electrolytic": ["electrolytic", "electrolyticcapacitor", "polarizedcapacitor",
                                       "smoothingcapacitor", "filtercapacitor"],
            "led_red": ["led"],
            "zener_diode": ["zener"],
            "bridge_rectifier_db107": ["bridgerectifier", "db107"],
            "transformer_ac": ["transformer"],
            "timer_555": ["555", "ne555", "lm555"],
            "op_amp": ["opamp", "lm741", "741"],
            "npn_bjt": ["npn", "2n2222", "2n3904", "bc547"],
            "pnp_bjt": ["pnp", "2n3906", "bc557"],
            "n_mosfet": ["nmos", "nmosfet"],
            "p_mosfet": ["pmos", "pmosfet"],
            "switch_spst": ["switch"],
            "pushbutton": ["button"],
            "potentiometer": ["pot"],
            "regulator_lm7805": ["lm7805", "7805"],
            "oscilloscope_probe": ["probe", "scopeprobe"]
        ]
        return Dictionary(uniqueKeysWithValues: groups.flatMap { type, names in names.map { ($0, type) } })
    }()

    /// The catalog or document part that `name` means: a typeID, a display name or a common alias.
    public static func resolveType(_ name: String, in document: CircuitDocument) -> ComponentDescriptor? {
        if let exact = document.descriptor(for: name) { return exact }
        let key = normalized(name)
        guard !key.isEmpty else { return nil }
        let all = ComponentCatalog.shared.allDescriptors + document.subcircuits.map { $0.makeDescriptor() }
        return all.first { normalized($0.typeID) == key }
            ?? typeAliases[key].flatMap { document.descriptor(for: $0) }
            ?? all.first { normalized($0.displayName) == key }
    }

    /// Finds a pin by ID, label, electrical role or 1-based number.
    public static func resolvePin(_ name: String, of descriptor: ComponentDescriptor) -> PinDefinition? {
        let pins = descriptor.pins
        let key = name.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "−", with: "-")
        func only(_ matches: (PinDefinition) -> Bool) -> PinDefinition? {
            let found = pins.filter(matches)
            return found.count == 1 ? found[0] : nil
        }
        if let pin = pins.first(where: { $0.id == name }) ?? only({ $0.id.lowercased() == key })
            ?? only({ $0.label.lowercased().replacingOccurrences(of: "−", with: "-") == key }) {
            return pin
        }
        let roles: [PinRole]
        let ids: [String]
        switch key {
        case "+", "pos", "positive", "plus": (roles, ids) = ([.powerPositive, .anode], ["pos", "anode"])
        case "-", "neg", "negative", "minus": (roles, ids) = ([.ground, .cathode], ["neg", "cathode"])
        case "anode": (roles, ids) = ([.anode], ["anode"])
        case "cathode", "k": (roles, ids) = ([.cathode], ["cathode"])
        case "gnd", "ground": (roles, ids) = ([.ground], ["gnd", "neg"])
        case "out", "output": (roles, ids) = ([.output], ["out"])
        case "in", "input": (roles, ids) = ([.input], ["in"])
        case "wiper": (roles, ids) = ([.wiper], ["wiper"])
        default: (roles, ids) = ([], [])
        }
        for id in ids {
            if let pin = only({ $0.id.lowercased() == id }) { return pin }
        }
        for role in roles {
            if let pin = only({ $0.role == role }) { return pin }
        }
        if let number = Int(key), pins.indices.contains(number - 1) { return pins[number - 1] }
        return nil
    }

    // MARK: - Layout

    public struct Bounds: Sendable, Equatable {
        public var minX, maxX, minY, maxY: Int
    }

    /// The grid area covered by everything on the canvas; `nil` when it is empty.
    public static func bounds(of document: CircuitDocument) -> Bounds? {
        var points: [GridPoint] = []
        for board in document.breadboards {
            let size = board.spec.gridSize
            points += [board.position, board.position + GridPoint(x: size.width, y: size.height)]
        }
        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID) else {
                points.append(component.position)
                continue
            }
            let corner = GridPoint(x: descriptor.bodySize.width, y: descriptor.bodySize.height)
            points += [component.position, component.position + corner.rotated(by: component.rotation)]
            points += descriptor.pins.map { component.worldPosition(for: $0) }
        }
        points += document.netLabels.map(\.position) + document.labels.map(\.position)
        points += document.wires.flatMap(\.waypoints)
        guard let first = points.first else { return nil }
        return points.reduce(into: Bounds(minX: first.x, maxX: first.x, minY: first.y, maxY: first.y)) {
            $0.minX = min($0.minX, $1.x)
            $0.maxX = max($0.maxX, $1.x)
            $0.minY = min($0.minY, $1.y)
            $0.maxY = max($0.maxY, $1.y)
        }
    }

    // MARK: - Instructions for the model

    /// The action format and parts list that go in the system prompt.
    public static func instructions(for document: CircuitDocument) -> String {
        let descriptors = ComponentCatalog.shared.allDescriptors + document.subcircuits.map { $0.makeDescriptor() }
        let parts = descriptors.map { descriptor in
            let pins = descriptor.pins.map { $0.id }.joined(separator: ",")
            let properties = descriptor.properties.map(\.key).joined(separator: ",")
            return "\(descriptor.typeID)(\(pins))" + (properties.isEmpty ? "" : " {\(properties)}")
        }
        return """
        To change the circuit, end your reply with one fenced block labelled \(blockLanguage) holding a \
        JSON array of actions. The app applies it to the open circuit immediately as one undo step and \
        hides the block from the user. Include a block only when the user wants the circuit changed.

        ```\(blockLanguage)
        [
          {"op":"add_component","ref":"V1","typeID":"function_generator","x":4,"y":30,"rotation":0,"properties":{"amplitude":12,"frequency":50}},
          {"op":"add_component","ref":"D1","typeID":"diode","x":14,"y":30},
          {"op":"add_wire","fromRef":"V1","fromPin":"pos","toRef":"D1","toPin":"anode"},
          {"op":"add_net_label","name":"GND","style":"ground","ref":"V1","pin":"neg"}
        ]
        ```

        Actions:
        - add_component: ref, typeID, x, y, rotation (0, 90, 180 or 270), properties, label
        - add_wire: fromRef, fromPin, toRef, toPin, color
        - add_net_label: name, style (local, globalPower or ground), then ref and pin, or x and y
        - update_component: ref, then any of properties, x, y, rotation, label
        - delete_component: ref
        - delete_wire: fromRef, fromPin, toRef, toPin
        - add_breadboard: kind (\(BreadboardKind.allCases.map(\.rawValue).joined(separator: ", "))), x, y

        A ref is either the label of a part already in the circuit (such as R1) or the ref of a part \
        added earlier in the same block. Give new parts refs that are not already used as labels.

        Coordinates are whole grid units; x grows right and y grows down. Most parts are about 4 wide \
        and 2 to 3 tall, so keep them at least 8 apart horizontally and 5 vertically. Pins that share a \
        grid point are connected, so never overlap parts. Net labels with the same name are one net. \
        A simulation needs a ground. SI values are plain numbers: 1 kΩ is 1000, 470 µF is 0.00047.

        Parts, as typeID(pin ids) {property keys}:
        \(parts.joined(separator: "\n"))
        """
    }

    // MARK: - Running actions

    private struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    private struct Batch {
        var document: CircuitDocument
        let settings: AICircuitActionExecutor
        var report = AICircuitActionReport()
        /// Parts added by this batch, by the ref the model gave them.
        var refs: [String: UUID] = [:]

        mutating func run(_ action: JSONValue) throws {
            switch action["op"]?.stringValue {
            case "add_component": try addComponent(action)
            case "add_wire", "connect_wire": try addWire(action)
            case "add_net_label": try addNetLabel(action)
            case "update_component": try updateComponent(action)
            case "delete_component", "remove_component": try deleteComponent(action)
            case "delete_wire", "remove_wire": try deleteWire(action)
            case "add_breadboard": try addBreadboard(action)
            case let other: throw Failure("Unknown action “\(other ?? "")”")
            }
        }

        // MARK: Values

        private func text(_ action: JSONValue, _ key: String) -> String? {
            switch action[key] {
            case .string(let value): value.isEmpty ? nil : value
            case .number(let value): Int(exactly: value).map(String.init)
            default: nil
            }
        }

        private func required(_ action: JSONValue, _ key: String) throws -> String {
            guard let value = text(action, key) else { throw Failure("Missing “\(key)”") }
            return value
        }

        private func coordinate(_ action: JSONValue, _ key: String) throws -> Int? {
            guard let value = action[key], value != .null else { return nil }
            guard let number = value.doubleValue, abs(number) <= AICircuitActionExecutor.coordinateLimit else {
                throw Failure("“\(key)” must be a number of grid units")
            }
            return Int(number.rounded())
        }

        private func rotation(_ action: JSONValue) throws -> Rotation? {
            guard let degrees = try coordinate(action, "rotation") else { return nil }
            guard let rotation = Rotation(rawValue: ((degrees % 360) + 360) % 360) else {
                throw Failure("“rotation” must be 0, 90, 180 or 270")
            }
            return rotation
        }

        /// Bad properties are reported and skipped, so one typo does not lose the part.
        private mutating func properties(_ action: JSONValue, for descriptor: ComponentDescriptor) -> [String: PropertyValue] {
            var result: [String: PropertyValue] = [:]
            for (given, value) in action["properties"]?.objectValue ?? [:] {
                let spec = descriptor.properties.first { $0.key.caseInsensitiveCompare(given) == .orderedSame }
                    ?? (given.lowercased() == "value"
                        ? descriptor.properties.first { ["resistance", "capacitance", "inductance", "voltage"].contains($0.key) }
                        : nil)
                guard let spec else {
                    report.errors.append("\(descriptor.typeID) has no property “\(given)”")
                    continue
                }
                let number = value.doubleValue ?? value.stringValue.flatMap { SIValue.parse($0) }
                switch spec.defaultValue {
                case .double:
                    if let number, number.isFinite { result[spec.key] = .double(number); continue }
                case .int:
                    if let number, let whole = Int(exactly: number) { result[spec.key] = .int(whole); continue }
                case .bool:
                    if let flag = value.boolValue { result[spec.key] = .bool(flag); continue }
                case .string:
                    if let string = value.stringValue {
                        if case .picker(let options) = spec.control {
                            if let option = options.first(where: { $0.caseInsensitiveCompare(string) == .orderedSame }) {
                                result[spec.key] = .string(option)
                                continue
                            }
                        } else {
                            result[spec.key] = .string(string)
                            continue
                        }
                    }
                }
                report.errors.append("Bad value for “\(spec.key)” of \(descriptor.typeID)")
            }
            return result
        }

        // MARK: References

        private func component(_ reference: String) throws -> ComponentInstance {
            func matches(_ other: String) -> Bool { other.caseInsensitiveCompare(reference) == .orderedSame }
            if let id = refs[reference] ?? refs.first(where: { matches($0.key) })?.value,
               let found = document.component(id: id) {
                return found
            }
            guard let found = document.components.first(where: { $0.label == reference })
                    ?? document.components.first(where: { matches($0.label) || matches($0.id.uuidString) }) else {
                throw Failure("No part “\(reference)”")
            }
            return found
        }

        private func endpoint(_ reference: String, _ pin: String) throws -> PinEndpoint {
            if refs[reference] == nil,
               let board = document.breadboards.first(where: { $0.label.caseInsensitiveCompare(reference) == .orderedSame }) {
                guard let hole = board.spec.holeByID[pin]
                        ?? board.spec.holeByID.values.first(where: { $0.displayLabel.caseInsensitiveCompare(pin) == .orderedSame }) else {
                    throw Failure("No hole “\(pin)” on \(reference)")
                }
                return .breadboardHole(breadboardID: board.id, holeID: hole.id)
            }
            let part = try component(reference)
            guard let descriptor = document.descriptor(for: part.typeID),
                  let found = AICircuitActionExecutor.resolvePin(pin, of: descriptor) else {
                let pins = document.descriptor(for: part.typeID)?.pins.map(\.id).joined(separator: ", ") ?? ""
                throw Failure("No pin “\(pin)” on \(reference) (pins: \(pins))")
            }
            return .componentPin(componentID: part.id, pinID: found.id)
        }

        /// A free spot under everything, for actions that give no position.
        private func freePosition() -> GridPoint {
            guard let bounds = AICircuitActionExecutor.bounds(of: document) else { return GridPoint(x: 8, y: 6) }
            return GridPoint(x: bounds.minX + 1, y: bounds.maxY + 6)
        }

        private func position(_ action: JSONValue) throws -> GridPoint? {
            switch (try coordinate(action, "x"), try coordinate(action, "y")) {
            case let (x?, y?): GridPoint(x: x, y: y)
            case (nil, nil): nil
            default: throw Failure("Give both “x” and “y”, or neither")
            }
        }

        // MARK: Actions

        private mutating func addComponent(_ action: JSONValue) throws {
            let name = try required(action, "typeID")
            guard let descriptor = AICircuitActionExecutor.resolveType(name, in: document) else {
                throw Failure("Unknown typeID “\(name)”")
            }
            let ref = text(action, "ref")
            if let ref, refs[ref] != nil { throw Failure("The ref “\(ref)” is used twice") }
            let wanted = text(action, "label") ?? ref
            let isFree = wanted.map { label in !document.components.contains { $0.label == label } } ?? false
            let given = properties(action, for: descriptor)
            let instance = ComponentInstance(
                typeID: descriptor.typeID,
                label: isFree ? wanted! : document.nextLabel(forPrefix: descriptor.shortPrefix),
                position: try position(action) ?? freePosition(),
                rotation: try rotation(action) ?? .deg0,
                properties: descriptor.defaultPropertyMap.merging(given) { _, new in new }
            )
            document.components.append(instance)
            if let ref { refs[ref] = instance.id }
            report.componentsAdded += 1
        }

        private mutating func addWire(_ action: JSONValue) throws {
            let start = try endpoint(required(action, "fromRef"), required(action, "fromPin"))
            let end = try endpoint(required(action, "toRef"), required(action, "toPin"))
            guard start != end else { throw Failure("A wire needs two different pins") }
            guard !document.wires.contains(where: { joins($0, start, end) }) else { return }
            let color = text(action, "color").flatMap { name in
                WireColor.allCases.first { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame }
            }
            document.wires.append(Wire(start: start, end: end, color: color ?? settings.wireColor,
                                       routingStyle: settings.routingStyle))
            report.wiresAdded += 1
        }

        private func joins(_ wire: Wire, _ a: PinEndpoint, _ b: PinEndpoint) -> Bool {
            (wire.start == a && wire.end == b) || (wire.start == b && wire.end == a)
        }

        private mutating func addNetLabel(_ action: JSONValue) throws {
            let name = try required(action, "name")
            let target: GridPoint
            if let reference = text(action, "ref") {
                let found = try endpoint(reference, required(action, "pin"))
                guard let point = document.worldPosition(for: found) else { throw Failure("That pin has no position") }
                target = point
            } else {
                guard let point = try position(action) else { throw Failure("Give “ref” and “pin”, or “x” and “y”") }
                target = point
            }
            let requested = text(action, "style")?.lowercased()
            let isGround = requested == "ground" || name.uppercased() == NetLabel.groundName || name == "0"
            let style: NetLabelStyle = isGround ? .ground
                : requested == "globalpower" || requested == "powerport" || requested == "power" ? .globalPower : .local
            let label = NetLabel(name: name, position: target, isGlobalPower: style == .globalPower, style: style)
            guard !document.netLabels.contains(where: { $0.position == target && $0.netName == label.netName }) else { return }
            document.netLabels.append(label)
            report.netLabelsAdded += 1
        }

        private mutating func updateComponent(_ action: JSONValue) throws {
            var part = try component(required(action, "ref"))
            guard let descriptor = document.descriptor(for: part.typeID) else {
                throw Failure("Unknown part type “\(part.typeID)”")
            }
            part.position = GridPoint(x: try coordinate(action, "x") ?? part.position.x,
                                      y: try coordinate(action, "y") ?? part.position.y)
            if let rotation = try rotation(action) { part.rotation = rotation }
            if let label = text(action, "label") { part.label = label }
            part.properties.merge(properties(action, for: descriptor)) { _, new in new }
            guard let index = document.components.firstIndex(where: { $0.id == part.id }),
                  document.components[index] != part else { return }
            document.components[index] = part
            report.componentsUpdated += 1
        }

        private mutating func deleteComponent(_ action: JSONValue) throws {
            let part = try component(required(action, "ref"))
            let wires = document.wires.count
            document.removeComponents(ids: [part.id])
            refs = refs.filter { $0.value != part.id }
            report.componentsRemoved += 1
            report.wiresRemoved += wires - document.wires.count
        }

        private mutating func deleteWire(_ action: JSONValue) throws {
            let start = try endpoint(required(action, "fromRef"), required(action, "fromPin"))
            let end = try endpoint(required(action, "toRef"), required(action, "toPin"))
            let ids = Set(document.wires.filter { joins($0, start, end) }.map(\.id))
            guard !ids.isEmpty else { throw Failure("No wire joins those pins") }
            document.removeWires(ids: ids)
            report.wiresRemoved += ids.count
        }

        private mutating func addBreadboard(_ action: JSONValue) throws {
            let name = text(action, "kind") ?? BreadboardKind.half400.rawValue
            guard let kind = BreadboardKind.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw Failure("Unknown breadboard kind “\(name)”")
            }
            var board = BreadboardInstance(kind: kind, label: document.nextBreadboardLabel(), position: .zero)
            if let finish = settings.breadboardFinish { board.colorTheme = finish }
            board.position = try position(action) ?? freePosition()
            document.breadboards.append(board)
            report.breadboardsAdded += 1
        }
    }
}
