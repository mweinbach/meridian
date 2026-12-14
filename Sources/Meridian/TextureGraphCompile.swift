import Foundation

/// A validated graph: nodes in dependency order with typed arguments.
struct TextureProgram: Sendable {
    enum Arg: Sendable {
        case scalar(Float), colour(V3), node(Int), number(Float), whole(Int), pair(SIMD2<Float>), choice(String)
        case stops([Float], [V3])
    }

    struct Node: Sendable {
        let kind: TextureKind
        let name: String
        var colour = false
        var args: [Arg]
        let seed: UInt32
    }

    var nodes: [Node]
    var outputs: [String: Arg]
    let width, height: Int
    var seams: [String] = []
    var unused: [String] = []
}

extension TextureGraph {
    /// Check the whole graph and return it in evaluation order. Every message
    /// names the node or output and says what is allowed.
    func compile() throws -> TextureProgram {
        func fail(_ message: String) -> TextureGraphError { TextureGraphError(message) }
        guard Self.sizeRange.contains(width), Self.sizeRange.contains(height) else {
            throw fail("width and height must each be \(Self.sizeRange.lowerBound)...\(Self.sizeRange.upperBound) pixels")
        }
        guard !nodes.isEmpty || !outputs.isEmpty else { throw fail("Give nodes and outputs") }
        guard nodes.count <= Self.maximumNodes else { throw fail("A graph has at most \(Self.maximumNodes) nodes") }
        if let strength = normalStrength, !(0...64).contains(strength) { throw fail("normalStrength must be 0...64") }
        let kinds = TextureKind.allCases.map(\.rawValue).joined(separator: ", ")
        let names = nodes.keys.sorted()
        var index = [String: Int]()
        for (i, name) in names.enumerated() {
            guard !name.isEmpty, !name.hasPrefix("#"), name.utf8.count <= 64 else {
                throw fail("Node name \"\(name)\" must be 1...64 characters and must not start with #")
            }
            index[name] = i
        }
        func reference(_ text: String, at place: String) throws -> Int {
            guard let i = index[text] else {
                let near = names.isEmpty ? "the graph has no nodes" : "nodes are: " + names.prefix(40).joined(separator: ", ")
                throw fail("\(place): \"\(text)\" is not a node. Use a number, [r,g,b], \"#rrggbb\" or a node name; \(near)")
            }
            return i
        }
        func field(_ value: TextureValue, at place: String) throws -> TextureProgram.Arg {
            if case .number(let x) = value { return .scalar(Float(x)) }
            if let c = value.colour { return .colour(c) }
            if case .text(let s) = value { return .node(try reference(s, at: place)) }
            throw fail("\(place): expected a number, [r,g,b], \"#rrggbb\" or a node name, got \(value.written)")
        }
        var built = [TextureProgram.Node]()
        for name in names {
            let node = nodes[name]!
            guard let kind = TextureKind(rawValue: node.kind) else {
                throw fail("node \"\(name)\": unknown kind \"\(node.kind)\". Kinds: \(kinds)")
            }
            let spec = kind.spec
            for key in node.inputs.keys.sorted() where !spec.inputs.contains(where: { $0.name == key }) {
                let allowed = spec.inputs.map(\.name).joined(separator: ", ")
                throw fail("node \"\(name)\" (\(kind.rawValue)): unknown input \"\(key)\". \(kind.rawValue) takes: \(allowed.isEmpty ? "nothing" : allowed)")
            }
            var args = [TextureProgram.Arg]()
            for input in spec.inputs {
                let place = "node \"\(name)\" (\(kind.rawValue)) input \"\(input.name)\""
                let given = node.inputs[input.name]
                switch input.input {
                case .field(let fallback):
                    guard let value = given ?? fallback else { throw fail("\(place) is required") }
                    args.append(try field(value, at: place))
                case .scalarField(let fallback):
                    if let given {
                        if case .number(let x) = given { args.append(.scalar(Float(x))) }
                        else if case .text(let s) = given, !s.hasPrefix("#") { args.append(.node(try reference(s, at: place))) }
                        else { throw fail("\(place): expected a number or a node name, got \(given.written)") }
                    } else if let fallback { args.append(.scalar(fallback)) }
                    else { throw fail("\(place) is required") }
                case .colourField:
                    guard let given else { throw fail("\(place) is required") }
                    args.append(try field(given, at: place))
                case .number(let fallback, let range):
                    var x = fallback
                    if let given {
                        guard case .number(let v) = given else { throw fail("\(place): expected a number, got \(given.written)") }
                        x = Float(v)
                    }
                    guard range.contains(x) else {
                        throw fail("\(place): expected a number \(range.lowerBound)...\(range.upperBound), got \(given?.written ?? "")")
                    }
                    args.append(.number(x))
                case .whole(let fallback, let range):
                    var n = fallback
                    if let given {
                        guard case .number(let x) = given, x == x.rounded(), range.contains(Int(exactly: x) ?? Int.min) else {
                            throw fail("\(place): expected a whole number \(range.lowerBound)...\(range.upperBound), got \(given.written)")
                        }
                        n = Int(x)
                    }
                    args.append(.whole(n))
                case .pair(let fallback, let range, let whole):
                    var p = fallback
                    if let given {
                        guard let n = given.numbers, n.count == 1 || n.count == 2 else {
                            throw fail("\(place): expected a number or [a,b], got \(given.written)")
                        }
                        p = n.count == 1 ? SIMD2(repeating: n[0]) : SIMD2(n[0], n[1])
                    }
                    guard range.contains(p.x), range.contains(p.y), !whole || (p.x == p.x.rounded() && p.y == p.y.rounded()) else {
                        throw fail("\(place): expected \(whole ? "whole numbers" : "numbers") \(range.lowerBound)...\(range.upperBound), got \(given?.written ?? "")")
                    }
                    args.append(.pair(p))
                case .choice(let options):
                    var word = options[0]
                    if case .text(let s)? = given { word = s }
                    else if case .flag(let b)? = given { word = b ? "true" : "false" }
                    else if let given { throw fail("\(place): expected one of \(options.joined(separator: ", ")), got \(given.written)") }
                    guard options.contains(word) else {
                        throw fail("\(place): \"\(word)\" is not allowed. Use one of \(options.joined(separator: ", "))")
                    }
                    args.append(.choice(word))
                case .stops:
                    args.append(try stops(given, at: place))
                }
            }
            let nodeSeed: UInt32
            if case .whole(let s)? = args.last, spec.inputs.last?.name == "seed" { nodeSeed = UInt32(s) } else { nodeSeed = 0 }
            built.append(.init(kind: kind, name: name, args: args, seed: TextureHash.seed(seed, name: name, extra: nodeSeed)))
        }
        var outputs = [String: TextureProgram.Arg]()
        guard !outputs.isEmpty || !self.outputs.isEmpty else { throw fail("outputs is empty") }
        for key in self.outputs.keys.sorted() {
            guard Self.outputNames.contains(key) else {
                throw fail("outputs.\(key) is not a map. Maps: \(Self.outputNames.joined(separator: ", "))")
            }
            outputs[key] = try field(self.outputs[key]!, at: "outputs.\(key)")
        }
        if outputs["opacity"] != nil, outputs["color"] == nil { throw fail("outputs.opacity is stored in the color map's alpha; give outputs.color too") }
        for map in exr ?? [] {
            guard map == "height" || map == "emission", outputs[map] != nil else {
                throw fail("exr lists \"\(map)\". It may list height and emission when outputs give them")
            }
        }
        var program = TextureProgram(nodes: built, outputs: outputs, width: width, height: height)
        try program.order(names: names)
        try program.typeCheck()
        return program
    }

    private func stops(_ given: TextureValue?, at place: String) throws -> TextureProgram.Arg {
        let example = "[[0, \"#2a1a10\"], [0.6, [0.5,0.3,0.1]], [1, \"#e0d0b0\"]]"
        guard case .list(let items)? = given, (1...64).contains(items.count) else {
            throw TextureGraphError("\(place): give 1...64 stops as [position, colour] pairs, for example \(example)")
        }
        var positions = [Float](), colours = [V3]()
        for item in items {
            guard case .list(let pair) = item, pair.count == 2, case .number(let at) = pair[0], (0...1).contains(at),
                  let c = pair[1].colour, c.min() >= 0, c.max() <= 64 else {
                throw TextureGraphError("\(place): each stop is [position 0...1, [r,g,b] or \"#rrggbb\"], got \(item.written)")
            }
            guard positions.last.map({ Float(at) >= $0 }) ?? true else {
                throw TextureGraphError("\(place): stop positions must not decrease")
            }
            positions.append(Float(at))
            colours.append(c)
        }
        return .stops(positions, colours)
    }
}
