import Foundation

extension PolyMesh {
    /// Combine with the operand by the exact triangle boolean, then bring the
    /// polygons back: every result triangle remembers its source face, so the
    /// pieces of one face merge into an n-gon again (`merge`, default true)
    /// and points the cut left on straight edges drop out. Parts, UVs, sharp
    /// flags, crease weights and marked seams carry over onto surviving and
    /// split edges; the cut line itself is sharp. Faces from the operand keep
    /// its parts, or take `part`.
    func boolean(_ edit: PolyEdit, inputs: PolyModifierInputs) throws -> PolyMesh {
        guard let operation = MeshBooleanOperation(rawValue: edit.mode ?? "difference") else { throw ModelingError("Unknown boolean mode") }
        let other = try inputs.operand(edit).placed(offset: edit.offset, rotation: edit.rotation, scale: edit.scale)
        let first = try trianglesIgnoringParts(scaleInvariant: true), second = try other.trianglesIgnoringParts(scaleInvariant: true)
        let result: MeshBooleanResult
        do { result = try first.boolean(operation, with: second) }
        catch {
            let name = edit.modifier.operand ?? ""
            throw ModelingError("\(error)".replacingOccurrences(of: "The first boolean operand", with: "This shape")
                .replacingOccurrences(of: "The second boolean operand", with: "Operand \(name)"))
        }
        guard !result.mesh.indices.isEmpty else {
            throw ModelingError(operation == .intersection ? "The shape and operand \(edit.modifier.operand ?? "") do not overlap"
                                : "The result is empty: operand \(edit.modifier.operand ?? "") covers the shape")
        }
        let faceA = triangleFaces(), faceB = other.triangleFaces()
        let flagsA = triangleEdgeFlags(scaleInvariant: true), flagsB = other.triangleEdgeFlags(scaleInvariant: true)
        let count = result.operand.count
        var group = [Int](repeating: 0, count: count), part = group
        for t in 0..<count {
            let s = Int(result.sourceTriangle[t])
            if result.operand[t] == 0 {
                group[t] = faceA[s]
                part[t] = parts[faceA[s]]
            } else {
                group[t] = faceCount + faceB[s]
                part[t] = edit.part ?? other.parts[faceB[s]]
            }
        }
        let welded = try Self.welding(result.mesh, parts: part, sharpFromNormals: false)
        let w = welded.mesh
        var sharp = [Bool](repeating: false, count: w.edgeCount)
        var creases = [Float](repeating: 0, count: w.edgeCount)
        var seams = [Bool](repeating: false, count: w.edgeCount)
        for f in 0..<w.faceCount {
            let t = welded.triangle[f], op = result.operand[t], src = Int(result.sourceTriangle[t]) * 3
            for j in 0..<3 {
                let h = 3 * f + j, e = w.edges[h]
                let se = Int(result.sourceEdge[3 * t + j])
                if se < 3 {
                    let flag = op == 0 ? flagsA[src + se] : flagsB[src + se]
                    if flag.sharp { sharp[e] = true }
                    if flag.crease > creases[e] { creases[e] = flag.crease }
                    if flag.seam { seams[e] = true }
                }
                let twin = w.twins[h]
                if twin >= 0, op != result.operand[welded.triangle[w.cornerFaces[twin]]] {
                    sharp[e] = true
                }
            }
        }
        let marked = PolyMesh(positions: w.positions, faceStart: w.faceStart, corners: w.corners, uvs: w.uvs, parts: w.parts,
                              creases: creases, sharp: sharp, seams: seams, twins: w.twins, cornerFaces: w.cornerFaces,
                              edges: w.edges, edgeCorners: w.edgeCorners, vertexCorners: w.vertexCorners)
        guard edit.modifier.merge != false else { return marked }
        // Only points the cut made may drop out; the inputs' own vertices stay.
        var original = Set<SIMD3<UInt32>>()
        for p in positions + other.positions { original.insert(SIMD3((p.x + 0).bitPattern, (p.y + 0).bitPattern, (p.z + 0).bitPattern)) }
        func removable(_ mesh: PolyMesh) -> [Bool] {
            mesh.positions.map { !original.contains(SIMD3(($0.x + 0).bitPattern, ($0.y + 0).bitPattern, ($0.z + 0).bitPattern)) }
        }
        let folded = try marked.collapsingStraightPoints(welded.triangle.map { group[$0] }, removable: removable(marked))
        return try folded.mesh.mergingGroups(folded.group, removable: removable(folded.mesh))
    }
}
