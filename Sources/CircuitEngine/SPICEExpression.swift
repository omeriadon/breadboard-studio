import Foundation
import CircuitCore

/// An arithmetic expression as written in SPICE netlists, such as `{2*Rbase + 1k}`.
///
/// Supports numbers with engineering suffixes, `+ - * / ** ^`, comparisons, `&& || !`,
/// `a ? b : c` and the usual maths functions. Names are case-insensitive.
public struct SPICEExpression: Sendable {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case syntax(String)
        case undefined(String)
        case unknownFunction(String)

        public var description: String {
            switch self {
            case .syntax(let text): return "cannot read the expression “\(text)”"
            case .undefined(let name): return "“\(name)” is not defined"
            case .unknownFunction(let name): return "the function “\(name)” is not supported"
            }
        }
    }

    indirect enum Node: Sendable {
        case number(Double)
        case variable(String)
        case negate(Node)
        case not(Node)
        case binary(String, Node, Node)
        case call(String, [Node])
        case choose(Node, Node, Node)
    }

    let root: Node

    public init(_ text: String) throws {
        var parser = try Parser(text)
        root = try parser.parse()
    }

    public func value(_ lookup: (String) throws -> Double) throws -> Double {
        try Self.evaluate(root, lookup)
    }

    public func value(variables: [String: Double] = [:]) throws -> Double {
        try value { name in
            guard let value = variables[name] else {
                throw Failure.undefined(name)
            }
            return value
        }
    }

    private static func evaluate(_ node: Node, _ lookup: (String) throws -> Double) throws -> Double {
        switch node {
        case .number(let value):
            return value
        case .variable(let name):
            if name == "pi" {
                return .pi
            }
            return try lookup(name)
        case .negate(let inner):
            return -(try evaluate(inner, lookup))
        case .not(let inner):
            return try evaluate(inner, lookup) == 0 ? 1 : 0
        case let .choose(condition, yes, no):
            return try evaluate(try evaluate(condition, lookup) != 0 ? yes : no, lookup)
        case let .binary(symbol, left, right):
            let a = try evaluate(left, lookup)
            let b = try evaluate(right, lookup)
            switch symbol {
            case "+": return a + b
            case "-": return a - b
            case "*": return a * b
            case "/": return a / (b == 0 ? 1e-30 : b)
            case "^": return pow(a, b)
            case "<": return a < b ? 1 : 0
            case ">": return a > b ? 1 : 0
            case "<=": return a <= b ? 1 : 0
            case ">=": return a >= b ? 1 : 0
            case "==": return a == b ? 1 : 0
            case "!=": return a != b ? 1 : 0
            case "&&": return a != 0 && b != 0 ? 1 : 0
            default: return a != 0 || b != 0 ? 1 : 0
            }
        case let .call(name, arguments):
            return try call(name, try arguments.map { try evaluate($0, lookup) })
        }
    }

    private static func call(_ name: String, _ x: [Double]) throws -> Double {
        let oneArgument: [String: @Sendable (Double) -> Double] = [
            "abs": { abs($0) }, "sqrt": { sqrt(max($0, 0)) }, "exp": { exp(min($0, 80)) },
            "ln": { log(max($0, 1e-30)) }, "log": { log(max($0, 1e-30)) }, "log10": { log10(max($0, 1e-30)) },
            "sin": { sin($0) }, "cos": { cos($0) }, "tan": { tan($0) }, "atan": { atan($0) },
            "asin": { asin(min(max($0, -1), 1)) }, "acos": { acos(min(max($0, -1), 1)) },
            "sinh": { sinh($0) }, "cosh": { cosh($0) }, "tanh": { tanh($0) },
            "sgn": { $0 > 0 ? 1 : ($0 < 0 ? -1 : 0) }, "u": { $0 > 0 ? 1 : 0 }, "uramp": { max($0, 0) },
            "int": { $0.rounded(.towardZero) }, "floor": { floor($0) }, "ceil": { ceil($0) }
        ]
        if x.count == 1, let function = oneArgument[name] {
            return function(x[0])
        }
        switch (name, x.count) {
        case ("min", 2): return min(x[0], x[1])
        case ("max", 2): return max(x[0], x[1])
        case ("pow", 2), ("pwr", 2): return pow(abs(x[0]), x[1])
        case ("pwrs", 2): return (x[0] < 0 ? -1 : 1) * pow(abs(x[0]), x[1])
        case ("atan2", 2): return atan2(x[0], x[1])
        case ("limit", 3): return min(max(x[0], min(x[1], x[2])), max(x[1], x[2]))
        case ("if", 3): return x[0] != 0 ? x[1] : x[2]
        default: throw Failure.unknownFunction(name)
        }
    }

    // MARK: - Parsing

    private struct Parser {
        private enum Token: Equatable {
            case number(Double)
            case name(String)
            case symbol(String)
        }

        private let source: String
        private var tokens: [Token] = []
        private var index = 0

        init(_ text: String) throws {
            source = text
            var characters = Array(text.lowercased())
            characters.removeAll { $0 == "{" || $0 == "}" || $0 == "'" }
            var i = 0
            while i < characters.count {
                let ch = characters[i]
                if ch.isWhitespace {
                    i += 1
                } else if ch.isNumber || (ch == "." && i + 1 < characters.count && characters[i + 1].isNumber) {
                    var end = i
                    while end < characters.count && (characters[end].isNumber || characters[end] == ".") {
                        end += 1
                    }
                    if end + 1 < characters.count && characters[end] == "e"
                        && (characters[end + 1].isNumber || characters[end + 1] == "-" || characters[end + 1] == "+") {
                        end += 2
                        while end < characters.count && characters[end].isNumber {
                            end += 1
                        }
                    }
                    while end < characters.count && characters[end].isLetter {
                        end += 1
                    }
                    guard let value = SPICEImporter.value(String(characters[i..<end])) else {
                        throw Failure.syntax(text)
                    }
                    tokens.append(.number(value))
                    i = end
                } else if ch.isLetter || ch == "_" {
                    var end = i
                    while end < characters.count && (characters[end].isLetter || characters[end].isNumber || "_.$".contains(characters[end])) {
                        end += 1
                    }
                    tokens.append(.name(String(characters[i..<end])))
                    i = end
                } else {
                    let pair = i + 1 < characters.count ? String(characters[i...i + 1]) : ""
                    if ["**", "<=", ">=", "==", "!=", "&&", "||"].contains(pair) {
                        tokens.append(.symbol(pair == "**" ? "^" : pair))
                        i += 2
                    } else if "+-*/^()<>,?:!&|".contains(ch) {
                        tokens.append(.symbol(ch == "&" ? "&&" : (ch == "|" ? "||" : String(ch))))
                        i += 1
                    } else {
                        throw Failure.syntax(text)
                    }
                }
            }
        }

        mutating func parse() throws -> Node {
            let node = try ternary()
            guard index == tokens.count else {
                throw Failure.syntax(source)
            }
            return node
        }

        private mutating func match(_ symbol: String) -> Bool {
            guard index < tokens.count, tokens[index] == .symbol(symbol) else {
                return false
            }
            index += 1
            return true
        }

        private mutating func expect(_ symbol: String) throws {
            guard match(symbol) else {
                throw Failure.syntax(source)
            }
        }

        private mutating func ternary() throws -> Node {
            let condition = try binary(level: 0)
            guard match("?") else {
                return condition
            }
            let yes = try ternary()
            try expect(":")
            return .choose(condition, yes, try ternary())
        }

        private static let levels = [["||"], ["&&"], ["==", "!="], ["<", ">", "<=", ">="], ["+", "-"], ["*", "/"]]

        private mutating func binary(level: Int) throws -> Node {
            guard level < Self.levels.count else {
                return try unary()
            }
            var node = try binary(level: level + 1)
            while let symbol = Self.levels[level].first(where: { match($0) }) {
                node = .binary(symbol, node, try binary(level: level + 1))
            }
            return node
        }

        private mutating func unary() throws -> Node {
            if match("-") {
                return .negate(try unary())
            }
            if match("+") {
                return try unary()
            }
            if match("!") {
                return .not(try unary())
            }
            let base = try primary()
            if match("^") {
                return .binary("^", base, try unary())
            }
            return base
        }

        private mutating func primary() throws -> Node {
            guard index < tokens.count else {
                throw Failure.syntax(source)
            }
            let token = tokens[index]
            index += 1
            switch token {
            case .number(let value):
                return .number(value)
            case .name(let name):
                guard match("(") else {
                    return .variable(name)
                }
                var arguments: [Node] = []
                if !match(")") {
                    repeat {
                        arguments.append(try ternary())
                    } while match(",")
                    try expect(")")
                }
                return .call(name, arguments)
            case .symbol("("):
                let node = try ternary()
                try expect(")")
                return node
            case .symbol:
                throw Failure.syntax(source)
            }
        }
    }
}
