import Foundation
import Meridian

extension Catalog {
    static let modifierCommands: [String: Operation] = [
        "shapeRename": Operation("Rename a shape. Shapes that read it as a boolean operand and entities that draw or vibrate with it follow the new name. Nothing changes on failure.",
                                 required: ["name", "to"], ["name": "shape key", "to": "new key, not used by any asset"]),
        "shapeRemove": Operation("Delete a shape. Refuses while another shape or an entity uses it, naming them.",
                                 required: ["name"], ["name": "shape key"]),
        "shapeDependencies": Operation("What a shape reads (source, boolean operands, displacement textures), and the shapes and entities that would change with it, in build order.",
                                       required: ["name"], ["name": "shape key"]),
        "shapeModifiers": Operation("List polygon stack kinds with their fields and modes. The modifier kinds (boolean, decimate, repair, unwrap, limitedDissolve, spin, extrudeAlong, deform, displace, quadRemesh, voxelRemesh) and the mirror, array and solidify extensions are described field by field.",
                                    ["kind": "optional edit kind to describe alone"]),
    ]
}

extension AgentSession {
    func modifierCommand(_ operation: String, _ a: Arguments) throws -> any Encodable {
        do {
            switch operation {
            case "shapeRename":
                let name = try a.string("name"), to = try a.string("to")
                _ = try editedShape(name)
                guard game.shapes[to] == nil else { throw Fault("A shape named \(to) already exists") }
                try checkKey(to, kind: "shape")
                try game.renameShape(name, to: to)
                return changed(["name": to, "renamed": name])
            case "shapeRemove":
                let name = try a.string("name")
                _ = try editedShape(name)
                try game.removeShape(name)
                return changed(["removed": name])
            case "shapeDependencies":
                struct Report: Encodable {
                    let name: String
                    let reads: [String]
                    let readBy: [String]
                    let entities: [String]
                }
                let name = try a.string("name"), recipe = try editedShape(name)
                let readers = game.shapeDependants(of: name)
                return Report(name: name, reads: recipe.dependencies, readBy: readers,
                              entities: ([name] + readers).flatMap(game.meshUsers(of:)).sorted())
            default:
                struct Kind: Encodable {
                    let kind: String
                    let modifier: Bool
                    let fields: [String: String]?
                    let modes: [String]?
                }
                let only = try a.optionalString("kind")
                if let only, !PolyEdit.kinds.contains(only) { throw Fault("Unknown edit kind \(only). Kinds: " + PolyEdit.kinds.joined(separator: ", ")) }
                return PolyEdit.kinds.filter { only == nil || $0 == only }.map {
                    Kind(kind: $0, modifier: PolyEdit.modifierKinds.contains($0), fields: PolyEdit.modifierParameters[$0], modes: PolyEdit.editModes[$0])
                }
            }
        } catch let error as ModelingError { throw Fault(error.description) }
    }

    /// Seam edges for `unwrapMesh` chosen by an edge selector on the part's
    /// welded polygons, as pairs of the part's own vertex indices.
    func selectedSeams(_ a: Arguments, mesh: Mesh) throws -> [SIMD2<UInt32>] {
        guard let selector: PolySelector = try a.patch("seamSelect", nil) else { return [] }
        let poly = try PolyMesh(mesh)
        let picked = try poly.select(selector)
        guard picked.element == .edge else { throw Fault("seamSelect must select edges") }
        func key(_ p: V3) -> SIMD3<UInt32> { SIMD3((p.x + 0).bitPattern, (p.y + 0).bitPattern, (p.z + 0).bitPattern) }
        var first: [SIMD3<UInt32>: UInt32] = [:]
        for (i, v) in mesh.vertices.enumerated().reversed() { first[key(v.position)] = UInt32(i) }
        return try picked.indices.map { e in
            let ends = poly.edgeVertices(e)
            guard let x = first[key(poly.positions[ends.0])], let y = first[key(poly.positions[ends.1])] else {
                throw Fault("seamSelect edge \(e) does not lie on the part's vertices")
            }
            return SIMD2(x, y)
        }
    }
}
