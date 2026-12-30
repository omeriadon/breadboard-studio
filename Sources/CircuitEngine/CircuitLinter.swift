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
        "ic_74hc74", "ic_74hc595", "ic_74hc161", "ic_74hc138", "ic_cd4511", "ic_cd4017", "ic_74hc14"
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
        case "fuse":
            return part.boolProperty("blown", default: false) ? [] : [("a", "b")]
        default:
            return []
        }
    }

    /// Positive and negative pins of everything the part powers.
    private static func supplyPins(_ flat: FlatComponent) -> [(String, String)] {
        switch flat.descriptor.simulationModelID {
        case "voltage_source", "lipo_pack", "solar_cell", "function_generator":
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
