import Foundation

/// The circuit built from a netlist, with anything that could not be carried over.
public struct SPICEImportResult: Sendable {
    public var document: CircuitDocument
    public var warnings: [String]

    public init(document: CircuitDocument, warnings: [String]) {
        self.document = document
        self.warnings = warnings
    }
}

/// Imports a SPICE `.cir` / `.spice` netlist.
///
/// Supports `R`, `C`, `L`, `V` (DC, SIN, PULSE), `D`, `Q` and `M` elements, node `0` / `GND`,
/// engineering suffixes, `.model` cards, `+` continuation lines and `*` / `;` comments.
/// Anything else is skipped with a warning.
public enum SPICEImporter {
    public static func importNetlist(_ text: String, title: String = "Imported Netlist") -> SPICEImportResult {
        var parser = SPICEParser(title: title)
        parser.parse(text)
        return parser.build()
    }

    /// Parses a SPICE number such as `4.7k`, `10meg` or `100uF`. Trailing unit letters are ignored.
    public static func value(_ token: String) -> Double? {
        let text = token.lowercased()
        let pattern = #"^[+-]?([0-9]+(\.[0-9]*)?|\.[0-9]+)(e[+-]?[0-9]+)?"#
        guard let range = text.range(of: pattern, options: .regularExpression),
              let number = Double(text[range]) else {
            return nil
        }
        let suffix = text[range.upperBound...]
        guard suffix.allSatisfy({ $0.isLetter }) else {
            return nil
        }
        let scales: [(String, Double)] = [
            ("meg", 1e6), ("mil", 25.4e-6), ("t", 1e12), ("g", 1e9), ("k", 1e3), ("m", 1e-3),
            ("u", 1e-6), ("µ", 1e-6), ("μ", 1e-6), ("n", 1e-9), ("p", 1e-12), ("f", 1e-15)
        ]
        let scale = scales.first { suffix.hasPrefix($0.0) }?.1 ?? 1
        let result = number * scale
        return result.isFinite ? result : nil
    }
}

private struct SPICEParser {
    private struct Line {
        var number: Int
        var tokens: [String]
    }

    private struct Model {
        var type: String
        var parameters: [String: Double]
    }

    private struct Part {
        var typeID: String
        var label: String
        var properties: [String: PropertyValue]
        var pins: [(id: String, node: String)]
    }

    private var title: String
    private var lines: [Line] = []
    private var models: [String: Model] = [:]
    private var parts: [Part] = []
    private var warnings: [String] = []

    init(title: String) {
        self.title = title
    }

    private mutating func warn(_ line: Line, _ message: String) {
        warnings.append("Line \(line.number): \(message)")
    }

    // MARK: - Reading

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

