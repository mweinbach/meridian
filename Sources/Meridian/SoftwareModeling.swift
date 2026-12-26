import Foundation

/// The modeling views of one software frame. The renderer shades a pixel of
/// a draw that has a look here through `shade`, in place of its material or
/// over it.
struct SoftwareModeling: @unchecked Sendable {
    /// What shading a pixel reads of its draw's mesh.
    struct Source {
        let look: ModelingLook
        let table: [V3]
        let vertices: [Vertex]
        let indices: [UInt32]
        let tints: [[VertexTint]]
        let edges: [UInt8]?
    }

    /// By draw; nil where the draw has no modeling view.
    let sources: [Source?]
    let gain, rowStep, line: Float
    let orthographic: Bool
    let width, height: Int
    let right, up, forward: V3
    let radii: (Int, Int)
    /// Facing and depth of the nearest surface a cavity view shades, a
    /// pixel each: x and y of the normal as the camera sees it, depth, and
    /// 1 where there is a surface. The frame owns the storage.
    var guide: UnsafeMutablePointer<V4>?

    init?(_ draws: [Draw], exposure: Float, right: V3, up: V3, forward: V3, rowStep: Float, width: Int, height: Int, orthographic: Bool = false) {
        guard draws.contains(where: { $0.display != nil }) else { return nil }
        let sources = draws.map { draw -> Source? in
            guard let look = ModelingLook(draw) else { return nil }
            return Source(look: look, table: ModelingLooks.texels(for: look.view), vertices: draw.mesh.vertices,
                          indices: draw.mesh.indices, tints: draw.mesh.live?.tints ?? [],
                          edges: draw.mesh.topology.polygonEdges)
        }
        guard sources.contains(where: { $0 != nil }) else { return nil }
        self.sources = sources
        gain = exp2f(exposure)
        self.rowStep = rowStep
        self.orthographic = orthographic
        self.width = width
        self.height = height
        self.right = right
        self.up = up
        self.forward = forward
        line = ModelingLook.lineWidth(height: height)
        radii = ModelingLook.cavityRadii(height: height)
    }

    var needsGuide: Bool { sources.contains { ($0?.look.view.cavity ?? 0) > 0 } }

    func usesCavity(_ draw: Int) -> Bool { (sources[draw]?.look.view.cavity ?? 0) > 0 }

    /// The plane of a triangle as a normal turned to face the viewer along `direction`.
    func facet(_ draw: Draw, _ source: Source, triangle: Int, toward direction: V3) -> V3 {
        let a = draw.transform(source.vertices[Int(source.indices[triangle])].position)
        let b = draw.transform(source.vertices[Int(source.indices[triangle + 1])].position)
        let c = draw.transform(source.vertices[Int(source.indices[triangle + 2])].position)
        let n = normalized(cross(b - a, c - a))
        return dot(n, direction) > 0 ? -n : n
    }

    /// Keeps the facing of the nearest surface at a pixel. `depth` is one over the distance along the view.
    func record(x: Int, y: Int, depth: Float, normal: V3) {
        guard let guide else { return }
        let at = guide.advanced(by: y * width + x)
        guard at.pointee.w == 0 || depth > 1 / at.pointee.z else { return }
        at.pointee = V4(dot(normal, right), dot(normal, up), 1 / depth, 1)
    }

    /// How sharply the surface turns at a pixel: above zero on a ridge, below in a crease.
    private func turn(_ x: Int, _ y: Int) -> Float {
        guard let guide else { return 0 }
        let here = guide[y * width + x]
        guard here.w > 0 else { return 0 }
        func bend(_ r: Int) -> Float {
            // A neighbour much nearer or farther is another surface.
            let limit = 8 * Float(r) * (orthographic ? 1 : here.z) * rowStep
            func facing(_ dx: Int, _ dy: Int) -> V4 {
                let px = x + dx, py = y + dy
                guard px >= 0, py >= 0, px < width, py < height else { return here }
                let there = guide[py * width + px]
                return there.w > 0 && abs(there.z - here.z) <= limit ? there : here
            }
            return (facing(r, 0).x - facing(-r, 0).x) + (facing(0, -r).y - facing(0, r).y)
        }
        return 0.5 * (bend(radii.0) + bend(radii.1))
    }

    /// The colour, as the display shows it, of a look's own shading where the surface faces `n`.
    private func painted(_ table: [V3], _ n: V3, _ direction: V3) -> V3 {
        let across = normalized(cross(direction, up)), along = cross(across, direction)
        return ModelingLooks.sample(table, at: ModelingLooks.coordinates(x: dot(n, across), y: dot(n, along), z: -dot(n, direction)))
    }

