import Foundation

/// One stroke being laid on a layer or its mask, dab by dab. Studio feeds
/// pointer samples as they arrive and uploads the tiles each call returns;
/// a replay feeds a saved stroke's samples the same way, so both leave the
/// same values. Paint and erase keep, for every texel the stroke reaches,
/// the layer as it was and how much the stroke has covered it, so flow adds
/// up within the stroke and never past its opacity.
public final class SurfacePaintStroke {
    private unowned let canvas: SurfacePaintCanvas
    private let state: PaintLayerState
    private let plane: PaintPlane
    private let layer: String
    private let onMask: Bool
    public private(set) var stroke: PaintStroke
    private var sampler: BrushSampler
    private let tool: PaintTool
    private let opacity: Float
    private let copies: [BrushSymmetry.Copy]
    private let through: Bool
    private let depthLimit: Float?
    private let dots: Bool
    /// Per slot of the plane: the value to lay down, and whether the stroke touches it.
    private let values: [SIMD4<Float>]
    private let enabled: [Bool]
    private let stamp: (texture: Texture2D, channel: Int, lod: Float)?
    private var before: [Int: UnsafeMutableBufferPointer<Float>] = [:]
    private var cover: [Int: UnsafeMutableBufferPointer<Float>] = [:]
    /// Last direction of travel of each symmetry copy, for stamps that follow it.
    private var heading: [V3?]
    private var throughScratch: PaintThroughScratch?
    private var finished = false
    /// Every tile the stroke has changed so far.
    public private(set) var touched = Set<Int>()

    init(canvas: SurfacePaintCanvas, state: PaintLayerState, layer: String, stroke: PaintStroke, mask: Bool) throws {
        self.canvas = canvas
        self.state = state
        self.layer = layer
        onMask = mask
        plane = mask ? state.maskPaint! : state.content!
        self.stroke = stroke
        sampler = BrushSampler(stroke.brush, evenCorners: true)
        tool = stroke.tool ?? .paint
        opacity = stroke.opacity ?? 1
        copies = stroke.brush.symmetry.copies
        through = stroke.paintThrough == true
        depthLimit = stroke.depth
        dots = stroke.dots == true
        heading = [V3?](repeating: nil, count: copies.count)
        if mask {
            values = [SIMD4(stroke.mask ?? 1, 0, 0, 0)]
            enabled = [true]
        } else {
            let channels = plane.channels, tool = self.tool
            values = channels.map { c in stroke.values?[c].map { SIMD4($0.x, $0.y, $0.z, 0) } ?? .zero }
            enabled = channels.map { c in tool != .paint || stroke.values?[c] != nil }
        }
        if let s = stroke.stamp {
            guard let texture = canvas.texture(s.texture) else { throw ModelingError("layer \(layer): no stamp texture named \(s.texture)") }
            let side = Float(max(texture.levels[0].width, texture.levels[0].height))
            let texels = 2 * stroke.brush.radius / canvas.atlas.medianTexelMeters
            stamp = (texture, ["r": 0, "g": 1, "b": 2, "a": 3][s.channel ?? "r"]!, max(0, log2f(side / max(texels, 1))))
        } else { stamp = nil }
    }

    deinit {
        for buffer in before.values { buffer.deallocate() }
        for buffer in cover.values { buffer.deallocate() }
    }

    /// Lay the dabs one more sample adds and composite the tiles they reach.
    /// Returns the tiles whose maps changed, for a viewer to upload.
    @discardableResult public func add(_ sample: BrushSample) -> [Int] {
        let tiles = lay(sample)
        return tiles.isEmpty ? [] : canvas.refresh(tiles, heights: state.channels.contains(.height))
    }

    /// Lay one more sample without compositing.
    func lay(_ sample: BrushSample) -> Set<Int> {
        precondition(!finished, "The stroke is finished")
        stroke.brush.samples.append(sample)
        var tiles = Set<Int>()
        let dabs = dots ? (sampler.single(sample).map { [$0] } ?? []) : sampler.add(sample)
        for dab in dabs {
            for (k, copy) in copies.enumerated() { tiles.formUnion(apply(dab.placed(copy), copy: k, reflected: copy.reflected)) }
        }
        touched.formUnion(tiles)
        return tiles
    }

