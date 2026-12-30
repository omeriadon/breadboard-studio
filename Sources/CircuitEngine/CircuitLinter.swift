import Foundation
import CircuitCore

/// Checks a circuit for wiring that would damage or confuse real hardware.
public enum CircuitLinter {
    private static let reverseTolerance = 0.1
    private static let regulatorMinimumInput = [
        "regulator_lm7805": 7.0,
        "regulator_ams1117_33": 4.3
    ]
    private static let logicModels: Set<String> = [
        "ic_74hc00", "ic_74hc04", "ic_74hc08", "ic_74hc32", "ic_74hc86", "ic_74hc02",
        "ic_74hc74", "ic_74hc595", "ic_74hc161", "ic_74hc138", "ic_cd4511", "ic_cd4017", "ic_74hc14",
        "ic_74hc165", "ic_74hc4051", "ic_74hc73", "ic_cd4051", "ic_dac8"
    ]

    /// `snapshot` supplies the voltages and power readings. Wiring checks work without it.
    public static func lint(
        document: CircuitDocument,
        snapshot: SimulationSnapshot,
        catalog: ComponentCatalog = .shared
    ) -> [SimulationDiagnostic] {
        var builder = NetlistBuilder(document: document, catalog: catalog)
        let netlist = builder.build()

        // Nets joined by wiring and by parts with next to no resistance.
        var shorts = UnionFind()
        for _ in 0..<netlist.netCount {
            _ = shorts.makeSet()
        }
        var usersPerNet = [Int](repeating: 0, count: netlist.netCount)
        for (key, net) in netlist.netOfKey {
            switch key {
            case .pin, .ground:
                usersPerNet[net] += 1
            default:
                break
            }
        }
        for flat in netlist.components {
            for (a, b) in conductingPins(flat) {
                if let first = netlist.net(flat.instance.id, a), let second = netlist.net(flat.instance.id, b) {
                    shorts.union(first, second)
                }
            }
        }
        func group(_ flat: FlatComponent, _ pin: String) -> Int? {
            netlist.net(flat.instance.id, pin).map { shorts.find($0) }
        }

        var supplies: [(flat: FlatComponent, positive: Int, negative: Int)] = []
        for flat in netlist.components {
            for (positive, negative) in supplyPins(flat) {
                if let p = group(flat, positive), let n = group(flat, negative) {
                    supplies.append((flat, p, n))
                }
            }
        }

        var found: [SimulationDiagnostic] = []
        func add(_ severity: DiagnosticSeverity, _ flat: FlatComponent, _ message: String) {
            let diagnostic = SimulationDiagnostic.make(severity, "\(flat.instance.label) \(message).", flat.ownerID)
            if !found.contains(diagnostic) {
                found.append(diagnostic)
            }
        }

        for supply in supplies where supply.positive == supply.negative {
            add(.error, supply.flat, "is short-circuited: its supply and ground are directly connected")
        }

        for flat in netlist.components {
            let modelID = flat.descriptor.simulationModelID
            let reading = flat.ownerID == flat.instance.id ? snapshot.componentTelemetry[flat.instance.id] : nil

            switch modelID {
            case "led":
                if let anode = group(flat, "anode"), let cathode = group(flat, "cathode"),
                   supplies.contains(where: { $0.positive == anode && $0.negative == cathode && anode != cathode }) {
                    add(.error, flat, "is wired straight across a supply with no current-limiting resistor")
                }
            case "capacitor" where flat.instance.typeID == "capacitor_electrolytic":
                if let positive = reading?.pinVoltages["pos"], let negative = reading?.pinVoltages["neg"],
                   positive < negative - reverseTolerance {
                    add(.error, flat, "is reverse polarised")
                }
            case "resistor":
                let rating = flat.instance.doubleProperty("powerRating", default: 0.25)
                if let power = reading?.power, power > rating {
                    add(.warning, flat, "dissipates more than its \(EngineeringFormatter.format(rating, unit: "W")) rating")
                }
            default:
                break
            }

            if let minimum = regulatorMinimumInput[modelID],
               let input = reading?.pinVoltages["in"], let ground = reading?.pinVoltages["gnd"] {
                let supplied = input - ground
                if supplied > 0.5 && supplied < minimum {
                    add(.warning, flat, "is below dropout: it needs at least \(EngineeringFormatter.format(minimum, unit: "V")) in")
                }
            }

            if logicModels.contains(modelID) {
                let floating = flat.descriptor.pins.filter { pin in
                    guard pin.role == .input, let net = netlist.net(flat.instance.id, pin.id) else {
                        return false
                    }
                    return usersPerNet[net] <= 1
                }
                if !floating.isEmpty {
                    add(.warning, flat, "has floating inputs: \(floating.map(\.label).joined(separator: ", "))")
                }
            }

            if flat.descriptor.category == .boards {
                for problem in scriptProblems(flat) {
                    add(.warning, flat, "has a problem: \(problem)")
                }
            }
        }

        checkContention(netlist, group: group, add: add)
        checkPower(netlist, add: add)
        // Power rails: the ground net, every supply terminal and regulator outputs.
        var rails = Set(supplies.flatMap { [$0.positive, $0.negative] })
        if let ground = netlist.groundNet {
            rails.insert(shorts.find(ground))
        }
        for flat in netlist.components where flat.descriptor.simulationModelID.hasPrefix("regulator_") {
            if let output = group(flat, "out") {
                rails.insert(output)
            }
        }
        checkFlyback(netlist, rails: rails, group: group, add: add)
        found += duplicateDesignators(document)
        found += danglingJunctions(document, catalog: catalog)
        found += netLabelProblems(document, netlist: netlist)

        return found
    }

