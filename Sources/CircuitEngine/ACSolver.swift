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
        var a = [Complex](repeating: .zero, count: n * n)
        var b = [Complex](repeating: .zero, count: n)
        var islands = UnionFind()
        islands.reset(count: n + 1)

        func admittance(_ p: Int?, _ q: Int?, _ y: Complex) {
            if let p {
                a[p * n + p] = a[p * n + p] + y
            }
            if let q {
                a[q * n + q] = a[q * n + q] + y
            }
            if let p, let q {
                a[p * n + q] = a[p * n + q] - y
                a[q * n + p] = a[q * n + p] - y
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
                            let rowBase = row * n
                            for (column, columnSign) in [(node(control.0), 1.0), (node(control.1), -1.0)] {
                                if let column {
                                    a[rowBase + column] = a[rowBase + column] + mutual * Complex(re: rowSign * columnSign)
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
                        let rowBase = row * n
                        if let cp {
                            a[rowBase + cp] = a[rowBase + cp] + Complex(re: sign * gm)
                        }
                        if let cn {
                            a[rowBase + cn] = a[rowBase + cn] - Complex(re: sign * gm)
                        }
                    }
                    if p == nil && gm != 0 {
                        islands.union(q ?? n, n)
                    }
                }
            }
        }

        for node in 0..<n {
            let diag = node * n + node
            a[diag] = a[diag] + Complex(re: 1e-11)
            if islands.find(node) != islands.find(n) {
                a[diag] = a[diag] + Complex(re: 1e-3)
                islands.union(node, n)
            }
        }

        return Self.eliminate(&a, &b, size: n)
    }

    /// Gaussian elimination with partial pivoting on a flat row-major `n × n` matrix.
    private static func eliminate(_ a: inout [Complex], _ b: inout [Complex], size n: Int) -> [Complex] {
        guard n > 0 else { return [] }
        for col in 0..<n {
            var pivot = col
            var maxMag = a[col * n + col].magnitude
            if col + 1 < n {
                for row in (col + 1)..<n {
                    let mag = a[row * n + col].magnitude
                    if mag > maxMag {
                        maxMag = mag
                        pivot = row
                    }
                }
            }
            let colBase = col * n
            if pivot != col {
                let pivBase = pivot * n
                for k in col..<n {
                    a.swapAt(pivBase + k, colBase + k)
                }
                b.swapAt(pivot, col)
            }
            let p = a[colBase + col]
            guard p.magnitude > 1e-18 else {
                continue
            }
            if col + 1 < n {
                for row in (col + 1)..<n {
                    let rowBase = row * n
                    let factor = a[rowBase + col] / p
                    if factor == .zero {
                        continue
                    }
                    a[rowBase + col] = .zero
                    for k in (col + 1)..<n {
                        a[rowBase + k] = a[rowBase + k] - factor * a[colBase + k]
                    }
                    b[row] = b[row] - factor * b[col]
                }
            }
        }
        var x = [Complex](repeating: .zero, count: n)
        for row in stride(from: n - 1, through: 0, by: -1) {
            let rowBase = row * n
            var sum = b[row]
            if row + 1 < n {
                for k in (row + 1)..<n {
                    sum = sum - a[rowBase + k] * x[k]
                }
            }
            let diag = a[rowBase + row]
            x[row] = diag.magnitude > 1e-18 ? sum / diag : .zero
        }
        return x
    }
}
