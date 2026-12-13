import XCTest
@testable import Meridian

/// A straight tube along +Y with a ring every eighth of a metre and a
/// two-joint skeleton whose elbow sits at its middle.
enum RigFixture {
    static func tube(length: Float = 2, radius: Float = 0.2, rings: Int = 17, segments: Int = 12, edits: [PolyEdit] = []) -> ShapeRecipe {
        let spine = (0..<rings).map { V3(0, length * Float($0) / Float(rings - 1), 0) }
        return ShapeRecipe(kind: "sweep", radius: radius, segments: segments, spine: spine, edits: edits)
    }

    static func arm() -> Skeleton {
        Skeleton(joints: [SkeletonJoint(name: "upper"), SkeletonJoint(name: "lower", parent: "upper", position: V3(0, 1, 0), tail: V3(0, 1, 0))])
    }

    /// Weights that blend from `upper` to `lower` across `blend` metres at the elbow.
    static func blended(_ cage: PolyMesh, blend: Float = 0.5) -> [JointWeights] {
        var upper = JointWeights(joint: "upper", vertices: [], weights: [])
        var lower = JointWeights(joint: "lower", vertices: [], weights: [])
        for (v, p) in cage.positions.enumerated() {
            let w = lowerWeight(p, blend: blend)
            if w < 1 { upper.vertices.append(v); upper.weights.append(1 - w) }
            if w > 0 { lower.vertices.append(v); lower.weights.append(w) }
        }
        return [lower, upper]
    }

    static func lowerWeight(_ p: V3, blend: Float = 0.5) -> Float { min(max((p.y - 1) / blend + 0.5, 0), 1) }

    /// A game holding the tube as shape `tube`, the skeleton `rig` and the binding `arm`, drawn by entity `hero`.
    static func game(edits: [PolyEdit] = []) throws -> Game {
        let game = Game(terrain: false)
        try game.modelShape(tube(edits: edits), as: "tube")
        try game.setSkeleton(arm(), named: "rig")
        let cage = try game.cage(ofShape: "tube")
        try game.setBinding(SkinBinding(shape: "tube", skeleton: "rig", vertices: cage.vertexCount, weights: blended(cage)), named: "arm")
        try game.upsert(Entity(id: "hero", mesh: "arm", position: .zero))
        return game
    }

    static func bend(_ model: String = "arm", pitch: Double = 1.2, joint: String = "lower") -> PoseClip {
        PoseClip(model: model, duration: 60, joints: [JointCurves(joint: joint, rotation: (0..<3).map { c in
            Curve(keys: [CurveKey(tick: 0, value: 0, interpolation: .linear),
                         CurveKey(tick: 60, value: c == 1 ? pitch : 0, interpolation: .linear)])
        })])
    }

    /// The posed render vertices of an entity's first drawn part.
    static func posed(_ game: Game, _ id: String = "hero") throws -> [Vertex] {
        let entity = try XCTUnwrap(game.presentedEntity(id))
        return try XCTUnwrap(game.draws(for: entity).first).mesh.vertices
    }
}