    /// Lay every sample of the stroke as given, without compositing.
    func layAll(_ samples: [BrushSample]) {
        for sample in samples { _ = lay(sample) }
    }

    /// Keep the stroke in the document. Further samples are refused.
    public func finish() {
        guard !finished else { return }
        finished = true
        canvas.record(stroke, layer: layer, mask: onMask)
    }

    /// The dab's picture frame on the surface: two directions across it.
    private func frame(_ n: V3, travel: V3, copy: Int, dab: Int, reflected: Bool) -> (V3, V3) {
        let s = stroke.stamp!
        var across: V3?
        if s.rotation == .follow {
            let along = travel - n * dot(travel, n)
            if length(along) > 1e-12 {
                across = along
                heading[copy] = along
            } else { across = heading[copy] }
        }
        var x: V3, y: V3
        if let across {
            // The picture's x runs along the travel.
            x = normalized(across - n * dot(n, across))
            y = cross(n, x)
        } else {
            // The picture's up runs up the world, or away from a front view on
            // surfaces that face up or down, so a stamp reads upright.
            let up = abs(n.y) < 0.9 ? V3(0, 1, 0) : V3(0, 0, -1)
            y = normalized(up - n * dot(n, up))
            x = cross(y, n)
        }
        var angle = s.angle ?? 0
        if s.rotation == .seeded {
            var h = (s.seed ?? 1) ^ UInt32(truncatingIfNeeded: dab) &* 0x9e37_79b9
            h ^= h >> 16
            h &*= 0x85eb_ca6b
            h ^= h >> 13
            angle += Float(h >> 8) * 0x1p-24 * 2 * .pi
        }
        let c = cosf(angle), si = sinf(angle)
        let tx = x * c + y * si, ty = y * c - x * si
        return (tx, reflected ? -ty : ty)
    }

    /// Apply one placed dab and return the tiles it changed.
    private func apply(_ dab: BrushDab, copy: Int, reflected: Bool) -> Set<Int> {
        let atlas = canvas.atlas
        let rawNormal = dab.normal ?? canvas.tree.closest(to: dab.position)?.normal ?? V3(0, 1, 0)
        let normal = length(rawNormal) > 1e-12 ? normalized(rawNormal) : V3(0, 1, 0)
        let through = self.through
        let limit = through ? (depthLimit ?? (dab.radius * 2)) : 0
        if through {
            let adjacency = canvas.adjacency
            let span = min(limit, max(dab.radius, adjacency.diagonal))
            let scratch = throughScratch ?? PaintThroughScratch()
            throughScratch = scratch
            guard scratch.prepare(center: dab.position, normal: normal, radius: dab.radius, limit: limit,
                                  span: span, adjacency: adjacency, tree: canvas.tree, surface: atlas.surface) else {
                return []
            }
            let reach = atlas.reach(scratch.reachCenter, scratch.reachRadius)
            guard !reach.isEmpty else { return [] }
            return scratch.withView { view in
                applyPrepared(dab, normal: normal, copy: copy, reflected: reflected, reach: reach, throughView: view)
            }
        }
        let reach = atlas.reach(dab.position, dab.radius)
        guard !reach.isEmpty else { return [] }
        return applyPrepared(dab, normal: normal, copy: copy, reflected: reflected, reach: reach, throughView: nil)
    }

