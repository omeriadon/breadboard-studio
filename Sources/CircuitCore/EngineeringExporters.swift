import Foundation

// MARK: - Shared Helpers

extension CircuitDocument {
    /// The instance's own property value, falling back to the descriptor default.
    fileprivate func value(_ key: String, of component: ComponentInstance, _ descriptor: ComponentDescriptor) -> PropertyValue? {
        component.properties[key] ?? descriptor.defaultPropertyMap[key]
    }

    fileprivate func number(_ key: String, of component: ComponentInstance, _ descriptor: ComponentDescriptor, default fallback: Double = 0) -> Double {
        value(key, of: component, descriptor)?.doubleValue ?? fallback
    }
}

// MARK: - Netlist Connectivity

/// Union-find over pins, breadboard strips and grid junctions.
struct NetBuilder {
    enum Node: Hashable {
        case pin(UUID, String)
        case strip(UUID, String)
        case point(GridPoint)
        case netName(String)
    }

    private var parent: [Node: Node] = [:]

    mutating func find(_ node: Node) -> Node {
        guard let next = parent[node], next != node else {
            parent[node] = node
            return node
        }
        let root = find(next)
        parent[node] = root
        return root
    }

    mutating func connect(_ a: Node, _ b: Node) {
        let rootA = find(a)
        let rootB = find(b)
        if rootA != rootB {
            parent[rootA] = rootB
        }
    }

    static func node(for endpoint: PinEndpoint, in document: CircuitDocument) -> Node? {
        switch endpoint {
        case .componentPin(let componentID, let pinID):
            return .pin(componentID, pinID)
        case .breadboardHole(let breadboardID, let holeID):
            guard let hole = document.breadboard(id: breadboardID)?.spec.holeByID[holeID] else {
                return nil
            }
            return .strip(breadboardID, hole.stripID)
        case .gridJunction(let point):
            return .point(point)
        }
    }

    init(document: CircuitDocument) {
        var junctions: Set<GridPoint> = []
        for wire in document.wires {
            for case .gridJunction(let point) in [wire.start, wire.end] {
                junctions.insert(point)
            }
            if let a = Self.node(for: wire.start, in: document), let b = Self.node(for: wire.end, in: document) {
                connect(a, b)
            }
        }

        // As in the simulator, anything at the same grid point is connected, as is
        // anything sitting on a breadboard hole to that hole's strip.
        var points = junctions
        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID) else {
                continue
            }
            for pin in descriptor.pins {
                let position = component.worldPosition(for: pin)
                points.insert(position)
                connect(.pin(component.id, pin.id), .point(position))
            }
            // A development board's ground pins, and its same-voltage supply pins, are one copper net.
            if descriptor.category == .boards {
                var first: [String: String] = [:]
                for pin in descriptor.pins where pin.role == .ground || pin.role == .powerPositive {
                    let key = pin.role == .ground ? "GND" : (pin.label == "3V3" ? "3V3" : "5V")
                    if let other = first[key] {
                        connect(.pin(component.id, other), .pin(component.id, pin.id))
                    } else {
                        first[key] = pin.id
                    }
                }
            }
        }
        // Net labels join their position to every other label of the same name.
        for label in document.netLabels {
            guard let name = label.netName else {
                continue
            }
            points.insert(label.position)
            connect(.point(label.position), .netName(name))
        }
        // A ground label and a ground symbol are the same net.
        if document.netLabels.contains(where: \.isGround) {
            for component in document.components where component.typeID == "ground" {
                connect(.pin(component.id, "gnd"), .netName(NetLabel.groundName))
            }
        }
        for point in points {
            for board in document.breadboards {
                if let hole = board.hole(atWorldPoint: point) {
                    connect(.point(point), .strip(board.id, hole.stripID))
                }
            }
        }
    }
}

// MARK: - SPICE

/// Exports a circuit as a SPICE `.cir` netlist (ngspice / LTspice dialect).
public enum SPICEExporter {
    public static func export(document: CircuitDocument) -> String {
        var writer = SPICEWriter(document: document)
        return writer.netlist()
    }
}

