import Foundation

extension GeometryGraph {
    /// Validate every node, including unused branches, before allocating any polygons.
    /// A group may call another definition in the top-level library.
    public func validate() throws {
        let library = groups ?? [:]
        guard library.count <= 16, nodes.count + library.values.reduce(0, { $0 + $1.nodes.count }) <= Self.maximumNodes else {
            throw ModelingError("Geometry graph exceeds 16 groups or \(Self.maximumNodes) nodes")
        }
        var active = Set<String>(), done = Set<String>()
        func checkGroup(_ key: String) throws {
            if done.contains(key) { return }
            guard active.insert(key).inserted else { throw ModelingError("Recursive geometry group cycle at \(key)") }
            guard let group = library[key], Self.validName(key), group.groups == nil else {
                throw ModelingError("Geometry groups need a name and share the top-level group library")
            }
            try group.checkNodes(library, root: false)
            for child in group.nodes.values.compactMap(\.group).sorted() { try checkGroup(child) }
            done.insert(key)
            active.remove(key)
        }
        for key in library.keys.sorted() { try checkGroup(key) }
        try checkNodes(library, root: true)
    }

    private static func validName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= 96
    }

    private func checkNodes(_ library: [String: GeometryGraph], root: Bool) throws {
        guard nodes[output]?.kind.output == .mesh else { throw ModelingError("Geometry output '\(output)' must name a mesh node") }
        var visited = Set<String>(), path = Set<String>()
        func visit(_ key: String) throws {
            if visited.contains(key) { return }
            guard path.insert(key).inserted else { throw ModelingError("Geometry connection cycle at '\(key)'") }
            guard Self.validName(key), let node = nodes[key] else { throw ModelingError("Invalid geometry node name '\(key)'") }
            let ports = node.kind.ports
            func error(_ reason: String) -> ModelingError { ModelingError("Geometry node '\(key)': \(reason)") }
            if let p = node.position, abs(p.x) > 100_000 || abs(p.y) > 100_000 || !p.x.isFinite || !p.y.isFinite {
                throw error("invalid canvas position")
            }
            if root && (node.kind == .input || node.kind == .parameter) { throw error("group inputs belong inside a group") }
            if node.kind == .group {
                guard let name = node.group, let target = library[name] else { throw error("missing group '\(node.group ?? "")'") }
                let takesMesh = target.nodes.values.contains { $0.kind == .input }
                guard takesMesh == (node.inputs["mesh"] != nil) else {
                    throw error(takesMesh ? "group \(name) needs a mesh" : "group \(name) has no mesh input")
                }
            } else if node.group != nil { throw error("only a group call names a group") }
            guard (node.kind == .selection) == (node.selector != nil) else { throw error("only selection needs a selector") }
            try node.selector?.validate()
            for name in node.values.keys.sorted() {
                guard let port = ports.first(where: { $0.name == name && $0.type == .number }) else {
                    throw error("unknown numeric parameter '\(name)'")
                }
                do { try port.check(node.values[name]!) } catch let problem { throw error("\(problem)") }
            }
            for name in node.inputs.keys.sorted() {
                guard let port = ports.first(where: { $0.name == name }) else { throw error("unknown input '\(name)'") }
                let source = node.inputs[name]!
                guard let from = nodes[source] else { throw error("\(name) reads missing node '\(source)'") }
                guard from.kind.output == port.type else {
                    throw error("\(name) needs \(port.type.rawValue), '\(source)' produces \(from.kind.output.rawValue)")
                }
                try visit(source)
            }
            for port in ports where port.required && node.inputs[port.name] == nil { throw error("missing input '\(port.name)'") }
            path.remove(key)
            visited.insert(key)
        }
        for key in nodes.keys.sorted() { try visit(key) }
    }
}
