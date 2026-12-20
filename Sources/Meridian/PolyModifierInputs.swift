import Foundation

/// The other assets a stack reads: boolean operands as polygon meshes and
/// displacement textures. `Game` resolves them from the scene; Swift callers
/// can fill them in directly.
public struct PolyModifierInputs: Sendable {
    /// Keyed by `PolyModifierInputs.key(operand, part)`.
    public var operands: [String: PolyMesh]
    public var textures: [String: Texture2D]
    /// Font assets that text shapes read.
    public var fonts: [String: FontFile] = [:]
    /// The surface a retopology cage is drawn on, when the shape names one.
    public var retopology: RetopologyContext?
    /// Multiresolution sculpts that `multires` stack entries read.
    public var multires: [String: MultiresSculpt] = [:]
    /// Named curve shapes that `extrudeAlongPath` stack entries read.
    public var curves: [String: CurveShape] = [:]
    /// When true, `multires` stack entries evaluate at `renderLevel` instead of `level`.
    public var forRender = false

    public init(operands: [String: PolyMesh] = [:], textures: [String: Texture2D] = [:]) {
        self.operands = operands
        self.textures = textures
    }

    /// `name`, or `name#part` when a model part is chosen.
    public static func key(_ name: String, _ part: ModelPartReference?) -> String {
        switch part {
        case nil: name
        case .index(let i)?: "\(name)#\(i)"
        case .name(let s)?: "\(name)#\"\(s)\""
        }
    }

    func operand(_ edit: PolyEdit) throws -> PolyMesh {
        let name = edit.modifier.operand ?? ""
        guard let mesh = operands[Self.key(name, edit.modifier.operandPart)] else {
            throw ModelingError("Operand \(name) is not resolved; build the shape through Game, or pass it in PolyModifierInputs")
        }
        return mesh
    }

    /// A whole asset read by name, such as an array cap.
    func operand(named name: String) throws -> PolyMesh {
        guard let mesh = operands[Self.key(name, nil)] else {
            throw ModelingError("Operand \(name) is not resolved; build the shape through Game, or pass it in PolyModifierInputs")
        }
        return mesh
    }

    func texture(_ edit: PolyEdit) throws -> Texture2D {
        let name = edit.modifier.texture ?? ""
        guard let map = textures[name] else { throw ModelingError("Texture \(name) is not resolved") }
        return map
    }
}

/// An asset a stack edit reads.
public struct ShapeReference: Hashable, Sendable {
    public enum Kind: String, Sendable { case operand, texture, multires, curve }
    public let kind: Kind
    public let name: String
    public let part: ModelPartReference?
    /// Index of the first edit that reads it.
    public let edit: Int
}


public extension ShapeRecipe {
    /// Boolean and shrinkwrap operands, array caps and displacement textures, in stack order, each once.
    /// A retopology target comes first, with edit -1.
    var references: [ShapeReference] {
        var result: [ShapeReference] = [], seen = Set<String>()
        if let target = retopology {
            seen.insert("o" + PolyModifierInputs.key(target.target, target.part))
            result.append(ShapeReference(kind: .operand, name: target.target, part: target.part, edit: -1))
        }
        for (i, edit) in (edits ?? []).enumerated() {
            if let name = edit.modifier.operand {
                let key = "o" + PolyModifierInputs.key(name, edit.modifier.operandPart)
                if seen.insert(key).inserted { result.append(ShapeReference(kind: .operand, name: name, part: edit.modifier.operandPart, edit: i)) }
            }
            for name in [edit.modifier.startCap, edit.modifier.endCap].compactMap({ $0 }) where seen.insert("o" + name).inserted {
                result.append(ShapeReference(kind: .operand, name: name, part: nil, edit: i))
            }
            if edit.kind == "displace", let name = edit.modifier.texture, seen.insert("t" + name).inserted {
                result.append(ShapeReference(kind: .texture, name: name, part: nil, edit: i))
            }
            if edit.kind == "multires", let name = edit.modifier.sculpt, seen.insert("m" + name).inserted {
                result.append(ShapeReference(kind: .multires, name: name, part: nil, edit: i))
            }
            if edit.kind == "extrudeAlongPath", let name = edit.modifier.curve, seen.insert("c" + name).inserted {
                result.append(ShapeReference(kind: .curve, name: name, part: nil, edit: i))
            }
        }
        return result
    }

