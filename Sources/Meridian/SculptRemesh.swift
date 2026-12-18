import Foundation

extension Sculpt {
    /// What `voxelRemeshed` would make, without making it: the voxel size it
    /// settles on and the vertices and faces to expect.
    public func voxelRemeshPlan(_ options: VoxelRemeshOptions = .init()) throws -> VoxelRemeshPlan {
        try PolyMesh.voxelRemeshPlan([mesh()], options)
    }

    /// The surface rebuilt as one even, closed skin of quads, for when
    /// sculpting has stretched the faces. The mask and the face groups come
    /// across from the nearest point of the old surface: a vertex takes the
    /// mask blended over the triangle there, a face the group of the face
    /// under its center. Parts, UVs and the saved form the `restore` brush
    /// returns to do not carry over; the new surface is its own saved form.
    /// Returns the voxel size used with the sculpt. A sculpt of any size
    /// goes in; the result has at most 1,048,576 quads.
    public func voxelRemeshed(_ options: VoxelRemeshOptions = .init()) throws -> (sculpt: Sculpt, size: Float) {
        let result = try PolyMesh.voxelRemeshed([mesh()], options)
        var made = try Sculpt.build(result.mesh).sculpt
        let old = self, source = view, target = made.view
        let masks = formParallelMap(made.pageCount, threads: SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount) { p -> [Float] in
            target.range(p).map { v -> Float in
                guard let hit = old.closest(to: target.position(v)) else { return 0 }
                let c = hit.vertices, w = hit.weights
                let mask = source.vertex(Int(c.x)).w * w.x + source.vertex(Int(c.y)).w * w.y + source.vertex(Int(c.z)).w * w.z
                return min(1, max(0, mask))
            }
        }
        _ = made.rewrite { v, old in V4(old.xyz, masks[v >> 8][v & 255]) }
        let groups = groups
        if groups.elements().contains(where: { $0 != 0 }) {
            let faces = made.groups
            let found = formParallelMap(faces.pages.count, threads: SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount) { p -> [Int32] in
                faces.range(p).map { f -> Int32 in
                    let c = target.faces[f]
                    var center = target.position(Int(c.x)) + target.position(Int(c.y)) + target.position(Int(c.z))
                    if c.w >= 0 { center += target.position(Int(c.w)) }
                    center /= c.w >= 0 ? 4 : 3
                    guard let hit = old.closest(to: center) else { return 0 }
                    return groups[hit.face]
                }
            }
            _ = made.regroup { f, _ in found[f >> 8][f & 255] }
        }
        return (made, result.size)
    }
}
