import Foundation

/// Read one text layer. Keep composition arcs and unselected variants as
/// authored opinions until the stronger layers and their selections are known.
struct USDParser {
    private enum Token: Equatable {
        case word(String), number(Double), integer(Int64), string(String), asset(String), path(String), mark(UInt8), end
    }
    private let bytes: [UInt8]
    private var i = 0
    private var token = Token.end
    private var layer = USDLayer()
    /// Bounds recursion so a hostile file cannot exhaust the stack.
    private var depth = 0

    private mutating func nest() throws {
        depth += 1
        guard depth <= 128 else { throw failure("Nesting deeper than 128 levels") }
    }

    static func parse(_ data: Data) throws -> USDLayer {
        if data.starts(with: Data("PXR-USDC".utf8)) {
            throw USDError("Binary USD (.usdc) is not supported. Convert it with usdcat -o file.usda first.")
        }
        guard data.starts(with: Data("#usda".utf8)) else { throw USDError("Expected a #usda 1.0 text layer") }
        var parser = USDParser(bytes: [UInt8](data))
        return try parser.run()
    }

    private init(bytes: [UInt8]) { self.bytes = bytes }

    private mutating func run() throws -> USDLayer {
        try advance()
        if token == .mark(UInt8(ascii: "(")) { layer.metadata = try metadata() }
        while token != .end {
            guard case .word(let w) = token, ["def", "over", "class"].contains(w) else { throw failure("Expected a prim") }
            if let prim = try prim(parent: nil) { layer.prims.append(prim) }
        }
        return layer
    }

    private func failure(_ message: String) -> USDError {
        let line = bytes[..<min(i, bytes.count)].reduce(1) { $0 + ($1 == 10 ? 1 : 0) }
        return USDError("USDA line \(line): \(message)")
    }

    // MARK: Tokens

    private mutating func advance() throws {
        while i < bytes.count {
            let c = bytes[i]
            if c == 35 { while i < bytes.count && bytes[i] != 10 { i += 1 } }
            else if c == 32 || c == 9 || c == 10 || c == 13 { i += 1 }
            else { break }
        }
        guard i < bytes.count else { token = .end; return }
        let c = bytes[i]
        if c == 34 || c == 39 { token = .string(try quoted()); return }
        if c == 64 { token = .asset(try asset()); return }
        if c == 60 {
            let start = i + 1
            guard let close = bytes[start...].firstIndex(of: 62) else { throw failure("Unterminated path") }
            token = .path(String(decoding: bytes[start..<close], as: UTF8.self))
            i = close + 1
            return
        }
        if Self.isDigit(c) || ((c == 45 || c == 43 || c == 46) && i + 1 < bytes.count && (Self.isDigit(bytes[i + 1]) || bytes[i + 1] == 46)) {
            let start = i
            i += 1
            while i < bytes.count, Self.isDigit(bytes[i]) || [46, 101, 69, 45, 43].contains(bytes[i]) {
                if (bytes[i] == 45 || bytes[i] == 43) && !(bytes[i - 1] == 101 || bytes[i - 1] == 69) { break }
                i += 1
            }
            let literal = String(decoding: bytes[start..<i], as: UTF8.self)
            guard let value = Double(literal) else { throw failure("Invalid number") }
            if abs(value) >= 9_007_199_254_740_992, let id = Int64(literal) { token = .integer(id) }
            else { token = .number(value) }
            return
        }
        if Self.isWord(c) || c == 45 && i + 3 < bytes.count && bytes[i + 1] == 105 {
            let start = i
            i += 1
            while i < bytes.count, Self.isWord(bytes[i]) || Self.isDigit(bytes[i]) || bytes[i] == 58 || bytes[i] == 46 || bytes[i] == 33 { i += 1 }
            let word = String(decoding: bytes[start..<i], as: UTF8.self)
            switch word {
            case "inf": token = .number(.infinity)
            case "-inf": token = .number(-.infinity)
            case "nan": token = .number(.nan)
            default: token = .word(word)
            }
            return
        }
        token = .mark(c)
        i += 1
    }

