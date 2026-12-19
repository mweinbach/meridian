import Foundation

/// Safe, portable, deterministic math expression parser and evaluator for `PropertyDriver`.
/// Uses a recursive-descent parser and a flat-array AST (no `NSExpression`).
///
/// Safe domain rules: division/modulo by zero, `sqrt` of a negative value, `log(x <= 0)`,
/// `asin`/`acos` outside `-1...1`, invalid `pow` domains, and any non-finite overflow
/// (`NaN`/`±Inf`) evaluate deterministically to `0`. `-0.0` is normalized to `0.0`.
public struct PropertyDriverExpression: Equatable, Hashable, Sendable {
    public static let maximumLength = 1024
    public static let maximumDepth = 32
    private static let eulerE = 2.7182818284590452353602874713526625

    public static let constants: Set<String> = ["pi", "tau", "e"]

    /// Supported built-in functions and their required argument counts.
    public static let functions: [String: Int] = [
        "abs": 1, "sign": 1, "floor": 1, "ceil": 1, "round": 1,
        "sqrt": 1, "sin": 1, "cos": 1, "tan": 1,
        "asin": 1, "acos": 1, "atan": 1, "exp": 1, "log": 1,
        "deg": 1, "rad": 1,
        "min": 2, "max": 2, "atan2": 2, "pow": 2,
        "clamp": 3, "lerp": 3, "smoothstep": 3, "select": 3,
    ]

    public static func isReserved(_ identifier: String) -> Bool {
        constants.contains(identifier) || functions[identifier] != nil
    }

    enum UnaryOp: UInt8, Hashable, Sendable { case negate }
    enum BinaryOp: UInt8, Hashable, Sendable { case add, sub, mul, div, mod, pow }
    enum FuncOp: UInt8, Hashable, Sendable {
        case abs, sign, floor, ceil, round, sqrt, sin, cos, tan, asin, acos, atan, exp, log, deg, rad
        case min, max, atan2, pow
        case clamp, lerp, smoothstep, select

        init?(_ name: String) {
            switch name {
            case "abs": self = .abs
            case "sign": self = .sign
            case "floor": self = .floor
            case "ceil": self = .ceil
            case "round": self = .round
            case "sqrt": self = .sqrt
            case "sin": self = .sin
            case "cos": self = .cos
            case "tan": self = .tan
            case "asin": self = .asin
            case "acos": self = .acos
            case "atan": self = .atan
            case "exp": self = .exp
            case "log": self = .log
            case "deg": self = .deg
            case "rad": self = .rad
            case "min": self = .min
            case "max": self = .max
            case "atan2": self = .atan2
            case "pow": self = .pow
            case "clamp": self = .clamp
            case "lerp": self = .lerp
            case "smoothstep": self = .smoothstep
            case "select": self = .select
            default: return nil
            }
        }
    }

    enum Node: Hashable, Sendable {
        case literal(Double)
        case variable(Int32)
        case unary(UnaryOp, Int32)
        case binary(BinaryOp, Int32, Int32)
        case call1(FuncOp, Int32)
        case call2(FuncOp, Int32, Int32)
        case call3(FuncOp, Int32, Int32, Int32)
    }

    let nodes: [Node]
    let root: Int32
    /// Unique variable names referenced by the expression, in sorted order.
    public let variableNames: [String]
    /// Sorted variable names as a set.
    public var referencedVariables: Set<String> { Set(variableNames) }

