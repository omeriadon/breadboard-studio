import Foundation
import CircuitCore

/// Something the SPICE importer wants to say about a line.
public struct SPICEImportDiagnostic: Codable, Sendable, Hashable, CustomStringConvertible {
    public enum Severity: String, Codable, Sendable {
        case warning
        case error
    }

    public var severity: Severity
    public var line: Int
    public var message: String

    public var description: String {
        line > 0 ? "Line \(line): \(message)" : message
    }
}

/// Why a subcircuit could not be turned into a circuit.
public enum SPICEImportError: Error, Equatable, CustomStringConvertible {
    case unknownSubcircuit(String)
    /// The chain of calls that leads back to itself, such as `a → b → a`.
    case cycle([String])
    case portCount(name: String, expected: Int, got: Int)
    case invalid(line: Int, message: String)

    public var description: String {
        switch self {
        case .unknownSubcircuit(let name):
            return "Subcircuit “\(name)” is not defined."
        case .cycle(let chain):
            return "Subcircuits call each other in a loop: \(chain.joined(separator: " → "))."
        case let .portCount(name, expected, got):
            return "“\(name)” has \(expected) ports but is called with \(got) nodes."
        case let .invalid(line, message):
            return "Line \(line): \(message)"
        }
    }
}

struct SPICELine: Sendable {
    var number: Int
    var tokens: [String]
}

public struct SPICEModelCard: Sendable {
    public var name: String
    /// `d`, `npn`, `pnp`, `nmos`, `pmos`, `njf` or `pjf`.
    public var type: String
    /// Lowercased parameter names with their unevaluated values.
    public var parameters: [String: String]
}

public struct SPICESubcircuit: Sendable {
    public var name: String
    public var ports: [String]
    /// The `PARAMS:` defaults, unevaluated.
    public var parameters: [String: String]
    var lines: [SPICELine] = []
    var localParameters: [String: String] = [:]
    var models: [String: SPICEModelCard] = [:]
    var subcircuits: [String: SPICESubcircuit] = [:]
}

/// Everything read from a `.lib`, `.mod` or `.cir` file.
public struct SPICELibrary: Sendable {
    public var title: String
    public var subcircuits: [String: SPICESubcircuit] = [:]
    public var models: [String: SPICEModelCard] = [:]
    public var parameters: [String: String] = [:]
    var elements: [SPICELine] = []
    public var diagnostics: [SPICEImportDiagnostic] = []
}

/// A subcircuit as Breadboard Studio custom ICs.
public struct SPICEDefinitionResult: Sendable {
    /// The part to place.
    public var definition: SubcircuitDefinition
    /// Every definition it needs, including itself. Add them all to the document.
    public var definitions: [SubcircuitDefinition]
    public var diagnostics: [SPICEImportDiagnostic]
}

public struct SPICECircuitResult: Sendable {
    public var document: CircuitDocument
    public var diagnostics: [SPICEImportDiagnostic]

    public var hasErrors: Bool {
        diagnostics.contains { $0.severity == .error }
    }
}

/// Reads SPICE netlists and vendor models with `.SUBCKT`, `.MODEL`, `.PARAM`, `{expressions}` and
/// controlled sources, and turns them into circuits the simulator flattens like any custom IC.
public enum SPICESubcircuitEngine {
    public static func parse(_ text: String, title: String = "Imported Netlist") -> SPICELibrary {
        var reader = SPICEReader(title: title)
        reader.read(text)
        return reader.library
    }

    /// Builds the circuit described by the top level elements of a netlist.
    public static func importNetlist(_ text: String, title: String = "Imported Netlist") -> SPICECircuitResult {
        let library = parse(text, title: title)
        var builder = SPICEBuilder(library: library)
        var document = CircuitDocument(title: library.title)
        do {
            let scope = try builder.topScope()
            let circuit = try builder.circuit(lines: library.elements, scope: scope, chain: [])
            document.components = circuit.components
            document.wires = circuit.wires
            document.netLabels = circuit.netLabels
            document.subcircuits = builder.definitions
        } catch {
            builder.diagnostics.append(SPICEImportDiagnostic(severity: .error, line: 0, message: "\(error)"))
        }
        return SPICECircuitResult(document: document, diagnostics: builder.diagnostics)
    }

    /// Turns one subcircuit of a library into a custom IC, with `parameters` overriding its defaults.
    public static func makeDefinition(
        named name: String,
        parameters: [String: Double] = [:],
        from library: SPICELibrary
    ) throws -> SPICEDefinitionResult {
        var builder = SPICEBuilder(library: library)
        let scope = try builder.topScope()
        var overrides: [String: Double] = [:]
        for (key, value) in parameters {
            overrides[key.lowercased()] = value
        }
        let definition = try builder.definition(named: name, overrides: overrides, scope: scope, chain: [])
        return SPICEDefinitionResult(definition: definition, definitions: builder.definitions, diagnostics: builder.diagnostics)
    }
}

// MARK: - Files

/// What a SPICE file turned out to hold.
public enum SPICEFileContents: Sendable {
    /// A netlist with elements of its own, which replaces the open circuit.
    case circuit(CircuitDocument, warnings: [String])
    /// Only `.SUBCKT` or `.MODEL` definitions, to be added to a document as custom ICs.
    case parts([SubcircuitDefinition], warnings: [String])
    case nothing(warnings: [String])
}