    private func applyPrepared(_ dab: BrushDab, normal: V3, copy: Int, reflected: Bool,
                               reach: [(tile: Int, blocks: UInt64)], throughView: PaintThroughView?) -> Set<Int> {
        let atlas = canvas.atlas
        let axes = stamp == nil ? nil : frame(normal, travel: dab.travel, copy: copy, dab: dab.index, reflected: reflected)
        let stride = plane.stride
        for (t, _) in reach {
            let tile = plane.ensure(t)
            if (tool == .paint || tool == .erase), before[t] == nil {
                let copy = UnsafeMutableBufferPointer<Float>.allocate(capacity: tile.count)
                _ = copy.initialize(from: tile)
                before[t] = copy
                let coverage = UnsafeMutableBufferPointer<Float>.allocate(capacity: PaintAtlas.tileTexels)
                coverage.initialize(repeating: 0)
                cover[t] = coverage
            }
        }
        let falloff = stroke.brush.profile, hardness = stroke.brush.hardness, flow = dab.strength
        let center = dab.position, radius = dab.radius, stamp = self.stamp, tool = self.tool, opacity = self.opacity
        let slots = plane.slots, values = self.values, enabled = self.enabled, plane = self.plane
        /// How much the dab reaches one covered texel.
        @Sendable @inline(__always) func weight(_ p: V3, _ n: V3, _ tri: Int) -> Float {
            let q = p - center
            var w: Float
            if let throughView {
                guard let hit = throughView.evaluate(at: p, normal: n, triangle: tri) else { return 0 }
                w = falloff.weight(at: hit.distance / radius, hardness: hardness) * hit.scale
            } else {
                let d = length(q)
                guard d < radius else { return 0 }
                // Leave surfaces that face away from the dab, such as the far side of a thin wall.
                w = falloff.weight(at: d / radius, hardness: hardness) * saturate((dot(n, normal) + 0.1) / 0.4)
            }
            if let stamp, let (x, y) = axes {
                let lx = dot(q, x) / radius, ly = dot(q, y) / radius
                guard abs(lx) < 1, abs(ly) < 1 else { return 0 }
                w *= stamp.texture.sample(V2(0.5 + 0.5 * lx, 0.5 - 0.5 * ly), lod: stamp.lod)[stamp.channel]
            }
            return w * flow
        }
        let tiles = reach.map(\.tile), masks = reach.map(\.blocks)
        // Which reached tiles the dab really changes: a box can reach a tile whose texels all face away.
        let touchedFlags = UnsafeMutableBufferPointer<Bool>.allocate(capacity: tiles.count)
        touchedFlags.initialize(repeating: false)
        defer { touchedFlags.deallocate() }
        switch tool {
        case .paint, .erase:
            let before = tiles.map { self.before[$0]! }, cover = tiles.map { self.cover[$0]! }
            nonisolated(unsafe) let b = before, cv = cover
            let targets = tiles.map { plane.tiles[$0]! }
            nonisolated(unsafe) let out = targets, hit = touchedFlags
            if let view = throughView {
                var totalBlocks = 0
                for mask in masks { totalBlocks += mask.nonzeroBitCount }
                let workers = totalBlocks > 32 ? min(canvas.threads, (totalBlocks + 31) / 32) : 1
                let invRadius = 1 / radius
                let isErase = tool == .erase
                let surface = atlas.surface
                nonisolated(unsafe) let atlasTri = atlas.triangle
                nonisolated(unsafe) let atlasW = atlas.weights
                surface.positions.withUnsafeBufferPointer { posBuf in
                    surface.normals.withUnsafeBufferPointer { normBuf in
                        surface.triangles.withUnsafeBufferPointer { triBuf in
                            nonisolated(unsafe) let positions = posBuf.baseAddress!
                            nonisolated(unsafe) let normals = normBuf.baseAddress!
                            nonisolated(unsafe) let triangles = triBuf.baseAddress!
                            TextureWork.rows(tiles.count, threads: workers) { k in
                                let base = tiles[k] << 12
                                let bRow = b[k], cvRow = cv[k], outRow = out[k]
                                var tileHit = false
                                Self.blocks(masks[k]) { local in
                                    let i = base + local
                                    let tri = Int(atlasTri[i])
                                    guard tri >= 0 else { return }
                                    let kind = view.kind(of: tri)
                                    guard kind != 0 else { return }
                                    let bw = atlasW[i]
                                    let s = Float(bw.x) * (1.0 / 65535), r = Float(bw.y) * (1.0 / 65535), q = 1 - s - r
                                    let c = triangles[tri]
                                    let p = positions[Int(c.x)] * q + positions[Int(c.y)] * s + positions[Int(c.z)] * r
                                    var w: Float
                                    if kind == 2 {
                                        guard let dist = view.evaluateFrontClear(at: p) else { return }
                                        w = falloff.weight(at: dist * invRadius, hardness: hardness)
                                    } else if kind == 1 {
                                        guard let dist = view.evaluateFront(at: p, triangle: tri) else { return }
                                        w = falloff.weight(at: dist * invRadius, hardness: hardness)
                                    } else {
                                        guard let bc = view.backCoords(at: p) else { return }
                                        let rn = normals[Int(c.x)] * q + normals[Int(c.y)] * s + normals[Int(c.z)] * r
                                        guard let res = view.evaluateBack(px: bc.px, py: bc.py, r2xy: bc.r2xy,
                                                                          along: bc.along, rawNormal: rn, triangle: tri) else { return }
                                        w = falloff.weight(at: res.distance * invRadius, hardness: hardness) * res.scale
                                    }
                                    if let stamp, let (x, y) = axes {
                                        let dp = p - center
                                        let lx = dot(dp, x) * invRadius, ly = dot(dp, y) * invRadius
                                        guard abs(lx) < 1, abs(ly) < 1 else { return }
                                        w *= stamp.texture.sample(V2(0.5 + 0.5 * lx, 0.5 - 0.5 * ly), lod: stamp.lod)[stamp.channel]
                                    }
                                    let f = w * flow
                                    guard f > 0 else { return }
                                    tileHit = true
                                    var a = cvRow[local]
                                    a += (opacity - a) * min(1, f)
                                    cvRow[local] = a
                                    for (si, slot) in slots.enumerated() where enabled[si] {
                                        let o = local * stride + slot.offset
                                        let width = slot.width
                                        let oldAlpha = bRow[o + width]
                                        if isErase {
                                            for ch in 0..<width { outRow[o + ch] = bRow[o + ch] }
                                            outRow[o + width] = oldAlpha * (1 - a)
                                        } else {
                                            let alpha = a + oldAlpha * (1 - a)
                                            for ch in 0..<width {
                                                let old = bRow[o + ch]
                                                outRow[o + ch] = alpha > 0 ? (values[si][ch] * a + old * oldAlpha * (1 - a)) / alpha : old
                                            }
                                            outRow[o + width] = alpha
                                        }
                                    }
                                }
                                if tileHit { hit[k] = true }
                            }
                        }
                    }
                }
            } else {
                TextureWork.rows(tiles.count, threads: tiles.count > 2 ? canvas.threads : 1) { k in
                    let base = tiles[k] << 12
                    Self.blocks(masks[k]) { local in
                        let i = base + local
                        guard atlas.triangle[i] >= 0 else { return }
                        let texel = atlas.texel(i), f = weight(texel.position, texel.normal, texel.triangle)
                        guard f > 0 else { return }
                        hit[k] = true
                        var a = cv[k][local]
                        a += (opacity - a) * min(1, f)
                        cv[k][local] = a
                        for (s, slot) in slots.enumerated() where enabled[s] {
                            let o = local * stride + slot.offset
                            let width = slot.width
                            let oldAlpha = b[k][o + width]
                            if tool == .erase {
                                for c in 0..<width { out[k][o + c] = b[k][o + c] }
                                out[k][o + width] = oldAlpha * (1 - a)
                            } else {
                                let alpha = a + oldAlpha * (1 - a)
                                for c in 0..<width {
                                    let old = b[k][o + c]
                                    out[k][o + c] = alpha > 0 ? (values[s][c] * a + old * oldAlpha * (1 - a)) / alpha : old
                                }
                                out[k][o + width] = alpha
                            }
                        }
                    }
                }
            }
        case .blur, .smudge, .clone:
            // Work out every new value from the layer as it stood before this dab, then write them all.
            let width = atlas.width, height = atlas.height
            let scratch = tiles.map { t -> UnsafeMutableBufferPointer<Float> in
                let copy = UnsafeMutableBufferPointer<Float>.allocate(capacity: stride * PaintAtlas.tileTexels)
                _ = copy.initialize(from: plane.tiles[t]!)
                return copy
            }
            defer { for buffer in scratch { buffer.deallocate() } }
            nonisolated(unsafe) let out = scratch, hit = touchedFlags
            let tree = canvas.tree, surface = atlas.surface, travel = dab.travel, offset = stroke.clone ?? .zero
            /// Premultiplied slot values of a texel, reading what its nearest covered texel holds where it lies off the surface.
            @Sendable @inline(__always) func premultiplied(_ j: Int, _ s: Int) -> SIMD4<Float> {
                let k = atlas.triangle[j] >= 0 ? j : Int(atlas.source[j])
                guard k >= 0 else { return .zero }
                let v = plane.read(k, slot: s)
                return SIMD4(v.x * v.w, v.y * v.w, v.z * v.w, v.w)
            }
            TextureWork.rows(tiles.count, threads: tiles.count > 2 ? canvas.threads : 1) { k in
                let base = tiles[k] << 12
                Self.blocks(masks[k]) { local in
                    let i = base + local
                    guard atlas.triangle[i] >= 0 else { return }
                    let texel = atlas.texel(i), f = min(1, weight(texel.position, texel.normal, texel.triangle) * opacity)
                    guard f > 0 else { return }
                    hit[k] = true
                    let (x, y) = atlas.coordinates(i)
                    var sources: [(Int, Float)] = []
                    switch tool {
                    case .blur:
                        for dy in -1...1 {
                            for dx in -1...1 where x + dx >= 0 && y + dy >= 0 && x + dx < width && y + dy < height {
                                sources.append((atlas.index(x + dx, y + dy), 1.0 / 9))
                            }
                        }
                    case .smudge:
                        let shift = atlas.uvOffset(travel, triangle: texel.triangle)
                        let fx = (texel.uv.x - shift.x) * Float(width) - 0.5, fy = (texel.uv.y - shift.y) * Float(height) - 0.5
                        let x0 = Int(fx.rounded(.down)), y0 = Int(fy.rounded(.down)), tx = fx - Float(x0), ty = fy - Float(y0)
                        for (ox, oy, w) in [(0, 0, (1 - tx) * (1 - ty)), (1, 0, tx * (1 - ty)), (0, 1, (1 - tx) * ty), (1, 1, tx * ty)] {
                            sources.append((atlas.index(min(width - 1, max(0, x0 + ox)), min(height - 1, max(0, y0 + oy))), w))
                        }
                    default:
                        guard let hit = tree.closest(to: texel.position + offset) else { return }
                        let c = surface.triangles[hit.triangle]
                        let uv = surface.uvs[Int(c.x)] * hit.weights.x + surface.uvs[Int(c.y)] * hit.weights.y + surface.uvs[Int(c.z)] * hit.weights.z
                        sources.append((atlas.texelIndex(uv), 1))
                    }
                    for (s, slot) in slots.enumerated() where enabled[s] {
                        var sum = SIMD4<Float>.zero, total: Float = 0
                        for (j, w) in sources {
                            sum += premultiplied(j, s) * w
                            total += w
                        }
                        guard total > 0 else { continue }
                        let here = premultiplied(i, s), mixed = here + (sum / total - here) * f
                        let o = local * stride + slot.offset
                        for c in 0..<slot.width { out[k][o + c] = mixed.w > 1e-12 ? mixed[c] / mixed.w : 0 }
                        out[k][o + slot.width] = mixed.w
                    }
                }
            }
            for (k, t) in tiles.enumerated() { _ = plane.tiles[t]!.update(fromContentsOf: scratch[k]) }
        }
        return Set(tiles.indices.filter { touchedFlags[$0] }.map { tiles[$0] })
    }