    /// The light to write for one pixel of a draw with a modeling view.
    /// `position` is the point on the surface relative to the camera,
    /// `direction` the unit ray to it, `depth` its distance along the view
    /// and `lit` the scene's own shading of it for a view that keeps that.
    func shade(_ source: Source, _ draw: Draw, triangle: Int, position p: V3, direction: V3, depth: Float,
               normal smooth: V3, uv: SoftwareUV, lit: V3?, x: Int, y: Int) -> V3 {
        let view = source.look.view
        let i0 = Int(source.indices[triangle]), i1 = Int(source.indices[triangle + 1]), i2 = Int(source.indices[triangle + 2])
        let a = source.vertices[i0], b = source.vertices[i1], c = source.vertices[i2]
        let pa = draw.transform(a.position), pb = draw.transform(b.position), pc = draw.transform(c.position)
        let e1 = pb - pa, e2 = pc - pa
        var facet = normalized(cross(e1, e2))
        let back = (dot(facet, direction) > 0) != source.look.mirrored
        if dot(facet, direction) > 0 { facet = -facet }
        let outward = back ? -smooth : smooth
        let n = view.flat ? facet : outward

        var color: V3
        switch view.shading {
        case .scene:
            color = ModelingTone.display((lit ?? .zero) * gain)
        case .clay, .matcap:
            color = painted(source.table, n, direction)
        case .normals:
            color = ModelingTone.decoded(n * 0.5 + V3(repeating: 0.5))
        case .uvCheck:
            let form = ModelingTone.luminance(painted(source.table, n, direction))
            color = uv.rgb(ModelingLooks.checker) * (0.38 + 0.62 * min(1.25, form / 0.5))
            let stretch = Self.stretch(e1, e2, b.uv - a.uv, c.uv - a.uv)
            color = mix(color, V3(0.9, 0.1, 0.06), 0.6 * softwareSmooth(1.3, 3, stretch))
        }

        if source.look.tinted {
            // The point's shares of the whole triangle, which a triangle cut at the screen's edge keeps.
            let q = p - pa
            let d11 = dot(e1, e1), d12 = dot(e1, e2), d22 = dot(e2, e2), q1 = dot(q, e1), q2 = dot(q, e2)
            let det = d11 * d22 - d12 * d12
            let v = det > 0 ? (d22 * q1 - d12 * q2) / det : 0, w = det > 0 ? (d11 * q2 - d12 * q1) / det : 0
            let tint = Self.tint(source.tints, i0) * (1 - v - w) + Self.tint(source.tints, i1) * v + Self.tint(source.tints, i2) * w
            if tint.w > 1e-4 {
                color = mix(color, ModelingTone.decoded(V3(tint.x, tint.y, tint.z) / tint.w), saturate(tint.w))
            }
        }

        if view.cavity > 0 {
            let bend = turn(x, y)
            let crease = softwareSmooth(0.03, 0.5, -bend), ridge = softwareSmooth(0.03, 0.5, bend)
            color = mix(color, color * 0.25, saturate(0.6 * view.cavity * crease))
            color = mix(color, color * 1.45 + V3(repeating: 0.06), saturate(0.4 * view.cavity * ridge))
        }

        let center = V2(Float(x) + 0.5, Float(y) + 0.5)
        if view.wireframe {
            let sides = source.edges?[triangle / 3] ?? 7
            let ink = wire(pa, pb, pc, sides: sides, at: center, depth: depth)
            // Dark lines, turning light where the surface under them is too dark to show one.
            let pale = 1 - softwareSmooth(0.03, 0.09, ModelingTone.luminance(color))
            color = mix(color, mix(color * 0.12, color + (V3(repeating: 1) - color) * 0.6, pale), ink)
        }

        // Read by index: a pixel takes no hold of the arrays every tile shares.
        if !source.look.rings.isEmpty || !source.look.planes.isEmpty {
            let pixel = (orthographic ? 1 : depth) * rowStep
            func band(_ d: Float, _ wide: Float) -> Float { 1 - softwareSmooth(0.75 * wide * pixel, 1.75 * wide * pixel, d) }
            let rb0 = source.look.ringBasisX, rb1 = source.look.ringBasisY, rb2 = source.look.ringBasisZ
            let rbDet = dot(rb0, cross(rb1, rb2))
            for i in 0..<source.look.rings.count {
                let ring = source.look.rings[i]
                let ringN: V3
                if ring.objectSpace {
                    let nObj = V3(dot(cross(rb1, rb2), smooth), dot(cross(rb2, rb0), smooth), dot(cross(rb0, rb1), smooth))
                    ringN = normalized(rbDet < 0 ? -nObj : nObj)
                } else {
                    ringN = smooth
                }
                guard dot(ringN, ring.normal) > -0.25 else { continue }
                let delta = p - ring.center
                let d: Float
                let invGrad: Float
                if ring.objectSpace {
                    let u = V3(dot(rb0, delta), dot(rb1, delta), dot(rb2, delta))
                    d = length(u)
                    let uHat = d > 1e-12 ? u / d : V3(1, 0, 0)
                    let grad = rb0 * uHat.x + rb1 * uHat.y + rb2 * uHat.z
                    invGrad = 1 / max(length(grad), 1e-12)
                } else {
                    d = length(delta)
                    invGrad = 1
                }
                if d < ring.radius { color = mix(color, ModelingLook.brush, 0.06) }
                let off = abs(d - ring.radius) * invGrad
                color *= 1 - 0.45 * band(off, 2.2)
                color = mix(color, ModelingLook.brush, band(off, 1))
                if ring.inner > 0 { color = mix(color, ModelingLook.brush, 0.5 * band(abs(d - ring.inner) * invGrad, 1)) }
            }
            for i in 0..<source.look.planes.count {
                let plane = source.look.planes[i]
                let q = p - plane.point
                guard plane.side == .zero || dot(q, plane.side) >= 0 else { continue }
                color = mix(color, plane.color, 0.85 * band(abs(dot(q, plane.normal)), 1))
            }
        }
        return ModelingTone.light(color) / gain
    }

