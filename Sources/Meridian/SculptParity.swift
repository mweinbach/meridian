import Foundation

extension StrictKeys {
    /// Decode a string-backed enumeration with an error listing every allowed value.
    static func choice<E: RawRepresentable & CaseIterable, K: CodingKey>(
        _ type: E.Type, in container: KeyedDecodingContainer<K>, forKey key: K, as label: String
    ) throws -> E where E.RawValue == String {
        let raw = try container.decode(String.self, forKey: key)
        guard let value = E(rawValue: raw) else {
            let allowed = E.allCases.map(\.rawValue).joined(separator: ", ")
            throw DecodingError.dataCorruptedError(forKey: key, in: container,
                                                   debugDescription: "Unknown \(label) \(raw). Use one of: \(allowed)")
        }
        return value
    }

    /// Optional variant of `choice`.
    static func optionalChoice<E: RawRepresentable & CaseIterable, K: CodingKey>(
        _ type: E.Type, in container: KeyedDecodingContainer<K>, forKey key: K, as label: String
    ) throws -> E? where E.RawValue == String {
        guard let raw = try container.decodeIfPresent(String.self, forKey: key) else { return nil }
        guard let value = E(rawValue: raw) else {
            let allowed = E.allCases.map(\.rawValue).joined(separator: ", ")
            throw DecodingError.dataCorruptedError(forKey: key, in: container,
                                                   debugDescription: "Unknown \(label) \(raw). Use one of: \(allowed)")
        }
        return value
    }
}

extension BrushSample {
    /// Allowed exponent for shaping raw pen pressure before storing a sample.
    public static let pressureCurveRange: ClosedRange<Float> = 0.25...4

    /// Clamp a raw pressure to 0...1 and raise it to `curve`.
    public static func curvedPressure(_ raw: Float, curve: Float) -> Float {
        let clamped = min(1, max(0, raw))
        return curve == 1 ? clamped : powf(clamped, curve)
    }
}

extension SculptBrush {
    /// Default pass depth as a share of radius, exposed so UI defaults match the engine.
    public var defaultDepth: Float { depth }

    /// Default pinch strength: 0.5 for `crease`, 0 otherwise.
    public var defaultPinch: Float { self == .cloth ? 0.35 : (self == .crease ? 0.5 : 0) }
}

extension Sculpt {
    /// The first face along a ray that is not in `hiding`, in the sculpt's own space.
    /// When `hiding` is empty, calls `raycast` directly.
    public func raycast(from origin: V3, direction: V3, within limit: Float = .infinity,
                        frontOnly: Bool = false, hiding: Set<Int32>) -> Hit? {
        guard !hiding.isEmpty else { return raycast(from: origin, direction: direction, within: limit, frontOnly: frontOnly) }
        let unit = normalized(direction)
        guard unit != .zero else { return nil }
        let nudge = max(1e-5, edgeLength * 1e-3)
        var start = origin, travelled: Float = 0
        for _ in 0..<64 {
            let remaining = limit - travelled
            guard remaining > 0, let hit = raycast(from: start, direction: unit, within: remaining, frontOnly: frontOnly) else { return nil }
            if !hiding.contains(group(hit.face)) { return hit }
            let step = hit.distance + nudge
            start += unit * step
            travelled += step
        }
        return nil
    }

    /// The drawable mesh with optional per-vertex tints and hidden face groups collapsed out.
    public func mesh(tints: [VertexTint]? = nil, hiding: Set<Int32>) throws -> Mesh {
        guard !hiding.isEmpty else {
            return try tints.map { try mesh(tints: $0) } ?? mesh()
        }
        var live = try LiveMesh(mesh())
        if let tints {
            guard tints.count == vertexCount else {
                throw ModelingError("A tinted sculpt takes one tint per vertex: \(vertexCount), not \(tints.count)")
            }
            let extras = topology.layout.extras
            try live.tint([0..<(vertexCount + extras.count)], with: tints + extras.map { tints[Int($0)] })
        }
        let all = 0..<live.triangleCount
        let triangles = meshTriangles(all, hiding: hiding)
        try live.updateTriangles([all], with: triangles.indices, polygonEdges: triangles.polygonEdges)
        return live.mesh
    }

    /// Face groups that remain visible when `hiding` is hidden. Returns nil when nothing is hidden,
    /// and an empty array when every group is hidden.
    public static func visibleGroups(in groups: [Int32], hiding: Set<Int32>) -> [Int32]? {
        guard !hiding.isEmpty else { return nil }
        return Set(groups.filter { $0 >= 0 && !hiding.contains($0) }).sorted()
    }