    /// Call `body` with each texel of the blocks set in `mask`.
    @inline(__always) static func blocks(_ mask: UInt64, _ body: (Int) -> Void) {
        var rest = mask
        while rest != 0 {
            let b = rest.trailingZeroBitCount
            rest &= rest - 1
            let row = (b >> 3) << 3, column = (b & 7) << 3
            for y in row..<(row + 8) {
                for x in column..<(column + 8) { body(y << 6 | x) }
            }
        }
    }
}

extension SurfacePaintCanvas {
    /// The layer and plane a stroke goes to, after checking it fits.
    private func target(_ layer: String, mask: Bool, strokes: [PaintStroke]) throws -> PaintLayerState {
        guard let state = states[layer], let definition = document.layer(layer) else { throw ModelingError("No layer named \(layer)") }
        let place = "layer \(layer)"
        for (i, stroke) in strokes.enumerated() {
            try stroke.validate("\(place) stroke \(i)", onMask: mask)
            if let s = stroke.stamp, texture(s.texture) == nil { throw ModelingError("\(place) stroke \(i): no stamp texture named \(s.texture)") }
        }
        if mask {
            if state.maskPaint == nil { state.maskPaint = PaintPlane(channels: [], tileCount: atlas.tileCount) }
            return state
        }
        guard definition.kind == .paint, let content = state.content else {
            throw ModelingError("\(place) is a \(definition.kind.rawValue) layer; strokes go on paint layers or on masks")
        }
        if let fixed = definition.channels {
            for (i, stroke) in strokes.enumerated() {
                for channel in stroke.values?.channels ?? [] where !fixed.contains(channel) {
                    throw ModelingError("\(place) stroke \(i): the layer does not write \(channel.rawValue). Add it to the layer's channels")
                }
            }
        } else {
            var grown = Set(state.channels)
            for stroke in strokes { grown.formUnion(stroke.values?.channels ?? []) }
            if grown.count != state.channels.count {
                let channels = grown.sorted()
                state.content = content.relaid(channels)
                state.setChannels(channels)
            }
        }
        return state
    }