    public static func parse(_ source: String) throws -> PropertyDriverExpression {
        guard source.count <= maximumLength else {
            throw TrackError("Driver expression exceeds maximum length of \(maximumLength) characters")
        }
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TrackError("Driver expression must not be blank")
        }
        var lexer = Lexer(source)
        let tokens = try lexer.tokenize()
        var parser = Parser(tokens: tokens)
        let root = try parser.parseExpression(depth: 1)
        if parser.peek() != Token.eof {
            throw TrackError("Unexpected token '\(parser.peek().describe)' in driver expression")
        }
        return parser.finish(root: root)
    }

    /// Evaluate the expression with a dictionary mapping variable names to values.
    /// Missing variables evaluate to `0`.
    public func evaluate(_ values: [String: Double]) -> Double {
        let slots = variableNames.map { values[$0] ?? 0 }
        return evaluate(slots: slots)
    }

    /// Fast evaluation using values aligned with `variableNames` (or a remapped slot array).
    func evaluate(slots: [Double], remap: [Int]? = nil) -> Double {
        Self.clean(evalNode(Int(root), slots: slots, remap: remap))
    }

    @inline(__always) private static func clean(_ v: Double) -> Double {
        guard v.isFinite else { return 0 }
        return v == 0 ? 0 : v
    }

    private func evalNode(_ index: Int, slots: [Double], remap: [Int]?) -> Double {
        switch nodes[index] {
        case .literal(let v):
            return v
        case .variable(let i):
            let slot = remap.map { $0[Int(i)] } ?? Int(i)
            return Self.clean(slot >= 0 && slot < slots.count ? slots[slot] : 0)
        case .unary(.negate, let a):
            return Self.clean(-evalNode(Int(a), slots: slots, remap: remap))
        case .binary(let op, let a, let b):
            let x = evalNode(Int(a), slots: slots, remap: remap)
            let y = evalNode(Int(b), slots: slots, remap: remap)
            switch op {
            case .add: return Self.clean(x + y)
            case .sub: return Self.clean(x - y)
            case .mul: return Self.clean(x * y)
            case .div: return y == 0 ? 0 : Self.clean(x / y)
            case .mod: return y == 0 ? 0 : Self.clean(x.truncatingRemainder(dividingBy: y))
            case .pow: return Self.safePow(x, y)
            }
        case .call1(let fn, let a):
            let x = evalNode(Int(a), slots: slots, remap: remap)
            switch fn {
            case .abs: return Self.clean(Swift.abs(x))
            case .sign: return x > 0 ? 1 : (x < 0 ? -1 : 0)
            case .floor: return Self.clean(x.rounded(.down))
            case .ceil: return Self.clean(x.rounded(.up))
            case .round: return Self.clean(x.rounded())
            case .sqrt: return x >= 0 ? Self.clean(x.squareRoot()) : 0
            case .sin: return Self.clean(Foundation.sin(x))
            case .cos: return Self.clean(Foundation.cos(x))
            case .tan: return Self.clean(Foundation.tan(x))
            case .asin: return (x >= -1 && x <= 1) ? Self.clean(Foundation.asin(x)) : 0
            case .acos: return (x >= -1 && x <= 1) ? Self.clean(Foundation.acos(x)) : 0
            case .atan: return Self.clean(Foundation.atan(x))
            case .exp: return Self.clean(Foundation.exp(x))
            case .log: return x > 0 ? Self.clean(Foundation.log(x)) : 0
            case .deg: return Self.clean(x * (180.0 / Double.pi))
            case .rad: return Self.clean(x * (Double.pi / 180.0))
            default: return 0
            }
        case .call2(let fn, let a, let b):
            let x = evalNode(Int(a), slots: slots, remap: remap)
            let y = evalNode(Int(b), slots: slots, remap: remap)
            switch fn {
            case .min: return Self.clean(Swift.min(x, y))
            case .max: return Self.clean(Swift.max(x, y))
            case .atan2: return Self.clean(Foundation.atan2(x, y))
            case .pow: return Self.safePow(x, y)
            default: return 0
            }
        case .call3(let fn, let a, let b, let c):
            let x = evalNode(Int(a), slots: slots, remap: remap)
            let y = evalNode(Int(b), slots: slots, remap: remap)
            let z = evalNode(Int(c), slots: slots, remap: remap)
            switch fn {
            case .clamp:
                let lo = Swift.min(y, z), hi = Swift.max(y, z)
                return Self.clean(Swift.min(hi, Swift.max(lo, x)))
            case .lerp:
                return Self.clean(x + (y - x) * z)
            case .smoothstep:
                if x == y { return z >= y ? 1 : 0 }
                let t = Swift.min(1, Swift.max(0, (z - x) / (y - x)))
                return Self.clean(t * t * (3 - 2 * t))
            case .select:
                return x > 0 ? Self.clean(y) : Self.clean(z)
            default: return 0
            }
        }
    }

    private static func safePow(_ base: Double, _ exp: Double) -> Double {
        if base == 0 && exp < 0 { return 0 }
        if base < 0 && exp.rounded(.towardZero) != exp { return 0 }
        return clean(Foundation.pow(base, exp))
    }

    // MARK: Lexer

    enum Token: Equatable {
        case number(Double)
        case ident(String)
        case plus, minus, star, slash, percent, caret
        case lparen, rparen, comma
        case eof

        var describe: String {
            switch self {
            case .number(let v): "\(v)"
            case .ident(let s): s
            case .plus: "+"
            case .minus: "-"
            case .star: "*"
            case .slash: "/"
            case .percent: "%"
            case .caret: "^"
            case .lparen: "("
            case .rparen: ")"
            case .comma: ","
            case .eof: "end of expression"
            }
        }
    }

    private struct Lexer {
        let bytes: [UInt8]
        var pos = 0

        init(_ source: String) {
            bytes = Array(source.utf8)
        }

        mutating func tokenize() throws -> [Token] {
            var tokens: [Token] = []
            while pos < bytes.count {
                let b = bytes[pos]
                if b == 32 || b == 9 || b == 10 || b == 13 { pos += 1; continue }
                switch b {
                case 43: tokens.append(.plus); pos += 1
                case 45: tokens.append(.minus); pos += 1
                case 42: tokens.append(.star); pos += 1
                case 47: tokens.append(.slash); pos += 1
                case 37: tokens.append(.percent); pos += 1
                case 94: tokens.append(.caret); pos += 1
                case 40: tokens.append(.lparen); pos += 1
                case 41: tokens.append(.rparen); pos += 1
                case 44: tokens.append(.comma); pos += 1
                default:
                    if isDigit(b) || (b == 46 && pos + 1 < bytes.count && isDigit(bytes[pos + 1])) {
                        tokens.append(try readNumber())
                    } else if isIdentStart(b) {
                        tokens.append(readIdent())
                    } else {
                        let ch = String(UnicodeScalar(b))
                        throw TrackError("Unexpected character '\(ch)' at position \(pos) in driver expression")
                    }
                }
            }
            tokens.append(.eof)
            return tokens
        }

        private mutating func readNumber() throws -> Token {
            let start = pos
            var hasDot = false
            while pos < bytes.count {
                let b = bytes[pos]
                if isDigit(b) { pos += 1 }
                else if b == 46 && !hasDot { hasDot = true; pos += 1 }
                else { break }
            }
            if pos < bytes.count && bytes[pos] == 46 {
                throw TrackError("Invalid number at position \(start) in driver expression")
            }
            if pos < bytes.count && (bytes[pos] == 101 || bytes[pos] == 69) {
                pos += 1
                if pos < bytes.count && (bytes[pos] == 43 || bytes[pos] == 45) { pos += 1 }
                let expStart = pos
                while pos < bytes.count && isDigit(bytes[pos]) { pos += 1 }
                guard pos > expStart else {
                    throw TrackError("Invalid exponent at position \(start) in driver expression")
                }
            }
            if pos < bytes.count && (isIdentStart(bytes[pos]) || bytes[pos] == 46) {
                throw TrackError("Invalid number literal at position \(start) in driver expression")
            }
            let text = String(decoding: bytes[start..<pos], as: UTF8.self)
            guard let value = Double(text), value.isFinite else {
                throw TrackError("Number '\(text)' is out of range in driver expression")
            }
            return .number(value)
        }

        private mutating func readIdent() -> Token {
            let start = pos
            while pos < bytes.count && isIdentCont(bytes[pos]) { pos += 1 }
            return .ident(String(decoding: bytes[start..<pos], as: UTF8.self))
        }

        private func isDigit(_ b: UInt8) -> Bool { b >= 48 && b <= 57 }
        private func isIdentStart(_ b: UInt8) -> Bool { (b >= 97 && b <= 122) || (b >= 65 && b <= 90) || b == 95 }
        private func isIdentCont(_ b: UInt8) -> Bool { isIdentStart(b) || isDigit(b) }
    }

    // MARK: Recursive-descent parser

    private struct Parser {
        let tokens: [Token]
        var pos = 0
        var nodes: [Node] = []
        var rawNames: [String] = []
        var rawIndex: [String: Int32] = [:]

        func peek() -> Token { tokens[pos] }
        @discardableResult mutating func advance() -> Token { let t = tokens[pos]; pos += 1; return t }

        mutating func emit(_ node: Node) -> Int32 {
            let id = Int32(nodes.count)
            nodes.append(node)
            return id
        }

        mutating func checkDepth(_ depth: Int) throws {
            guard depth <= PropertyDriverExpression.maximumDepth else {
                throw TrackError("Driver expression exceeds maximum AST depth of \(PropertyDriverExpression.maximumDepth)")
            }
        }

        mutating func parseExpression(depth: Int) throws -> Int32 {
            try checkDepth(depth)
            var left = try parseTerm(depth: depth)
            var chainDepth = depth
            while true {
                switch peek() {
                case .plus:
                    advance()
                    chainDepth += 1
                    try checkDepth(chainDepth)
                    let right = try parseTerm(depth: depth + 1)
                    left = emit(.binary(.add, left, right))
                case .minus:
                    advance()
                    chainDepth += 1
                    try checkDepth(chainDepth)
                    let right = try parseTerm(depth: depth + 1)
                    left = emit(.binary(.sub, left, right))
                default:
                    return left
                }
            }
        }

        mutating func parseTerm(depth: Int) throws -> Int32 {
            try checkDepth(depth)
            var left = try parseUnary(depth: depth)
            var chainDepth = depth
            while true {
                let op: BinaryOp
                switch peek() {
                case .star: op = .mul
                case .slash: op = .div
                case .percent: op = .mod
                default: return left
                }
                advance()
                chainDepth += 1
                try checkDepth(chainDepth)
                let right = try parseUnary(depth: depth + 1)
                left = emit(.binary(op, left, right))
            }
        }

        /// Unary binds looser than `^` on the left (`-2^2 == -4`),
        /// while `^` allows unary on its right (`2^-3 == 0.125`).
        mutating func parseUnary(depth: Int) throws -> Int32 {
            try checkDepth(depth)
            switch peek() {
            case .plus:
                advance()
                return try parseUnary(depth: depth + 1)
            case .minus:
                advance()
                let inner = try parseUnary(depth: depth + 1)
                return emit(.unary(.negate, inner))
            default:
                return try parsePower(depth: depth)
            }
        }

        mutating func parsePower(depth: Int) throws -> Int32 {
            try checkDepth(depth)
            let base = try parsePrimary(depth: depth)
            if peek() == .caret {
                advance()
                let exponent = try parseUnary(depth: depth + 1)
                return emit(.binary(.pow, base, exponent))
            }
            return base
        }

        mutating func parsePrimary(depth: Int) throws -> Int32 {
            try checkDepth(depth)
            switch advance() {
            case .number(let v):
                return emit(.literal(v))
            case .ident(let name):
                if peek() == .lparen {
                    advance()
                    guard let expected = PropertyDriverExpression.functions[name], let fn = FuncOp(name) else {
                        throw TrackError("Unknown function '\(name)' in driver expression")
                    }
                    var args: [Int32] = []
                    if peek() != .rparen {
                        while true {
                            args.append(try parseExpression(depth: depth + 1))
                            if peek() == .comma { advance() } else { break }
                        }
                    }
                    guard advance() == .rparen else {
                        throw TrackError("Expected ')' after arguments to '\(name)' in driver expression")
                    }
                    guard args.count == expected else {
                        throw TrackError("Function '\(name)' expects \(expected) argument\(expected == 1 ? "" : "s"), got \(args.count)")
                    }
                    switch expected {
                    case 1: return emit(.call1(fn, args[0]))
                    case 2: return emit(.call2(fn, args[0], args[1]))
                    default: return emit(.call3(fn, args[0], args[1], args[2]))
                    }
                }
                switch name {
                case "pi": return emit(.literal(Double.pi))
                case "tau": return emit(.literal(2 * Double.pi))
                case "e": return emit(.literal(PropertyDriverExpression.eulerE))
                default:
                    guard PropertyDriverExpression.functions[name] == nil else {
                        throw TrackError("Function '\(name)' must be called with parentheses in driver expression")
                    }
                    let id: Int32
                    if let existing = rawIndex[name] {
                        id = existing
                    } else {
                        id = Int32(rawNames.count)
                        rawNames.append(name)
                        rawIndex[name] = id
                    }
                    return emit(.variable(id))
                }
            case .lparen:
                let inner = try parseExpression(depth: depth + 1)
                guard advance() == .rparen else {
                    throw TrackError("Unclosed '(' in driver expression")
                }
                return inner
            case let other:
                throw TrackError("Unexpected token '\(other.describe)' in driver expression")
            }
        }

        func finish(root: Int32) -> PropertyDriverExpression {
            let sorted = rawNames.sorted()
            if sorted == rawNames {
                return PropertyDriverExpression(nodes: nodes, root: root, variableNames: sorted)
            }
            var remap = [Int32](repeating: 0, count: rawNames.count)
            for (newIdx, name) in sorted.enumerated() {
                if let oldIdx = rawIndex[name] { remap[Int(oldIdx)] = Int32(newIdx) }
            }
            let remapped = nodes.map { node -> Node in
                if case .variable(let i) = node { return .variable(remap[Int(i)]) }
                return node
            }
            return PropertyDriverExpression(nodes: remapped, root: root, variableNames: sorted)
        }
    }
}