    /// Every asset key the recipe reads: its source and its references.
    var dependencies: [String] {
        Array(Set((source.map { [$0] } ?? []) + references.map(\.name) + (text?.font.map { [$0] } ?? []) + (text?.fallback ?? []))).sorted()
    }

    /// A copy whose references to `old` read `name` instead.
    func renamingReferences(_ old: String, to name: String) -> ShapeRecipe {
        var copy = self
        if copy.source == old { copy.source = name }
        if copy.text?.font == old { copy.text?.font = name }
        if let fallback = copy.text?.fallback { copy.text?.fallback = fallback.map { $0 == old ? name : $0 } }
        if copy.retopology?.target == old { copy.retopology?.target = name }
        copy.edits = edits?.map { edit in
            var edit = edit
            if edit.modifier.operand == old { edit.modifier.operand = name }
            if edit.modifier.texture == old { edit.modifier.texture = name }
            if edit.modifier.startCap == old { edit.modifier.startCap = name }
            if edit.modifier.endCap == old { edit.modifier.endCap = name }
            if edit.modifier.sculpt == old { edit.modifier.sculpt = name }
            if edit.modifier.curve == old { edit.modifier.curve = name }
            return edit
        }
        return copy
    }
}

/// Build order of shapes that read one another.
public enum ShapeDependencies {
    /// Shapes in an order where every source or operand shape precedes its readers;
    /// ties go by name. A cycle is an error naming its members in order.
    public static func order(_ shapes: [String: ShapeRecipe]) throws -> [String] {
        var readers: [String: [String]] = [:], pending: [String: Int] = [:]
        for name in shapes.keys.sorted() {
            let needs = shapes[name]!.dependencies.filter { shapes[$0] != nil }
            pending[name] = needs.count
            for need in needs { readers[need, default: []].append(name) }
        }
        var ready = pending.filter { $0.value == 0 }.map(\.key).sorted(by: >), order: [String] = []
        while let name = ready.popLast() {
            order.append(name)
            for reader in readers[name] ?? [] {
                pending[reader]! -= 1
                if pending[reader] == 0 {
                    ready.append(reader)
                    ready.sort(by: >)
                }
            }
        }
        if order.count < shapes.count {
            let stuck = shapes.keys.filter { pending[$0]! > 0 }.sorted()
            if let cycle = cycle(from: stuck[0], in: shapes) { throw ModelingError(describe(cycle)) }
            throw ModelingError("Shapes \(stuck.joined(separator: ", ")) depend on a cycle")
        }
        return order
    }

    /// The first cycle through shape sources and operands reachable from `start`, as a closed path.
    public static func cycle(from start: String, in shapes: [String: ShapeRecipe]) -> [String]? {
        var path: [String] = [], onPath = Set<String>(), done = Set<String>()
        func visit(_ name: String) -> [String]? {
            if onPath.contains(name) { return Array(path[path.firstIndex(of: name)!...]) + [name] }
            guard !done.contains(name), let recipe = shapes[name] else { return nil }
            path.append(name)
            onPath.insert(name)
            for next in recipe.dependencies where shapes[next] != nil {
                if let found = visit(next) { return found }
            }
            path.removeLast()
            onPath.remove(name)
            done.insert(name)
            return nil
        }
        return visit(start)
    }

    public static func describe(_ cycle: [String]) -> String {
        cycle.count == 2 ? "Shape \(cycle[0]) reads itself"
            : "Shapes form a dependency cycle: \(cycle.joined(separator: " → "))"
    }

    /// Shapes that read `key`, directly or through other shapes, in build order.
    public static func dependants(of key: String, in shapes: [String: ShapeRecipe]) -> [String] {
        var found = Set<String>(), frontier = [key]
        while let next = frontier.popLast() {
            for (name, recipe) in shapes where !found.contains(name) && recipe.dependencies.contains(next) {
                found.insert(name)
                frontier.append(name)
            }
        }
        let order = (try? Self.order(shapes)) ?? shapes.keys.sorted()
        return order.filter(found.contains)
    }
}
