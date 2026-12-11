import Foundation

/// An indexed surface with independent U and V resolution. Dimensions and
/// displacement are in metres. Construction validates the allocation budget
/// without building a vertex buffer, so callers can preflight a large asset.
public struct DenseMeshRecipe: Sendable {
    public enum Form: Sendable {
        case plane(span: V2)
        case sphere(radius: Float)
        case torus(radius: Float, tubeRadius: Float)
        case lathe(profile: [V2])
        case refine(source: Mesh, levels: Int)
    }

    public enum Channel: String, CaseIterable, Sendable {
        case red, green, blue, alpha, luminance
    }

    public struct Relief: Sendable {
        public let map: Texture2D
        public let channel: Channel
        public let displacement, midpoint: Float

        public init(map: Texture2D, displacement: Float, midpoint: Float = 0.5, channel: Channel = .red) {
            self.map = map
            self.channel = channel
            self.displacement = displacement
            self.midpoint = midpoint
        }

        func offset(uv: V2, lod: Float) -> Float {
            let sample = map.sample(uv, lod: lod)
            let value: Float
            switch channel {
            case .red: value = sample.x
            case .green: value = sample.y
            case .blue: value = sample.z
            case .alpha: value = sample.w
            case .luminance: value = dot(V3(sample.x, sample.y, sample.z), V3(0.2126, 0.7152, 0.0722))
            }
            return (saturate(value) - midpoint) * displacement
        }
    }

    /// Match the GLB reader's per-scene limits for UInt32 triangle lists.
    public static let maximumTriangles = 8_388_608
    public let segments, rings, vertices, triangles: Int
    public var levels: Int? {
        if case .refine(_, let levels) = form { return levels }
        return nil
    }
    /// Resident vertex and index storage, excluding textures and optional detail levels.
    public var meshBytes: Int { vertices * MemoryLayout<Vertex>.stride + 12 * triangles }
    /// Packed glTF positions, normals, UVs and indices, before the JSON header.
    public var bufferBytes: Int { vertices * 32 + 12 * triangles }
    public let heightLOD: Float?
    public let uvScale: V2
    let form: Form
    let relief: Relief?
    let poles: Bool
    private let refinement: TriangleSubdivision?

