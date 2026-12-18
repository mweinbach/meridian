import Foundation

extension PolyEdit {
    /// The remesh a `voxelRemesh` entry asks for, on every core: the result does not depend on it.
    var voxelRemeshOptions: VoxelRemeshOptions {
        VoxelRemeshOptions(size: modifier.size, resolution: modifier.resolution, faces: count, sharpAngle: angle,
                           project: modifier.project ?? 0, smooth: modifier.smooth ?? 0, adaptivity: modifier.adaptivity ?? 0,
                           symmetry: axis, shell: modifier.shell, threads: min(64, max(1, ProcessInfo.processInfo.activeProcessorCount)))
    }

    func validateVoxelRemesh() throws {
        guard select == nil else { throw ModelingError("voxelRemesh rebuilds the whole mesh and takes no select") }
        guard mode == nil else { throw ModelingError("voxelRemesh has no modes") }
        try voxelRemeshOptions.validate()
    }
}

extension PolyMesh {
    /// The `voxelRemesh` stack entry: a new even quad skin, with parts, UVs,
    /// sharp edges and creases carried from this mesh unless `transfer` is false.
    func voxelRemeshing(_ edit: PolyEdit) throws -> PolyMesh {
        let options = edit.voxelRemeshOptions
        let transfer = edit.modifier.transfer ?? true ? AttributeTransferOptions(threads: options.threads) : nil
        let result = try voxelRemeshed(options, transfer: transfer)
        return result.transfer?.mesh ?? result.remesh.mesh
    }
}

extension PolyMesh {
    /// Remesh, then carry parts, UVs, sharp edges and creases from this mesh
    /// unless `transfer` is nil. The `voxelRemesh` stack entry and the
    /// `remeshMesh` agent operation both run this.
    public func voxelRemeshed(_ options: VoxelRemeshOptions,
                              transfer: AttributeTransferOptions?) throws -> (remesh: VoxelRemeshResult, transfer: AttributeTransferResult?) {
        let remesh = try voxelRemeshed(options)
        guard let transfer else { return (remesh, nil) }
        return (remesh, try remesh.mesh.transferringAttributes(from: self, transfer))
    }

    /// Several meshes side by side as one, each keeping its parts, UVs and edge flags.
    public static func gathering(_ meshes: [PolyMesh]) -> PolyMesh {
        guard meshes.count != 1 else { return meshes[0] }
        var positions: [V3] = [], faceStart = [0], corners: [Int] = [], uvs: [V2] = [], parts: [Int] = [], creases: [Float] = []
        var sharp: [Bool] = [], twins: [Int] = [], cornerFaces: [Int] = [], edges: [Int] = [], edgeCorners: [Int] = []
        var vertexCorners: [Int] = [], seams: [Bool] = []
        for mesh in meshes {
            func shift(_ base: Int) -> (Int) -> Int { { $0 < 0 ? $0 : $0 + base } }
            let vertexBase = positions.count, cornerBase = corners.count, faceBase = parts.count, edgeBase = edgeCorners.count
            positions += mesh.positions
            faceStart += mesh.faceStart.dropFirst().map { $0 + cornerBase }
            corners += mesh.corners.map(shift(vertexBase))
            uvs += mesh.uvs
            parts += mesh.parts
            creases += mesh.creases
            sharp += mesh.sharp
            seams += mesh.seams
            twins += mesh.twins.map(shift(cornerBase))
            cornerFaces += mesh.cornerFaces.map(shift(faceBase))
            edges += mesh.edges.map(shift(edgeBase))
            edgeCorners += mesh.edgeCorners.map(shift(cornerBase))
            vertexCorners += mesh.vertexCorners.map(shift(cornerBase))
        }
        return PolyMesh(positions: positions, faceStart: faceStart, corners: corners, uvs: uvs, parts: parts, creases: creases,
                        sharp: sharp, seams: seams, twins: twins, cornerFaces: cornerFaces, edges: edges, edgeCorners: edgeCorners,
                        vertexCorners: vertexCorners)
    }

    /// The faces of one part as their own mesh, with the vertices they use.
    /// Where the part only touches itself at a vertex, that vertex is split.
    public func faces(inPart part: Int) throws -> PolyMesh {
        var builder = PolyBuilder(self)
        for f in 0..<faceCount where parts[f] == part { builder.copy(f, of: self) }
        return try builder.build(splittingFans: true)
    }
}

extension PolyMesh {
    /// Every face in one part.
    public func relabelled(part: Int) -> PolyMesh {
        PolyMesh(positions: positions, faceStart: faceStart, corners: corners, uvs: uvs, parts: [Int](repeating: part, count: faceCount),
                 creases: creases, sharp: sharp, seams: seams, twins: twins, cornerFaces: cornerFaces, edges: edges,
                 edgeCorners: edgeCorners, vertexCorners: vertexCorners)
    }

    /// Bytes the arrays of this mesh hold, as `VoxelRemeshPlan.polygonBytes` predicts them.
    public var memoryBytes: Int { vertexCount * 24 + faceCount * 16 + cornerCount * 40 + edgeCount * 13 }
}
