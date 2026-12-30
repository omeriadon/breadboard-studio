import CircuitCore
import Foundation

public enum EquationError: Error, Equatable, Sendable {
    case empty
    case tooLong
    case tooDeep
    case unexpected(String)
    case unexpectedEnd
    case unknownFunction(String)
    case unknownNet(String)
    case unknownPart(String)
    case divisionByZero
    case domain(String)
    case notFinite

    public var message: String {
        switch self {
        case .empty: "Empty expression"
        case .tooLong: "Expression too long"
        case .tooDeep: "Too many nested brackets"
        case .unexpected(let token): "Unexpected “\(token)”"
        case .unexpectedEnd: "Incomplete expression"
        case .unknownFunction(let name): "Unknown name “\(name)”"
        case .unknownNet(let name): "No net “\(name)”"
        case .unknownPart(let name): "No part “\(name)”"
        case .divisionByZero: "Division by zero"
        case .domain(let what): "\(what) is undefined"
        case .notFinite: "Result is not finite"
        }
    }
}

/// The live circuit values an equation can read.
public protocol EquationContext {
    func voltage(net: String) -> Double?
    func current(part: String) -> Double?
    func power(part: String) -> Double?
}

/// A small recursive-descent evaluator for canvas equations. It only ever does arithmetic.
///
///     expression := term (("+" | "-") term)*
///     term       := unary (("*" | "/") unary)*
///     unary      := ("+" | "-") unary | power
///     power      := primary ("^" unary)?
///     primary    := number | "(" expression ")" | name "(" argument ")"
public enum EquationEvaluator {
    public static let maximumLength = 500
    static let maximumDepth = 64

    private static let functions: Set<String> = ["abs", "sqrt", "log10", "ln", "sin", "cos", "db"]