private struct SPICEWriter {
    let document: CircuitDocument
    var nets: NetBuilder
    var names: [NetBuilder.Node: String] = [:]
    /// Lower-cased node names taken by net labels.
    var usedNames: Set<String> = ["0", "gnd"]
    var netCount = 0
    var elementNames: Set<String> = []
    var elements: [String] = []
    var models: [String] = []
    var skipped: [String] = []

    init(document: CircuitDocument) {
        self.document = document
        self.nets = NetBuilder(document: document)
        assignGround()
    }

    private var parts: [(ComponentInstance, ComponentDescriptor)] {
        document.components.compactMap { component in
            document.descriptor(for: component.typeID).map { (component, $0) }
        }
    }

    /// Every ground symbol is node 0. Without one, the first source's negative terminal is.
    private mutating func assignGround() {
        var grounds = document.components
            .filter { $0.typeID == "ground" }
            .map { NetBuilder.Node.pin($0.id, "gnd") }
        if document.netLabels.contains(where: \.isGround) {
            grounds.append(.netName(NetLabel.groundName))
        }
        if grounds.isEmpty, let fallback = parts.lazy.compactMap(Self.referencePin).first {
            grounds = [fallback]
        }
        for ground in grounds {
            names[nets.find(ground)] = "0"
        }
        assignLabelledNets()
    }

    /// Nets carrying a label keep its name. SPICE ignores case, so clashing names get a suffix.
    private mutating func assignLabelledNets() {
        for name in document.netLabels.compactMap(\.netName).sorted() {
            let root = nets.find(.netName(name))
            guard names[root] == nil else {
                continue
            }
            let base = Self.nodeName(name)
            var candidate = base
            var suffix = 2
            while usedNames.contains(candidate.lowercased()) {
                candidate = "\(base)_\(suffix)"
                suffix += 1
            }
            usedNames.insert(candidate.lowercased())
            names[root] = candidate
        }
    }

    /// Spaces and the characters SPICE treats as syntax become underscores.
    private static func nodeName(_ name: String) -> String {
        let reserved: Set<Character> = ["(", ")", ",", "=", ";", "*", "$", "{", "}", "'", "\""]
        return String(name.map { $0.isWhitespace || reserved.contains($0) ? "_" : $0 })
    }

    /// The pin the simulator would pick as 0 V for this part, if it can supply one.
    private static func referencePin(_ component: ComponentInstance, _ descriptor: ComponentDescriptor) -> NetBuilder.Node? {
        if ["voltage_source", "function_generator", "lipo_pack", "solar_cell"].contains(descriptor.simulationModelID) {
            return .pin(component.id, "neg")
        }
        if descriptor.category == .boards, let pin = descriptor.pins.first(where: { $0.role == .ground }) {
            return .pin(component.id, pin.id)
        }
        return nil
    }

    private mutating func net(_ component: ComponentInstance, _ pinID: String) -> String {
        let root = nets.find(.pin(component.id, pinID))
        if let name = names[root] {
            return name
        }
        let name = newNet()
        names[root] = name
        return name
    }

    private mutating func newNet() -> String {
        var name: String
        repeat {
            netCount += 1
            name = String(format: "N%03d", netCount)
        } while usedNames.contains(name.lowercased())
        return name
    }

