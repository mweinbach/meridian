import Foundation

extension Sculpt {
    /// What `voxelRemeshed` would make, without making it: the voxel size it
    /// settles on (the steady size when none is asked for) and the vertices
    /// and faces to expect.
    public func voxelRemeshPlan(_ options: VoxelRemeshOptions = .init()) throws -> VoxelRemeshPlan {
        try PolyMesh.voxelRemeshPlan([mesh()], voxelOptions(options))
    }
}

extension Sculpt {
    /// Quads of the even voxel skin a sculpt too dense for polygons is first
    /// rebuilt as before `retopologized` lays its cage over it.
    public static let retopologySkin = 400_000

    /// A light cage of quads whose loops follow the surface, as
    /// `PolyMesh.quadRemeshedReporting` builds it. A sculpt with more
    /// triangles than polygons hold (`PolyMesh.maximumTriangles`) is first
    /// rebuilt as an even voxel skin of about `retopologySkin` quads, which
    /// keeps its form to within a voxel and is far finer than any cage.
    /// Masks and face groups do not carry over; the cage has no UVs.
    public func retopologized(_ options: QuadRemeshOptions, threads: Int = ProcessInfo.processInfo.activeProcessorCount)
        throws -> (mesh: PolyMesh, report: QuadRemeshReport) {
        try retopologized(options, threads: threads, polygonLimit: PolyMesh.maximumTriangles)
    }

    func retopologized(_ options: QuadRemeshOptions, threads: Int, polygonLimit: Int) throws -> (mesh: PolyMesh, report: QuadRemeshReport) {
        try options.validate()
        let source: PolyMesh
        if triangleCount <= polygonLimit {
            source = try polyMesh()
        } else {
            let skin = VoxelRemeshOptions(faces: Sculpt.retopologySkin, threads: max(1, threads))
            source = try PolyMesh.voxelRemeshed([mesh()], skin).mesh
        }
        return try source.quadRemeshedReporting(options, threads: threads)
    }
}
