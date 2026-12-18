import Foundation

/// How a closed form meets a sculpt in `Sculpt.combined`.
public enum SculptFormMode: String, Codable, CaseIterable, Sendable {
    /// The sculpt and the form as one volume.
    case add
    /// The sculpt with the form cut out of it.
    case carve
    /// Only where both are.
    case intersect
}

/// A sculpt rebuilt with new vertices: remeshed, or joined with a form.
public struct SculptRebuild: Sendable {
    public let sculpt: Sculpt
    /// Voxel size and lattice cells of a voxel rebuild.
    public let size: Float?
    public let cells: [Int]?
    /// What a quad retopology reports.
    public let quads: QuadRemeshReport?
    /// Faces of the result that lie on the form rather than on the old surface.
    public let formFaces: Int
    /// The group those faces were given.
    public let formGroup: Int32?
}

extension Sculpt {
    /// Build from polygons with a mask per vertex of `mesh` and a group per
    /// face of it. Parts and creases do not carry over.
    public init(_ mesh: PolyMesh, masks: [Float], groups: [Int32]) throws {
        guard masks.count == mesh.vertexCount, groups.count == mesh.faceCount else {
            throw ModelingError("A sculpt takes one mask per vertex (\(mesh.vertexCount)) and one group per face (\(mesh.faceCount))")
        }
        guard masks.allSatisfy({ (0...1).contains($0) }), groups.allSatisfy({ $0 >= 0 }) else {
            throw ModelingError("Masks must be 0...1 and face groups 0 or more")
        }
        var (list, start) = Sculpt.parts(mesh.relabelled(part: 0))
        for v in list.positions.indices { list.positions[v].w = masks[v] }
        list.groups = [Int32](repeating: 0, count: list.faces.count)
        for f in 0..<mesh.faceCount { for slot in start[f]..<start[f + 1] { list.groups[slot] = groups[f] } }
        self = try Sculpt.build(list).sculpt
    }

    /// The surface as polygons whose part numbers are its face groups.
    private func groupedPolygons() throws -> PolyMesh {
        let mesh = try polyMesh(), table = groups.table
        return PolyMesh(positions: mesh.positions, faceStart: mesh.faceStart, corners: mesh.corners, uvs: mesh.uvs,
                        parts: (0..<faceCount).map { Int(table[$0 >> 8][$0 & 255]) }, creases: mesh.creases, sharp: mesh.sharp,
                        twins: mesh.twins, cornerFaces: mesh.cornerFaces, edges: mesh.edges, edgeCorners: mesh.edgeCorners,
                        vertexCorners: mesh.vertexCorners)
    }

    private static var workers: Int { min(64, max(1, SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount)) }

    /// A new skin with this sculpt's masks and groups laid on it by attribute
    /// transfer. Where `form` is given, the parts of the skin nearer to it than
    /// to the old surface are left unmasked and put in `group`.
    private func dressed(_ skin: PolyMesh, source: PolyMesh, form: SurfaceTree? = nil, group: Int32 = 0) throws -> (Sculpt, formFaces: Int) {
        let options = AttributeTransferOptions(parts: true, uvs: false, edges: false, threads: Self.workers)
        let carried = try skin.transferringAttributes(from: source, values: [masks], options)
        var masks = carried.values[0].map { min(1, max(0, $0)) }, groups = carried.mesh.parts.map { Int32(clamping: $0) }
        var formFaces = 0
        if let form {
            let old = self
            let nearer = formParallelMap(skin.vertexCount, threads: Self.workers) { v -> Bool in
                let p = skin.positions[v]
                guard let far = old.closest(to: p) else { return true }
                return form.closest(to: p, within: far.distance) .map { $0.distance < far.distance } ?? false
            }
            for v in 0..<skin.vertexCount where nearer[v] { masks[v] = 0 }
            // A face belongs to the form when most of its corners do.
            for f in 0..<skin.faceCount {
                let corners = skin.face(f)
                let count = corners.reduce(0) { $0 + (nearer[skin.corners[$1]] ? 1 : 0) }
                guard 2 * count > corners.count else { continue }
                groups[f] = group
                formFaces += 1
            }
        }
        return (try Sculpt(carried.mesh, masks: masks, groups: groups), formFaces)
    }

