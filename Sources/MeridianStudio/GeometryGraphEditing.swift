#if os(macOS)
import Foundation
import Meridian
import SwiftUI

extension Editor {
    func createGeometry(_ graph: GeometryGraph, name base: String) {
        guard !playing else { return }
        let key = name(base, asset: true)
        edit("Add \(key)") { game in
            try game.modelShape(ShapeRecipe(geometry: graph), as: key)
            try insert(mesh: key)
        }
    }

    @discardableResult func setGeometry(_ graph: GeometryGraph, for key: String, label: String) -> Bool {
        guard var recipe = game.shapes[key], recipe.geometry != nil else { return false }
        recipe.geometry = graph
        return editShape(key, to: recipe, label: label)
    }

    /// Realise just the node generator. Keep the ordinary modifiers after it.
    @discardableResult func bakeGeometry(_ key: String) -> Bool {
        guard let recipe = game.shapes[key], recipe.geometry != nil else { return false }
        do {
            let polygons = try game.shapePolygons(key, upTo: 0)
            return editShape(key, to: recipe.applying(polygons, through: 0), label: "Bake geometry nodes")
        } catch {
            message = error.localizedDescription
            return false
        }
    }
}

extension GeometryGraph {
    static let evergreenField = GeometryGraph(nodes: [
        "Pine": GeometryNode(.cone, values: ["radius": 0.55, "height": 2.4, "segments": 16]),
        "Root": GeometryNode(.transform, inputs: ["mesh": "Pine"], values: ["y": 1.2]),
        "Sites": GeometryNode(.grid, values: ["columns": 64, "rows": 64, "spacing": 2]),
        "Height": GeometryNode(.randomField, values: ["seed": 601, "low": 0.7, "high": 1.4]),
        "Needles": GeometryNode(.tint, inputs: ["factor": "Height"],
                                values: ["r": 0.36, "g": 0.59, "b": 0.18, "endR": 0.05, "endG": 0.24, "endB": 0.12]),
        "Forest": GeometryNode(.instance, inputs: ["mesh": "Root", "points": "Sites", "size": "Height", "color": "Needles"],
                               values: ["yaw": 3.14, "seed": 72])
    ], output: "Forest")

    static let raisedBlock = GeometryGraph(nodes: [
        "Block": GeometryNode(.box), "Top": GeometryNode(.normal),
        "Lift": GeometryNode(.extrude, inputs: ["mesh": "Block", "selection": "Top"], values: ["amount": 0.35]),
        "Cap": GeometryNode(.setPart, inputs: ["mesh": "Lift", "selection": "Top"])
    ], output: "Cap")

    static let orchard = GeometryGraph(nodes: [
        "Ground": GeometryNode(.plane, values: ["radius": 2.5, "height": 4, "segments": 3]),
        "Sites": GeometryNode(.scatter, inputs: ["mesh": "Ground"], values: ["count": 12, "seed": 93]),
        "Tree": GeometryNode(.group, values: ["value": 0.65], group: "Sapling"),
        "Grove": GeometryNode(.instance, inputs: ["mesh": "Tree", "points": "Sites"],
                              values: ["variation": 0.35, "yaw": 3.14, "seed": 17]),
        "Landscape": GeometryNode(.join, inputs: ["a": "Ground", "b": "Grove"])
    ], output: "Landscape", groups: [
        "Sapling": GeometryGraph(nodes: [
            "Size": GeometryNode(.parameter),
            "Crown": GeometryNode(.cone, inputs: ["height": "Size"], values: ["radius": 0.22, "segments": 6]),
            "Half": GeometryNode(.multiply, inputs: ["a": "Size"], values: ["b": 0.5]),
            "Root": GeometryNode(.transform, inputs: ["mesh": "Crown", "y": "Half"])
        ], output: "Root")
    ])
}

/// Only incomplete edits are local. A valid graph lives in the scene recipe
/// and uses the same history as every other Studio shape edit.
@MainActor final class GeometryGraphEditing: ObservableObject {
    unowned let editor: Editor
    let key: String
    @Published var selected: String?
    @Published var source: String?
    @Published private(set) var scope = ""
    @Published private(set) var draft: GeometryGraph?
    @Published private(set) var problem: String?
    private var baseline: GeometryGraph?

    init(editor: Editor, key: String) {
        self.editor = editor
        self.key = key
        selected = editor.game.shapes[key]?.geometry?.output
    }

    var live: GeometryGraph? { editor.game.shapes[key]?.geometry }
    var graph: GeometryGraph? { draft ?? live }
    var network: GeometryGraph? { scope.isEmpty ? graph : graph?.groups?[scope] }
    var groups: [String] { graph?.groups?.keys.sorted() ?? [] }