    // MARK: - Output contention

    /// Outputs that only pull low (open collector or open drain) may safely share a net.
    private static let openOutputModels: Set<String> = ["ic_lm339", "sensor_hall", "rotary_encoder", "hall_effect_sensor"]

    private struct Driver {
        var flat: FlatComponent
        var pin: PinDefinition
        /// `nil` for a chip output, whose level depends on its inputs; otherwise the GPIO mode.
        var gpioMode: String?

        var description: String {
            "\(flat.instance.label) \(pin.label)" + (gpioMode.map { " (\($0))" } ?? "")
        }
    }

    private static func checkContention(
        _ netlist: Netlist,
        group: (FlatComponent, String) -> Int?,
        add: (DiagnosticSeverity, FlatComponent, String) -> Void
    ) {
        var drivers: [Int: [Driver]] = [:]
        for flat in netlist.components {
            let isBoard = flat.descriptor.category == .boards
            func property(_ key: String) -> String {
                flat.instance.stringProperty(key, default: flat.descriptor.defaultPropertyMap[key]?.stringValue ?? "")
            }
            // A script decides pin modes at run time, so they are unknown here.
            let isScripted = isBoard && !BoardScript.activeSource(
                script: property(BoardScript.sourceKey),
                preset: property(BoardScript.presetKey),
                board: flat.descriptor.typeID
            ).isEmpty
            let isPowered = flat.instance.boolProperty("powered", default: true)

            for pin in flat.descriptor.pins {
                guard let net = group(flat, pin.id) else {
                    continue
                }
                // "sw" is a bare switch contact on the joystick and encoder modules.
                if pin.role == .output && pin.id != "sw" && !openOutputModels.contains(flat.descriptor.simulationModelID) {
                    drivers[net, default: []].append(Driver(flat: flat, pin: pin, gpioMode: nil))
                } else if isBoard && pin.role == .gpio && isPowered && !isScripted {
                    let key = "mode_\(pin.id)"
                    let mode = property(key).isEmpty ? "LOW" : property(key)
                    // An untouched pin defaults to LOW; it only matters against a pin driven high.
                    if mode != "INPUT" {
                        let isDefault = flat.instance.properties[key] == nil
                        drivers[net, default: []].append(Driver(flat: flat, pin: pin, gpioMode: isDefault ? "default LOW" : mode))
                    }
                }
            }
        }

        for net in drivers.keys.sorted() {
            let sharing = drivers[net] ?? []
            let chips = sharing.filter { $0.gpioMode == nil }
            let high = sharing.filter { $0.gpioMode == "HIGH" || $0.gpioMode == "BLINK" }
            let explicit = sharing.filter { $0.gpioMode != nil && $0.gpioMode != "default LOW" }
            let low = sharing.filter { $0.gpioMode == "LOW" || $0.gpioMode == "default LOW" }

            var pair: (Driver, Driver)?
            if chips.count > 1 {
                pair = (chips[0], chips[1])
            } else if let chip = chips.first, let pin = explicit.first {
                pair = (chip, pin)
            } else if let first = high.first, let second = low.first {
                pair = (first, second)
            } else if let blink = high.first(where: { $0.gpioMode == "BLINK" }), let steady = high.first(where: { $0.gpioMode == "HIGH" }) {
                pair = (blink, steady)
            }
            if let (first, second) = pair {
                add(.error, first.flat, "output \(first.pin.label)\(first.gpioMode.map { " (\($0))" } ?? "") is in contention with \(second.description) on the same net")
            }
        }
    }

    // MARK: - Unpowered parts

    private static func needsPower(_ descriptor: ComponentDescriptor) -> Bool {
        let model = descriptor.simulationModelID
        return descriptor.category == .boards
            || model.hasPrefix("ic_")
            || model == "timer_555"
            || model == "op_amp"
            || model == "acs712"
    }