    private func voxelOptions(_ options: VoxelRemeshOptions) -> VoxelRemeshOptions {
        var options = options
        // With no size asked for, the skin is as fine as the surface was.
        if options.size == nil, options.resolution == nil, options.faces == nil { options.size = max(topology.edgeLength, 1e-6) }
        return options
    }

    /// One even, all-quad, closed skin of this surface, as
    /// `PolyMesh.voxelRemeshed` makes it, keeping masks and face groups.
    /// With no size, resolution or face count the voxels are as long as the
    /// sculpt's mean edge. Texture coordinates, part numbers and a saved form
    /// do not carry over.
    public func voxelRemeshed(_ options: VoxelRemeshOptions = .init()) throws -> SculptRebuild {
        let source = try groupedPolygons()
        let made = try source.voxelRemeshed(voxelOptions(options))
        return SculptRebuild(sculpt: try dressed(made.mesh, source: source).0, size: made.size, cells: made.cells, quads: nil,
                             formFaces: 0, formGroup: nil)
    }

    /// Quads that follow the surface's curvature, as `PolyMesh.quadRemeshed`
    /// makes them, keeping masks and face groups.
    public func quadRemeshed(_ options: QuadRemeshOptions) throws -> SculptRebuild {
        let source = try groupedPolygons()
        let (mesh, report) = try source.quadRemeshedReporting(options, threads: Self.workers)
        return SculptRebuild(sculpt: try dressed(mesh, source: source).0, size: nil, cells: nil, quads: report, formFaces: 0, formGroup: nil)
    }

    /// Join a closed form to this sculpt, cut it out, or keep only where both
    /// are, and return one even skin. Both must be closed and wound outward.
    /// The old surface keeps its masks and face groups; what comes from the
    /// form is unmasked and in `group`, by default one above the highest in use.
    public func combined(with form: [Mesh], _ mode: SculptFormMode, _ options: VoxelRemeshOptions = .init(),
                         group: Int32? = nil) throws -> SculptRebuild {
        guard (0..<vertexCount).allSatisfy({ !topology.isBorder($0) }) else {
            throw ModelingError("A form needs a closed sculpt to join or cut; this one has open borders. Remesh it first, which closes them")
        }
        guard group.map({ $0 >= 0 }) != false else { throw ModelingError("group must be 0 or more") }
        var options = voxelOptions(options)
        try options.validate()
        options.shell = 0
        let source = try groupedPolygons(), surface = SurfaceTree(source)
        func turned(_ t: SIMD3<Int32>) -> SIMD3<Int32> { SIMD3(t.x, t.z, t.y) }
        var pieces = [(surface.positions, volume < 0 ? surface.triangles.map(turned) : surface.triangles)]
        var points: [V3] = [], triangles: [SIMD3<Int32>] = []
        for mesh in form {
            let (p, t) = VoxelSoup.triangles(mesh), base = Int32(points.count)
            points += p
            triangles += t.map { $0 &+ base }
        }
        guard !triangles.isEmpty else { throw ModelingError("The form has no surface") }
        pieces.append((points, mode == .carve ? triangles.map(turned) : triangles))
        let made: VoxelRemeshResult
        do { made = try VoxelRemesher(VoxelSoup(pieces), options, level: mode == .intersect ? 1.5 : 0.5).run() }
        catch let error as ModelingError where error.description.hasPrefix("Nothing is inside") {
            throw ModelingError("Nothing is left of the sculpt after this form at this voxel size")
        }
        let label = group ?? ((faceGroups.max() ?? 0) + 1)
        let (sculpt, count) = try dressed(made.mesh, source: source, form: SurfaceTree(positions: points, triangles: triangles), group: label)
        return SculptRebuild(sculpt: sculpt, size: made.size, cells: made.cells, quads: nil, formFaces: count, formGroup: label)
    }
}