extension SPICESubcircuitEngine {
    /// Reads any SPICE file: a netlist, a vendor library or a set of model cards.
    ///
    /// Plain netlists still go through `SPICEImporter`; anything it cannot express is read here.
    public static func load(_ text: String, title: String = "Imported Netlist") -> SPICEFileContents {
        var library = parse(text, title: title)
        let isAdvanced = !library.subcircuits.isEmpty
            || !library.parameters.isEmpty
            || library.elements.contains { line in
                "efghbxji".contains(line.tokens[0].lowercased().prefix(1)) || line.tokens.contains { $0.contains("{") }
            }

        if library.elements.isEmpty {
            if library.subcircuits.isEmpty {
                for card in library.models.values {
                    library.subcircuits[card.name.lowercased()] = wrapper(for: card)
                }
            }
            return parts(from: library)
        }

        if isAdvanced {
            let result = importNetlist(text, title: title)
            let warnings = result.diagnostics.map(\.description)
            return result.document.components.isEmpty
                ? .nothing(warnings: warnings)
                : .circuit(result.document, warnings: warnings)
        }
        let result = SPICEImporter.importNetlist(text, title: title)
        return result.document.components.isEmpty
            ? .nothing(warnings: result.warnings)
            : .circuit(result.document, warnings: result.warnings)
    }

    /// Every top level subcircuit of a library. One that cannot be built is reported and skipped.
    private static func parts(from library: SPICELibrary) -> SPICEFileContents {
        var builder = SPICEBuilder(library: library)
        do {
            let scope = try builder.topScope()
            for name in library.subcircuits.keys.sorted() {
                do {
                    _ = try builder.definition(named: name, overrides: [:], scope: scope, chain: [])
                } catch {
                    builder.diagnostics.append(SPICEImportDiagnostic(severity: .error, line: 0, message: "\(error)"))
                }
            }
        } catch {
            builder.diagnostics.append(SPICEImportDiagnostic(severity: .error, line: 0, message: "\(error)"))
        }
        let warnings = builder.diagnostics.map(\.description)
        return builder.definitions.isEmpty
            ? .nothing(warnings: warnings)
            : .parts(builder.definitions, warnings: warnings)
    }

    /// A one device subcircuit, so that a lone `.MODEL` card can be placed as a part.
    private static func wrapper(for card: SPICEModelCard) -> SPICESubcircuit {
        let ports: [String]
        let element: String
        switch card.type {
        case "d": (ports, element) = (["anode", "cathode"], "D1")
        case "npn", "pnp": (ports, element) = (["collector", "base", "emitter"], "Q1")
        case "nmos", "pmos": (ports, element) = (["drain", "gate", "source"], "M1")
        default: (ports, element) = (["drain", "gate", "source"], "J1")
        }
        // A MOSFET names its body node too; tie it to the source.
        let nodes = element == "M1" ? ports + ["source"] : ports
        var subcircuit = SPICESubcircuit(name: card.name, ports: ports, parameters: [:])
        subcircuit.lines = [SPICELine(number: 0, tokens: [element] + nodes + [card.name])]
        return subcircuit
    }
}

// MARK: - Reading

private struct SPICEReader {
    var library: SPICELibrary
    private var stack: [SPICESubcircuit] = []

    init(title: String) {
        library = SPICELibrary(title: title)
    }

    private mutating func report(_ severity: SPICEImportDiagnostic.Severity, _ line: Int, _ message: String) {
        library.diagnostics.append(SPICEImportDiagnostic(severity: severity, line: line, message: message))
    }

    private static func stripComment(_ line: String) -> String {
        var text = line
        if let semicolon = text.firstIndex(of: ";") {
            text = String(text[..<semicolon])
        }
        if let dollar = text.range(of: " $ ") {
            text = String(text[..<dollar.lowerBound])
        }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("*") ? "" : trimmed
    }

