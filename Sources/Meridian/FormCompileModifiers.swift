import Foundation

extension FormCompiler {
    /// A node that reshapes the union of its children.
    mutating func modifier(_ node: FormNode, blend: Float) throws -> FormField {
        let copies = ["mirror", "repeat", "radial"].contains(node.kind)
        let child = try children(node, blend: copies ? 0 : blend)
        func bounded(_ what: String) throws {
            guard child.bounds.isFinite else { throw fail(node, "cannot \(what) a solid with no end, such as a bare plane") }
        }
        switch node.kind {
        case "round": return FormRound(child: child, radius: try measure(node, "radius", node.radius, default: 0.05))
        case "shell": return FormShell(child: child, thickness: try measure(node, "thickness", node.thickness, default: 0.05))
        case "elongate":
            return FormElongate(child: child, half: try vector(node, "size", node.size, default: V3(0, 1, 0), in: 0...100_000) * 0.5)
        case "twist":
            try bounded("twist")
            return FormTwist(child: child, axis: try axis(node, node.axis, default: 1),
                             angle: try measure(node, "angle", node.angle, default: .pi / 2, in: -100...100))
        case "taper":
            try bounded("taper")
            return FormTaper(child: child, axis: try axis(node, node.axis, default: 1),
                             start: try measure(node, "start", node.start, default: 1, in: 0.01...100),
                             end: try measure(node, "end", node.end, default: 0.5, in: 0.01...100))
        case "bend":
            try bounded("bend")
            let along = try axis(node, node.axis, default: 1), toward = try axis(node, node.toward, default: along == 0 ? 1 : 0)
            let angle = try measure(node, "angle", node.angle, default: .pi / 2, in: -6...6)
            guard along != toward, angle != 0 else { throw fail(node, "needs a nonzero angle and a toward axis other than axis") }
            guard let bend = FormBend(child: child, axis: along, toward: toward, angle: angle) else {
                throw fail(node, "the solid is too wide for so tight a bend. Lengthen it, narrow it or reduce the angle")
            }
            return bend
        case "mirror": return FormMirror(child: child, axis: try axis(node, node.axis, default: 0), blend: blend)
        case "repeat": return try repeated(node, child, blend: blend)
        case "radial":
            try bounded("repeat")
            let count = Int(node.count?.values.first ?? 6), angle = try measure(node, "angle", node.angle, default: 2 * .pi, in: -2 * .pi...2 * .pi)
            guard node.count.map({ $0.values.count == 1 }) != false, (2...4096).contains(count), angle != 0 else {
                throw fail(node, "count is one whole number within 2...4096, and angle is not zero")
            }
            let closed = Swift.abs(angle) > 2 * .pi - 1e-4
            let layout = FormRepeat.Layout.radial(axis: try axis(node, node.axis, default: 1), count: count,
                                                  step: closed ? angle / Float(count) : angle / Float(count - 1), closed: closed)
            return FormRepeat(child: child, layout: layout, blend: blend)
        case "strata":
            let thickness = try measure(node, "thickness", node.thickness, default: 0.2)
            let amplitude = try measure(node, "amplitude", node.amplitude, default: thickness * 0.15, in: -100_000...100_000)
            guard amplitude != 0 else { throw fail(node, "amplitude must not be zero") }
            let dip = try measure(node, "angle", node.angle, default: 0, in: -Float.pi / 2...Float.pi / 2)
            let up = try axis(node, node.axis, default: 1), side = (up + 2) % 3
            var normal = V3.zero
            normal[up] = cosf(dip)
            normal[side] = sinf(dip)
            // The groove at a seam is three cells wide a side unless told otherwise, so that the mesh can hold it.
            let groove = try measure(node, "blend", node.blend, default: min(thickness * 0.5, max(thickness * 0.125, detail * 3)), in: 0...thickness * 0.5)
            relief += Swift.abs(amplitude)
            if plain { return child }
            return FormStrata(child: child, normal: normal, thickness: thickness, amplitude: amplitude, seed: (node.seed ?? 1) &+ seed &* 0x85eb_ca6b,
                              seam: groove / (thickness * 0.5))
        case "fracture":
            guard child.bounds.isFinite else { throw fail(node, "cannot fracture a solid with no end, such as a bare plane") }
            let count = Int(node.count?.values.first ?? 8)
            guard node.count.map({ $0.values.count == 1 }) != false, (1...256).contains(count) else { throw fail(node, "count is one whole number within 1...256") }
            let size = child.bounds.high - child.bounds.low
            let depth = try measure(node, "amplitude", node.amplitude, default: min(size.x, size.y, size.z) * 0.15)
            return FormFracture.cut(child, count: count, depth: depth, seed: (node.seed ?? 1) &+ seed &* 0x85eb_ca6b, blend: blend)
        default:
            let rough = try displaced(node, child)
            relief += (rough as? FormDisplace)?.amplitude ?? 0
            return plain ? child : rough
        }
    }