    func enter(_ name: String) {
        scope = name
        source = nil
        selected = network?.output
    }

    func discard() {
        draft = nil
        baseline = nil
        problem = nil
        source = nil
        if network == nil { enter("") }
        if let selected, network?.nodes[selected] == nil { self.selected = network?.output }
    }

    func refresh() {
        if let baseline, live != baseline { discard() }
        if network == nil { enter("") }
    }

    func change(_ label: String, _ action: (inout GeometryGraph) -> Void) {
        guard var root = graph, !editor.playing else { return }
        if scope.isEmpty { action(&root) }
        else if var definition = root.groups?[scope] {
            action(&definition)
            root.groups?[scope] = definition
        } else { return }
        save(root, label)
    }

    private func save(_ root: GeometryGraph, _ label: String) {
        if root == live { discard(); return }
        do {
            try root.validate()
            if editor.setGeometry(root, for: key, label: label) {
                discard()
                return
            }
            problem = editor.message ?? "Cannot rebuild this shape right now."
        } catch { problem = error.localizedDescription }
        baseline = live
        draft = root
    }

    func update(_ name: String, _ edit: (inout GeometryNode) -> Void) {
        change("Edit \(name)") { graph in
            guard var node = graph.nodes[name] else { return }
            edit(&node)
            graph.nodes[name] = node
        }
    }

    func connect(_ from: String?, to name: String, port: String) {
        source = nil
        update(name) { $0.inputs[port] = from }
    }

    func output(_ name: String) {
        change("Set geometry output") { $0.output = name }
    }

    private func nextName(_ base: String, in names: Set<String>) -> String {
        var next = base, suffix = 2
        while names.contains(next) { next = "\(base) \(suffix)"; suffix += 1 }
        return next
    }

    func add(_ kind: GeometryKind, group: String? = nil) {
        guard let net = network else { return }
        let name = nextName(group ?? kind.rawValue, in: Set(net.nodes.keys))
        var node = GeometryNode(kind, selector: kind == .selection ? .all(.face) : nil, group: group)
        let previous = selected ?? net.output
        let wantsMesh = kind == .group ? graph?.groups?[group ?? ""]?.nodes.values.contains { $0.kind == .input } == true
            : kind.ports.contains { $0.name == "mesh" }
        let mesh = net.nodes[previous]?.kind.output == .mesh ? previous : net.output
        if wantsMesh { node.inputs["mesh"] = mesh }
        if kind == .join {
            node.inputs["a"] = net.output
            if mesh != net.output { node.inputs["b"] = mesh }
        }
        if kind == .instance, net.nodes[previous]?.kind.output == .points { node.inputs["points"] = previous }
        change("Add \(name)") { network in
            network.nodes[name] = node
            if wantsMesh && kind.output == .mesh && mesh == network.output { network.output = name }
        }
        selected = name
    }

    func remove(_ name: String) {
        change("Delete \(name)") { net in
            let previous = net.nodes.removeValue(forKey: name)
            for key in net.nodes.keys.sorted() {
                let wires = net.nodes[key]!.inputs
                net.nodes[key]?.inputs = wires.filter { $0.value != name }
            }
            if net.output == name { net.output = previous?.inputs["mesh"] ?? previous?.inputs["a"] ?? "" }
        }
        selected = network?.output
        source = nil
    }

    func rename(_ name: String, to replacement: String) {
        guard let net = network, name != replacement, net.nodes[replacement] == nil, !replacement.isEmpty else { return }
        change("Rename \(name)") { graph in
            let renamed = graph.nodes.removeValue(forKey: name)
            graph.nodes[replacement] = renamed
            for key in graph.nodes.keys.sorted() {
                let old = graph.nodes[key]!.inputs
                graph.nodes[key]?.inputs = old.mapValues { $0 == name ? replacement : $0 }
            }
            if graph.output == name { graph.output = replacement }
        }
        source = nil
        selected = replacement
    }

    func makeGroup() {
        guard var root = graph else { return }
        let name = nextName("Group", in: Set(groups))
        var definitions = root.groups ?? [:]
        definitions[name] = GeometryGraph(nodes: [
            "Source": GeometryNode(.input), "Value": GeometryNode(.parameter),
            "Raise": GeometryNode(.transform, inputs: ["mesh": "Source", "y": "Value"])
        ], output: "Raise")
        root.groups = definitions
        save(root, "Create \(name)")
        enter(name)
    }

    func removeGroup() {
        guard !scope.isEmpty, var root = graph else { return }
        root.groups?[scope] = nil
        if root.groups?.isEmpty == true { root.groups = nil }
        let name = scope
        enter("")
        save(root, "Delete \(name)")
    }
}
#endif