    /// Splits on spaces and commas, keeping `{…}`, `'…'` and `(…)` groups together.
    static func tokens(_ line: String) -> [String] {
        let text = line.replacingOccurrences(of: #"(?<![<>=!])\s*=(?!=)\s*"#, with: "=", options: .regularExpression)
        var result: [String] = []
        var current = ""
        var depth = 0
        var isQuoted = false
        for ch in text {
            if ch == "'" {
                isQuoted.toggle()
            } else if ch == "{" || ch == "(" {
                depth += 1
            } else if ch == "}" || ch == ")" {
                depth -= 1
            }
            if depth <= 0 && !isQuoted && (ch.isWhitespace || ch == ",") {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    private static func looksLikeElement(_ text: String) -> Bool {
        let tokens = tokens(text)
        guard tokens.count >= 3, let type = tokens[0].lowercased().first else {
            return false
        }
        return "rclvidqmjefghbx".contains(type) && tokens[0].contains { $0.isNumber }
    }

    mutating func read(_ text: String) {
        var logical: [(number: Int, text: String)] = []
        var isFirst = true
        let normalised = text.replacingOccurrences(of: "\r\n", with: "\n")
        for (index, raw) in normalised.components(separatedBy: .newlines).enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if isFirst && !trimmed.isEmpty {
                isFirst = false
                if !trimmed.hasPrefix("*") && !trimmed.hasPrefix(".") && !Self.looksLikeElement(trimmed) {
                    library.title = trimmed
                    continue
                }
            }
            let content = Self.stripComment(raw)
            if content.isEmpty {
                continue
            }
            if content.hasPrefix("+"), !logical.isEmpty {
                logical[logical.count - 1].text += " " + content.dropFirst()
            } else {
                logical.append((index + 1, content))
            }
        }

        var isControlBlock = false
        for entry in logical {
            let line = SPICELine(number: entry.number, tokens: Self.tokens(entry.text))
            guard let head = line.tokens.first?.lowercased() else {
                continue
            }
            if head == ".control" {
                isControlBlock = true
                report(.warning, line.number, "control scripts are not supported")
            } else if head == ".endc" {
                isControlBlock = false
            } else if isControlBlock {
                continue
            } else if head == ".end" {
                break
            } else if head == ".subckt" {
                open(line)
            } else if head == ".ends" {
                close(line)
            } else if head == ".model" {
                model(line)
            } else if head == ".param" || head == ".params" {
                let pairs = Self.pairs(line.tokens.dropFirst())
                if stack.isEmpty {
                    library.parameters.merge(pairs) { _, new in new }
                } else {
                    stack[stack.count - 1].localParameters.merge(pairs) { _, new in new }
                }
            } else if head.hasPrefix(".") {
                let ignored = [".op", ".options", ".option", ".tran", ".ac", ".dc", ".print", ".plot", ".probe", ".save", ".endl", ".temp", ".ic", ".lib"]
                if !ignored.contains(head) || (head == ".lib" && line.tokens.count > 2) {
                    report(.warning, line.number, "\(head) is not supported")
                }
            } else if stack.isEmpty {
                library.elements.append(line)
            } else {
                stack[stack.count - 1].lines.append(line)
            }
        }
        while let open = stack.last {
            report(.error, 0, "“\(open.name)” has no .ENDS")
            close(SPICELine(number: 0, tokens: [".ends"]))
        }
    }

    /// `name=value` tokens, with lowercased names.
    static func pairs<S: Sequence>(_ tokens: S) -> [String: String] where S.Element == String {
        var result: [String: String] = [:]
        for token in tokens {
            guard let equals = token.firstIndex(of: "=") else {
                continue
            }
            result[token[..<equals].lowercased()] = String(token[token.index(after: equals)...])
        }
        return result
    }

    private mutating func open(_ line: SPICELine) {
        guard line.tokens.count >= 2 else {
            report(.error, line.number, ".SUBCKT needs a name")
            return
        }
        var rest = Array(line.tokens.dropFirst(2))
        var parameters: [String: String] = [:]
        if let start = rest.firstIndex(where: { $0.lowercased().hasPrefix("params:") || $0.contains("=") }) {
            parameters = Self.pairs(rest[start...].map { $0.lowercased().hasPrefix("params:") ? String($0.dropFirst(7)) : $0 })
            rest = Array(rest[..<start])
        }
        stack.append(SPICESubcircuit(name: line.tokens[1], ports: rest.map { $0.lowercased() }, parameters: parameters))
    }

    private mutating func close(_ line: SPICELine) {
        guard let finished = stack.popLast() else {
            report(.warning, line.number, ".ENDS without .SUBCKT")
            return
        }
        if stack.isEmpty {
            library.subcircuits[finished.name.lowercased()] = finished
        } else {
            stack[stack.count - 1].subcircuits[finished.name.lowercased()] = finished
        }
    }

    private mutating func model(_ line: SPICELine) {
        guard line.tokens.count >= 3 else {
            report(.error, line.number, "incomplete .MODEL")
            return
        }
        var rest = line.tokens.dropFirst(2).joined(separator: " ")
        let type = String(rest.prefix { $0.isLetter }).lowercased()
        rest = String(rest.dropFirst(type.count)).trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("(") && rest.hasSuffix(")") {
            rest = String(rest.dropFirst().dropLast())
        }
        guard ["d", "npn", "pnp", "nmos", "pmos", "njf", "pjf"].contains(type) else {
            report(.warning, line.number, "model type “\(type)” is not supported")
            return
        }
        let name = line.tokens[1]
        let card = SPICEModelCard(name: name, type: type, parameters: Self.pairs(Self.tokens(rest)))
        if stack.isEmpty {
            library.models[name.lowercased()] = card
        } else {
            stack[stack.count - 1].models[name.lowercased()] = card
        }
    }
}

// MARK: - Building

/// The names visible while building one subcircuit.
private struct SPICEScope {
    var parameters: [String: Double]
    var models: [String: SPICEModelCard]
    var subcircuits: [String: SPICESubcircuit]
}

private struct SPICEPart {
    var id = UUID()
    var typeID: String
    var label: String
    var properties: [String: PropertyValue]
    var pins: [(pin: String, node: String)]
}

private struct SPICECircuit {
    var components: [ComponentInstance]
    var wires: [Wire]
    var netLabels: [NetLabel]
    /// The first pin found on each node, for port mappings.
    var pinOfNode: [String: (component: UUID, pin: String)]
}

private struct SPICEBuilder {
    let library: SPICELibrary
    var diagnostics: [SPICEImportDiagnostic]
    var definitions: [SubcircuitDefinition] = []
    private var definitionOfKey: [String: SubcircuitDefinition] = [:]

    init(library: SPICELibrary) {
        self.library = library
        diagnostics = library.diagnostics
    }

    private mutating func warn(_ line: SPICELine, _ message: String) {
        diagnostics.append(SPICEImportDiagnostic(severity: .warning, line: line.number, message: message))
    }

    private static func fail(_ line: SPICELine, _ message: String) -> SPICEImportError {
        .invalid(line: line.number, message: message)
    }

    // MARK: Parameters

    /// Evaluates a set of parameter definitions that may refer to each other in any order.
    private static func resolve(_ raw: [String: String], over base: [String: Double]) throws -> [String: Double] {
        var values: [String: Double] = [:]
        var active: Set<String> = []

        func value(of name: String) throws -> Double {
            if let done = values[name] {
                return done
            }
            guard let text = raw[name], !active.contains(name) else {
                if let outer = base[name] {
                    return outer
                }
                throw SPICEExpression.Failure.undefined(name)
            }
            active.insert(name)
            defer { active.remove(name) }
            let result = try SPICEExpression(text).value(value(of:))
            values[name] = result
            return result
        }

        for name in raw.keys.sorted() {
            _ = try value(of: name)
        }
        return base.merging(values) { _, new in new }
    }

    func topScope() throws -> SPICEScope {
        do {
            return SPICEScope(
                parameters: try Self.resolve(library.parameters, over: [:]),
                models: library.models,
                subcircuits: library.subcircuits
            )
        } catch let failure as SPICEExpression.Failure {
            throw SPICEImportError.invalid(line: 0, message: ".PARAM: \(failure)")
        }
    }

    private func evaluate(_ text: String, _ scope: SPICEScope, _ line: SPICELine) throws -> Double {
        do {
            return try SPICEExpression(text).value(variables: scope.parameters)
        } catch {
            throw Self.fail(line, "\(error)")
        }
    }

    // MARK: Subcircuits

    mutating func definition(
        named name: String,
        overrides: [String: Double],
        scope: SPICEScope,
        chain: [String]
    ) throws -> SubcircuitDefinition {
        let key = name.lowercased()
        guard let subcircuit = scope.subcircuits[key] else {
            throw SPICEImportError.unknownSubcircuit(name)
        }
        if chain.contains(key) {
            throw SPICEImportError.cycle(chain + [key])
        }

        var inner = scope
        inner.models.merge(subcircuit.models) { _, new in new }
        inner.subcircuits.merge(subcircuit.subcircuits) { _, new in new }
        do {
            // Call site values win over the PARAMS: defaults, which win over outer parameters.
            var defaults = subcircuit.parameters
            for override in overrides.keys {
                defaults[override] = nil
            }
            let outer = scope.parameters.merging(overrides) { _, new in new }
            var parameters = try Self.resolve(defaults, over: outer)
            parameters.merge(overrides) { _, new in new }
            inner.parameters = try Self.resolve(subcircuit.localParameters, over: parameters)
        } catch let failure as SPICEExpression.Failure {
            throw SPICEImportError.invalid(line: 0, message: "\(subcircuit.name): \(failure)")
        }

        let signature = inner.parameters.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
        let cacheKey = "\(chain.joined(separator: "/"))/\(key)(\(signature))"
        if let cached = definitionOfKey[cacheKey] {
            return cached
        }

        let circuit = try circuit(lines: subcircuit.lines, scope: inner, chain: chain + [key], ports: subcircuit.ports)
        var mappings: [SubcircuitPinMapping] = []
        let half = (subcircuit.ports.count + 1) / 2
        for (index, port) in subcircuit.ports.enumerated() {
            guard let target = circuit.pinOfNode[Self.canonical(port)] else {
                continue
            }
            mappings.append(SubcircuitPinMapping(
                externalPinID: "p\(index + 1)",
                externalLabel: port,
                internalComponentID: target.component,
                internalPinID: target.pin,
                side: index < half ? .left : .right
            ))
        }
        let definition = SubcircuitDefinition(
            // Unique across calls, so definitions made with different parameters can share a document.
            typeID: "spice_\(key)_\(UUID().uuidString.prefix(12).lowercased())",
            name: subcircuit.name,
            summary: "Imported SPICE subcircuit",
            components: circuit.components,
            wires: circuit.wires,
            pinMappings: mappings
        )
        definitions.append(definition)
        definitionOfKey[cacheKey] = definition
        return definition
    }

    // MARK: Circuits

    private static func canonical(_ node: String) -> String {
        let lowered = node.lowercased()
        return lowered == "gnd" ? "0" : lowered
    }

    mutating func circuit(
        lines: [SPICELine],
        scope: SPICEScope,
        chain: [String],
        ports: [String] = []
    ) throws -> SPICECircuit {
        // Voltage sources first: current controlled sources and I(V) refer to them.
        var sources: [String: SPICESense] = [:]
        for line in lines where line.tokens[0].lowercased().hasPrefix("v") && line.tokens.count >= 4 {
            sources[line.tokens[0].lowercased()] = try sense(line, scope)
        }

        var parts: [SPICEPart] = []
        for line in lines {
            try read(line, scope: scope, chain: chain, sources: sources, into: &parts)
        }

        for port in ports.map(Self.canonical) where !parts.contains(where: { $0.pins.contains { $0.node == port } }) {
            parts.append(SPICEPart(typeID: SPICEPrimitives.nodeTypeID, label: "NC_\(port)", properties: [:], pins: [("n", port)]))
        }
        if parts.contains(where: { $0.pins.contains { $0.node == "0" } }) {
            parts.append(SPICEPart(typeID: "ground", label: "GND1", properties: [:], pins: [("gnd", "0")]))
        }

        var components: [ComponentInstance] = []
        var order: [String] = []
        var nets: [String: [PinEndpoint]] = [:]
        var pinOfNode: [String: (component: UUID, pin: String)] = [:]
        var positions: [String: GridPoint] = [:]
        for (index, part) in parts.enumerated() {
            // One row, spaced widely enough that no two pins ever touch.
            let component = ComponentInstance(
                id: part.id,
                typeID: part.typeID,
                label: part.label,
                position: GridPoint(x: index * 10, y: 0),
                properties: part.properties
            )
            components.append(component)
            let descriptor = ComponentCatalog.shared.descriptor(for: part.typeID)
                ?? SPICEPrimitives.descriptor(for: part.typeID)
                ?? definitions.first { $0.typeID == part.typeID }?.makeDescriptor()
            for (pin, node) in part.pins {
                if nets[node] == nil {
                    order.append(node)
                    pinOfNode[node] = (part.id, pin)
                }
                nets[node, default: []].append(.componentPin(componentID: part.id, pinID: pin))
                if positions[node] == nil, let definition = descriptor?.pins.first(where: { $0.id == pin }) {
                    positions[node] = component.worldPosition(for: definition)
                }
            }
        }

        var wires: [Wire] = []
        for node in order {
            let endpoints = nets[node] ?? []
            for (start, end) in zip(endpoints, endpoints.dropFirst()) {
                wires.append(Wire(start: start, end: end, color: node == "0" ? .black : .green))
            }
        }

        // Named nodes of the top level keep their names as net labels.
        var netLabels: [NetLabel] = []
        if chain.isEmpty {
            for node in order where node != "0" && node.contains(where: \.isLetter) && !node.contains("#") {
                if let position = positions[node] {
                    netLabels.append(NetLabel(name: node, position: position))
                }
            }
        }
        return SPICECircuit(components: components, wires: wires, netLabels: netLabels, pinOfNode: pinOfNode)
    }

    // MARK: Elements

    private func nodes(_ line: SPICELine, _ count: Int) throws -> [String] {
        guard line.tokens.count > count else {
            throw Self.fail(line, "“\(line.tokens[0])” is incomplete")
        }
        return line.tokens[1...count].map { token in
            Self.canonical(token.trimmingCharacters(in: CharacterSet(charactersIn: "()")))
        }
    }

    /// The pieces of `KEYWORD(a b c)` or `KEYWORD a b c` starting at `tokens[start]`.
    private func arguments(_ tokens: [String], from start: Int, _ scope: SPICEScope, _ line: SPICELine) throws -> [Double] {
        var pieces: [String] = []
        for token in tokens.dropFirst(start) {
            if pieces.isEmpty && token.hasPrefix("(") && token.hasSuffix(")") {
                pieces = SPICEReader.tokens(String(token.dropFirst().dropLast()))
            } else {
                pieces.append(token)
            }
        }
        return try pieces
            .prefix { !["ac", "dc", "sin", "pulse", "pwl"].contains($0.lowercased()) }
            .map { try evaluate($0, scope, line) }
    }

    /// The waveform of a `V` or `I` line.
    private func waveform(_ line: SPICELine, _ scope: SPICEScope) throws -> (kind: String, values: [Double]) {
        var rest = Array(line.tokens.dropFirst(3))
        for keyword in ["sin", "pulse", "pwl"] {
            guard let index = rest.firstIndex(where: { $0.lowercased().hasPrefix(keyword) }) else {
                continue
            }
            var tail = Array(rest[index...])
            tail[0] = String(tail[0].dropFirst(keyword.count))
            if tail[0].isEmpty {
                tail.removeFirst()
            }
            return (keyword, try arguments(tail, from: 0, scope, line))
        }
        if let ac = rest.firstIndex(where: { $0.lowercased() == "ac" }) {
            // The AC magnitude only matters to small-signal analysis, which drives 1 V itself.
            var end = ac + 1
            while end < rest.count && rest[end].lowercased() != "dc" && end <= ac + 2 {
                end += 1
            }
            rest.removeSubrange(ac..<end)
        }
        if rest.first?.lowercased() == "dc" {
            rest.removeFirst()
        }
        return ("dc", [try rest.first.map { try evaluate($0, scope, line) } ?? 0])
    }

    /// What `I(V…)` reads: the voltage across the source's series resistance.
    private struct SPICESense {
        var positive: String
        var negative: String
        var conductance: Double
        var volts: Double?
    }

    private func sense(_ line: SPICELine, _ scope: SPICEScope) throws -> SPICESense {
        let ends = try nodes(line, 2)
        let shape = try waveform(line, scope)
        return SPICESense(
            positive: ends[0],
            negative: ends[1],
            conductance: 1_000,
            volts: shape.kind == "dc" ? shape.values.first ?? 0 : nil
        )
    }

    private mutating func read(
        _ line: SPICELine,
        scope: SPICEScope,
        chain: [String],
        sources: [String: SPICESense],
        into parts: inout [SPICEPart]
    ) throws {
        let name = line.tokens[0]
        switch name.first?.lowercased() {
        case "r": try passive(line, scope, "resistor", "resistance", ("a", "b"), into: &parts)
        case "c": try passive(line, scope, "capacitor_ceramic", "capacitance", ("a", "b"), into: &parts)
        case "l": try passive(line, scope, "inductor", "inductance", ("a", "b"), into: &parts)
        case "v", "i": try independent(line, scope, isCurrent: name.first?.lowercased() == "i", into: &parts)
        case "d": try diode(line, scope, into: &parts)
        case "q": try bipolar(line, scope, into: &parts)
        case "m": try mosfet(line, scope, into: &parts)
        case "j": try jfet(line, scope, into: &parts)
        case "e", "g", "f", "h", "b": try controlled(line, scope, sources: sources, into: &parts)
        case "x": try call(line, scope, chain: chain, into: &parts)
        default:
            warn(line, "“\(name)” is an unsupported element")
        }
    }

    private mutating func passive(
        _ line: SPICELine,
        _ scope: SPICEScope,
        _ typeID: String,
        _ key: String,
        _ pins: (String, String),
        into parts: inout [SPICEPart]
    ) throws {
        let ends = try nodes(line, 2)
        guard line.tokens.count >= 4 else {
            throw Self.fail(line, "“\(line.tokens[0])” needs a value")
        }
        let value = try evaluate(line.tokens[3], scope, line)
        guard value > 0 else {
            warn(line, "“\(line.tokens[0])” has no positive value and was left out")
            return
        }
        var properties: [String: PropertyValue] = [key: .double(value)]
        if typeID == "inductor" {
            properties["seriesResistance"] = .double(0.001)
        }
        if typeID == "resistor" {
            // A model resistor is not a physical part, so it has no power rating to exceed.
            properties["powerRating"] = .double(1e9)
        }
        parts.append(SPICEPart(typeID: typeID, label: line.tokens[0], properties: properties, pins: [(pins.0, ends[0]), (pins.1, ends[1])]))
    }

    private mutating func independent(_ line: SPICELine, _ scope: SPICEScope, isCurrent: Bool, into parts: inout [SPICEPart]) throws {
        let ends = try nodes(line, 2)
        let shape = try waveform(line, scope)
        let label = line.tokens[0]
        if !isCurrent && shape.kind == "dc" {
            parts.append(SPICEPart(
                typeID: "dc_voltage_source",
                label: label,
                properties: ["voltage": .double(shape.values.first ?? 0), "internalResistance": .double(0.001)],
                pins: [("pos", ends[0]), ("neg", ends[1])]
            ))
            return
        }
        parts.append(SPICEPart(
            typeID: SPICEPrimitives.sourceTypeID,
            label: label,
            properties: [
                "mode": .string(isCurrent ? "current" : "voltage"),
                "waveform": .string(shape.kind),
                "values": .string(shape.values.map { "\($0)" }.joined(separator: " "))
            ],
            pins: [("pos", ends[0]), ("neg", ends[1])]
        ))
    }

    // MARK: Semiconductors

    private func model(_ name: String, _ types: [String], _ scope: SPICEScope, _ line: SPICELine) throws -> (type: String, values: [String: Double]) {
        guard let card = scope.models[name.lowercased()] else {
            throw Self.fail(line, "model “\(name)” is not defined")
        }
        guard types.contains(card.type) else {
            throw Self.fail(line, "model “\(name)” is a \(card.type.uppercased()), not a \(types.map { $0.uppercased() }.joined(separator: " or "))")
        }
        var values: [String: Double] = [:]
        for (key, text) in card.parameters {
            // Vendor cards carry metadata such as mfg=… that is not a number.
            if let value = try? SPICEExpression(text).value(variables: scope.parameters) {
                values[key] = value
            }
        }
        return (card.type, values)
    }

    /// Puts a series resistor in front of a terminal and returns the node the device itself sits on.
    private func series(_ ohms: Double?, _ node: String, _ label: String, into parts: inout [SPICEPart]) -> String {
        guard let ohms, ohms > 0 else {
            return node
        }
        let inner = "#\(label.lowercased())"
        parts.append(SPICEPart(
            typeID: "resistor",
            label: label,
            properties: ["resistance": .double(ohms), "powerRating": .double(1e9)],
            pins: [("a", node), ("b", inner)]
        ))
        return inner
    }

    private func capacitor(_ farads: Double?, _ a: String, _ b: String, _ label: String, into parts: inout [SPICEPart]) {
        guard let farads, farads > 0 else {
            return
        }
        parts.append(SPICEPart(typeID: "capacitor_ceramic", label: label, properties: ["capacitance": .double(farads)], pins: [("a", a), ("b", b)]))
    }

    private mutating func diode(_ line: SPICELine, _ scope: SPICEScope, into parts: inout [SPICEPart]) throws {
        let ends = try nodes(line, 2)
        guard line.tokens.count >= 4 else {
            throw Self.fail(line, "“\(line.tokens[0])” needs a model")
        }
        let card = try model(line.tokens[3], ["d"], scope, line)
        let area = line.tokens.count > 4 ? (try? evaluate(line.tokens[4], scope, line)) ?? 1 : 1
        let label = line.tokens[0]
        capacitor(card.values["cjo"] ?? card.values["cj0"], ends[0], ends[1], "\(label)_CJ", into: &parts)
        var properties: [String: PropertyValue] = [
            "saturationCurrent": .double((card.values["is"] ?? 1e-14) * area),
            "emission": .double(card.values["n"] ?? 1),
            "seriesResistance": .double((card.values["rs"] ?? 0) / max(area, 1e-9))
        ]
        var typeID = "diode"
        if let breakdown = card.values["bv"] {
            typeID = "zener_diode"
            properties["zenerVoltage"] = .double(breakdown)
        }
        parts.append(SPICEPart(typeID: typeID, label: label, properties: properties, pins: [("anode", ends[0]), ("cathode", ends[1])]))
    }

    private mutating func bipolar(_ line: SPICELine, _ scope: SPICEScope, into parts: inout [SPICEPart]) throws {
        let ends = try nodes(line, 3)
        // A substrate node may sit between the emitter and the model name.
        guard let modelName = line.tokens.dropFirst(4).first(where: { scope.models[$0.lowercased()] != nil }) ?? line.tokens.dropFirst(4).first else {
            throw Self.fail(line, "“\(line.tokens[0])” needs a model")
        }
        let card = try model(modelName, ["npn", "pnp"], scope, line)
        let label = line.tokens[0]
        let collector = series(card.values["rc"], ends[0], "\(label)_RC", into: &parts)
        let base = series(card.values["rb"], ends[1], "\(label)_RB", into: &parts)
        let emitter = series(card.values["re"], ends[2], "\(label)_RE", into: &parts)
        capacitor(card.values["cje"], base, emitter, "\(label)_CJE", into: &parts)
        capacitor(card.values["cjc"], base, collector, "\(label)_CJC", into: &parts)
        parts.append(SPICEPart(
            typeID: card.type == "pnp" ? "pnp_bjt" : "npn_bjt",
            label: label,
            properties: [
                "saturationCurrent": .double(card.values["is"] ?? 1e-16),
                "beta": .double(card.values["bf"] ?? 100),
                "betaReverse": .double(card.values["br"] ?? 1),
                "earlyVoltage": .double(card.values["vaf"] ?? card.values["va"] ?? 0)
            ],
            pins: [("collector", collector), ("base", base), ("emitter", emitter)]
        ))
    }

    private mutating func mosfet(_ line: SPICELine, _ scope: SPICEScope, into parts: inout [SPICEPart]) throws {
        let ends = try nodes(line, 3)
        let positional = line.tokens.filter { !$0.contains("=") }
        // The body node is optional; the model is the last name on the line.
        guard positional.count >= 5, let modelName = positional.last else {
            throw Self.fail(line, "“\(line.tokens[0])” needs drain, gate, source and a model")
        }
        let card = try model(modelName, ["nmos", "pmos"], scope, line)
        let geometry = SPICEReader.pairs(line.tokens)
        let width = try geometry["w"].map { try evaluate($0, scope, line) } ?? card.values["w"] ?? 1
        let length = try geometry["l"].map { try evaluate($0, scope, line) } ?? card.values["l"] ?? 1
        let threshold = card.values["vto"] ?? card.values["vth0"] ?? 0
        if (card.type == "nmos" && threshold < 0) || (card.type == "pmos" && threshold > 0) {
            warn(line, "depletion mode MOSFETs are simulated as enhancement mode")
        }
        let label = line.tokens[0]
        let drain = series(card.values["rd"], ends[0], "\(label)_RD", into: &parts)
        let source = series(card.values["rs"], ends[2], "\(label)_RS", into: &parts)
        capacitor(card.values["cgso"].map { $0 * width }, ends[1], source, "\(label)_CGS", into: &parts)
        capacitor(card.values["cgdo"].map { $0 * width }, ends[1], drain, "\(label)_CGD", into: &parts)
        parts.append(SPICEPart(
            typeID: card.type == "pmos" ? "p_mosfet" : "n_mosfet",
            label: label,
            properties: [
                "vThreshold": .double(abs(threshold)),
                "kp": .double((card.values["kp"] ?? 2e-5) * width / max(length, 1e-12)),
                "lambda": .double(card.values["lambda"] ?? 0)
            ],
            pins: [("drain", drain), ("gate", ends[1]), ("source", source)]
        ))
    }

    private mutating func jfet(_ line: SPICELine, _ scope: SPICEScope, into parts: inout [SPICEPart]) throws {
        let ends = try nodes(line, 3)
        guard line.tokens.count >= 5 else {
            throw Self.fail(line, "“\(line.tokens[0])” needs a model")
        }
        let card = try model(line.tokens[4], ["njf", "pjf"], scope, line)
        let pinchOff = max(abs(card.values["vto"] ?? -2), 0.05)
        let label = line.tokens[0]
        let drain = series(card.values["rd"], ends[0], "\(label)_RD", into: &parts)
        let source = series(card.values["rs"], ends[2], "\(label)_RS", into: &parts)
        parts.append(SPICEPart(
            typeID: card.type == "pjf" ? "jfet_p" : "jfet_n",
            label: label,
            properties: [
                "pinchOff": .double(pinchOff),
                "idss": .double((card.values["beta"] ?? 1e-4) * pinchOff * pinchOff),
                "lambda": .double(card.values["lambda"] ?? 0)
            ],
            pins: [("drain", drain), ("gate", ends[1]), ("source", source)]
        ))
    }

    // MARK: Controlled sources

    private mutating func controlled(
        _ line: SPICELine,
        _ scope: SPICEScope,
        sources: [String: SPICESense],
        into parts: inout [SPICEPart]
    ) throws {
        let ends = try nodes(line, 2)
        let label = line.tokens[0]
        let kind = label.first?.lowercased() ?? "e"
        var rest = Array(line.tokens.dropFirst(3))
        guard let first = rest.first?.lowercased() else {
            throw Self.fail(line, "“\(label)” is incomplete")
        }

        func sense(_ name: String) throws -> SPICESense {
            guard let found = sources[name.lowercased()] else {
                throw Self.fail(line, "“\(name)” is not a voltage source in this circuit")
            }
            guard found.volts != nil else {
                throw Self.fail(line, "current can only be sensed through a DC voltage source")
            }
            return found
        }

        func add(voltage: Bool, gain: Double, offset: Double, control: (String, String)) {
            parts.append(SPICEPart(
                typeID: SPICEPrimitives.controlledTypeID,
                label: label,
                properties: ["mode": .string(voltage ? "voltage" : "current"), "gain": .double(gain), "offset": .double(offset)],
                pins: [("p", ends[0]), ("n", ends[1]), ("cp", control.0), ("cn", control.1)]
            ))
        }

        var controls: [String] = []
        func pinName(_ node: String) -> String {
            let node = Self.canonical(node.trimmingCharacters(in: .whitespaces))
            if node == "0" {
                return "0"
            }
            if let index = controls.firstIndex(of: node) {
                return "c\(index + 1)"
            }
            controls.append(node)
            return "c\(controls.count)"
        }

        func behavioral(voltage: Bool, expression: String) throws {
            guard controls.count <= SPICEPrimitives.maximumControls else {
                throw Self.fail(line, "“\(label)” reads more than \(SPICEPrimitives.maximumControls) nodes")
            }
            let known = Set(["time"] + controls.indices.map { "c\($0 + 1)" })
            do {
                _ = try SPICEExpression(expression).value { name in
                    guard known.contains(name) else {
                        throw SPICEExpression.Failure.undefined(name)
                    }
                    return 0
                }
            } catch {
                throw Self.fail(line, "\(error)")
            }
            var pins: [(pin: String, node: String)] = [("p", ends[0]), ("n", ends[1])]
            pins += controls.enumerated().map { ("c\($0.offset + 1)", $0.element) }
            parts.append(SPICEPart(
                typeID: SPICEPrimitives.behavioralTypeID,
                label: label,
                properties: ["mode": .string(voltage ? "voltage" : "current"), "expression": .string(expression)],
                pins: pins
            ))
        }

        // Behavioral forms: B V={…} / I={…}, and E or G with VALUE={…}.
        let joined = rest.joined(separator: " ")
        if kind == "b" || first.hasPrefix("value") {
            var isVoltage = kind == "e"
            var text = joined
            if kind == "b" {
                guard first.hasPrefix("v=") || first.hasPrefix("i=") else {
                    throw Self.fail(line, "“\(label)” needs V={…} or I={…}")
                }
                isVoltage = first.hasPrefix("v=")
                text = String(joined.dropFirst(2))
            } else {
                text = String(joined.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: "= "))
            }
            let expression = try translate(text, scope: scope, line: line, pinName: pinName, sense: sense)
            try behavioral(voltage: isVoltage, expression: expression)
            return
        }
        if first.hasPrefix("table") || first.hasPrefix("laplace") || first.hasPrefix("freq") {
            throw Self.fail(line, "TABLE, LAPLACE and FREQ sources are not supported")
        }

        let isVoltageOutput = kind == "e" || kind == "h"
        let isCurrentControlled = kind == "f" || kind == "h"

        if first.hasPrefix("poly") {
            let digits = joined.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
            guard let dimensions = Int(digits.trimmingCharacters(in: .whitespaces)), dimensions > 0 else {
                throw Self.fail(line, "“\(label)” has a POLY with no size")
            }
            if rest[0].lowercased() == "poly" {
                rest.removeFirst()
            }
            rest.removeFirst()
            let flat = rest.flatMap { token -> [String] in
                token.hasPrefix("(") ? SPICEReader.tokens(String(token.dropFirst().dropLast())) : [token]
            }
            let needed = isCurrentControlled ? dimensions : dimensions * 2
            guard flat.count > needed else {
                throw Self.fail(line, "“\(label)” has no POLY coefficients")
            }
            var inputs: [String] = []
            for index in 0..<dimensions {
                if isCurrentControlled {
                    let source = try sense(flat[index])
                    let across = "(\(pinName(source.positive))-\(pinName(source.negative))-(\(source.volts ?? 0)))"
                    inputs.append("(\(source.conductance)*\(across))")
                } else {
                    inputs.append("(\(pinName(flat[index * 2]))-\(pinName(flat[index * 2 + 1])))")
                }
            }
            let coefficients = try flat.dropFirst(needed).map { try evaluate($0, scope, line) }
            try behavioral(voltage: isVoltageOutput, expression: Self.polynomial(inputs, coefficients))
            return
        }

        if isCurrentControlled {
            guard rest.count >= 2 else {
                throw Self.fail(line, "“\(label)” needs a source and a gain")
            }
            let source = try sense(rest[0])
            let gain = try evaluate(rest[1], scope, line) * source.conductance
            add(voltage: isVoltageOutput, gain: gain, offset: -gain * (source.volts ?? 0), control: (source.positive, source.negative))
            return
        }
        let flat = rest.flatMap { token -> [String] in
            token.hasPrefix("(") ? SPICEReader.tokens(String(token.dropFirst().dropLast())) : [token]
        }
        guard flat.count >= 3 else {
            throw Self.fail(line, "“\(label)” needs two control nodes and a gain")
        }
        add(voltage: isVoltageOutput, gain: try evaluate(flat[2], scope, line), offset: 0, control: (Self.canonical(flat[0]), Self.canonical(flat[1])))
    }

    /// Rewrites `V(a)`, `V(a,b)` and `I(Vx)` in terms of the source's control pins,
    /// and substitutes parameter values.
    private func translate(
        _ text: String,
        scope: SPICEScope,
        line: SPICELine,
        pinName: (String) -> String,
        sense: (String) throws -> SPICESense
    ) throws -> String {
        let characters = Array(text.filter { $0 != "{" && $0 != "}" && $0 != "'" })
        var result = ""
        var i = 0
        while i < characters.count {
            let ch = characters[i]
            if ch.isNumber {
                // Copy numbers whole, so a suffix such as 1meg is not taken for a name.
                while i < characters.count && (characters[i].isNumber || characters[i].isLetter || characters[i] == ".") {
                    result.append(characters[i])
                    i += 1
                }
                continue
            }
            guard ch.isLetter || ch == "_" else {
                result.append(ch)
                i += 1
                continue
            }
            var end = i
            while end < characters.count && (characters[end].isLetter || characters[end].isNumber || "_.$".contains(characters[end])) {
                end += 1
            }
            let word = String(characters[i..<end]).lowercased()
            var next = end
            while next < characters.count && characters[next].isWhitespace {
                next += 1
            }
            let isCall = next < characters.count && characters[next] == "("
            if isCall && (word == "v" || word == "i") {
                guard let close = characters[next...].firstIndex(of: ")") else {
                    throw Self.fail(line, "unbalanced brackets")
                }
                let inside = String(characters[(next + 1)..<close]).split(separator: ",").map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                if word == "i" {
                    let source = try sense(inside.first ?? "")
                    result += "(\(source.conductance)*(\(pinName(source.positive))-\(pinName(source.negative))-(\(source.volts ?? 0))))"
                } else if inside.count == 2 {
                    result += "(\(pinName(inside[0]))-\(pinName(inside[1])))"
                } else {
                    result += pinName(inside.first ?? "0")
                }
                i = close + 1
                continue
            }
            if isCall || word == "time" || word == "pi" {
                result += word
            } else if let value = scope.parameters[word] {
                result += "(\(value))"
            } else {
                // Checked here, before an undefined c1 could be taken for a control pin.
                throw Self.fail(line, "\(SPICEExpression.Failure.undefined(word))")
            }
            i = end
        }
        return result
    }

    /// SPICE's `POLY` order: the constant, each input, then every product of two inputs, and so on.
    private static func polynomial(_ inputs: [String], _ coefficients: [Double]) -> String {
        // A lone coefficient of a one dimensional polynomial is the linear gain.
        if inputs.count == 1 && coefficients.count == 1 {
            return "(\(coefficients[0]))*\(inputs[0])"
        }
        var terms: [[Int]] = [[]]
        var degree = [[Int]]([[]])
        while terms.count < coefficients.count {
            degree = degree.flatMap { term in
                ((term.last ?? 0)..<inputs.count).map { term + [$0] }
            }
            terms += degree
        }
        return zip(coefficients, terms)
            .filter { $0.0 != 0 }
            .map { coefficient, term in
                (["(\(coefficient))"] + term.map { inputs[$0] }).joined(separator: "*")
            }
            .joined(separator: "+")
            .nonEmpty ?? "0"
    }

    // MARK: Calls

    private mutating func call(_ line: SPICELine, _ scope: SPICEScope, chain: [String], into parts: inout [SPICEPart]) throws {
        var positional = Array(line.tokens.dropFirst())
        var overrides: [String: Double] = [:]
        if let start = positional.firstIndex(where: { $0.lowercased().hasPrefix("params:") || $0.contains("=") }) {
            let pairs = SPICEReader.pairs(positional[start...].map {
                $0.lowercased().hasPrefix("params:") ? String($0.dropFirst(7)) : $0
            })
            for (key, text) in pairs {
                overrides[key] = try evaluate(text, scope, line)
            }
            positional = Array(positional[..<start])
        }
        guard let name = positional.popLast() else {
            throw Self.fail(line, "“\(line.tokens[0])” names no subcircuit")
        }
        guard let subcircuit = scope.subcircuits[name.lowercased()] else {
            throw SPICEImportError.unknownSubcircuit(name)
        }
        guard positional.count == subcircuit.ports.count else {
            throw SPICEImportError.portCount(name: subcircuit.name, expected: subcircuit.ports.count, got: positional.count)
        }
        let child = try definition(named: name, overrides: overrides, scope: scope, chain: chain)
        let pins = positional.enumerated().map { (pin: "p\($0.offset + 1)", node: Self.canonical($0.element)) }
        parts.append(SPICEPart(typeID: child.typeID, label: line.tokens[0], properties: [:], pins: pins))
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
