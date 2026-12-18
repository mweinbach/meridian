import Foundation

/// A polygon mesh saved without loss, for the base polygons of an applied
/// stack. Every array is little-endian binary in base64, so a scene holds
/// roughly 16 bytes per corner instead of a JSON number per value, and floats
/// come back bit for bit. Edge attributes are keyed by vertex pair, so the
/// rebuilt mesh numbers its edges, twins and fans exactly as the original did.
///
/// - `positions`: float32 x, y, z per vertex, unused vertices included
/// - `faces`: uint32 corner count per face
/// - `corners`: uint32 vertex per corner, in face order
/// - `uvs`: float32 u, v per corner; omitted when all are zero
/// - `parts`: uint16 per face; omitted when all are zero
/// - `creases`: uint32 a, uint32 b, float32 crease per creased edge; omitted when none
/// - `sharp`: uint32 a, uint32 b per sharp edge; omitted when none
/// - `seams`: uint32 a, uint32 b per texture seam; omitted when none
/// - `groups`: saved selections, each a name, an element and packed vertex and face numbers; omitted when none
/// - `normals`: the face weighting of shading normals; omitted when none
extension PolyMesh: Codable {
    enum CodingKeys: String, CodingKey { case positions, faces, corners, uvs, parts, creases, sharp, seams, groups, normals }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.pack(positions.flatMap { [$0.x.bitPattern, $0.y.bitPattern, $0.z.bitPattern] }), forKey: .positions)
        try c.encode(Self.pack((0..<faceCount).map { UInt32(face($0).count) }), forKey: .faces)
        try c.encode(Self.pack(corners.map(UInt32.init)), forKey: .corners)
        if uvs.contains(where: { $0 != .zero }) {
            try c.encode(Self.pack(uvs.flatMap { [$0.x.bitPattern, $0.y.bitPattern] }), forKey: .uvs)
        }
        if parts.contains(where: { $0 != 0 }) { try c.encode(Self.pack(parts.map(UInt16.init)), forKey: .parts) }
        var creased: [UInt32] = [], hard: [UInt32] = [], cut: [UInt32] = []
        for e in 0..<edgeCount where creases[e] != 0 || sharp[e] || seams[e] {
            let (a, b) = edgeVertices(e)
            if creases[e] != 0 { creased += [UInt32(a), UInt32(b), creases[e].bitPattern] }
            if sharp[e] { hard += [UInt32(a), UInt32(b)] }
            if seams[e] { cut += [UInt32(a), UInt32(b)] }
        }
        if !creased.isEmpty { try c.encode(Self.pack(creased), forKey: .creases) }
        if !hard.isEmpty { try c.encode(Self.pack(hard), forKey: .sharp) }
        if !cut.isEmpty { try c.encode(Self.pack(cut), forKey: .seams) }
        if !groups.isEmpty { try c.encode(groups.map(PolyGroupRecord.init), forKey: .groups) }
        try c.encodeIfPresent(normalWeighting, forKey: .normals)
    }

    /// Rebuilt through the same checks as any edit, so a damaged file cannot load a broken mesh.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func words<T: FixedWidthInteger>(_ key: CodingKeys, as: T.Type, stride: Int) throws -> [T] {
            guard let text = try c.decodeIfPresent(String.self, forKey: key) else { return [] }
            guard let values: [T] = Self.unpack(text), values.count % stride == 0 else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "Expected base64 groups of \(stride) values")
            }
            return values
        }
        let p = try words(.positions, as: UInt32.self, stride: 3), sizes = try words(.faces, as: UInt32.self, stride: 1)
        let corners = try words(.corners, as: UInt32.self, stride: 1), uv = try words(.uvs, as: UInt32.self, stride: 2)
        let parts = try words(.parts, as: UInt16.self, stride: 1)
        let creased = try words(.creases, as: UInt32.self, stride: 3), hard = try words(.sharp, as: UInt32.self, stride: 2)
        let cut = try words(.seams, as: UInt32.self, stride: 2)
        guard sizes.reduce(0, { $0 + Int($1) }) == corners.count, uv.isEmpty || uv.count == 2 * corners.count,
              parts.isEmpty || parts.count == sizes.count else {
            throw ModelingError("Base polygons: face sizes, corners, UVs and parts disagree")
        }
        var builder = PolyBuilder(positions: stride(from: 0, to: p.count, by: 3).map {
            V3(Float(bitPattern: p[$0]), Float(bitPattern: p[$0 + 1]), Float(bitPattern: p[$0 + 2]))
        })
        var start = 0
        for (f, size) in sizes.enumerated() {
            let range = start..<start + Int(size)
            let face = range.map { Int(corners[$0]) }
            let uvs = uv.isEmpty ? [V2](repeating: .zero, count: face.count)
                : range.map { V2(Float(bitPattern: uv[2 * $0]), Float(bitPattern: uv[2 * $0 + 1])) }
            try builder.addChecked(face, uvs, part: parts.isEmpty ? 0 : Int(parts[f]))
            start = range.upperBound
        }
        for i in stride(from: 0, to: creased.count, by: 3) {
            let amount = Float(bitPattern: creased[i + 2])
            guard amount > 0, amount <= 1 else { throw ModelingError("Base polygons: crease must be within 0...1") }
            var value = builder.flag(Int(creased[i]), Int(creased[i + 1]))
            value.crease = amount
            builder.setFlag(Int(creased[i]), Int(creased[i + 1]), value)
        }
        for i in stride(from: 0, to: hard.count, by: 2) {
            var value = builder.flag(Int(hard[i]), Int(hard[i + 1]))
            value.sharp = true
            builder.setFlag(Int(hard[i]), Int(hard[i + 1]), value)
        }
        for i in stride(from: 0, to: cut.count, by: 2) {
            var value = builder.flag(Int(cut[i]), Int(cut[i + 1]))
            value.seam = true
            builder.setFlag(Int(cut[i]), Int(cut[i + 1]), value)
        }
        let mesh = try builder.build(keepingUnused: true)
        let flagged = (0..<mesh.edgeCount).filter { mesh.creases[$0] != 0 || mesh.sharp[$0] || mesh.seams[$0] }.count
        guard flagged == builder.flags.count else {
            throw ModelingError("Base polygons: a crease, sharp edge or seam names two vertices that share no edge")
        }
        self = mesh
        groups = try (c.decodeIfPresent([PolyGroupRecord].self, forKey: .groups) ?? []).map {
            try $0.group(vertexCount: mesh.vertexCount, faceCount: mesh.faceCount)
        }
        normalWeighting = try c.decodeIfPresent(PolyNormalWeighting.self, forKey: .normals)
        if let weighting = normalWeighting {
            guard PolyEdit.deformerModes["weightedNormals"]!.contains(weighting.mode), (1...100).contains(weighting.weight) else {
                throw ModelingError("Base polygons: normal weighting needs mode area, angle or areaAngle and a weight of 1...100")
            }
        }
    }

    static func pack<T: FixedWidthInteger>(_ values: [T]) -> String {
        var data = Data(capacity: values.count * MemoryLayout<T>.size)
        for value in values { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        return data.base64EncodedString()
    }

    static func unpack<T: FixedWidthInteger>(_ text: String) -> [T]? {
        guard let data = Data(base64Encoded: text), data.count % MemoryLayout<T>.size == 0 else { return nil }
        return data.withUnsafeBytes { raw in
            (0..<data.count / MemoryLayout<T>.size).map { T(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * MemoryLayout<T>.size, as: T.self)) }
        }
    }
}
