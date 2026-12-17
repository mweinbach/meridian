import Foundation

/// Integer hashing for every random choice in a graph. Platform independent:
/// it never uses Swift's per-process seeded Hasher.
enum TextureHash {
    @inline(__always) static func mix(_ x: UInt32) -> UInt32 {
        var h = x
        h ^= h >> 16; h &*= 0x7feb352d
        h ^= h >> 15; h &*= 0x846ca68b
        h ^= h >> 16
        return h
    }

    @inline(__always) static func cell(_ x: Int, _ y: Int, _ seed: UInt32) -> UInt32 {
        mix(UInt32(truncatingIfNeeded: x) &* 0x8da6b343 ^ UInt32(truncatingIfNeeded: y) &* 0xd8163841 ^ seed &* 0xcb1ab31f)
    }

    /// A number in 0..<1 from a hash.
    @inline(__always) static func unit(_ h: UInt32) -> Float { Float(h >> 8) * (1 / 16_777_216) }

    /// Nodes of one kind with equal inputs and seed give the same pattern, so
    /// a layout's edge and id can come from two nodes. Vary `seed` to differ.
    static func seed(_ graph: UInt32, extra: UInt32) -> UInt32 {
        mix(mix(graph &+ 0x9e3779b9) ^ mix(extra &* 0x85ebca77 &+ 1))
    }
}

extension TextureProgram {
    func arg(_ node: Node, _ name: String) -> Arg {
        node.args[node.kind.spec.inputs.firstIndex { $0.name == name }!]
    }

    /// References made by a node's arguments.
    private static func links(_ node: Node) -> [Int] {
        node.args.compactMap { if case .node(let i) = $0 { i } else { nil } }
    }

    /// Keep only nodes the outputs reach, in dependency order, and renumber.
    mutating func order(names: [String]) throws {
        var state = [UInt8](repeating: 0, count: nodes.count)  // 0 new, 1 visiting, 2 done
        var sorted = [Int](), path = [Int]()
        func visit(_ i: Int) throws {
            if state[i] == 2 { return }
            if state[i] == 1 {
                let loop = path[path.lastIndex(of: i)!...].map { names[$0] } + [names[i]]
                throw TextureGraphError("nodes form a cycle: \(loop.joined(separator: " → ")). A node cannot depend on itself")
            }
            state[i] = 1
            path.append(i)
            for j in Self.links(nodes[i]) { try visit(j) }
            path.removeLast()
            state[i] = 2
            sorted.append(i)
        }
        for key in outputs.keys.sorted() { if case .node(let i) = outputs[key]! { try visit(i) } }
        // Report a cycle among unused nodes too, so a draft cannot hide one.
        // Nodes finished from the outputs come first in the sorted list.
        let used = state, usedCount = sorted.count
        for i in nodes.indices { try visit(i) }
        sorted.removeLast(sorted.count - usedCount)
        unused = nodes.indices.filter { used[$0] == 0 }.map { names[$0] }
        var renumber = [Int](repeating: -1, count: nodes.count)
        for (k, i) in sorted.enumerated() { renumber[i] = k }
        func remap(_ arg: Arg) -> Arg { if case .node(let i) = arg { .node(renumber[i]) } else { arg } }
        nodes = sorted.map { i in
            var node = nodes[i]
            node.args = node.args.map(remap)
            return node
        }
        outputs = outputs.mapValues(remap)
    }

    private func isColour(_ arg: Arg) -> Bool {
        switch arg {
        case .colour: true
        case .node(let i): nodes[i].colour
        default: false
        }
    }

    /// Give every node its result type and reject a colour where a single
    /// value is needed. Also list what stops the result tiling.
    mutating func typeCheck() throws {
        for k in nodes.indices {
            let node = nodes[k], spec = node.kind.spec
            for (input, arg) in zip(spec.inputs, node.args) {
                if case .scalarField = input.input, isColour(arg), case .node(let i) = arg {
                    throw TextureGraphError("node \"\(node.name)\" (\(node.kind.rawValue)) input \"\(input.name)\" needs a single value but \"\(nodes[i].name)\" gives a colour. Use a channel node to pick one")
                }
            }
            switch node.kind.result {
            case .scalar: nodes[k].colour = false
            case .colour: nodes[k].colour = true
            case .input: nodes[k].colour = isColour(arg(node, "input"))
            case .widest:
                nodes[k].colour = zip(spec.inputs, node.args).contains { input, arg in
                    if case .field = input.input { return isColour(arg) } else { return false }
                }
            }
            if let seam = seam(nodes[k]) { seams.append("\(node.name): \(seam)") }
            if let problem = repeatProblem(node) {
                throw TextureGraphError("node \"\(node.name)\" (\(node.kind.rawValue)): \(problem)")
            }
        }
        for (map, arg) in outputs.sorted(by: { $0.key < $1.key }) {
            let colourMap = map == "color" || map == "emission" || map == "normal"
            if !colourMap, isColour(arg) {
                throw TextureGraphError("outputs.\(map) needs a single value but gets a colour. Use a channel node or a scalar node")
            }
            if map == "normal", !isColour(arg) {
                throw TextureGraphError("outputs.normal needs a colour such as a normal node. Leave it out to derive normals from outputs.height")
            }
        }
    }

    /// Patterns whose rows only repeat for some counts.
    private func repeatProblem(_ node: Node) -> String? {
        switch node.kind {
        case .bricks:
            let rows = Int(arg(node, "count").pairValue.y), bond = arg(node, "bond").word
            if bond == "running", rows % 2 != 0 { return "a running bond needs an even number of rows, got \(rows)" }
            if bond == "third", rows % 3 != 0 { return "a third bond needs a multiple of 3 rows, got \(rows)" }
        case .checker:
            let p = arg(node, "count").pairValue
            if Int(p.x) % 2 != 0 || Int(p.y) % 2 != 0 { return "a checker needs even counts to repeat, got \(Int(p.x)) by \(Int(p.y))" }
        case .weave:
            if arg(node, "pattern").word == "twill", arg(node, "count").whole % 4 != 0 {
                return "twill needs a count that is a multiple of 4, got \(arg(node, "count").whole)"
            }
        default: break
        }
        return nil
    }

    private func seam(_ node: Node) -> String? {
        switch node.kind {
        case .uv: return "uv coordinates do not repeat"
        case .polar: return "polar coordinates do not repeat"
        case .erode: return "erosion drains water off the edges, so it does not repeat"
        case .gradient:
            if case .choice("angular") = arg(node, "shape") { return "an angular gradient does not repeat" }
        case .rotate:
            if case .number(let a) = arg(node, "angle"), a.truncatingRemainder(dividingBy: 90) != 0 {
                return "rotating by \(a) degrees; only multiples of 90 repeat"
            }
        case .scale:
            if case .pair(let p) = arg(node, "by"), p.x != p.x.rounded() || p.y != p.y.rounded() {
                return "scaling by \(p.x), \(p.y); only whole numbers repeat"
            }
        case .rings:
            if case .number(let n) = arg(node, "count"), n != n.rounded() { return "a fractional ring count does not repeat" }
        default: break
        }
        return nil
    }
}
