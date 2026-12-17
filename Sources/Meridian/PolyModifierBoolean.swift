import Foundation

extension PolyMesh {
    /// Combine with the operand by the exact triangle boolean, then bring the
    /// polygons back: every result triangle remembers its source face, so the
    /// pieces of one face merge into an n-gon again (`merge`, default true)
    /// and points the cut left on straight edges drop out. Parts, UVs and
    /// sharp edges carry over; the cut itself is a sharp edge. Faces from the
    /// operand keep its parts, or take `part`.
    func boolean(_ edit: PolyEdit, inputs: PolyModifierInputs) throws -> PolyMesh {
        guard let operation = MeshBooleanOperation(rawValue: edit.mode ?? "difference") else { throw ModelingError("Unknown boolean mode") }
        let other = try inputs.operand(edit).placed(offset: edit.offset, rotation: edit.rotation, scale: edit.scale)
        let first = try trianglesIgnoringParts(), second = try other.trianglesIgnoringParts()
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
        let welded = try Self.welding(result.mesh, parts: part)
        guard edit.modifier.merge != false else { return welded.mesh }
        // Only points the cut made may drop out; the inputs' own vertices stay.
        var original = Set<SIMD3<UInt32>>()
        for p in positions + other.positions { original.insert(SIMD3((p.x + 0).bitPattern, (p.y + 0).bitPattern, (p.z + 0).bitPattern)) }
        func removable(_ mesh: PolyMesh) -> [Bool] {
            mesh.positions.map { !original.contains(SIMD3(($0.x + 0).bitPattern, ($0.y + 0).bitPattern, ($0.z + 0).bitPattern)) }
        }
        let folded = try welded.mesh.collapsingStraightPoints(welded.triangle.map { group[$0] }, removable: removable(welded.mesh))
        return try folded.mesh.mergingGroups(folded.group, removable: removable(folded.mesh))
    }
}