    /// SPICE picks the element type from the first letter and ignores case.
    private mutating func elementName(_ type: String, _ label: String) -> String {
        let cleaned = String(label.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
        let base = cleaned.uppercased().hasPrefix(type) ? cleaned : type + cleaned
        var name = base
        var suffix = 2
        while elementNames.contains(name.uppercased()) {
            name = "\(base)_\(suffix)"
            suffix += 1
        }
        elementNames.insert(name.uppercased())
        return name
    }

    private func format(_ value: Double) -> String {
        String(format: "%.9g", value)
    }

    private mutating func add(_ type: String, _ label: String, _ nodes: [String], _ value: String) {
        let name = elementName(type, label)
        elements.append(([name] + nodes + [value]).joined(separator: " "))
    }

    private mutating func resistor(_ label: String, _ a: String, _ b: String, _ ohms: Double) {
        add("R", label, [a, b], format(max(ohms, 1e-3)))
    }

    private mutating func model(_ name: String, _ definition: String) -> String {
        let line = ".model \(name) \(definition)"
        if !models.contains(line) {
            models.append(line)
        }
        return name
    }

    /// Emission coefficient chosen so the junction drops about `forwardVoltage` at 10 mA.
    private mutating func diode(_ label: String, _ anode: String, _ cathode: String, forwardVoltage: Double, breakdown: Double? = nil) {
        let emission = forwardVoltage / (0.025852 * log(0.01 / 1e-14))
        var parameters = "IS=1e-14 N=\(String(format: "%.4g", emission))"
        var name = "D_\(Int((forwardVoltage * 100).rounded()))"
        if let breakdown {
            parameters += " BV=\(format(breakdown)) IBV=5e-3"
            name += "_Z\(Int((breakdown * 100).rounded()))"
        }
        let modelName = model(name, "D(\(parameters))")
        add("D", label, [anode, cathode], modelName)
    }

    /// An ideal source, with a series resistor when the part has internal resistance.
    private mutating func source(_ label: String, _ positive: String, _ negative: String, _ waveform: String, series: Double = 0) {
        if series > 0 {
            let inner = newNet()
            add("V", label, [inner, negative], waveform)
            resistor("\(label)_int", inner, positive, series)
        } else {
            add("V", label, [positive, negative], waveform)
        }
    }

    mutating func netlist() -> String {
        for (component, descriptor) in parts {
            emit(component, descriptor)
        }
        var lines = ["* \(singleLine(document.title))"]
        lines += skipped.map { "* Not exported: \($0)" }
        lines += elements
        lines += models
        // A high shunt to ground keeps unconnected pins from making the matrix singular.
        lines += [".options rshunt=1e12", ".op", ".end"]
        return lines.joined(separator: "\n") + "\n"
    }

    private func singleLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ")
    }