    private static func isDigit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
    private static func isWord(_ c: UInt8) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 33 || c >= 128 }

    private mutating func quoted() throws -> String {
        let q = bytes[i]
        let triple = i + 2 < bytes.count && bytes[i + 1] == q && bytes[i + 2] == q
        i += triple ? 3 : 1
        var out: [UInt8] = []
        while i < bytes.count {
            let c = bytes[i]
            if c == q && (!triple || (i + 2 < bytes.count && bytes[i + 1] == q && bytes[i + 2] == q)) {
                i += triple ? 3 : 1
                return String(decoding: out, as: UTF8.self)
            }
            if c == 92, i + 1 < bytes.count {
                let e = bytes[i + 1]
                out.append(e == 110 ? 10 : e == 116 ? 9 : e)
                i += 2
                continue
            }
            out.append(c)
            i += 1
        }
        throw failure("Unterminated string")
    }

    private mutating func asset() throws -> String {
        let triple = i + 2 < bytes.count && bytes[i + 1] == 64 && bytes[i + 2] == 64
        let marker: [UInt8] = triple ? [64, 64, 64] : [64]
        i += marker.count
        let start = i
        while i + marker.count <= bytes.count && Array(bytes[i..<(i + marker.count)]) != marker { i += 1 }
        guard i + marker.count <= bytes.count else { throw failure("Unterminated asset path") }
        let value = String(decoding: bytes[start..<i], as: UTF8.self)
        i += marker.count
        return value
    }

    private func isMark(_ c: Character) -> Bool { token == .mark(UInt8(ascii: c.unicodeScalars.first!)) }

    private mutating func expect(_ c: Character) throws {
        guard isMark(c) else { throw failure("Expected \(c)") }
        try advance()
    }

    // MARK: Values

    private mutating func value() throws -> USDValue {
        switch token {
        case .number(let v): try advance(); return .number(v)
        case .integer(let v): try advance(); return .integer(v)
        case .string(let s): try advance(); return .string(s)
        case .asset(let s):
            try advance()
            return .asset(s)
        case .path(let s): try advance(); return .path(s)
        case .word(let w): try advance(); return w == "None" ? .none : w == "true" ? .number(1) : w == "false" ? .number(0) : .token(w)
        case .mark(UInt8(ascii: "(")): return .tuple(try sequence(close: ")"))
        case .mark(UInt8(ascii: "[")): return .list(try sequence(close: "]"))
        case .mark(UInt8(ascii: "{")): return .dictionary(try dictionary())
        default: throw failure("Expected a value")
        }
    }

    private mutating func sequence(close: Character) throws -> [USDValue] {
        try nest()
        defer { depth -= 1 }
        try advance()
        var items: [USDValue] = []
        while !isMark(close) {
            guard token != .end else { throw failure("Unterminated list") }
            items.append(try value())
            if isMark(",") { try advance() }
        }
        try advance()
        return items
    }

    /// `{ type name = value ... }`; nested dictionaries use the `dictionary` type.
    private mutating func dictionary() throws -> [String: USDValue] {
        try nest()
        defer { depth -= 1 }
        try advance()
        var out: [String: USDValue] = [:]
        while !isMark("}") {
            guard case .word = token else { throw failure("Expected a dictionary entry") }
            try advance()
            if isMark("[") { try advance(); try expect("]") }
            let key: String
            switch token {
            case .word(let w), .string(let w): key = w
            default: throw failure("Expected a dictionary key")
            }
            try advance()
            try expect("=")
            out[key] = try value()
            if isMark(";") || isMark(",") { try advance() }
        }
        try advance()
        return out
    }

    private mutating func arcs() throws -> [USDArc] {
        if token == .word("None") { try advance(); return [] }
        let list = isMark("[")
        if list { try advance() }
        var items: [USDArc] = []
        while !list || !isMark("]") {
            var arc = USDArc()
            if case .asset(let file) = token { arc.file = file; try advance() }
            if case .path(let path) = token { arc.target = path; try advance() }
            guard !arc.file.isEmpty || !arc.target.isEmpty else { throw failure("Expected an asset or prim path") }
            if isMark("(") {
                let fields = try metadata()
                arc.offset = fields["offset"]?.number ?? 0
                arc.scale = fields["scale"]?.number ?? 1
                guard arc.offset.isFinite, arc.scale.isFinite, arc.scale > 0 else { throw failure("Invalid layer offset or scale") }
            }
            items.append(arc)
            if !list { break }
            if isMark(",") { try advance() }
        }
        if list { try advance() }
        return items
    }

    private mutating func metadata(in prim: USDPrim? = nil) throws -> [String: USDValue] {
        try nest()
        defer { depth -= 1 }
        try advance()
        var out: [String: USDValue] = [:]
        while !isMark(")") {
            switch token {
            case .string(let doc): out["doc"] = .string(doc); try advance()
            case .word(var key):
                try advance()
                var operation = "explicit"
                if ["prepend", "append", "add", "delete", "reorder"].contains(key), case .word(let next) = token {
                    operation = key
                    key = next
                    try advance()
                }
                if isMark("=") {
                    try advance()
                    if ["references", "payload", "subLayers"].contains(key) {
                        let values = try arcs()
                        prim?.arcs[key, default: []].append(USDArcEdit(operation: operation, arcs: values))
                        out[key] = .list(values.map(USDValue.arc))
                    } else {
                        out[key] = try value()
                    }
                }
            case .mark(UInt8(ascii: ";")), .mark(UInt8(ascii: ",")): try advance()
            default: throw failure("Unexpected metadata")
            }
        }
        try advance()
        return out
    }

    // MARK: Prims

    private mutating func prim(parent: USDPrim?) throws -> USDPrim? {
        try nest()
        defer { depth -= 1 }
        guard case .word(let specifier) = token else { throw failure("Expected a prim") }
        try advance()
        var type = ""
        if case .word(let w) = token { type = w; try advance() }
        guard case .string(let name) = token else { throw failure("Expected a prim name") }
        try advance()
        let prim = USDPrim(specifier: specifier, type: type, name: name, path: (parent?.path ?? "") + "/" + name)
        prim.parent = parent
        if isMark("(") { prim.metadata = try metadata(in: prim) }
        for arc in ["inherits", "specializes", "subLayers"] where prim.metadata[arc] != nil {
            layer.warnings.append("\(prim.path): \(arc) are not resolved")
        }
        try expect("{")
        while !isMark("}") {
            guard token != .end else { throw failure("Unterminated prim \(name)") }
            try statement(in: prim)
        }
        try advance()
        if specifier == "class" { return nil }
        layer.index[prim.path] = prim
        return prim
    }

    private mutating func skipBlock() throws {
        var depth = 0
        repeat {
            if isMark("{") { depth += 1 } else if isMark("}") { depth -= 1 }
            guard token != .end else { throw failure("Unterminated block") }
            try advance()
        } while depth > 0
    }

    private mutating func statement(in prim: USDPrim) throws {
        guard case .word(var word) = token else {
            if isMark(";") { try advance(); return }
            throw failure("Unexpected token in \(prim.path)")
        }
        if ["def", "over", "class"].contains(word) {
            if let child = try self.prim(parent: prim) { prim.children.append(child) }
            return
        }
        if word == "variantSet" {
            try nest()
            defer { depth -= 1 }
            try advance()
            guard case .string(let set) = token else { throw failure("Expected a variant set name") }
            try advance()
            try expect("=")
            try expect("{")
            while !isMark("}") {
                guard case .string(let name) = token else { throw failure("Expected a variant name") }
                try advance()
                let variant = USDPrim(specifier: "over", type: "", name: prim.name, path: prim.path)
                if isMark("(") { variant.metadata = try metadata(in: variant) }
                try expect("{")
                while !isMark("}") { try statement(in: variant) }
                try advance()
                prim.variants[set, default: [:]][name] = variant
            }
            try advance()
            return
        }
        try advance()
        if ["prepend", "append", "add", "delete", "reorder"].contains(word), case .word(let next) = token {
            word = next
            try advance()
        }
        if word == "nameChildren" || word == "properties" {
            try expect("=")
            _ = try value()
            return
        }
        var custom = false
        while ["custom", "uniform", "varying", "config"].contains(word), case .word(let next) = token {
            custom = custom || word == "custom"
            word = next
            try advance()
        }
        if word == "rel" {
            guard case .word(let name) = token else { throw failure("Expected a relationship name") }
            try advance()
            var targets: [String] = []
            if isMark("=") {
                try advance()
                let v = try value()
                targets = v.items.isEmpty ? [v.text].compactMap { $0 } : v.items.compactMap(\.text)
            }
            if isMark("(") { _ = try metadata() }
            prim.relationships[name] = targets
            return
        }
        var type = word
        if isMark("[") { try advance(); try expect("]"); type += "[]" }
        guard case .word(var name) = token else { throw failure("Expected an attribute name in \(prim.path)") }
        try advance()
        var suffix = ""
        for tail in [".connect", ".timeSamples", ".spline"] where name.hasSuffix(tail) {
            suffix = tail
            name.removeLast(tail.count)
        }
        var attribute = prim.attributes[name] ?? USDAttribute()
        attribute.type = type
        if isMark("=") {
            try advance()
            switch suffix {
            case ".connect":
                let v = try value()
                attribute.connections = v.items.isEmpty ? [v.text].compactMap { $0 } : v.items.compactMap(\.text)
            case ".timeSamples":
                try expect("{")
                while !isMark("}") {
                    guard case .number(let time) = token, time.isFinite else { throw failure("Expected a finite time code") }
                    try advance()
                    try expect(":")
                    attribute.samples.append((time, try value()))
                    if isMark(",") { try advance() }
                }
                try advance()
                // Readers bisect by time; a repeated time keeps its last value, as USD does.
                var sorted: [(time: Double, value: USDValue)] = []
                for sample in attribute.samples.enumerated().sorted(by: { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }).map(\.element) {
                    if sorted.last?.time == sample.time { sorted[sorted.count - 1] = sample } else { sorted.append(sample) }
                }
                attribute.samples = sorted
            case ".spline":
                layer.warnings.append("\(prim.path).\(name): splines are ignored")
                try skipBlock()
            default:
                attribute.value = try value()
            }
        }
        if isMark("(") { attribute.metadata.merge(try metadata()) { _, b in b } }
        prim.attributes[name] = attribute
    }
}