    public init(form: Form, segments requestedSegments: Int? = nil, rings requested: Int? = nil,
                uvScale: V2 = V2(repeating: 1), relief: Relief? = nil,
                triangleBudget: Int = DenseMeshRecipe.maximumTriangles) throws {
        let extent: ClosedRange<Float> = 0.0001...1_000_000
        let segments = requestedSegments ?? 256
        guard (1...16_384).contains(segments), (1...16_384).contains(requested ?? 1),
              (1...Self.maximumTriangles).contains(triangleBudget),
              uvScale.x > 0, uvScale.y > 0, uvScale.max() <= 16_384 else {
            throw ModelingError("Use 1...16384 segments and rings, positive UV scales up to 16384, and a triangle budget of 1...8388608")
        }
        self.uvScale = uvScale
        self.relief = relief
        let wrapsU: Bool, wrapsV: Bool
        var subdivision: TriangleSubdivision?
        switch form {
        case .plane(let span):
            guard extent.contains(span.x), extent.contains(span.y) else { throw ModelingError("Invalid plane span") }
            rings = requested ?? segments
            poles = false
            wrapsU = false
            wrapsV = false
            self.form = form
        case .sphere(let radius):
            guard extent.contains(radius) else { throw ModelingError("Invalid sphere radius") }
            rings = requested ?? max(2, segments / 2)
            poles = true
            wrapsU = true
            wrapsV = false
            self.form = form
        case .torus(let radius, let tube):
            rings = requested ?? max(3, segments / 4)
            guard extent.contains(radius), extent.contains(tube), tube < radius, rings >= 3,
                  tube * sinf(2 * .pi / Float(rings)) > radius.ulp else {
                throw ModelingError("A torus needs at least 3 rings and a resolvable tubeRadius smaller than radius")
            }
            poles = false
            wrapsU = true
            wrapsV = true
            self.form = form
        case .lathe(let profile):
            let contour = try Self.closeProfile(profile)
            rings = requested ?? max(contour.count - 1, segments / 2)
            guard rings >= contour.count - 1 else {
                throw ModelingError("Use at least \(contour.count - 1) rings to retain every profile edge and end cap")
            }
            poles = true
            wrapsU = true
            wrapsV = false
            self.form = .lathe(profile: contour)
        case .refine(let source, let levels):
            guard requestedSegments == nil, requested == nil, !source.indices.isEmpty else {
                throw ModelingError("Refinement needs source triangles and levels instead of segments or rings")
            }
            let grid = try TriangleSubdivision(source, levels: levels, triangleBudget: triangleBudget)
            subdivision = grid
            rings = grid.divisions
            poles = false
            wrapsU = false
            wrapsV = false
            self.form = form
        }
        self.refinement = subdivision
        self.segments = subdivision?.divisions ?? segments
        guard (!wrapsU || segments >= 3), (!poles || rings >= 2) else {
            throw ModelingError("A surface of revolution needs at least 3 segments and 2 rings")
        }
        vertices = subdivision?.vertices ?? ((segments + 1) * (rings + 1) - (poles ? 2 : 0))
        triangles = subdivision?.triangles ?? (2 * segments * (rings - (poles ? 1 : 0)))
        guard triangles <= triangleBudget, vertices <= 8_388_608 else {
            throw ModelingError("Requested \(triangles) triangles and \(vertices) vertices exceed the budget of \(triangleBudget) triangles or 8388608 vertices")
        }
        if let relief {
            guard abs(relief.displacement) <= 1e6, (0...1).contains(relief.midpoint),
                  (!wrapsU || uvScale.x.rounded() == uvScale.x), (!wrapsV || uvScale.y.rounded() == uvScale.y) else {
                throw ModelingError("Use displacement within ±1000000, midpoint in 0...1 and whole UV repeats around closed axes")
            }
            let base = relief.map.levels[0]
            // Filter a high-resolution map to the actual sampling lattice.
            // Detail finer than one interval stays in the surface normal map.
            let texels = V2(Float(base.width), Float(base.height)) * uvScale
            let footprint = try subdivision?.footprint(texels) ?? (texels / V2(Float(segments), Float(rings))).max()
            heightLOD = min(Float(relief.map.levels.count - 1), log2f(max(1, footprint)))
        } else {
            heightLOD = nil
        }
    }

    public func build() throws -> Mesh { try tessellate().build() }

    fileprivate func tessellate() throws -> MeshBuilder {
        var mesh = try baseMesh()
        if uvScale != V2(repeating: 1) {
            for i in mesh.vertices.indices { mesh.vertices[i].uv *= uvScale }
        }
        if let relief, let heightLOD, relief.displacement != 0 {
            try displace(&mesh.vertices, indices: mesh.indices, relief: relief, lod: heightLOD)
        }
        return mesh
    }

    private func baseMesh() throws -> MeshBuilder {
        if let refinement { return refinement.tessellate() }
        if case .plane(let span) = form {
            var mesh = MeshBuilder(vertices: vertices, triangles: triangles)
            let step = UInt32(segments + 1)
            for row in 0...rings {
                let v = Float(row) / Float(rings)
                for column in 0...segments {
                    let u = Float(column) / Float(segments)
                    let p = V3((u - 0.5) * span.x, 0, (v - 0.5) * span.y)
                    mesh.vertices.append(Vertex(position: p, normal: V3(0, 1, 0), uv: V2(u, v)))
                    if row > 0 && column > 0 {
                        let i = UInt32(mesh.vertices.count - 1)
                        mesh.quad(i - step - 1, i - 1, i, i - step)
                    }
                }
            }
            return mesh
        }
        var solid = Revolution(segments: segments, rows: rings + 1)
        switch form {
        case .sphere(let radius):
            for row in 0...rings {
                let t = Float(row) / Float(rings), angle = (t - 0.5) * .pi
                let n = row == 0 ? V2(0, -1) : (row == rings ? V2(0, 1) : V2(cosf(angle), sinf(angle)))
                solid.ring(n * radius, normal: n, v: 1 - t)
            }
        case .torus(let radius, let tube):
            for row in 0...rings {
                let t = Float(row) / Float(rings), angle = t * (2 * .pi)
                let n = row == 0 || row == rings ? V2(1, 0) : V2(cosf(angle), sinf(angle))
                solid.ring(V2(radius, 0) + n * tube, normal: n, v: 1 - t)
            }
        case .lathe(let contour): try revolve(contour, into: &solid)
        case .plane, .refine: break
        }
        return solid.mesh
    }