    private static func checkPower(
        _ netlist: Netlist,
        add: (DiagnosticSeverity, FlatComponent, String) -> Void
    ) {
        // Which parts touch each net. A part's own internally joined pins do not count as wiring.
        var partsPerNet: [Int: Set<UUID>] = [:]
        for (key, net) in netlist.netOfKey {
            if case .pin(let id, _) = key {
                partsPerNet[net, default: []].insert(id)
            }
        }
        for flat in netlist.components where needsPower(flat.descriptor) {
            func isWired(_ pin: PinDefinition) -> Bool {
                guard let net = netlist.net(flat.instance.id, pin.id) else {
                    return false
                }
                return partsPerNet[net, default: []].contains { $0 != flat.instance.id }
            }
            let pins = flat.descriptor.pins
            let supplies = pins.filter { $0.role == .powerPositive }
            let grounds = pins.filter { $0.role == .ground }
            let signals = pins.filter { $0.role != .powerPositive && $0.role != .ground }
            guard signals.contains(where: isWired) else {
                continue
            }
            var missing: [String] = []
            if flat.descriptor.category == .boards {
                // A board runs from USB, so it only needs a supply pin when that is off.
                if !grounds.isEmpty && !grounds.contains(where: isWired) {
                    missing.append("ground")
                }
                if !flat.instance.boolProperty("powered", default: true) && !supplies.contains(where: isWired) {
                    missing.append("supply")
                }
            } else {
                missing = supplies.filter { !isWired($0) }.map(\.label)
                // Extra ground pins are joined inside the package, so one is enough.
                if !grounds.isEmpty && !grounds.contains(where: isWired) {
                    missing.append(grounds[0].label)
                }
            }
            if !missing.isEmpty {
                add(.warning, flat, "is unpowered: \(missing.joined(separator: " and ")) is not connected")
            }
        }
    }

    // MARK: - Flyback diodes

    private static let coils: [String: (String, String)] = [
        "inductor": ("a", "b"),
        "dc_motor": ("pos", "neg"),
        "relay_spdt": ("coil1", "coil2")
    ]
    private static let flybackModels: Set<String> = ["diode", "schottky_diode", "zener_diode"]

    private static func checkFlyback(
        _ netlist: Netlist,
        rails: Set<Int>,
        group: (FlatComponent, String) -> Int?,
        add: (DiagnosticSeverity, FlatComponent, String) -> Void
    ) {
        var switched: Set<Int> = []
        var diodes: Set<Set<Int>> = []
        for flat in netlist.components {
            let pins: [String]
            switch flat.descriptor.simulationModelID {
            case "npn_bjt", "pnp_bjt", "darlington_npn": pins = ["collector", "emitter"]
            case "n_mosfet": pins = ["drain", "source"]
            default: pins = []
            }
            // A terminal tied to ground or a supply is not a switching node.
            for pin in pins {
                if let net = group(flat, pin), !rails.contains(net) {
                    switched.insert(net)
                }
            }
            if flybackModels.contains(flat.descriptor.simulationModelID),
               let anode = group(flat, "anode"), let cathode = group(flat, "cathode") {
                diodes.insert([anode, cathode])
            }
        }
        for flat in netlist.components {
            guard let (first, second) = coils[flat.descriptor.simulationModelID],
                  let a = group(flat, first), let b = group(flat, second),
                  switched.contains(a) || switched.contains(b),
                  !diodes.contains([a, b]) else {
                continue
            }
            add(.warning, flat, "is switched by a transistor with no flyback diode across it")
        }
    }

    // MARK: - Document checks

    private static func duplicateDesignators(_ document: CircuitDocument) -> [SimulationDiagnostic] {
        var byLabel: [String: [ComponentInstance]] = [:]
        for component in document.components where !component.label.isEmpty {
            byLabel[component.label, default: []].append(component)
        }
        return byLabel.keys.sorted().flatMap { label -> [SimulationDiagnostic] in
            let sharing = byLabel[label] ?? []
            guard sharing.count > 1 else {
                return []
            }
            return sharing.dropFirst().map {
                SimulationDiagnostic.make(.warning, "\(label) is used as the designator of \(sharing.count) components.", $0.id)
            }
        }
    }