    private mutating func emit(_ part: ComponentInstance, _ descriptor: ComponentDescriptor) {
        let label = part.label
        func number(_ key: String, _ fallback: Double = 0) -> Double {
            document.number(key, of: part, descriptor, default: fallback)
        }
        func flag(_ key: String) -> Bool {
            document.value(key, of: part, descriptor)?.boolValue ?? false
        }
        func text(_ key: String) -> String {
            document.value(key, of: part, descriptor)?.stringValue ?? ""
        }

        if descriptor.category == .boards {
            emitBoard(part, descriptor, powered: flag("powered"))
            return
        }

        switch descriptor.simulationModelID {
        case "ground", "voltmeter", "oscilloscope_probe":
            break
        case "voltage_source":
            source(label, net(part, "pos"), net(part, "neg"), "DC \(format(number("voltage")))", series: number("internalResistance"))
        case "lipo_pack":
            let volts = MegaPartMath.lipoVoltage(cells: text("cells"))
            source(label, net(part, "pos"), net(part, "neg"), "DC \(format(volts))", series: 0.15 * volts / MegaPartMath.lipoCellVoltage)
        case "solar_cell":
            let sunlight = min(max(number("sunlight", 0.8), 0), 1)
            let volts = MegaPartMath.solarVoltage(sunlight: sunlight)
            source(label, net(part, "pos"), net(part, "neg"), "DC \(format(volts))", series: number("internalResistance") / max(sunlight, 0.01))
        case "function_generator":
            source(label, net(part, "pos"), net(part, "neg"), waveform(
                text("waveform"),
                amplitude: number("amplitude"),
                frequency: number("frequency", 1),
                offset: number("dcOffset")
            ))
        case "resistor":
            resistor(label, net(part, "a"), net(part, "b"), number("resistance"))
        case "buzzer", "dc_motor", "speaker":
            resistor(label, net(part, "pos"), net(part, "neg"), number("resistance"))
        case "potentiometer":
            let total = number("resistance")
            let wiper = number("wiper", 0.5)
            let middle = net(part, "wiper")
            resistor("\(label)_a", net(part, "a"), middle, total * wiper)
            resistor("\(label)_b", middle, net(part, "b"), total * (1 - wiper))
        case "photoresistor":
            resistor(label, net(part, "a"), net(part, "b"), SensorMath.photoresistance(
                lightLevel: number("lightLevel", 0.5),
                dark: number("darkResistance"),
                bright: number("brightResistance")
            ))
        case "thermistor":
            resistor(label, net(part, "a"), net(part, "b"), SensorMath.thermistorResistance(
                celsius: number("temperature"),
                nominal: number("nominalResistance"),
                beta: number("beta")
            ))
        case "capacitor":
            let positive = descriptor.pins.first?.id ?? "a"
            let negative = descriptor.pins.last?.id ?? "b"
            add("C", label, [net(part, positive), net(part, negative)], format(number("capacitance")))
        case "inductor":
            let inner = newNet()
            add("L", label, [net(part, "a"), inner], format(number("inductance")))
            resistor("\(label)_esr", inner, net(part, "b"), number("seriesResistance"))
        case "diode", "schottky_diode", "ir_led":
            diode(label, net(part, "anode"), net(part, "cathode"), forwardVoltage: number("forwardVoltage", 0.7))
        case "zener_diode":
            diode(label, net(part, "anode"), net(part, "cathode"), forwardVoltage: number("forwardVoltage", 0.7), breakdown: number("zenerVoltage", 5.1))
        case "led":
            diode(label, net(part, "anode"), net(part, "cathode"), forwardVoltage: number("forwardVoltage", 2.0))
        case "rgb_led":
            for (channel, forwardVoltage) in [("r", 2.0), ("g", 3.0), ("b", 3.1)] {
                diode("\(label)_\(channel)", net(part, channel), net(part, "cathode"), forwardVoltage: forwardVoltage)
            }
        case "led_bar_graph":
            for index in 1...10 {
                diode("\(label)_\(index)", net(part, "a\(index)"), net(part, "k\(index)"), forwardVoltage: 2.0)
            }
        case "seven_segment":
            for segment in ["a", "b", "c", "d", "e", "f", "g"] {
                diode("\(label)_\(segment)", net(part, segment), net(part, "com"), forwardVoltage: 2.0)
            }
        case "npn_bjt", "pnp_bjt":
            let kind = descriptor.simulationModelID == "npn_bjt" ? "NPN" : "PNP"
            let beta = number("beta", 100)
            let name = model("\(kind)_\(Int(beta.rounded()))", "\(kind)(BF=\(format(beta)))")
            add("Q", label, [net(part, "collector"), net(part, "base"), net(part, "emitter")], name)
        case "n_mosfet", "p_mosfet":
            let isPChannel = descriptor.simulationModelID == "p_mosfet"
            let kind = isPChannel ? "PMOS" : "NMOS"
            let threshold = number("vThreshold", 2)
            let resistance = number("rdsOn", 0.2)
            let name = model(
                "\(kind)_\(Int((threshold * 100).rounded()))_\(Int((resistance * 1000).rounded()))",
                "\(kind)(VTO=\(format(isPChannel ? -threshold : threshold)) KP=1 RD=\(format(resistance)))"
            )
            let sourceNet = net(part, "source")
            add("M", label, [net(part, "drain"), net(part, "gate"), sourceNet, sourceNet], name)
        case "switch_spst":
            // An open switch is left as a very large resistance so no node floats.
            resistor(label, net(part, "a"), net(part, "b"), flag("closed") ? 1e-3 : 1e9)
        case "switch_spdt":
            let onA = text("position") != "B"
            let common = net(part, "com")
            resistor("\(label)_a", common, net(part, "a"), onA ? 1e-3 : 1e9)
            resistor("\(label)_b", common, net(part, "b"), onA ? 1e9 : 1e-3)
        case "dip_switch_4":
            for index in 1...4 {
                resistor("\(label)_\(index)", net(part, "a\(index)"), net(part, "b\(index)"), flag("sw\(index)") ? 1e-3 : 1e9)
            }
        case "fuse":
            resistor(label, net(part, "a"), net(part, "b"), flag("blown") ? 1e9 : 1e-3)
        case "ammeter":
            // A 0 V source in series is how SPICE measures current.
            source(label, net(part, "pos"), net(part, "neg"), "DC 0")
        case "relay_spdt":
            let coilA = net(part, "coil1")
            let coilB = net(part, "coil2")
            let common = net(part, "com")
            let pullIn = number("pullInVoltage", 3)
            let key = Int((pullIn * 100).rounded())
            resistor("\(label)_coil", coilA, coilB, number("coilResistance", 70))
            // The control voltage is coil1 minus coil2; reversed polarity does not pull in.
            let normallyOpen = model("RELAY_NO_\(key)", "SW(RON=0.05 ROFF=1e9 VT=\(format(pullIn)))")
            let normallyClosed = model("RELAY_NC_\(key)", "SW(RON=1e9 ROFF=0.05 VT=\(format(pullIn)))")
            add("S", "\(label)_no", [common, net(part, "no"), coilA, coilB], normallyOpen)
            add("S", "\(label)_nc", [common, net(part, "nc"), coilA, coilB], normallyClosed)
        default:
            skipped.append("\(singleLine(label)) (\(singleLine(descriptor.displayName)) has no SPICE model)")
        }
    }