    /// Lay a saved stroke into a layer state without compositing; used while building.
    func lay(_ stroke: PaintStroke, state: PaintLayerState, mask: Bool, place: String) throws {
        if !mask, state.definition.channels == nil {
            let missing = (stroke.values?.channels ?? []).filter { !state.channels.contains($0) }
            if !missing.isEmpty {
                let channels = Set(state.channels + missing).sorted()
                state.content = state.content!.relaid(channels)
                state.setChannels(channels)
            }
        }
        let session = try SurfacePaintStroke(canvas: self, state: state, layer: state.definition.name,
                                             stroke: stroke.emptied, mask: mask)
        session.layAll(stroke.brush.samples)
    }

    /// Start a live stroke on a paint layer, or on any layer's mask. Feed it
    /// samples with `add`, then `finish` it to keep it in the document. The
    /// stroke's own samples, if any, are laid at once.
    public func beginStroke(_ stroke: PaintStroke, layer: String, mask: Bool = false) throws -> SurfacePaintStroke {
        var probe = stroke
        if probe.brush.samples.isEmpty { probe.brush.samples = [BrushSample(.zero)] }
        let state = try target(layer, mask: mask, strokes: [probe])
        let session = try SurfacePaintStroke(canvas: self, state: state, layer: layer,
                                             stroke: stroke.emptied, mask: mask)
        if !stroke.brush.samples.isEmpty {
            _ = refresh(Set(stroke.brush.samples.flatMap { session.lay($0) }), heights: state.channels.contains(.height))
        }
        return session
    }

    /// Lay finished strokes, keep them in the document and composite the
    /// tiles they reach once at the end. Returns those tiles, ascending.
    /// Nothing changes when a stroke does not fit the layer.
    @discardableResult
    public func paint(_ strokes: [PaintStroke], layer: String, mask: Bool = false) throws -> [Int] {
        let state = try target(layer, mask: mask, strokes: strokes)
        var tiles = Set<Int>()
        for stroke in strokes {
            let session = try SurfacePaintStroke(canvas: self, state: state, layer: layer,
                                                 stroke: stroke.emptied, mask: mask)
            session.layAll(stroke.brush.samples)
            session.finish()
            tiles.formUnion(session.touched)
        }
        return tiles.isEmpty ? [] : refresh(tiles, heights: state.channels.contains(.height))
    }
}

extension BrushStroke {
    /// The same brush with no samples yet.
    var emptied: BrushStroke {
        var copy = self
        copy.samples = []
        return copy
    }
}

extension PaintStroke {
    /// The same stroke settings with no samples yet.
    var emptied: PaintStroke {
        var copy = self
        copy.brush = brush.emptied
        return copy
    }
}
