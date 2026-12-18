import Foundation

/// Reads a fill layer's values at any point of the surface.
struct PaintFillSampler: Sendable {
    let channels: [PaintChannel]
    private let constant, given: PaintLanes
    private let color, orm, height, emission: Texture2D?
    private let projection: PaintFill.Projection
    private let scale, cosine, sine, sharpness: Float
    private let blend: Float?
    private let offset: V2
    private let planeU, planeV: V3
    private let resolution: Float

    init(_ fill: PaintFill, channels: [PaintChannel], canvas: SurfacePaintCanvas, place: String) throws {
        self.channels = channels
        var constant = PaintLanes.zero, given = PaintLanes.zero
        if let values = fill.values {
            for channel in values.channels {
                let v = values[channel]!
                for (k, lane) in channel.lanes.enumerated() {
                    constant[lane] = v[k]
                    given[lane] = 1
                }
            }
        }
        self.constant = constant
        self.given = given
        var maps: [String: Texture2D] = [:]
        if let material = fill.material {
            for name in ["color", "orm", "height", "emission"] { maps[name] = canvas.texture(material + "/" + name) }
            guard !maps.isEmpty else { throw ModelingError("\(place): no texture set named \(material). Make one with generateMaterial or generateTexture") }
        }
        if let graph = fill.graph {
            let rendered: TextureGraph.Maps
            do { rendered = try graph.textureGraph.render(threads: canvas.threads) } catch let error as TextureGraphError {
                throw ModelingError("\(place): \(error.message)")
            }
            for (name, sRGB) in [("color", true), ("orm", false), ("height", false), ("emission", true)] {
                if let data = rendered.files[name] { maps[name] = try Texture2D(data: data, sRGB: sRGB) }
            }
        }
        color = maps["color"]
        orm = maps["orm"]
        height = maps["height"]
        emission = maps["emission"]
        projection = fill.projection ?? .uv
        scale = fill.scale ?? 1
        let angle = fill.rotation ?? 0
        cosine = cosf(angle)
        sine = sinf(angle)
        offset = fill.offset ?? .zero
        sharpness = fill.sharpness ?? 8
        blend = fill.blend
        let axis = normalized(fill.axis ?? V3(0, 0, 1))
        let reference = abs(axis.y) < 0.99 ? V3(0, 1, 0) : V3(0, 0, -1)
        planeU = normalized(cross(reference, axis))
        planeV = cross(axis, planeU)
        resolution = Float([color, orm, height, emission].compactMap { $0.map { max($0.levels[0].width, $0.levels[0].height) } }.max() ?? 1)
    }

    @inline(__always) private func place(_ q: V2) -> V2 {
        V2(q.x * cosine - q.y * sine, q.x * sine + q.y * cosine) * scale + offset
    }

    /// Every map at one place of the texture, as lanes.
    @inline(__always) private func read(_ uv: V2, lod: Float) -> PaintLanes {
        var v = PaintLanes.zero
        if let color {
            let c = color.sample(uv, lod: lod)
            v[0] = c.x; v[1] = c.y; v[2] = c.z
        }
        if let orm {
            let m = orm.sample(uv, lod: lod)
            v[9] = m.x; v[3] = m.y; v[4] = m.z
        }
        if let height { v[5] = (height.sample(uv, lod: lod).x - 0.5) * 2 }
        if let emission {
            let e = emission.sample(uv, lod: lod)
            v[6] = e.x; v[7] = e.y; v[8] = e.z
        }
        return v
    }

    /// The fill at a texel of the surface. `meters` is the size of one texel there.
    @inline(__always) func sample(_ texel: (position: V3, normal: V3, uv: V2, triangle: Int), meters: Float, docSize: Float) -> PaintLanes {
        guard color != nil || orm != nil || height != nil || emission != nil else { return constant }
        var v: PaintLanes
        switch projection {
        case .uv:
            v = read(place(texel.uv), lod: log2f(max(1, resolution * scale / docSize)))
        case .plane:
            let p = texel.position
            v = read(place(V2(dot(p, planeU), -dot(p, planeV))), lod: log2f(max(1, resolution * scale * meters)))
        case .box:
            let p = texel.position, n = texel.normal, lod = log2f(max(1, resolution * scale * meters))
            let w: V3
            if let blend {
                let unit = pointwiseMax(n, -n) / max(length(n), 1e-12)
                let peak = unit.max()
                if blend <= 0 {
                    w = unit.x >= peak ? V3(1, 0, 0) : unit.y >= peak ? V3(0, 1, 0) : V3(0, 0, 1)
                } else {
                    let lean = pointwiseMax(unit - V3(repeating: peak - blend), .zero)
                    let sq = lean * lean
                    w = sq / max(sq.sum(), 1e-12)
                }
            } else {
                let raw = V3(powf(abs(n.x), sharpness), powf(abs(n.y), sharpness), powf(abs(n.z), sharpness))
                w = raw / max(raw.sum(), 1e-12)
            }
            v = .zero
            if w.x > 1e-4 { v += read(place(V2(n.x >= 0 ? -p.z : p.z, -p.y)), lod: lod) * w.x }
            if w.y > 1e-4 { v += read(place(V2(p.x, n.y >= 0 ? p.z : -p.z)), lod: lod) * w.y }
            if w.z > 1e-4 { v += read(place(V2(n.z >= 0 ? p.x : -p.x, -p.y)), lod: lod) * w.z }
        }
        return v * (1 - given) + constant
    }
}
