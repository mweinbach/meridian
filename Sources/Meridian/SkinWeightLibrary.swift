import Foundation

/// One cage vertex's influences, strongest first.
public struct VertexWeights: Codable, Sendable, Equatable {
    public var vertex: Int
    public var position: V3
    public var joints: [String]
    public var weights: [Float]
}

extension Game {
    /// Apply weight edits to a binding in order, as one change: if any edit
    /// fails, or the result no longer builds, nothing changes.
    @discardableResult
    public func editWeights(_ key: String, _ edits: [WeightEdit]) throws -> [WeightEdit.Report] {
        guard var binding = assets.rigging.bindings[key], let built = assets.rigging.built[key] else {
            throw ModelingError("No binding named \(key)")
        }
        var table = WeightTable(binding.weights, skeleton: built.skeleton, count: binding.vertices)
        let reports = try edits.enumerated().map { i, edit in
            do { return try table.apply(edit, cage: built.cage, skeleton: built.skeleton) }
            catch { throw ModelingError("Weight edit \(i) (\(edit.kind)): \(error)") }
        }
        binding.weights = table.groups
        try setBinding(binding, named: key)
        return reports
    }

    /// The weights of a binding's cage vertices: those a selector picks, or all.
    public func weights(of key: String, select: PolySelector? = nil) throws -> [VertexWeights] {
        guard let built = assets.rigging.built[key] else { throw ModelingError("No binding named \(key)") }
        let table = WeightTable(built.binding.weights, skeleton: built.skeleton, count: built.binding.vertices)
        let chosen = try select.map { built.cage.converting(try built.cage.select($0), to: .vertex).indices } ?? Array(0..<table.count)
        return chosen.map { v in
            let order = table.joints.indices.filter { table[v, $0] > 0 }
                .sorted { table[v, $0] > table[v, $1] || (table[v, $0] == table[v, $1] && $0 < $1) }
            return VertexWeights(vertex: v, position: built.cage.positions[v], joints: order.map { table.joints[$0] },
                                 weights: order.map { table[v, $0] })
        }
    }

    /// One joint's weight at every cage vertex of a binding, for heat views.
    public func jointWeights(of key: String, joint: String) throws -> [Float] {
        guard let built = assets.rigging.built[key] else { throw ModelingError("No binding named \(key)") }
        _ = try built.skeleton.joint(joint)
        var column = [Float](repeating: 0, count: built.binding.vertices)
        for group in built.binding.weights where group.joint == joint {
            for (v, w) in zip(group.vertices, group.weights) { column[v] = w }
        }
        return column
    }
}