    private static func danglingJunctions(_ document: CircuitDocument, catalog: ComponentCatalog) -> [SimulationDiagnostic] {
        var occupied: Set<GridPoint> = []
        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID, catalog: catalog) else {
                continue
            }
            for pin in descriptor.pins {
                occupied.insert(component.worldPosition(for: pin))
            }
        }
        var ends: [GridPoint: Int] = [:]
        for wire in document.wires {
            for case .gridJunction(let point) in [wire.start, wire.end] {
                ends[point, default: 0] += 1
            }
        }

        for label in document.netLabels {
            occupied.insert(label.position)
        }

        var found: [SimulationDiagnostic] = []
        for wire in document.wires {
            for (end, other) in [(wire.start, wire.end), (wire.end, wire.start)] {
                guard case .gridJunction(let point) = end,
                      ends[point] == 1,
                      !occupied.contains(point),
                      !document.breadboards.contains(where: { $0.hole(atWorldPoint: point) != nil }) else {
                    continue
                }
                var owner: UUID?
                if case .componentPin(let componentID, _) = other {
                    owner = componentID
                }
                let source = owner.flatMap { document.component(id: $0)?.label }.map { " from \($0)" } ?? ""
                found.append(.make(.warning, "A wire\(source) ends unconnected at (\(point.x), \(point.y)).", owner))
            }
        }
        return found
    }

    // MARK: - Net labels

    /// Warns about names that look mistyped: used once, differing only in spelling, or touching nothing.
    private static func netLabelProblems(_ document: CircuitDocument, netlist: Netlist) -> [SimulationDiagnostic] {
        let named = document.netLabels.filter { $0.netName != nil && !$0.isGround }
        let byName = Dictionary(grouping: named) { $0.normalizedName }
        var found: [SimulationDiagnostic] = []
        for name in byName.keys.sorted() {
            if byName[name]?.count == 1 {
                found.append(.make(.warning, "Net label “\(name)” is used only once, so it connects to no other label."))
            }
        }

        // Names that differ only in case, spaces or underscores are probably meant to be one.
        let similar = Dictionary(grouping: byName.keys) { name in
            name.lowercased().filter { !$0.isWhitespace && $0 != "_" }
        }
        for key in similar.keys.sorted() {
            let spellings = (similar[key] ?? []).sorted()
            if spellings.count > 1 {
                let list = spellings.map { "“\($0)”" }.joined(separator: " and ")
                found.append(.make(.warning, "Net labels \(list) are separate nets. Check for a typo."))
            }
        }

        var pinNets: Set<Int> = []
        for (key, net) in netlist.netOfKey {
            if case .pin = key {
                pinNets.insert(net)
            }
        }
        for label in named {
            let key = NodeKey.point(scope: NetlistBuilder.rootScope, label.position)
            if let net = netlist.netOfKey[.netName(label.normalizedName)] ?? netlist.netOfKey[key], !pinNets.contains(net) {
                let warning = SimulationDiagnostic.make(.warning, "Net label “\(label.normalizedName)” is not on any pin.")
                if !found.contains(warning) {
                    found.append(warning)
                }
            }
        }
        return found
    }

    private static func scriptProblems(_ flat: FlatComponent) -> [String] {
        func value(_ key: String) -> String {
            flat.instance.stringProperty(key, default: flat.descriptor.defaultPropertyMap[key]?.stringValue ?? "")
        }
        let source = BoardScript.activeSource(
            script: value(BoardScript.sourceKey),
            preset: value(BoardScript.presetKey),
            board: flat.descriptor.typeID
        )
        return BoardScriptEngine.problems(in: source, descriptor: flat.descriptor)
    }

    /// Pin pairs that carry current with practically no resistance.
    private static func conductingPins(_ flat: FlatComponent) -> [(String, String)] {
        let part = flat.instance
        switch flat.descriptor.simulationModelID {
        case "switch_spst":
            return part.boolProperty("closed", default: flat.descriptor.defaultPropertyMap["closed"]?.boolValue ?? false) ? [("a", "b")] : []
        case "switch_spdt":
            return [("com", part.stringProperty("position", default: "A") == "A" ? "a" : "b")]
        case "dip_switch_4":
            return (1...4).filter { part.boolProperty("sw\($0)", default: $0 == 1) }.map { ("a\($0)", "b\($0)") }
        case "ammeter":
            return [("pos", "neg")]
        case "polyfuse", "fuse_ptc":
            return [("a", "b")]
        case "fuse":
            return part.boolProperty("blown", default: false) ? [] : [("a", "b")]
        default:
            return []
        }
    }

    /// Positive and negative pins of everything the part powers.
    private static func supplyPins(_ flat: FlatComponent) -> [(String, String)] {
        switch flat.descriptor.simulationModelID {
        case "voltage_source", "lipo_pack", "solar_cell", "function_generator", "current_source":
            return [("pos", "neg")]
        case "clock_generator":
            return [("out", "gnd")]
        default:
            break
        }
        guard flat.descriptor.category == .boards,
              let ground = flat.descriptor.pins.first(where: { $0.role == .ground }) else {
            return []
        }
        return flat.descriptor.pins.filter { $0.role == .powerPositive }.map { ($0.id, ground.id) }
    }
}
