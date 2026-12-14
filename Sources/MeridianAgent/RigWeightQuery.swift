import Foundation
import Meridian

private struct WeightListing: Encodable {
    let binding: String
    let vertices: Int
    let matched: Int
    let joints: [JointTotal]
    let entries: [WeightEntry]
}

/// A cage vertex's weights, with its world position on an entity when one was asked for.
private struct WeightEntry: Encodable {
    let vertex: Int
    let position: V3
    let joints: [String]
    let weights: [Float]
    let posed: D3?
}

extension AgentSession {
    /// `weights`: a binding's cage weights, and where an entity's pose puts the listed vertices.
    func rigWeights(_ a: Arguments) throws -> any Encodable {
        let key = try a.string("binding"), limit = try a.integer("limit", default: 64)
        guard (0...4096).contains(limit) else { throw Fault("limit must be within 0...4096") }
        guard let binding = game.bindings[key] else { throw Fault("No binding named \(key)", code: "notFound") }
        let selector: PolySelector? = try a.patch("select", nil)
        let entries = try game.weights(of: key, select: selector)
        var posed: [D3]?
        if let id = try a.optionalString("entity") {
            guard game.entities[id]?.mesh == key else { throw Fault("\(id) does not draw binding \(key)") }
            let tick = a.fields["tick"] == nil ? nil : try a.integer("tick", default: 0)
            posed = try game.posedCage(of: id, sequence: a.optionalString("sequence"), tick: tick)
        } else if a.fields["sequence"] != nil || a.fields["tick"] != nil || a.fields["expect"] != nil {
            throw Fault("sequence, tick and expect need an entity")
        }
        // A script's check on deformation: one vertex, where the pose should put it.
        if a.fields["expect"] != nil, let posed {
            guard entries.count == 1, let entry = entries.first else { throw Fault("expect needs a selection of exactly one vertex, not \(entries.count)") }
            let expected: D3 = try a.vector("expect", default: D3.zero), tolerance = try a.double("tolerance", default: 1e-3, in: 0...1000)
            let found = posed[entry.vertex], gap = found - expected, miss = (gap * gap).sum().squareRoot()
            guard miss <= tolerance else {
                throw Fault("Assertion failed: vertex \(entry.vertex) is posed at [\(found.x), \(found.y), \(found.z)], \(miss) m from expect",
                            code: "assertionFailed")
            }
        } else if a.fields["tolerance"] != nil {
            throw Fault("tolerance needs expect")
        }
        return WeightListing(binding: key, vertices: binding.vertices, matched: entries.count, joints: rigTotals(binding),
                             entries: entries.prefix(limit).map {
            WeightEntry(vertex: $0.vertex, position: $0.position, joints: $0.joints, weights: $0.weights, posed: posed?[$0.vertex])
        })
    }
}