    private func waveform(_ kind: String, amplitude: Double, frequency: Double, offset: Double) -> String {
        let period = 1 / max(frequency, 1e-6)
        let low = format(offset - amplitude)
        let high = format(offset + amplitude)
        switch kind {
        case "Square":
            return "PULSE(\(low) \(high) 0 1n 1n \(format(period / 2)) \(format(period)))"
        case "Triangle":
            return "PULSE(\(low) \(high) 0 \(format(period / 2)) \(format(period / 2)) 1n \(format(period)))"
        default:
            return "SIN(\(format(offset)) \(format(amplitude)) \(format(frequency)))"
        }
    }

    /// A powered board drives its supply rails and its HIGH, LOW and BLINK pins.
    private mutating func emitBoard(_ part: ComponentInstance, _ descriptor: ComponentDescriptor, powered: Bool) {
        guard powered, let groundPin = descriptor.pins.first(where: { $0.role == .ground }) else {
            return
        }
        let ground = net(part, groundPin.id)
        let logicHigh = descriptor.typeID == "arduino_uno_r3" ? 5.0 : 3.3
        let script = BoardScript.activeSource(
            script: document.value(BoardScript.sourceKey, of: part, descriptor)?.stringValue ?? "",
            preset: document.value(BoardScript.presetKey, of: part, descriptor)?.stringValue ?? "",
            board: descriptor.typeID
        )
        if !script.isEmpty {
            skipped.append("\(singleLine(part.label)) GPIO pins (driven by a script)")
        }
        var drivenRails: Set<String> = []

        for pin in descriptor.pins {
            let waveform: String
            if pin.role == .powerPositive {
                switch pin.label {
                case "3V3":
                    waveform = "DC 3.3"
                case "5V", "VSYS":
                    waveform = "DC 5"
                default:
                    continue
                }
            } else if script.isEmpty {
                let mode = document.value("mode_\(pin.id)", of: part, descriptor)?.stringValue
                switch mode {
                case "HIGH":
                    waveform = "DC \(format(logicHigh))"
                case "LOW":
                    waveform = "DC 0"
                case "BLINK":
                    waveform = "PULSE(0 \(format(logicHigh)) 0 1n 1n 0.5 1)"
                default:
                    continue
                }
            } else {
                continue
            }
            guard isWired(part, pin.id) else {
                continue
            }
            let node = net(part, pin.id)
            if node != ground && drivenRails.insert(node).inserted {
                source("\(part.label)_\(pin.id)", node, ground, waveform)
            }
        }
    }

    /// Whether anything besides the board's own pins shares this pin's net.
    private mutating func isWired(_ board: ComponentInstance, _ pinID: String) -> Bool {
        let root = nets.find(.pin(board.id, pinID))
        for (component, descriptor) in parts where component.id != board.id {
            for pin in descriptor.pins where nets.find(.pin(component.id, pin.id)) == root {
                return true
            }
        }
        return false
    }
}

