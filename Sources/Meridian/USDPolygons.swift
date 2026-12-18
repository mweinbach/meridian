import Foundation

/// A polygon-modelled shape as `UsdGeomMesh` n-gons in its entity's frame
/// (one with edits, applied base polygons or another shape as its source):
/// the faces as modelled, per-corner UVs, edge creases and corner sharpness
/// in subdivision levels (Meridian crease × 10, so crease 1 is USD's
/// infinitely sharp 10). As a cage, a stack ending in `subdivide` is written
/// before that step with `catmullClark`, which refines like the engine:
/// sharp boundaries with fixed corners, and UV charts smoothed inside with
/// fixed chart corners. Otherwise faces carry the render's split normals.
struct USDPolygonMesh {
    var points: [V3] = []
    var counts: [Int] = []
    var indices: [Int] = []
    var uvs: [V2] = []
    var normals: [V3]?
    var creases: [(Int, Int, Float)] = []
    var corners: [(Int, Float)] = []
    var levels = 0

    /// Nil unless the entity draws exactly one polygon-edited shape.
    init?(_ e: Entity, draws: [Draw], world: USDAffine, game: Game, cage: Bool) throws {
        guard draws.count == 1, let recipe = game.shapes[e.mesh], recipe.hasPolygons(in: game.shapes),
              game.model(e.mesh) == nil, !USDStageWriter.deforms(e, in: game), let inverse = world.inverse else { return nil }
        // Disabled entries build nothing, so the cage ends before the last enabled one.
        let stack = recipe.edits ?? [], last = stack.lastIndex { !$0.disabled }
        let refined = cage && last.map { stack[$0].kind == "subdivide" } == true
        // Through the scene, so boolean operands, model parts and textures resolve.
        let poly = try game.shapePolygons(e.mesh, upTo: refined ? last : nil)
        let draw = draws[0]
        points = poly.positions.map { V3(inverse.direction(D3(draw.transform($0)))) }
        for f in 0..<poly.faceCount {
            let range = poly.face(f)
            counts.append(range.count)
            for h in range {
                indices.append(poly.corners[h])
                uvs.append(V2(poly.uvs[h].x, 1 - poly.uvs[h].y))
            }
        }
        for edge in 0..<poly.edgeCount where poly.creases[edge] > 0 {
            let (a, b) = poly.edgeVertices(edge)
            creases.append((a, b, min(10, 10 * poly.creases[edge])))
        }
        // Three or more creased edges hold a vertex in place.
        for v in 0..<poly.vertexCount {
            let creased = poly.vertexEdges(v).filter { poly.creases[$0] > 0 }
            guard creased.count >= 3 else { continue }
            let values = creased.map { poly.creases[$0] }
            corners.append((v, values.contains { $0 >= 1 } ? 10 : 10 * values.reduce(0, +) / Float(values.count)))
        }
        if refined, let last { levels = stack[last].count ?? 1 }
        else {
            normals = Self.cornerNormals(poly, smoothing: recipe.smoothing).map { normal in
                let n = D3(draw.transformNormal(normal))
                let local = D3((world.x * n).sum(), (world.y * n).sum(), (world.z * n).sum())
                let size = (local * local).sum().squareRoot()
                return size > 0 && size.isFinite ? V3(local / size) : V3(0, 1, 0)
            }
        }
    }

    /// Corner-angle weighted normals per smooth fan, broken at sharp edges,
    /// part borders and edges bent more than `smoothing`, as rendering does.
    static func cornerNormals(_ p: PolyMesh, smoothing: Float?) -> [V3] {
        let faces = (0..<p.faceCount).map(p.faceNormal)
        var hard = [Bool](repeating: false, count: p.edgeCount)
        for e in 0..<p.edgeCount {
            let h = p.edgeCorners[e], t = p.twins[h]
            guard t >= 0 else { continue }
            let f = p.cornerFaces[h], g = p.cornerFaces[t]
            hard[e] = p.sharp[e] || p.parts[f] != p.parts[g]
                || smoothing.map { acosf(min(1, max(-1, dot(faces[f], faces[g])))) > $0 } == true
        }
        var normals = [V3](repeating: .zero, count: p.cornerCount)
        for v in 0..<p.vertexCount {
            let fan = p.outgoing(v)
            guard !fan.isEmpty else { continue }
            var start = 0
            if p.twins[p.prev(fan[fan.count - 1])] >= 0 {
                for i in fan.indices where hard[p.edges[p.prev(fan[i])]] { start = (i + 1) % fan.count; break }
            }
            var sector: [Int] = [], sum = V3.zero
            func flush() {
                var n = normalized(sum)
                if n == .zero || !n.x.isFinite { n = V3(0, 1, 0) }
                for h in sector { normals[h] = n }
                sector = []
                sum = .zero
            }
            for k in 0..<fan.count {
                let h = fan[(start + k) % fan.count]
                if k > 0 && hard[p.edges[h]] { flush() }
                sector.append(h)
                sum += faces[p.cornerFaces[h]] * p.normalWeight(h)
            }
            flush()
        }
        return normals
    }

    func write(name: String, material: String, out: inout USDText) {
        out.open("def Mesh \(USDNumber.quoted(name)) (\n    prepend apiSchemas = [\"MaterialBindingAPI\"]\n)")
        out.line("uniform bool doubleSided = 1")
        out.line("float3[] extent = \(USDMeshText.extent(points))")
        out.line("int[] faceVertexCounts = [\(counts.map(String.init).joined(separator: ", "))]")
        out.line("int[] faceVertexIndices = [\(indices.map(String.init).joined(separator: ", "))]")
        if !material.isEmpty { out.line("rel material:binding = </World/Materials/\(material)>") }
        if !creases.isEmpty {
            out.line("int[] creaseIndices = [\(creases.map { "\($0.0), \($0.1)" }.joined(separator: ", "))]")
            out.line("int[] creaseLengths = [\(creases.map { _ in "2" }.joined(separator: ", "))]")
            out.line("float[] creaseSharpnesses = [\(creases.map { USDNumber.text($0.2) }.joined(separator: ", "))]")
        }
        if !corners.isEmpty {
            out.line("int[] cornerIndices = [\(corners.map { String($0.0) }.joined(separator: ", "))]")
            out.line("float[] cornerSharpnesses = [\(corners.map { USDNumber.text($0.1) }.joined(separator: ", "))]")
        }
        if let normals {
            out.line("normal3f[] normals = \(USDMeshText.list(normals.map(USDNumber.tuple))) (interpolation = \"faceVarying\")")
        }
        out.line("point3f[] points = \(USDMeshText.list(points.map(USDNumber.tuple)))")
        out.line("texCoord2f[] primvars:st = \(USDMeshText.list(uvs.map(USDNumber.tuple))) (interpolation = \"faceVarying\")")
        if levels > 0 {
            out.line("uniform token faceVaryingLinearInterpolation = \"cornersPlus1\"")
            out.line("uniform token interpolateBoundary = \"edgeAndCorner\"")
            out.line("custom int meridian:subdivisionLevels = \(levels)")
        }
        out.line("uniform token subdivisionScheme = \(levels > 0 ? "\"catmullClark\"" : "\"none\"")")
        out.close()
    }
}
