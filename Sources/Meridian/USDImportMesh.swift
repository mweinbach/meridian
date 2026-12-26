import Foundation

/// UsdGeomMesh to OBJ text, so n-gons go through the engine's own polygon
/// triangulator and normal smoothing. Points are baked into the entity frame.
enum USDImportMesh {
    struct Result {
        let obj: String
        let skipped: Int
    }

    static func obj(_ prim: USDPrim, source: USDSource, bake: USDAffine) throws -> Result {
        let points = source.value(prim, "points")?.items.compactMap(\.v3) ?? []
        let counts = source.value(prim, "faceVertexCounts")?.integers ?? []
        let indices = source.value(prim, "faceVertexIndices")?.integers ?? []
        guard !points.isEmpty, !counts.isEmpty, counts.allSatisfy({ $0 >= 0 }), counts.reduce(0, +) == indices.count,
              indices.allSatisfy({ (0..<points.count).contains($0) }), points.count <= 4_000_000
        else { throw USDError("\(prim.path): invalid mesh topology") }
        let flip = (source.value(prim, "orientation")?.text == "leftHanded") != (bake.determinant < 0)
        let st = primvar(prim, source: source, names: ["primvars:st", "primvars:st0", "primvars:UVMap", "primvars:uv"], type: "texCoord2f[]")
        var normals = primvar(prim, source: source, names: ["primvars:normals"], type: nil)
        if normals == nil, let values = source.value(prim, "normals") {
            normals = (values.items, prim.attributes["normals"]?.metadata["interpolation"]?.text ?? "vertex", nil)
        }
        // No per-prim header: identical geometry must produce identical text to share one asset.
        var text = "# Meridian USD import\n"
        text.reserveCapacity(points.count * 40)
        for p in points { text += "v \(format(bake.apply(p)))\n" }
        let uv = st.map { lookup($0, counts: counts, indices: indices, points: points.count) }
        if let st {
            let scale = source.uvScale(prim)
            for v in st.values {
                let n = v.numbers
                text += "vt \(n.count == 2 ? "\(n[0] * scale.x) \(n[1] * scale.y)" : "0 0")\n"
            }
        }
        let normal = normals.map { lookup($0, counts: counts, indices: indices, points: points.count) }
        if let normals {
            for v in normals.values {
                // The inverse transpose keeps authored normals outward, even through a mirror.
                text += "vn \(format(v.v3.flatMap(bake.normal) ?? D3(0, 1, 0)))\n"
            }
        }
        if normals == nil { text += source.value(prim, "subdivisionScheme")?.text == "none" ? "s off\n" : "s 1\n" }
        var corner = 0, skipped = 0
        for (face, count) in counts.enumerated() {
            defer { corner += count }
            guard count >= 3 else { skipped += 1; continue }
            var ring = Array(corner..<(corner + count))
            if flip { ring.reverse() }
            guard area(ring.map { bake.apply(points[indices[$0]]) }) > 1e-24 else { skipped += 1; continue }
            text += "f"
            for c in ring {
                text += " \(indices[c] + 1)"
                let t = uv?(face, c), n = normal?(face, c)
                if t != nil || n != nil { text += "/" + (t.map { "\($0 + 1)" } ?? "") }
                if let n { text += "/\(n + 1)" }
            }
            text += "\n"
        }
        guard skipped < counts.count else { throw USDError("\(prim.path): no faces with area") }
        return Result(obj: text, skipped: skipped)
    }

    typealias Primvar = (values: [USDValue], interpolation: String, indices: [Int]?)

    static func primvar(_ prim: USDPrim, source: USDSource, names: [String], type: String?) -> Primvar? {
        var candidates = names
        if let type {
            candidates += prim.attributes.filter { $0.value.type == type && $0.key.hasPrefix("primvars:") }.map(\.key).sorted()
        }
        for name in candidates {
            guard let attribute = prim.attributes[name], let value = source.value(prim, name), !value.items.isEmpty else { continue }
            let indices = source.value(prim, name + ":indices")?.integers
            return (value.items, attribute.metadata["interpolation"]?.text ?? "vertex", indices)
        }
        return nil
    }

    /// Element index for a face corner, by interpolation mode.
    static func lookup(_ p: Primvar, counts: [Int], indices: [Int], points: Int) -> ((Int, Int) -> Int?) {
        { face, corner in
            let raw: Int
            switch p.interpolation {
            case "faceVarying": raw = corner
            case "uniform": raw = face
            case "constant": raw = 0
            default: raw = indices[corner]
            }
            let element = p.indices.map { raw < $0.count ? $0[raw] : -1 } ?? raw
            return (0..<p.values.count).contains(element) ? element : nil
        }
    }

    static func area(_ ring: [D3]) -> Double {
        var sum = D3.zero
        for i in 1..<(ring.count - 1) {
            let a = ring[i] - ring[0], b = ring[i + 1] - ring[0]
            sum += D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
        }
        return (sum * sum).sum()
    }

    private static func format(_ v: D3) -> String {
        "\(USDNumber.text(Float(v.x))) \(USDNumber.text(Float(v.y))) \(USDNumber.text(Float(v.z)))"
    }
}