// MARK: - Bill of Materials

/// Exports the parts list, grouped by part and value.
public enum BOMExporter {
    private struct Row {
        var part: String
        var value: String
        var designators: [String]
    }

    public static func exportMarkdown(document: CircuitDocument) -> String {
        func cell(_ text: String) -> String {
            text.replacingOccurrences(of: "|", with: "\\|")
                .components(separatedBy: .newlines)
                .joined(separator: " ")
        }

        var lines = [
            "# Bill of Materials: \(cell(document.title))",
            "",
            "| Qty | Designators | Part | Value |",
            "| ---: | --- | --- | --- |"
        ]
        for row in rows(for: document) {
            lines.append("| \(row.designators.count) | \(cell(row.designators.joined(separator: ", "))) | \(cell(row.part)) | \(cell(row.value)) |")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func exportCSV(document: CircuitDocument) -> String {
        func field(_ text: String) -> String {
            let needsQuotes = text.contains { $0 == "," || $0 == "\"" || $0.isNewline }
            guard needsQuotes else {
                return text
            }
            return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }

        var lines = ["Quantity,Designators,Part,Value"]
        for row in rows(for: document) {
            let fields = [String(row.designators.count), row.designators.joined(separator: ", "), row.part, row.value]
            lines.append(fields.map(field).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    private static func rows(for document: CircuitDocument) -> [Row] {
        var grouped: [[String]: [String]] = [:]
        for board in document.breadboards {
            grouped[["Breadboard", board.kind.displayName], default: []].append(board.label)
        }
        // Ground is a schematic symbol, not something to buy.
        for component in document.components where component.typeID != "ground" {
            let descriptor = document.descriptor(for: component.typeID)
            let name = descriptor?.displayName ?? component.typeID
            let value = descriptor.map { valueText(for: component, $0, in: document) } ?? ""
            grouped[[name, value], default: []].append(component.label)
        }
        return grouped
            .map { key, designators in
                Row(part: key[0], value: key[1], designators: designators.sorted(by: naturalOrder))
            }
            .sorted { naturalOrder($0.designators[0], $1.designators[0]) }
    }

    /// Orders R2 before R10 on every platform, independent of locale.
    private static func naturalOrder(_ a: String, _ b: String) -> Bool {
        func split(_ label: String) -> (String, Int) {
            let digits = String(label.reversed().prefix { $0.isASCII && $0.isNumber }.reversed())
            return (String(label.dropLast(digits.count)), Int(digits) ?? 0)
        }
        let left = split(a)
        let right = split(b)
        return left == right ? a < b : left < right
    }

    private static func valueText(for component: ComponentInstance, _ descriptor: ComponentDescriptor, in document: CircuitDocument) -> String {
        func number(_ key: String) -> Double {
            document.number(key, of: component, descriptor)
        }
        func format(_ key: String, _ unit: String) -> String {
            EngineeringFormatter.format(number(key), unit: unit)
        }

        switch descriptor.simulationModelID {
        case "resistor", "potentiometer", "buzzer", "dc_motor", "speaker":
            return format("resistance", "Ω")
        case "capacitor":
            return format("capacitance", "F")
        case "inductor":
            return format("inductance", "H")
        case "voltage_source":
            return format("voltage", "V")
        case "lipo_pack":
            return document.value("cells", of: component, descriptor)?.stringValue ?? ""
        case "crystal":
            return "16 MHz"
        case "led_bar_graph":
            return document.value("color", of: component, descriptor)?.stringValue ?? ""
        case "zener_diode":
            return format("zenerVoltage", "V")
        case "fuse":
            return format("maxCurrent", "A")
        case "led":
            return document.value("color", of: component, descriptor)?.stringValue ?? ""
        case "thermistor":
            return format("nominalResistance", "Ω") + " NTC"
        case "photoresistor":
            return "\(format("brightResistance", "Ω")) to \(format("darkResistance", "Ω"))"
        default:
            return ""
        }
    }
}