    private static func tokens(_ line: String) -> [String] {
        var text = line.replacingOccurrences(of: #"\s*=\s*"#, with: "=", options: .regularExpression)
        for separator in ["(", ")", ","] {
            text = text.replacingOccurrences(of: separator, with: " ")
        }
        return text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    mutating func parse(_ text: String) {
        var logical: [(number: Int, text: String)] = []
        var isFirst = true
        for (index, raw) in text.components(separatedBy: .newlines).enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if isFirst && !trimmed.isEmpty {
                isFirst = false
                // By convention the first line is the title, but snippets often start with an element.
                if trimmed.hasPrefix("*") {
                    let name = trimmed.drop { $0 == "*" }.trimmingCharacters(in: .whitespaces)
                    title = name.isEmpty ? title : name
                    continue
                }
                if !looksLikeStatement(Self.stripComment(trimmed)) {
                    title = trimmed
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

        // Models may be declared after the elements that use them, so read them first.
        var subcircuitDepth = 0
        var isControlBlock = false
        for entry in logical {
            let line = Line(number: entry.number, tokens: Self.tokens(entry.text))
            guard let head = line.tokens.first?.lowercased() else {
                continue
            }
            if head == ".control" {
                isControlBlock = true
                warn(line, "control scripts are not supported")
            } else if head == ".endc" {
                isControlBlock = false
            } else if isControlBlock {
                continue
            } else if head == ".subckt" {
                subcircuitDepth += 1
                warn(line, "subcircuit “\(line.tokens.dropFirst().first ?? "")” was skipped")
            } else if head == ".ends" {
                subcircuitDepth = max(subcircuitDepth - 1, 0)
            } else if subcircuitDepth > 0 {
                continue
            } else if head == ".model" {
                readModel(line)
            } else if head == ".end" {
                break
            } else if head.hasPrefix(".") {
                if ![".op", ".options", ".option", ".tran", ".ac", ".dc", ".print", ".plot", ".probe", ".save"].contains(head) {
                    warn(line, "\(head) is not supported")
                }
            } else {
                lines.append(line)
            }
        }
        for line in lines {
            readElement(line)
        }
    }

    private func looksLikeStatement(_ text: String) -> Bool {
        let tokens = Self.tokens(text)
        guard let head = tokens.first?.lowercased(), let type = head.first else {
            return false
        }
        if head.hasPrefix(".") {
            return true
        }
        switch type {
        case "r", "c", "l":
            return tokens.count >= 4 && SPICEImporter.value(tokens[3]) != nil
        case "v":
            let source = ["dc", "ac", "sin", "pulse"]
            return tokens.count >= 4 && (SPICEImporter.value(tokens[3]) != nil || source.contains(tokens[3].lowercased()))
        case "d", "q", "m":
            // "R C filter" is a title; a device line has a digit in its name.
            return tokens.count >= 4 && head.contains { $0.isNumber }
        default:
            return false
        }
    }

    private mutating func readModel(_ line: Line) {
        guard line.tokens.count >= 3 else {
            warn(line, "incomplete .model")
            return
        }
        var parameters: [String: Double] = [:]
        for token in line.tokens.dropFirst(3) {
            let pair = token.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2, let number = SPICEImporter.value(pair[1]) {
                parameters[pair[0].lowercased()] = number
            }
        }
        models[line.tokens[1].lowercased()] = Model(type: line.tokens[2].lowercased(), parameters: parameters)
    }

    // MARK: - Elements

    private mutating func readElement(_ line: Line) {
        let tokens = line.tokens
        let name = tokens[0]
        switch name.first?.lowercased() {
        case "r":
            twoTerminal(line, typeID: "resistor", key: "resistance", pins: ("a", "b"))
        case "c":
            twoTerminal(line, typeID: "capacitor_ceramic", key: "capacitance", pins: ("a", "b"))
        case "l":
            twoTerminal(line, typeID: "inductor", key: "inductance", pins: ("a", "b"), extra: ["seriesResistance": .double(0.001)])
        case "v":
            voltageSource(line)
        case "d":
            diode(line)
        case "q":
            bipolar(line)
        case "m":
            mosfet(line)
        default:
            warn(line, "“\(name)” is an unsupported element")
        }
    }

    private mutating func add(_ typeID: String, _ name: String, _ properties: [String: PropertyValue], _ pins: [(String, String)]) {
        parts.append(Part(typeID: typeID, label: name, properties: properties, pins: pins.map { ($0.0, $0.1) }))
    }

    private mutating func twoTerminal(
        _ line: Line,
        typeID: String,
        key: String,
        pins: (String, String),
        extra: [String: PropertyValue] = [:]
    ) {
        let tokens = line.tokens
        guard tokens.count >= 4, let number = SPICEImporter.value(tokens[3]), number > 0 else {
            warn(line, "“\(tokens[0])” needs two nodes and a positive value")
            return
        }
        var properties = extra
        properties[key] = .double(number)
        add(typeID, tokens[0], properties, [(pins.0, tokens[1]), (pins.1, tokens[2])])
    }

    private mutating func voltageSource(_ line: Line) {
        let tokens = line.tokens
        guard tokens.count >= 4 else {
            warn(line, "“\(tokens[0])” needs two nodes and a value")
            return
        }
        let name = tokens[0]
        let nodes = [("pos", tokens[1]), ("neg", tokens[2])]
        let rest = tokens.dropFirst(3).map { $0.lowercased() }

        func arguments(after keyword: String) -> [Double]? {
            guard let start = rest.firstIndex(of: keyword) else {
                return nil
            }
            return rest[(start + 1)...].prefix { SPICEImporter.value($0) != nil }.compactMap(SPICEImporter.value)
        }

        if let sine = arguments(after: "sin"), sine.count >= 3 {
            add("function_generator", name, [
                "waveform": .string("Sine"),
                "dcOffset": .double(sine[0]),
                "amplitude": .double(sine[1]),
                "frequency": .double(sine[2])
            ], nodes)
            if sine.dropFirst(3).contains(where: { $0 != 0 }) {
                warn(line, "sine delay and damping are ignored")
            }
        } else if let pulse = arguments(after: "pulse"), pulse.count >= 2 {
            pulseSource(line, name: name, pulse: pulse, nodes: nodes)
        } else {
            let token = rest[0] == "dc" ? rest.dropFirst().first : rest.first
            guard let token, let volts = SPICEImporter.value(token) else {
                warn(line, "“\(name)” has no supported source value")
                return
            }
            add("dc_voltage_source", name, ["voltage": .double(volts), "internalResistance": .double(0.000_1)], nodes)
        }
    }

    /// PULSE(v1 v2 delay rise fall width period) becomes a square or triangle generator or a clock.
    private mutating func pulseSource(_ line: Line, name: String, pulse: [Double], nodes: [(String, String)]) {
        let low = pulse[0]
        let high = pulse[1]
        let rise = pulse.count > 3 ? pulse[3] : 0
        let width = pulse.count > 5 ? pulse[5] : 0
        let period = pulse.count > 6 ? pulse[6] : 0
        guard period > 0 else {
            warn(line, "“\(name)” has a PULSE with no period")
            return
        }
        if pulse.count > 2 && pulse[2] != 0 {
            warn(line, "the PULSE delay is ignored")
        }
        let isTriangle = rise > period * 0.25
        let duty = width / period
        if !isTriangle && abs(duty - 0.5) > 0.01 {
            if low == 0 && (high == 5 || high == 3.3) {
                // A clock source has a ground pin in place of a negative terminal.
                add("clock_generator", name, [
                    "frequencyHz": .double(1 / period),
                    "dutyCycle": .double(duty),
                    "voltage": .string(high == 5 ? "5V" : "3.3V")
                ], [("out", nodes[0].1), ("gnd", nodes[1].1)])
                return
            }
            warn(line, "duty cycle is not supported at these levels; using 50%")
        }
        if isTriangle {
            warn(line, "the triangle wave starts at its midpoint rather than its low level")
        }
        add("function_generator", name, [
            "waveform": .string(isTriangle ? "Triangle" : "Square"),
            "dcOffset": .double((high + low) / 2),
            "amplitude": .double((high - low) / 2),
            "frequency": .double(1 / period)
        ], nodes)
    }

    private mutating func diode(_ line: Line) {
        let tokens = line.tokens
        guard tokens.count >= 4 else {
            warn(line, "“\(tokens[0])” needs two nodes and a model")
            return
        }
        let model = models[tokens[3].lowercased()]
        if model == nil {
            warn(line, "model “\(tokens[3])” is missing; using a silicon diode")
        }
        var forward = 0.7
        if let emission = model?.parameters["n"] {
            let saturation = model?.parameters["is"] ?? 1e-14
            // The voltage at 10 mA, matching what the exporter encodes.
            forward = emission * 0.025852 * log(0.01 / saturation)
            forward = (forward * 1000).rounded() / 1000
        }
        var properties: [String: PropertyValue] = ["forwardVoltage": .double(forward)]
        var typeID = "diode"
        if let breakdown = model?.parameters["bv"] {
            typeID = "zener_diode"
            properties["zenerVoltage"] = .double(breakdown)
        } else if forward >= 1.5 {
            typeID = forward < 2.15 ? "led_red" : (forward < 2.65 ? "led_green" : "led_blue")
        }
        add(typeID, tokens[0], properties, [("anode", tokens[1]), ("cathode", tokens[2])])
    }

    private mutating func bipolar(_ line: Line) {
        let tokens = line.tokens
        guard tokens.count >= 5 else {
            warn(line, "“\(tokens[0])” needs collector, base, emitter and a model")
            return
        }
        // A fourth (substrate) node may sit between the emitter and the model.
        let name = tokens.dropFirst(4).first { models[$0.lowercased()] != nil } ?? tokens[4]
        let model = models[name.lowercased()]
        if model == nil {
            warn(line, "model “\(name)” is missing; using an NPN with a gain of 100")
        }
        add(
            model?.type == "pnp" ? "pnp_bjt" : "npn_bjt",
            tokens[0],
            ["beta": .double(model?.parameters["bf"] ?? 100)],
            [("collector", tokens[1]), ("base", tokens[2]), ("emitter", tokens[3])]
        )
    }

    private mutating func mosfet(_ line: Line) {
        let tokens = line.tokens.filter { !$0.contains("=") }
        guard tokens.count >= 5 else {
            warn(line, "“\(tokens[0])” needs drain, gate, source and a model")
            return
        }
        // The body node is optional; the model is the last name on the line.
        let name = tokens.count >= 6 ? tokens[5] : tokens[4]
        let model = models[name.lowercased()]
        let isPChannel = model?.type == "pmos"
        var properties: [String: PropertyValue] = [:]
        if let threshold = model?.parameters["vto"] {
            properties["vThreshold"] = .double(abs(threshold))
        }
        if let resistance = model?.parameters["rd"] {
            properties["rdsOn"] = .double(resistance)
        }
        add(isPChannel ? "p_mosfet" : "n_mosfet", tokens[0], properties, [("drain", tokens[1]), ("gate", tokens[2]), ("source", tokens[3])])
    }

    // MARK: - Layout

    private static func isGround(_ node: String) -> Bool {
        node == "0" || node.lowercased() == "gnd"
    }

    /// A node name worth keeping: it has a letter or a sign, and is not ground or an automatic `N001`.
    private static func isNetName(_ node: String) -> Bool {
        guard node != "0" else {
            return false
        }
        guard node.contains(where: { $0.isLetter || $0 == "+" || $0 == "-" }) else {
            return false
        }
        return node.range(of: #"^n\d+$"#, options: [.regularExpression, .caseInsensitive]) == nil
    }

    /// Places parts on a grid wide enough that no two pins touch, then chains each net together.
    func build() -> SPICEImportResult {
        var parts = self.parts
        var warnings = self.warnings
        if parts.contains(where: { $0.pins.contains { Self.isGround($0.node) } }) {
            parts.append(Part(typeID: "ground", label: "GND1", properties: [:], pins: [("gnd", "0")]))
        } else if !parts.isEmpty {
            warnings.append("The netlist has no ground node (0 or GND).")
        }
        if parts.isEmpty {
            warnings.append("No supported elements were found.")
        }

        let columns = max(Int(Double(parts.count).squareRoot().rounded(.up)), 1)
        var components: [ComponentInstance] = []
        var labels: Set<String> = []
        var netOrder: [String] = []
        var nets: [String: [PinEndpoint]] = [:]
        /// The spelling and pin positions of each node, for turning named nodes back into net labels.
        var spellings: [String: String] = [:]
        var positions: [String: [GridPoint]] = [:]
        let catalog = ComponentCatalog.shared

        for (index, part) in parts.enumerated() {
            var label = part.label
            var suffix = 2
            while labels.contains(label.uppercased()) {
                label = "\(part.label)_\(suffix)"
                suffix += 1
            }
            labels.insert(label.uppercased())

            let component = ComponentInstance(
                typeID: part.typeID,
                label: label,
                position: GridPoint(x: (index % columns) * 10, y: (index / columns) * 8),
                properties: part.properties
            )
            components.append(component)
            for pin in part.pins {
                let node = Self.isGround(pin.node) ? "0" : pin.node.lowercased()
                if nets[node] == nil {
                    netOrder.append(node)
                }
                nets[node, default: []].append(.componentPin(componentID: component.id, pinID: pin.id))
                if spellings[node] == nil {
                    spellings[node] = pin.node
                }
                if let definition = catalog.descriptor(for: component.typeID)?.pins.first(where: { $0.id == pin.id }) {
                    positions[node, default: []].append(component.worldPosition(for: definition))
                }
            }
        }

        var wires: [Wire] = []
        for node in netOrder {
            let endpoints = nets[node] ?? []
            for (start, end) in zip(endpoints, endpoints.dropFirst()) {
                wires.append(Wire(start: start, end: end, color: node == "0" ? .black : .green, routingStyle: .orthogonal))
            }
        }

        var netLabels: [NetLabel] = []
        for node in netOrder where Self.isNetName(node) {
            guard let name = spellings[node] else {
                continue
            }
            // Two labels, where the net has two pins, so the name does not look like a typo.
            for position in (positions[node] ?? []).prefix(2) {
                netLabels.append(NetLabel(name: name, position: position))
            }
        }

        let document = CircuitDocument(title: title, components: components, wires: wires, netLabels: netLabels)
        return SPICEImportResult(document: document, warnings: warnings)
    }
}
