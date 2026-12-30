import Foundation

struct Complex: Equatable {
    var re: Double
    var im: Double

    static let zero = Complex(re: 0, im: 0)

    init(re: Double, im: Double = 0) {
        self.re = re
        self.im = im
    }

    var magnitude: Double { hypot(re, im) }
    var phaseDegrees: Double { atan2(im, re) * 180 / .pi }

    static func + (a: Complex, b: Complex) -> Complex {
        Complex(re: a.re + b.re, im: a.im + b.im)
    }

    static func - (a: Complex, b: Complex) -> Complex {
        Complex(re: a.re - b.re, im: a.im - b.im)
    }

    static func * (a: Complex, b: Complex) -> Complex {
        Complex(re: a.re * b.re - a.im * b.im, im: a.re * b.im + a.im * b.re)
    }

    static func / (a: Complex, b: Complex) -> Complex {
        let d = b.re * b.re + b.im * b.im
        return Complex(re: (a.re * b.re + a.im * b.im) / d, im: (a.im * b.re - a.re * b.im) / d)
    }
}

/// Small-signal analysis of a linearised circuit at one frequency, excited by 1 V on one source.
struct ACSolver {
    let operatingPoint: CircuitSimulator.Linearization
    /// Flat component ID of the source that drives the circuit.
    let sourceID: UUID

    /// Voltage of every node, indexed like `Linearization.nodeOfNet`.
    func solve(frequencyHz: Double) -> [Complex] {
        let n = operatingPoint.nodeCount
        let omega = 2 * .pi * frequencyHz
        var a = [[Complex]](repeating: [Complex](repeating: .zero, count: n), count: n)
        var b = [Complex](repeating: .zero, count: n)
        var islands = UnionFind()
        for _ in 0...n {
            _ = islands.makeSet()
        }

        func admittance(_ p: Int?, _ q: Int?, _ y: Complex) {
            if let p {
                a[p][p] = a[p][p] + y
            }
            if let q {
                a[q][q] = a[q][q] + y
            }
            if let p, let q {
                a[p][q] = a[p][q] - y
                a[q][p] = a[q][p] - y
            }
            if y.magnitude > 0 {
                islands.union(p ?? n, q ?? n)
            }
        }

        for element in operatingPoint.elements {
            let context = element.context
            let modelID = element.model.modelID
            func node(_ pin: String) -> Int? {
                context.nodes[pin] ?? nil
            }
            func isStamped(_ pin: String) -> Bool {
                context.nodes[pin] != nil
            }

            if modelID == "capacitor" {
                let isPolarised = element.flat.instance.typeID == "capacitor_electrolytic"
                let (p, q) = isPolarised ? ("pos", "neg") : ("a", "b")
                if isStamped(p) && isStamped(q) {
                    admittance(node(p), node(q), Complex(re: 0, im: omega * context.double("capacitance", 1e-4)))
                }
                continue
            }
            if modelID == "inductor" {
                if isStamped("a") && isStamped("b") {
                    let resistance = max(context.double("seriesResistance", 1), 1e-3)
                    let impedance = Complex(re: resistance, im: omega * context.double("inductance", 0.01))
                    admittance(node("a"), node("b"), Complex(re: 1) / impedance)
                }
                continue
            }

            if modelID == "transformer" {
                if ["p1", "p2", "s1", "s2"].allSatisfy(isStamped) {
                    let part = TransformerParameters(context)
                    let z11 = Complex(re: part.resistance, im: omega * part.primaryInductance)
                    let z22 = Complex(re: part.resistance, im: omega * part.secondaryInductance)
                    let z12 = Complex(re: 0, im: omega * part.mutualInductance)
                    let determinant = z11 * z22 - z12 * z12
                    admittance(node("p1"), node("p2"), z22 / determinant)
                    admittance(node("s1"), node("s2"), z11 / determinant)
                    let mutual = Complex.zero - z12 / determinant
                    for (from, control) in [(("p1", "p2"), ("s1", "s2")), (("s1", "s2"), ("p1", "p2"))] {
                        for (row, rowSign) in [(node(from.0), 1.0), (node(from.1), -1.0)] {
                            guard let row else {
                                continue
                            }
                            for (column, columnSign) in [(node(control.0), 1.0), (node(control.1), -1.0)] {
                                if let column {
                                    a[row][column] = a[row][column] + mutual * Complex(re: rowSign * columnSign)
                                }
                            }
                        }
                    }
                }
                continue
            }

            // A varactor adds its bias-dependent capacitance to the junction stamped below.
            if modelID == "varactor" && isStamped("anode") && isStamped("cathode") {
                let bias = context.voltage("anode", "cathode")
                let capacitance = VaractorModel.capacitance(context, anodeToCathode: bias)
                admittance(node("anode"), node("cathode"), Complex(re: 0, im: omega * capacitance))
            }

            var hasExcited = false
            for entry in context.stamps {
                switch entry.stamp {
                case let .conductance(p, q, g):
                    admittance(p, q, Complex(re: g))
                    // A source is a conductance from + to −, so 1 V injects `g` amps into +.
                    if element.flat.instance.id == sourceID && !hasExcited {
                        hasExcited = true
                        if let p {
                            b[p] = b[p] + Complex(re: g)
                        }
                        if let q {
                            b[q] = b[q] - Complex(re: g)
                        }
                    }
                case .current:
                    // Constant currents do not take part in small-signal analysis.
                    break
                case let .transconductance(p, q, cp, cn, gm):
                    for (row, sign) in [(p, 1.0), (q, -1.0)] {
                        guard let row else {
                            continue
                        }
                        if let cp {
                            a[row][cp] = a[row][cp] + Complex(re: sign * gm)
                        }
                        if let cn {
                            a[row][cn] = a[row][cn] - Complex(re: sign * gm)
                        }
                    }
                    if p == nil && gm != 0 {
                        islands.union(q ?? n, n)
                    }
                }
            }
        }

        for node in 0..<n {
            a[node][node] = a[node][node] + Complex(re: 1e-11)
            if islands.find(node) != islands.find(n) {
                a[node][node] = a[node][node] + Complex(re: 1e-3)
                islands.union(node, n)
            }
        }

        return Self.eliminate(&a, &b)
    }

    /// Gaussian elimination with partial pivoting.
    private static func eliminate(_ a: inout [[Complex]], _ b: inout [Complex]) -> [Complex] {
        let n = b.count
        for col in 0..<n {
            var pivot = col
            for row in (col + 1)..<max(n, col + 1) where a[row][col].magnitude > a[pivot][col].magnitude {
                pivot = row
            }
            if pivot != col {
                a.swapAt(pivot, col)
                b.swapAt(pivot, col)
            }
            guard a[col][col].magnitude > 1e-18 else {
                continue
            }
            for row in (col + 1)..<max(n, col + 1) {
                let factor = a[row][col] / a[col][col]
                if factor == .zero {
                    continue
                }
                for k in col..<n {
                    a[row][k] = a[row][k] - factor * a[col][k]
                }
                b[row] = b[row] - factor * b[col]
            }
        }
        var x = [Complex](repeating: .zero, count: n)
        for row in stride(from: n - 1, through: 0, by: -1) {
            var sum = b[row]
            for k in (row + 1)..<max(n, row + 1) {
                sum = sum - a[row][k] * x[k]
            }
            x[row] = a[row][row].magnitude > 1e-18 ? sum / a[row][row] : .zero
        }
        return x
    }
}