    /// Validate a landmark name: 1...160 non-blank characters and not a view side name.
    public static func validateLandmarkName(_ name: String) throws {
        guard name.count <= 160, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ModelingError("A landmark needs a name of 1...160 characters")
        }
        guard InspectionSide(rawValue: name) == nil else {
            throw ModelingError("\(name) names a view; choose another name for the landmark")
        }
    }

    /// Validate a session checkpoint name: 1...160 characters.
    public static func validateCheckpointName(_ name: String) throws {
        guard !name.isEmpty, name.count <= 160 else {
            throw ModelingError("A checkpoint needs a name of 1...160 characters")
        }
    }

    /// Frame one named side of the sculpt as a square `InspectionView` of `size` pixels.
    public func sideView(_ side: InspectionSide, size: Int) throws -> InspectionView {
        let (low, high) = bounds, angles = side.angles
        var framed = InspectionView(framing: low, high, yaw: angles.0, pitch: angles.1)
        framed.size = viewSize(from: [angles], target: framed.target, width: framed.width, height: framed.height)
        let shape = Float(framed.width) / Float(max(1, framed.height))
        (framed.width, framed.height) = (min(4096, max(1, Int((Float(size) * shape).rounded()))), size)
        try framed.validate()
        return framed
    }

    /// Compare `sculpt`'s silhouette in `view` against a reference `Texture2D`.
    /// Shared by Studio's Compare tool and the agent's `sculptCompare`.
    public static func compare(
        sculpt: Sculpt, to picture: Texture2D, in view: InspectionView,
        background: V3? = nil, tolerance: Float = 0.12, fit: Bool = true, most: Int = 6
    ) throws -> (comparison: SilhouetteComparison, referenceCount: Int, sculptCount: Int) {
        guard (0...1).contains(tolerance) else { throw ModelingError("tolerance must be 0...1") }
        guard (0...32).contains(most) else { throw ModelingError("gaps must be 0...32") }
        try view.validate()
        let wanted = Silhouette(picture: picture, background: background, tolerance: tolerance)
        guard wanted.count > 0 else {
            throw ModelingError("The reference picture shows no object: check background, or give a picture with alpha")
        }
        guard wanted.count < wanted.width * wanted.height else {
            throw ModelingError("The reference picture is all object: check background and tolerance")
        }
        let mine = sculpt.silhouette(view)
        guard mine.count > 0 else { throw ModelingError("The sculpt is not in this view") }
        let reference = wanted.placed(over: mine, fit: fit)
        let compared = try sculpt.compare(to: reference, in: view, most: most)
        return (compared, reference.count, mine.count)
    }

    /// Pairwise distances and normal angles, plus interior corner angles, for a list of probe results.
    /// Up to 8 points measure every pair; longer lists measure neighbouring pairs.
    public static func measureProbes(
        _ probes: [SculptProbe]
    ) -> (pairs: [(from: Int, to: Int, distance: Float, normalAngle: Float)], corners: [(at: Int, angle: Float)]) {
        func degrees(_ a: V3, _ b: V3) -> Float {
            let la = length(a), lb = length(b)
            guard la > 0, lb > 0 else { return 0 }
            return acosf(max(-1, min(1, dot(a, b) / (la * lb)))) * 180 / .pi
        }
        var pairs: [(from: Int, to: Int, distance: Float, normalAngle: Float)] = []
        if probes.count > 1 {
            for i in probes.indices {
                for j in probes.indices where j > i && (probes.count <= 8 || j == i + 1) {
                    pairs.append((i, j, length(probes[j].position - probes[i].position),
                                  degrees(probes[i].normal, probes[j].normal)))
                }
            }
        }
        var corners: [(at: Int, angle: Float)] = []
        if probes.count > 2 {
            corners = (1..<(probes.count - 1)).map { i in
                (i, degrees(probes[i - 1].position - probes[i].position, probes[i + 1].position - probes[i].position))
            }
        }
        return (pairs, corners)
    }

    /// Transform form meshes by scale, then roll/pitch/yaw (`FormRotation`), then translation.
    /// Matches `FormNode` and `Entity` rotation order so Studio and agent asset combines agree.
    public static func transformFormMeshes(
        _ meshes: [Mesh], position: V3 = .zero, yaw: Float = 0, pitch: Float = 0, roll: Float = 0,
        scale: V3 = V3(repeating: 1)
    ) throws -> [Mesh] {
        guard PolyBuilder.valid(position) else { throw ModelingError("position must be within ±1000000 metres") }
        guard [yaw, pitch, roll].allSatisfy({ $0.isFinite && abs($0) <= 1000 }) else {
            throw ModelingError("yaw, pitch and roll must be within ±1000 radians")
        }
        guard (0..<3).allSatisfy({ scale[$0].isFinite && (0.001...1000).contains(scale[$0]) }) else {
            throw ModelingError("scale must be 0.001...1000 on each axis")
        }
        guard position != .zero || yaw != 0 || pitch != 0 || roll != 0 || scale != V3(repeating: 1) else { return meshes }
        let rotation = FormRotation(yaw: yaw, pitch: pitch, roll: roll)
        let inverseScale = V3(1 / scale.x, 1 / scale.y, 1 / scale.z)
        return meshes.map { mesh in
            let vertices = mesh.vertices.map { vertex -> Vertex in
                var copy = vertex
                copy.position = position + rotation.apply(vertex.position * scale)
                let turned = rotation.apply(vertex.normal * inverseScale)
                copy.normal = turned == .zero ? vertex.normal : normalized(turned)
                return copy
            }
            return Mesh(vertices: vertices, indices: mesh.indices)
        }
    }
}