    /// `count` as one number repeats along the `spacing` vector; as three,
    /// it fills a grid whose steps are the components of `spacing`.
    private func repeated(_ node: FormNode, _ child: FormField, blend: Float) throws -> FormField {
        guard child.bounds.isFinite else { throw fail(node, "cannot repeat a solid with no end, such as a bare plane") }
        guard let counts = node.count?.values, counts.count == 1 || counts.count == 3,
              counts.allSatisfy({ $0 >= 1 && $0 <= 4096 && $0 == $0.rounded() }) else {
            throw fail(node, "count is one whole number or three, each within 1...4096")
        }
        let spacing = try point(node, "spacing", node.spacing, default: V3(1, 0, 0)), centered = node.centered ?? false
        func first(_ n: Int32) -> Int32 { centered ? -(n - 1) / 2 : 0 }
        if counts.count == 3 {
            let n = SIMD3<Int32>(Int32(counts[0]), Int32(counts[1]), Int32(counts[2]))
            guard (0..<3).allSatisfy({ n[$0] == 1 || Swift.abs(spacing[$0]) >= 0.0001 }) else {
                throw fail(node, "spacing must be nonzero on every axis that has more than one copy")
            }
            // An even centred count sits half a step off the origin.
            var shift = V3.zero
            if centered { for a in 0..<3 where n[a] % 2 == 0 { shift[a] = -spacing[a] * 0.5 } }
            let grid = FormRepeat(child: child, layout: .grid(spacing: spacing, count: n, first: SIMD3(first(n.x), first(n.y), first(n.z))), blend: blend)
            return shift == .zero ? grid : FormTransform(child: grid, position: shift, rotation: .identity, scale: V3(repeating: 1))
        }
        let step = length(spacing), n = Int32(counts[0])
        guard step >= 0.0001 else { throw fail(node, "spacing must not be zero") }
        // Turn the line onto +Y, repeat there, and turn it back.
        let turn = FormRotation(aligningY: spacing)
        let inverse = FormRotation.transposed(turn)
        let laid = FormTransform(child: child, position: .zero, rotation: inverse, scale: V3(repeating: 1))
        let row = FormRepeat(child: laid, layout: .grid(spacing: V3(0, step, 0), count: SIMD3(1, n, 1), first: SIMD3(0, first(n), 0)), blend: blend)
        let shift = centered && n % 2 == 0 ? -step * 0.5 : 0
        return FormTransform(child: row, position: turn.apply(V3(0, shift, 0)), rotation: turn, scale: V3(repeating: 1))
    }

    private func displaced(_ node: FormNode, _ child: FormField) throws -> FormField {
        let amplitude = try measure(node, "amplitude", node.amplitude, default: 0.05, in: -100_000...100_000)
        guard amplitude != 0 else { throw fail(node, "amplitude must not be zero") }
        let noiseFields: [Any?] = [node.noise, node.frequency, node.seed, node.octaves, node.lacunarity, node.gain]
        let mapFields: [Any?] = [node.channel, node.projection, node.axis, node.size, node.midpoint]
        guard let key = node.map else {
            guard mapFields.allSatisfy({ $0 == nil }) else { throw fail(node, "channel, projection, axis, size and midpoint need a map") }
            guard let kind = FormNoise.Kind(rawValue: node.noise ?? "fbm") else {
                throw fail(node, "noise is one of \(FormNoise.Kind.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            let octaves = node.octaves ?? 4
            guard (1...8).contains(octaves) else { throw fail(node, "octaves must be within 1...8") }
            let noise = FormNoise(kind: kind, seed: (node.seed ?? 1) &+ seed &* 0x85eb_ca6b,
                                  frequency: try measure(node, "frequency", node.frequency, default: 1, in: 0.0001...10_000),
                                  octaves: octaves, lacunarity: try measure(node, "lacunarity", node.lacunarity, default: 2, in: 1...4),
                                  gain: try measure(node, "gain", node.gain, default: 0.5, in: 0.01...1))
            return FormNoiseDisplace(child: child, noise: noise, amplitude: amplitude)
        }
        guard noiseFields.allSatisfy({ $0 == nil }) else { throw fail(node, "choose noise or a map, not both") }
        guard let map = texture(key) else { throw fail(node, "no texture is registered as \(key)") }
        guard let channel = ["red", "green", "blue", "alpha"].firstIndex(of: node.channel ?? "red") else {
            throw fail(node, "channel is red, green, blue or alpha")
        }
        guard let projection = FormMapDisplace.Projection(rawValue: node.projection ?? "planar") else {
            throw fail(node, "projection is one of \(FormMapDisplace.Projection.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        let size = node.size?.values ?? [1, 1]
        guard size.count == 2, size.allSatisfy(FormCompiler.lengths.contains) else { throw fail(node, "size takes two lengths, the metres one repeat of the map covers") }
        return FormMapDisplace(child: child, map: map, projection: projection, axis: try axis(node, node.axis, default: 1),
                               channel: channel, size: V2(size[0], size[1]), amplitude: amplitude,
                               midpoint: try measure(node, "midpoint", node.midpoint, default: 0.5, in: 0...1), detail: detail)
    }
}

extension FormRotation {
    /// The opposite turn.
    static func transposed(_ r: FormRotation) -> FormRotation {
        var t = FormRotation()
        t.x = V3(r.x.x, r.y.x, r.z.x)
        t.y = V3(r.x.y, r.y.y, r.z.y)
        t.z = V3(r.x.z, r.y.z, r.z.z)
        return t
    }
}
