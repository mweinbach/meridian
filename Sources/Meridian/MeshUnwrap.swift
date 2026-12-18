import Foundation

public struct MeshUnwrapOptions: Sendable, Equatable {
    public enum Method: String, Codable, Sendable, CaseIterable {
        /// Cut only along the supplied seams.
        case seams
        /// Also cut wherever two faces meet at more than `angle`.
        case angle
        /// Grow charts of faces that lean at most `angle` from a common
        /// direction, then split any chart that stretches too much.
        case charts
    }

    public var method: Method
    /// Edges to cut, as pairs of vertex indices. Honored by every method.
    public var seams: [SIMD2<UInt32>]
    /// Degrees. See `Method`.
    public var angle: Float
    /// The most texture stretch a chart may have under `charts` before it
    /// is split, as a root mean square where one is undistorted.
    public var maximumStretch: Float
    /// Rounds of as-rigid-as-possible relaxation after the conformal map.
    /// Zero keeps angles exact; more evens out texel density.
    public var relaxIterations: Int
    /// Width of the square texture in texels, for the margin and the metrics.
    public var resolution: Int
    /// Texels between charts. Half of it is kept free along the texture's border.
    public var margin: Int
    /// Flatten each chart by viewing it along its mean normal instead of
    /// solving for the least angle distortion. Much faster on large meshes,
    /// and fine for charts grown under a narrow `angle`, whose faces all lean
    /// the same way; a chart whose view folds is halved as ever.
    public var projected: Bool

    public init(method: Method = .charts, seams: [SIMD2<UInt32>] = [], angle: Float = 60, maximumStretch: Float = 1.15,
                relaxIterations: Int = 0, resolution: Int = 1024, margin: Int = 4, projected: Bool = false) {
        self.projected = projected
        self.method = method
        self.seams = seams
        self.angle = angle
        self.maximumStretch = maximumStretch
        self.relaxIterations = relaxIterations
        self.resolution = resolution
        self.margin = margin
    }
}

public struct MeshUnwrapResult: Sendable {
    /// The same triangles in the same order. Vertices are split along seams
    /// and carry the new coordinates in the unit square.
    public let mesh: Mesh
    /// The chart of each triangle.
    public let chart: [UInt32]
    public let metrics: MeshUnwrapMetrics
}

public extension Mesh {
    /// Give the mesh a texture layout of its own: cut it into charts along
    /// seams, flatten each chart with a least squares conformal map, and
    /// pack the charts into the unit square at one texel density.
    ///
    /// A chart that cannot lie flat as cut, because it is closed or its
    /// image folds over itself, is halved until its pieces can, so the
    /// layout never overlaps whatever seams were asked for.
    func uvUnwrapped(_ options: MeshUnwrapOptions = .init()) throws -> MeshUnwrapResult {
        guard options.angle.isFinite, (0...180).contains(options.angle) else { throw ModelingError("Expected an unwrap angle in 0...180 degrees") }
        guard options.maximumStretch.isFinite, (1...1000).contains(options.maximumStretch) else {
            throw ModelingError("Expected a maximum stretch in 1...1000")
        }
        guard (0...1000).contains(options.relaxIterations) else { throw ModelingError("Expected 0...1000 relaxation iterations") }
        guard (16...16384).contains(options.resolution) else { throw ModelingError("Expected a texture resolution in 16...16384") }
        guard (0...options.resolution / 4).contains(options.margin) else {
            throw ModelingError("Expected a margin of 0...\(options.resolution / 4) texels")
        }
        guard !indices.isEmpty else { throw ModelingError("Mesh has no triangles to unwrap") }
        var surface = try MeshUnwrapSurface(self)
        try surface.cut(seams: options.seams, vertexCount: vertices.count)
        switch options.method {
        case .seams: break
        case .angle: surface.cut(angle: Double(options.angle) * .pi / 180)
        case .charts: surface.cut(between: surface.grow(cone: Double(options.angle) * .pi / 180))
        }
        let pieces = surface.components()
        var pending = [[Int32]](repeating: [], count: pieces.count)
        for face in 0..<surface.faceCount { pending[Int(pieces.label[face])].append(Int32(face)) }
        pending.reverse()
        let limit = options.method == .charts ? Double(options.maximumStretch) : .infinity
        var charts: [MeshUnwrapChart] = []
        while let faces = pending.popLast() {
            var chart = surface.chart(faces)
            if surface.flatten(&chart, projected: options.projected) && (faces.count == 1 || surface.stretch(chart) <= limit) {
                surface.relax(&chart, iterations: options.relaxIterations)
                charts.append(chart)
            } else if faces.count == 1 {
                // A lone triangle always lies flat as itself.
                let z = surface.reference(faces[0])
                chart.uv = [z.0, z.1, z.2]
                charts.append(chart)
            } else {
                let halves = surface.halve(faces)
                if halves.0.isEmpty || halves.1.isEmpty {
                    for face in faces.reversed() {
                        for i in 0..<3 { surface.cut(slot: Int(face) * 3 + i) }
                        pending.append([face])
                    }
                } else {
                    pending.append(halves.1)
                    pending.append(halves.0)
                }
            }
        }
        charts.sort { $0.faces[0] < $1.faces[0] }
        for i in charts.indices { charts[i].align() }
        _ = try MeshUnwrapPacking.pack(&charts, margin: Double(options.margin) / Double(options.resolution))

        // Split vertices: one per chart-local vertex and distinct normal.
        struct Key: Hashable {
            let chart, vertex: Int32
            let normal: SIMD3<UInt32>
            let extra: SIMD4<Int16>
        }
        var slots = [SIMD2<Int32>](repeating: .zero, count: indices.count), chartOfFace = [UInt32](repeating: 0, count: indices.count / 3)
        for (c, chart) in charts.enumerated() {
            for (i, face) in chart.faces.enumerated() {
                chartOfFace[Int(face)] = UInt32(c)
                for k in 0..<3 { slots[Int(face) * 3 + k] = SIMD2(Int32(c), chart.corners[i * 3 + k]) }
            }
        }
        var lookup: [Key: UInt32] = [:], output: [Vertex] = [], order: [UInt32] = []
        order.reserveCapacity(indices.count)
        for (slot, index) in indices.enumerated() {
            var vertex = vertices[Int(index)]
            let place = slots[slot], n = vertex.normal
            let key = Key(chart: place.x, vertex: place.y, normal: SIMD3(n.x.bitPattern, n.y.bitPattern, n.z.bitPattern), extra: vertex.liquid)
            if let known = lookup[key] { order.append(known) }
            else {
                // Texture rows run downward, as in the engine's own shapes.
                let uv = charts[Int(place.x)].uv[Int(place.y)]
                vertex.uv = V2(Float(uv.x), Float(1 - uv.y))
                lookup[key] = UInt32(output.count)
                order.append(UInt32(output.count))
                output.append(vertex)
            }
        }
        let mesh = Mesh(vertices: output, indices: order, strandColumns: 0, polygonEdges: topology.polygonEdges)
        var metrics = try mesh.unwrapMetrics(resolution: options.resolution)
        metrics.charts = charts.count
        return MeshUnwrapResult(mesh: mesh, chart: chartOfFace, metrics: metrics)
    }
}