    private static func tint(_ pages: [[VertexTint]], _ index: Int) -> V4 {
        let t = pages[index >> LiveMesh.pageShift][index & (LiveMesh.pageSize - 1)]
        let strength = Float(t.strength) / 255
        // Colour times strength, so a vertex with no tint does not darken its neighbours.
        return V4(Float(t.red) / 255 * strength, Float(t.green) / 255 * strength, Float(t.blue) / 255 * strength, strength)
    }

    /// How much longer the texture is laid along one direction of the
    /// surface than across it: 1 for squares that stay square. Infinite
    /// where the triangle has no area in the texture.
    static func stretch(_ e1: V3, _ e2: V3, _ t1: V2, _ t2: V2) -> Float {
        let p11 = dot(e1, e1), p12 = dot(e1, e2), p22 = dot(e2, e2)
        let u11 = (t1 * t1).sum(), u12 = (t1 * t2).sum(), u22 = (t2 * t2).sum()
        let area = p11 * p22 - p12 * p12, mapped = u11 * u22 - u12 * u12
        guard area > 0 else { return 1 }
        let half = 0.5 * (p22 * u11 - 2 * p12 * u12 + p11 * u22) / area, product = mapped / area
        let spread = max(0, half * half - product).squareRoot()
        guard half - spread > 1e-12 * half, half > 0 else { return .infinity }
        return ((half + spread) / (half - spread)).squareRoot()
    }

    /// How much of the pixel centred on `center` the sides of a triangle
    /// cover as lines. Bit k of `sides` draws the side that leaves corner k.
    private func wire(_ a: V3, _ b: V3, _ c: V3, sides: UInt8, at center: V2, depth: Float) -> Float {
        let floor: Float = orthographic ? -.infinity : 0.05 * depth
        func place(_ q: V3) -> V2 {
            let z: Float = orthographic ? 1 : dot(q, forward)
            return V2(Float(width) * 0.5 + dot(q, right) / (z * rowStep), Float(height) * 0.5 - dot(q, up) / (z * rowStep))
        }
        let za = dot(a, forward), zb = dot(b, forward), zc = dot(c, forward)
        let sa = za > floor ? place(a) : .zero, sb = zb > floor ? place(b) : .zero, sc = zc > floor ? place(c) : .zero
        var nearest = Float.infinity, longest: Float = 0
        func side(_ q0: V3, _ q1: V3, _ z0: Float, _ z1: Float, _ s0: V2, _ s1: V2, drawn: Bool) {
            var s0 = s0, s1 = s1
            if z0 <= floor || z1 <= floor {
                // Cut the side where it passes behind the viewer.
                guard z0 > floor || z1 > floor else { return }
                let cut = place(mix(q0, q1, (floor * 1.001 - z0) / (z1 - z0)))
                if z0 <= floor { s0 = cut } else { s1 = cut }
            }
            let d = s1 - s0, q = center - s0, span = (d * d).sum()
            longest = max(longest, span)
            guard drawn else { return }
            let off = q - d * saturate((q * d).sum() / max(1e-9, span))
            nearest = min(nearest, (off * off).sum())
        }
        side(a, b, za, zb, sa, sb, drawn: sides & 1 != 0)
        side(b, c, zb, zc, sb, sc, drawn: sides & 2 != 0)
        side(c, a, zc, za, sc, sa, drawn: sides & 4 != 0)
        guard nearest.isFinite else { return 0 }
        var ink = 1 - softwareSmooth(0.5 * line, 0.5 * line + 1, nearest.squareRoot())
        if min(za, zb, zc) > floor, longest > 0 {
            // Triangles a few pixels across would be all line: let them fade to a tone.
            let area = abs((sb.x - sa.x) * (sc.y - sa.y) - (sb.y - sa.y) * (sc.x - sa.x))
            ink *= saturate(area / longest.squareRoot() / 5)
        }
        return 0.85 * ink
    }
}
