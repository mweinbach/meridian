@testable import Meridian

/// Models the texture layout tests judge layouts on: a bevelled crate, a mug with a
/// handle, a character-like form of several shells and a long bent pipe.
enum UVTestModels {
    static func crate() throws -> PolyMesh {
        try ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [PolyEdit(kind: "bevel", amount: 0.06, count: 2)]).polygons()
    }

    static func mug() throws -> PolyMesh {
        let profile: [V2] = [V2(0, 0), V2(0.4, 0), V2(0.42, 0.04), V2(0.42, 0.9), V2(0.38, 0.9), V2(0.38, 0.06), V2(0, 0.06)]
        let cup = try ShapeRecipe(kind: "lathe", segments: 32, profile: profile).polygons()
        let spine: [V3] = [V3(0.4, 0.75, 0), V3(0.56, 0.72, 0), V3(0.64, 0.55, 0), V3(0.6, 0.32, 0), V3(0.4, 0.22, 0)]
        let handle = try ShapeRecipe(kind: "sweep", radius: 0.045, segments: 12, spine: spine).polygons()
        return try joined([cup, handle])
    }

    static func character() throws -> PolyMesh {
        func moved(_ shape: PolyMesh, _ offset: V3, _ rotation: V3 = .zero) throws -> PolyMesh {
            try shape.applying([PolyEdit(kind: "transform", offset: offset, rotation: rotation)])
        }
        let head = try ShapeRecipe(kind: "sphere", radius: 0.14, segments: 20).polygons()
        let torso = try ShapeRecipe(kind: "capsule", radius: 0.2, height: 0.7, segments: 20).polygons()
        let limb = try ShapeRecipe(kind: "capsule", radius: 0.06, height: 0.6, segments: 12).polygons()
        let leg = try ShapeRecipe(kind: "capsule", radius: 0.08, height: 0.8, segments: 12).polygons()
        return try joined([
            try moved(head, V3(0, 1.65, 0)), try moved(torso, V3(0, 1.1, 0)),
            try moved(limb, V3(-0.36, 1.2, 0), V3(0, 0, 0.5)), try moved(limb, V3(0.36, 1.2, 0), V3(0, 0, -0.5)),
            try moved(leg, V3(-0.12, 0.42, 0)), try moved(leg, V3(0.12, 0.42, 0)),
        ])
    }

    static func pipe() throws -> PolyMesh {
        var spine: [V3] = []
        for i in 0...40 {
            let t = Float(i) / 40
            spine.append(V3(t * 6, 0.4 * sin(t * 9), 0.3 * cos(t * 5)))
        }
        return try ShapeRecipe(kind: "sweep", radius: 0.08, segments: 16, spine: spine).polygons()
    }

    static func all() throws -> [(String, PolyMesh)] {
        [("crate", try crate()), ("mug", try mug()), ("character", try character()), ("pipe", try pipe())]
    }

    /// Several meshes as the shells of one.
    static func joined(_ meshes: [PolyMesh]) throws -> PolyMesh {
        var builder = PolyBuilder(positions: [])
        for mesh in meshes {
            let base = builder.positions.count
            builder.positions += mesh.positions
            for e in 0..<mesh.edgeCount where mesh.creases[e] != 0 || mesh.sharp[e] || mesh.seams[e] {
                let (a, b) = mesh.edgeVertices(e)
                builder.flags[EdgeKey(a + base, b + base)] = mesh.edgeFlags(e)
            }
            for f in 0..<mesh.faceCount {
                builder.face(mesh.face(f).map { mesh.corners[$0] + base }, mesh.face(f).map { mesh.uvs[$0] }, part: mesh.parts[f])
            }
        }
        return try builder.build()
    }
}