    /// The expression of a label such as `= V(OUT) * 2`, or `nil` for an ordinary label.
    public static func expression(inLabel text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("=") else { return nil }
        return String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    public static func evaluate(_ expression: String, context: any EquationContext) -> Result<Double, EquationError> {
        guard expression.count <= maximumLength else { return .failure(.tooLong) }
        var parser = Parser(characters: Array(expression), context: context)
        do {
            parser.skipSpaces()
            guard !parser.isAtEnd else { throw EquationError.empty }
            let value = try parser.expression()
            parser.skipSpaces()
            if let extra = parser.peek { throw EquationError.unexpected(String(extra)) }
            return .success(value)
        } catch {
            return .failure(error as? EquationError ?? .unexpectedEnd)
        }
    }

    /// A readout value: up to four significant digits.
    public static func format(_ value: Double) -> String {
        // Avoids "-0" and solver noise around zero.
        abs(value) < 1e-12 ? "0" : String(format: "%.4g", value)
    }

    private struct Parser {
        let characters: [Character]
        let context: any EquationContext
        var index = 0
        var depth = 0

        var isAtEnd: Bool { index >= characters.count }
        var peek: Character? { isAtEnd ? nil : characters[index] }

        mutating func skipSpaces() {
            while peek?.isWhitespace == true { index += 1 }
        }

        mutating func take(_ options: String) -> Character? {
            skipSpaces()
            guard let next = peek, options.contains(next) else { return nil }
            index += 1
            return next
        }

        mutating func expect(_ character: Character) throws {
            guard take(String(character)) != nil else {
                if let next = peek { throw EquationError.unexpected(String(next)) }
                throw EquationError.unexpectedEnd
            }
        }

        func finite(_ value: Double) throws -> Double {
            guard value.isFinite else { throw EquationError.notFinite }
            return value
        }

        mutating func expression() throws -> Double {
            var value = try term()
            while let op = take("+-−") {
                let next = try term()
                value = try finite(op == "+" ? value + next : value - next)
            }
            return value
        }

        mutating func term() throws -> Double {
            var value = try unary()
            while let op = take("*/×÷") {
                let next = try unary()
                if op == "/" || op == "÷" {
                    guard next != 0 else { throw EquationError.divisionByZero }
                    value = try finite(value / next)
                } else {
                    value = try finite(value * next)
                }
            }
            return value
        }

        /// Every recursive path goes through here, so this is where nesting is bounded.
        mutating func unary() throws -> Double {
            depth += 1
            defer { depth -= 1 }
            guard depth <= EquationEvaluator.maximumDepth else { throw EquationError.tooDeep }
            if let sign = take("+-−") {
                let value = try unary()
                return sign == "+" ? value : -value
            }
            let base = try primary()
            guard take("^") != nil else { return base }
            let exponent = try unary()
            if base == 0, exponent < 0 { throw EquationError.divisionByZero }
            return try finite(pow(base, exponent))
        }

        mutating func primary() throws -> Double {
            skipSpaces()
            guard let next = peek else { throw EquationError.unexpectedEnd }
            if next == "(" {
                index += 1
                let value = try expression()
                try expect(")")
                return value
            }
            if next.isASCII && next.isNumber || next == "." { return try number() }
            guard next.isLetter else { throw EquationError.unexpected(String(next)) }

            var name = ""
            while let c = peek, c.isLetter || c.isNumber || c == "_" {
                name.append(c)
                index += 1
            }
            switch name {
            case "V", "I", "P":
                return try variable(name)
            default:
                let function = name.lowercased()
                guard EquationEvaluator.functions.contains(function) else { throw EquationError.unknownFunction(name) }
                try expect("(")
                let argument = try expression()
                try expect(")")
                return try apply(function, argument)
            }
        }

        mutating func number() throws -> Double {
            var text = ""
            func digits() {
                while let c = peek, c.isASCII && c.isNumber || c == "." {
                    text.append(c)
                    index += 1
                }
            }
            digits()
            if let e = peek, e == "e" || e == "E" {
                var end = index + 1
                if end < characters.count, characters[end] == "+" || characters[end] == "-" { end += 1 }
                if end < characters.count, characters[end].isASCII, characters[end].isNumber {
                    text.append(contentsOf: characters[index..<end])
                    index = end
                    digits()
                }
            }
            guard let value = Double(text) else { throw EquationError.unexpected(text) }
            return try finite(value)
        }

        /// The argument is taken verbatim up to the matching bracket: net names may hold `+` or `-`.
        mutating func variable(_ kind: String) throws -> Double {
            try expect("(")
            var argument = ""
            var open = 0
            while let c = peek {
                if c == ")" {
                    if open == 0 { break }
                    open -= 1
                } else if c == "(" {
                    open += 1
                }
                argument.append(c)
                index += 1
            }
            try expect(")")
            let key = argument.trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { throw EquationError.unexpected(")") }
            switch kind {
            case "V":
                guard let value = context.voltage(net: key) else { throw EquationError.unknownNet(key) }
                return try finite(value)
            case "I":
                guard let value = context.current(part: key) else { throw EquationError.unknownPart(key) }
                return try finite(value)
            default:
                guard let value = context.power(part: key) else { throw EquationError.unknownPart(key) }
                return try finite(value)
            }
        }

        func apply(_ function: String, _ x: Double) throws -> Double {
            switch function {
            case "abs": return abs(x)
            case "sqrt":
                guard x >= 0 else { throw EquationError.domain("sqrt of a negative number") }
                return x.squareRoot()
            case "log10":
                guard x > 0 else { throw EquationError.domain("log10 of zero or less") }
                return log10(x)
            case "ln":
                guard x > 0 else { throw EquationError.domain("ln of zero or less") }
                return log(x)
            case "sin": return sin(x)
            case "cos": return cos(x)
            default:
                guard x != 0 else { throw EquationError.domain("dB of zero") }
                return 20 * log10(abs(x))
            }
        }
    }
}

/// Resolves equation variables against a solved circuit. Names ignore case.
public struct CircuitEquationContext: EquationContext {
    private var voltages: [String: Double] = [:]
    private var currents: [String: Double] = [:]
    private var powers: [String: Double] = [:]

    /// - Parameter nets: the document's `CircuitSimulator.electricalNets`, passed in so a
    ///   caller drawing many frames can cache them.
    public init(document: CircuitDocument, nets: [ElectricalNet], snapshot: SimulationSnapshot) {
        for net in CircuitSimulator.applyingVoltages(to: nets, snapshot: snapshot) {
            let voltage = net.name == "GND" ? 0 : net.voltage
            voltages[net.name.lowercased()] = voltage
            // Unnamed nets read "N1 · R1.1"; "N1" is enough.
            if let short = net.name.components(separatedBy: " · ").first, short != net.name {
                voltages[short.lowercased()] = voltage
            }
        }
        // Covers second names on a net, and labels that sit on a node with no pins.
        for label in document.netLabels {
            guard let name = label.netName?.lowercased(), voltages[name] == nil else { continue }
            voltages[name] = snapshot.nodeVoltages[label.position]
        }
        for label in document.netLabels {
            guard let name = label.netName, voltages[label.name.lowercased()] == nil else { continue }
            voltages[label.name.lowercased()] = voltages[name.lowercased()]
        }
        if voltages["gnd"] == nil { voltages["gnd"] = 0 }
        for component in document.components {
            guard let telemetry = snapshot.componentTelemetry[component.id] else { continue }
            currents[component.label.lowercased()] = telemetry.current
            powers[component.label.lowercased()] = telemetry.power
        }
    }

    public func voltage(net: String) -> Double? { voltages[net.lowercased()] }
    public func current(part: String) -> Double? { currents[part.lowercased()] }
    public func power(part: String) -> Double? { powers[part.lowercased()] }
}