    private static func closeProfile(_ points: [V2]) throws -> [V2] {
        guard (2...256).contains(points.count), points[0].y < points[points.count - 1].y,
              points.allSatisfy({ (0...1_000_000).contains($0.x) && abs($0.y) <= 1e6 }),
              points.dropFirst().dropLast().allSatisfy({ $0.x > 0 }) else {
            throw ModelingError("A lathe needs 2...256 bottom-to-top [radius,Y] points with positive interior radii")
        }
        var profile = points
        if points[0].x > 0 { profile.insert(V2(0, points[0].y), at: 0) }
        if let end = points.last, end.x > 0 { profile.append(V2(0, end.y)) }
        try ProjectedCorner.validate(profile.enumerated().map { i, p in
            ProjectedCorner(x: Double(p.x), y: Double(p.y), index: UInt32(i))
        })
        return profile
    }

    /// Retain every artist's knot. Reserve one strip for each edge, then
    /// distribute the remaining strips in proportion to arc length.
    private func revolve(_ profile: [V2], into solid: inout Revolution) throws {
        var lengths = [Double(0)], normals: [V2] = []
        for i in 1..<profile.count {
            let d = SIMD2<Double>(profile[i]) - SIMD2<Double>(profile[i - 1])
            let distance = hypot(d.x, d.y)
            lengths.append(lengths[i - 1] + distance)
            normals.append(V2(SIMD2(d.y, -d.x) / distance))
        }
        let total = lengths[profile.count - 1], extra = rings - normals.count
        var start = 0, previous = profile[0]
        solid.ring(previous, normal: V2(0, -1), v: 1)
        for edge in normals.indices {
            let end = edge + 1 + Int((Double(extra) * (lengths[edge + 1] / total)).rounded())
            for row in (start + 1)...end {
                let t = Double(row - start) / Double(end - start)
                let p = row == end ? profile[edge + 1] :
                    V2(SIMD2<Double>(profile[edge]) * (1 - t) + SIMD2<Double>(profile[edge + 1]) * t)
                guard p != previous, p.x > 0 || row == rings else {
                    throw ModelingError("A lathe strip collapsed. Use fewer rings or increase the profile feature size")
                }
                var n = normals[edge]
                if row == rings { n = V2(0, 1) }
                else if row == end {
                    n += normals[edge + 1]
                    let length = hypotf(n.x, n.y)
                    guard length > 0 else { throw ModelingError("Opposing lathe normals at a profile knot") }
                    n /= length
                }
                let distance = lengths[edge] * (1 - t) + lengths[edge + 1] * t
                solid.ring(p, normal: n, v: Float(1 - distance / total))
                previous = p
            }
            start = end
        }
    }
}

extension Game {
    /// The writer bakes an identity draw. Reuse that mesh for the registered
    /// model so initial authoring does not immediately decode its own GLB.
    package func generateMesh(_ recipe: DenseMeshRecipe, as key: String, path: String, assetRoot: URL,
                              publish: (Data) throws -> Void) throws -> (bytes: Int, lower: V3, upper: V3) {
        let material = Material()
        func encode(_ mesh: Mesh) throws -> Data {
            let writer = GLBWriter()
            try writer.append(key, draws: [Draw(mesh: mesh, material: material, offset: .zero)])
            return try writer.finish()
        }
        var geometry = try recipe.tessellate()
        let data = try encode(geometry.build())
        // Match the normalization in Draw.transformNormal and the static
        // glTF decoder. Even a one-ULP difference can change a render hash.
        for i in geometry.vertices.indices {
            geometry.vertices[i].normal = normalized(normalized(geometry.vertices[i].normal))
        }
        let mesh = geometry.build()
        let model = Model(parts: [Model.Part(mesh: mesh, material: material, materialName: key + " 1")])
        let asset = SceneAsset(kind: "model", path: path)
        var replacement = assets
        try replacement.register(asset, as: key, root: assetRoot, preparedModel: model)
        try installModel(replacement, as: key) { try publish(data) }
        return (data.count, mesh.bounds.low, mesh.bounds.high)
    }
}
