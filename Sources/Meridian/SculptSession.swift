import Foundation

/// A stroke being drawn. Feed it samples as they arrive; the surface, its
/// normals and its queries are current after each one. The finished result is
/// exactly what `Sculpt.apply` makes of the recorded stroke, however the
/// samples were grouped.
public final class SculptSession {
    /// The surface with the stroke so far.
    public private(set) var sculpt: Sculpt
    /// The stroke with every sample given so far: save this to replay it.
    public private(set) var stroke: SculptStroke
    /// The surface before the stroke.
    public let start: Sculpt

    private let brush: SculptBrush
    private let copies: [BrushSymmetry.Copy]
    private let pivot: V3
    private var sampler: BrushSampler
    private let alpha: SculptStamp?
    private let scratch: SculptScratch
    /// Share of a full pass one dab gives, so that closer dabs each do less.
    private let wholeShare: Float
    /// Share of a whole dab that the dab being applied stands for: less than 1 only for the last one of a stroke.
    private var part: Float = 1
    private var share: Float { wholeShare * part }
    /// Where the last dab went and how wide it was, and whether the stroke has been ended.
    private var lastDab: (position: V3, radius: Float)?
    private var ended = false
    /// Where the stroke's own dabs have landed, relative to the pivot, with a grid to find them by and the
    /// box around them. Kept only for strokes with symmetry whose dabs add up.
    private var trail: [V3] = []
    private var trailCells: [SIMD3<Int32>: [Int32]] = [:]
    private var trailBox: (low: V3, high: V3)?
    /// How much of a whole dab each copy's part of the dab being applied counts for.
    private var counts: [Float] = []
    /// What one straight pass leaves beside its path: `SculptKernel.profile`.
    private let profile: [Float]
    private let paintGroup: Int32

    // What brushes that follow the first sample keep.
    private var origin: SculptFrame?
    private var captured: [Int] = []
    private var travelled: Double = 0
    private var tip: V3?
    /// Face group under the first dab, per symmetry copy.
    private var homeGroups: [Int32]?
    /// By group number, whether `stroke.groups` names it. Nil without that limit.
    private let open: [Bool]?

    /// Begin a stroke. Samples already in `stroke` are applied at once.
    /// `alphas` must hold the texture the stroke names, if it names one.
    public init(_ sculpt: Sculpt, stroke: SculptStroke, alphas: [String: Texture2D] = [:]) throws {
        try stroke.validate()
        self.sculpt = sculpt
        start = sculpt
        self.stroke = stroke
        self.stroke.stroke.samples = []
        brush = stroke.brush
        copies = stroke.stroke.symmetry.copies
        pivot = stroke.stroke.symmetry.pivot
        sampler = BrushSampler(self.stroke.stroke)
        if let settings = stroke.alpha {
            guard let texture = alphas[settings.texture] else { throw ModelingError("No texture named \(settings.texture) for the brush's alpha") }
            alpha = SculptStamp(texture, settings, radius: stroke.stroke.radius, edge: sculpt.topology.edgeLength)
        } else { alpha = nil }
        scratch = SculptScratch(pages: sculpt.pageCount, vertices: sculpt.vertexCount)
        wholeShare = min(1, stroke.stroke.spacing / SculptKernel.width(stroke))
        profile = SculptKernel.profile(stroke, share: wholeShare)
        paintGroup = stroke.invert ? 0 : stroke.group ?? (brush == .group ? (sculpt.faceGroups.max() ?? 0) + 1 : 0)
        open = stroke.groups.map { list in
            var open = [Bool](repeating: false, count: Int(list.max() ?? 0) + 1)
            for group in list { open[Int(group)] = true }
            return open
        }
        self.stroke.group = brush == .group && !stroke.invert ? paintGroup : stroke.group
        try add(stroke.stroke.samples)
    }

    /// Continue the stroke. Returns what a viewer must bring up to date.
    @discardableResult
    public func add(_ samples: [BrushSample]) throws -> SculptUpdate {
        guard stroke.stroke.samples.count + samples.count <= BrushStroke.maximumSamples else {
            throw ModelingError("A stroke takes at most \(BrushStroke.maximumSamples) samples")
        }
        for sample in samples {
            guard PolyBuilder.valid(sample.position), (0...1).contains(sample.pressure),
                  sample.normal.map({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) != false else {
                throw ModelingError("A stroke sample needs a finite position and normal, and a pressure of 0...1")
            }
        }
        var update = SculptUpdate()
        if brush.isCaptured {
            for sample in samples {
                if let last = stroke.stroke.samples.last {
                    let d = D3(sample.position) - D3(last.position)
                    travelled += (d * d).sum().squareRoot()
                }
                stroke.stroke.samples.append(sample)
            }
            if !samples.isEmpty { follow(&update) }
            return update
        }
        for sample in samples {
            stroke.stroke.samples.append(sample)
            for dab in sampler.add(sample) {
                apply(dab, &update)
                lastDab = (dab.position, dab.radius)
            }
        }
        return update
    }

    @discardableResult
    public func add(_ sample: BrushSample) throws -> SculptUpdate { try add([sample]) }

    /// Close the stroke where its last sample is. Dabs are spaced evenly from the first sample, so the path
    /// usually runs on a little past the last of them; this works that last stretch with a dab as much lighter
    /// as the stretch is shorter than the spacing. A stroke then reaches exactly as far as it was drawn, and
    /// two mirrored halves that end on the mirror plane meet there. `finish` does it if it was not done.
    @discardableResult
    public func end() -> SculptUpdate {
        var update = SculptUpdate()
        guard !ended else { return update }
        ended = true
        guard !brush.isCaptured, let from = lastDab, let sample = stroke.stroke.samples.last,
              sampler.count < BrushStroke.maximumDabs else { return update }
        let stretch = length(sample.position - from.position) / (from.radius * stroke.stroke.spacing)
        guard stretch > 1e-3 else { return update }
        let strength = stroke.stroke.strength * (1 + (sample.pressure - 1) * stroke.stroke.pressureStrength)
        part = min(1, stretch)
        apply(BrushDab(position: sample.position, normal: sample.normal, radius: from.radius, strength: strength,
                       travel: sample.position - from.position, index: sampler.count), &update)
        part = 1
        return update
    }

    /// The whole stroke as one edit that can be undone.
    public func finish() -> SculptChange {
        end()
        return SculptChange(from: start, to: &sculpt)
    }

    // MARK: Dabs

    /// Whether the brush measures from the surface as it was at the start, so
    /// that a pass over raised ground finds the ground and not the ridge.
    private var measuresFromStart: Bool {
        brush == .layer || brush == .drawSharp || (brush.isDisplacing && !(stroke.accumulate ?? brush.accumulates))
    }

    private var clampsDepth: Bool { brush == .layer || brush == .mask || (brush.isDisplacing && !(stroke.accumulate ?? brush.accumulates)) }

    private func apply(_ dab: BrushDab, _ update: inout SculptUpdate) {
        guard let frame = frame(for: dab) else { return }
        if brush == .group { paint(frame, &update); return }
        let source = measuresFromStart ? start : sculpt
        let reach = gather(source, frame)
        guard !reach.pages.isEmpty else { return }
        if brush == .smooth {
            smooth(reach, frame, amount: 8 * dab.strength * 5 * share)
        } else {
            if copies.count > 1, brush.addsUp { counts = shares(of: frame) }
            displace(reach, frame, from: source)
            if copies.count > 1, brush.addsUp { remember(frame.center) }
            if stroke.autosmooth > 0, !brush.isPainting { smooth(reach, frame, amount: 4 * stroke.autosmooth * 5 * share) }
        }
        settle(reach.pages, &update)
    }

    /// With symmetry, how much of a whole dab each copy's dab counts for. The copies work one surface, and a
    /// stretch of path counts once however many of them pass over it: a copy whose dab lands where another
    /// copy has already been counts for nothing there, and copies that land on one spot together share the
    /// dab between them. So a stroke along a mirror plane or across it, which lies on top of its own image,
    /// works the surface once, and two halves that end on the plane join as one stroke.
    private func shares(of frame: SculptFrame) -> [Float] {
        let gap = stroke.stroke.spacing * frame.radius, centers = copies.map { $0.direction(frame.center) }
        // How far the other copies' earlier dabs count as the same place: as far as this dab is from the last.
        var near = gap
        if part == 1, let last = trail.last {
            let step = length(frame.center - last)
            if step > 1e-3 * gap { near = step }
        }
        return copies.indices.map { a in
            var together = 0.0, covered: Float = 0
            for b in copies.indices where b != a {
                let t = min(1, length(centers[a] - centers[b]) / gap)
                together += SculptKernel.snapped(Double((1 - t) / (1 + t)))
                covered = max(covered, visited(copies[b].inverse(centers[a]), within: near))
            }
            return Float(1 / (1 + together)) * (1 - covered)
        }
    }

    /// 1 where an earlier dab of the stroke landed within half of `reach` of `p`, falling to 0 at `reach`.
    private func visited(_ p: V3, within reach: Float) -> Float {
        guard let box = trailBox, p.x >= box.low.x - reach, p.y >= box.low.y - reach, p.z >= box.low.z - reach,
              p.x <= box.high.x + reach, p.y <= box.high.y + reach, p.z <= box.high.z + reach else { return 0 }
        let size = trailCell, span = Int32(min(3, (reach / size).rounded(.up)))
        let home = SIMD3<Int32>(Int32((p.x / size).rounded(.down)), Int32((p.y / size).rounded(.down)), Int32((p.z / size).rounded(.down)))
        var closest = Float.infinity
        for x in -span...span {
            for y in -span...span {
                for z in -span...span {
                    guard let cell = trailCells[home &+ SIMD3<Int32>(x, y, z)] else { continue }
                    for i in cell { closest = min(closest, length(trail[Int(i)] - p)) }
                }
            }
        }
        return saturate(2 - 2 * closest / reach)
    }

    /// Edge of the grid over the trail: the widest the stroke's dabs are spaced.
    private var trailCell: Float { stroke.stroke.spacing * stroke.stroke.radius }

    private func remember(_ center: V3) {
        let size = trailCell
        let cell = SIMD3<Int32>(Int32((center.x / size).rounded(.down)), Int32((center.y / size).rounded(.down)), Int32((center.z / size).rounded(.down)))
        trailCells[cell, default: []].append(Int32(trail.count))
        trail.append(center)
        if let box = trailBox {
            trailBox = (V3(min(box.low.x, center.x), min(box.low.y, center.y), min(box.low.z, center.z)),
                        V3(max(box.high.x, center.x), max(box.high.y, center.y), max(box.high.z, center.z)))
        } else {
            trailBox = (center, center)
        }
    }

    /// Recompute a captured brush from the start surface and the last sample.
    private func follow(_ update: inout SculptUpdate) {
        let samples = stroke.stroke.samples, first = samples[0], last = samples[samples.count - 1]
        if origin == nil {
            let dab = BrushDab(position: first.position, normal: first.normal, radius: stroke.stroke.radius, strength: stroke.stroke.strength, travel: .zero, index: 0)
            guard let frame = frame(for: dab) else { return }
            origin = frame
            captured = gather(start, frame).pages
        }
        guard var frame = origin, samples.count > 1, !captured.isEmpty else { return }
        frame.travel = last.position - first.position
        frame.strength = stroke.stroke.strength * (1 + (last.pressure - 1) * stroke.stroke.pressureStrength)
        frame.angle = Double(frame.strength * (stroke.turn ?? 1) * (stroke.invert ? -1 : 1)) * travelled / Double(frame.radius)
        let reach = gather(start, frame)
        displace(reach, frame, from: start, anew: true)
        if stroke.autosmooth > 0 { smooth(reach, frame, amount: 4 * stroke.autosmooth) }
        settle(reach.pages, &update)
    }

    /// Where a dab sits, how it faces and what plane lies under it. Symmetry
    /// copies reuse the answer mirrored, which keeps them exact mirror images.
    private func frame(for dab: BrushDab) -> SculptFrame? {
        let source = measuresFromStart || brush.isCaptured ? start : sculpt
        var frame = SculptFrame(center: dab.position - pivot, radius: dab.radius, strength: dab.strength, normal: dab.normal.map(normalized) ?? .zero)
        frame.index = dab.index
        frame.travel = dab.travel
        if brush == .snakeHook {
            // The tip trails the pointer when the brush is weak, so it is followed on its own.
            let from = tip ?? dab.position
            tip = from + dab.travel * dab.strength
            frame.center = from - pivot
        }
        let depth = 1 + (stroke.depth ?? brush.depth)
        if brush == .snakeHook {
            guard let hit = source.closest(to: frame.center + pivot, within: 2 * frame.radius) else { return nil }
            frame.seed = hit
            frame.normal = hit.normal
        } else {
            guard let hit = source.settled(dab.position, facing: dab.normal, reach: depth * frame.radius, rest: start) else { return nil }
            frame.seed = hit
            frame.center = hit.position - pivot
            if frame.normal == .zero || dot(frame.normal, hit.normal) <= 0 { frame.normal = hit.normal }
        }
        frame.plane = frame.center
        sample(source, &frame)
        let along = frame.travel - frame.normal * dot(frame.travel, frame.normal)
        frame.along = normalized(along)
        if frame.along != .zero { scratch.heading = frame.along }
        alpha?.aim(&frame, heading: scratch.heading)
        if stroke.sameGroup, homeGroups == nil, let face = frame.seed?.face {
            homeGroups = [source.group(face)] + copies.dropFirst().map { copy in
                source.closest(to: copy.point(frame.center + pivot), within: frame.radius).map { source.group($0.face) } ?? -1
            }
        }
        return frame
    }

    /// Average normal and height of the surface under the brush, weighted toward its middle.
    /// A brush smaller than the faces it sits on reads twice as wide.
    private func sample(_ source: Sculpt, _ frame: inout SculptFrame) {
        let view = source.view, facing = frame.normal, center = frame.center + pivot
        for share in [Float(1), 2] {
            let radius = frame.radius * share, pages = source.pages(within: radius, of: center)
            let sums = formParallelMap(pages.count, threads: pages.count > 32 ? ProcessInfo.processInfo.activeProcessorCount : 1) { i -> (D3, D3, Double) in
                var n = D3.zero, p = D3.zero, total = 0.0
                for v in view.range(pages[i]) {
                    let d = view.position(v) - center, distance = dot(d, d)
                    guard distance < radius * radius else { continue }
                    let normal = view.normal(v)
                    guard dot(normal, facing) > 0 else { continue }
                    let x = 1 - distance.squareRoot() / radius, w = Double(x * x * (3 - 2 * x))
                    n += D3(normal) * w
                    p += D3(d) * w
                    total += w
                }
                return (n, p, total)
            }
            var n = D3.zero, p = D3.zero, total = 0.0
            for s in sums {
                n += s.0
                p += s.1
                total += s.2
            }
            guard total > 0 else { continue }
            let normal = normalized(V3(n / total))
            if normal != .zero { frame.normal = normal }
            frame.plane = frame.center + V3(p / total)
            return
        }
    }

    /// The pages a dab can touch, and which symmetry copies reach each.
    private struct Reach {
        var pages: [Int] = []
        /// Copies that reach page `i`: `copies[start[i]..<start[i + 1]]`.
        var start: [Int] = [0]
        var copies: [Int] = []
    }

    private func gather(_ source: Sculpt, _ frame: SculptFrame) -> Reach {
        let radius = frame.radius * brush.reach
        var pairs: [(page: Int, copy: Int)] = []
        for (c, copy) in copies.enumerated() {
            for p in source.pages(within: radius, of: copy.point(frame.center + pivot)) { pairs.append((p, c)) }
        }
        if copies.count > 1 { pairs.sort { ($0.page, $0.copy) < ($1.page, $1.copy) } }
        var reach = Reach()
        for pair in pairs {
            if reach.pages.last != pair.page {
                reach.pages.append(pair.page)
                reach.start.append(reach.copies.count)
            }
            reach.copies.append(pair.copy)
            reach.start[reach.pages.count] = reach.copies.count
        }
        if stroke.connected { flood(source, frame, radius) }
        return reach
    }

    /// Mark what is joined to the brush's center by surface that stays inside the brush.
    private func flood(_ source: Sculpt, _ frame: SculptFrame, _ radius: Float) {
        let view = source.view, tick = scratch.nextTick(), marks = scratch.marks
        let centers = copies.map { $0.point(frame.center + pivot) }
        func inside(_ v: Int) -> Bool {
            let p = view.position(v)
            return centers.contains { let d = p - $0; return dot(d, d) < radius * radius }
        }
        var stack: [Int32] = []
        for (c, center) in centers.enumerated() {
            let seed = c == 0 ? frame.seed : source.closest(to: center, within: frame.radius)
            guard let seed else { continue }
            for k in 0..<3 where marks[Int(seed.vertices[k])] != tick {
                marks[Int(seed.vertices[k])] = tick
                stack.append(seed.vertices[k])
            }
        }
        while let v = stack.popLast() {
            for i in view.rings(Int(v)) {
                let u = view.ring[i]
                guard marks[Int(u)] != tick, inside(Int(u)) else { continue }
                marks[Int(u)] = tick
                stack.append(u)
            }
        }
    }

    /// What decides how much of a dab a vertex gets, apart from its distance.
    private struct Gate {
        let frontOnly, holdBorders, ignoresMask: Bool
        let marks: UnsafeMutablePointer<UInt32>?
        let tick: UInt32
        let homeGroups: [Int32]?
        /// By group number, whether the stroke may work it. Nil when every group is open.
        let open: [Bool]?
    }

    private var gate: Gate {
        Gate(frontOnly: stroke.frontOnly, holdBorders: stroke.holdBorders, ignoresMask: brush == .mask,
             marks: stroke.connected ? scratch.marks : nil, tick: scratch.tick, homeGroups: homeGroups, open: open)
    }

    /// Move every vertex in reach. New values are computed from the old ones
    /// and put in place together, so no vertex sees another half done.
    private func displace(_ reach: Reach, _ frame: SculptFrame, from source: Sculpt, anew: Bool = false) {
        let here = sculpt.view, there = source.view, base = sculpt.base.table, groups = source.groups
        let kernel = SculptKernel(stroke, frame, share: share), gate = gate, copies = copies, pivot = pivot
        let clamps = clampsDepth, falloff = stroke.stroke.profile, hardness = stroke.stroke.hardness, alpha = alpha
        // `mask` and `restore` answer with a share, which has no direction to mirror.
        let scalar = brush == .mask || brush == .restore
        // With symmetry a vertex keeps count of what each copy has given it. For brushes whose dabs add up it
        // takes the sum of what the copies gave, each counted by `shares(of:)`, up to what one pass leaves there
        // and never less than the copy that gave the most. The other brushes follow the copy that has given
        // the most.
        let shared = copies.count > 1 && !anew, sums = shared && brush.addsUp, profile = profile
        if clamps || shared { scratch.prepareAmounts(reach.pages) }
        if shared { scratch.prepareCopyAmounts(reach.pages, reach.start, reach.copies, of: copies.count) }
        let crowding = sums ? counts : [Float](repeating: 1, count: copies.count)
        nonisolated(unsafe) let amounts = scratch.amounts, out = scratch.reserve(reach.pages.count), base_ = base
        nonisolated(unsafe) let copyAmounts = scratch.copyAmounts
        nonisolated(unsafe) let gate_ = gate
        let pages = reach.pages
        let changed = formParallelMap(pages.count, threads: sculptWorkers(pages.count)) { slot -> Bool in
            let p = pages[slot], list = reach.copies[reach.start[slot]..<reach.start[slot + 1]]
            let target = out + slot * SculptPages<V4>.size
            let givens = shared ? list.map { copyAmounts[p * copies.count + $0]! } : []
            var any = false
            for v in there.range(p) {
                let now = here.vertex(v), from = anew ? there.vertex(v) : now
                target[v & 255] = from
                let free = gate_.ignoresMask ? 1 : 1 - from.w
                guard free > 0, gate_.marks == nil || gate_.marks![v] == gate_.tick, !gate_.holdBorders || !there.isBorder(v),
                      gate_.open == nil || there.belongs(v, among: gate_.open!, groups) else {
                    if anew, from != now { any = true }
                    continue
                }
                let rest = there.position(v) - pivot
                var sum = SculptSum(snap: there.positionSnap), squares = D3.zero, cubes = D3.zero
                var single = V3.zero, lone: Float = 0, count = 0
                // What the last copy had given the vertex before this dab, the most any copy has given it after,
                // and what the copies add to their sum with this dab.
                var had: Float = 0, lead: Float = 0, added = 0.0
                var alone = true
                // For brushes whose dabs add up: what the copies would move the vertex between them, and the
                // amount that goes with it.
                var joint = SculptSum(snap: there.positionSnap), planned = 0.0
                // The most one pass may give the vertex, by the copy that allows the most.
                var top: Float = 0
                for (k, c) in list.enumerated() {
                    let copy = copies[c], q = copy.inverse(rest) - frame.center
                    let n = copy.inverse(there.normal(v))
                    let whole = kernel.weight(q, falloff, hardness)
                    guard whole > 0, free > 0 else { continue }
                    // What holds the vertex back: its mask, and facing away when only the front is worked.
                    let share = gate_.frontOnly ? free * SculptKernel.ramp(dot(n, frame.normal) / 0.35) : free
                    let w = whole * share
                    if let homes = gate_.homeGroups, !there.belongs(v, to: homes[c], groups) { continue }
                    guard w > 0 else { continue }
                    let most = clamps || sums ? kernel.ceiling(q, falloff, hardness, profile) * share : 0
                    var u = kernel.offset(q, at: copy.inverse(from.xyz - pivot) - frame.center, normal: n, weight: w)
                    if let alpha { u *= alpha.value(q, normal: n, frame, place: q + frame.center) }
                    if !scalar { u = copy.direction(u) }
                    if shared {
                        let given = givens[k] + (v & 255)
                        had = given.pointee.x
                        given.pointee.y = max(given.pointee.y, most)
                        given.pointee.x = clamps ? min(had + w * kernel.pace, given.pointee.y) : had + w * kernel.pace
                        lead = max(lead, given.pointee.x)
                        added += SculptKernel.snapped(Double(given.pointee.x - had) * Double(crowding[c]))
                        alone = crowding[c] == 1
                        if sums {
                            joint.add(u * crowding[c])
                            planned += SculptKernel.snapped(Double(w * kernel.pace) * Double(crowding[c]))
                        }
                    }
                    count += 1
                    top = max(top, most)
                    (single, lone) = (u, w)
                    let square = Double(w) * Double(w)
                    sum.add(u * (w * w))
                    squares.x += SculptKernel.snapped(square)
                    cubes.x += SculptKernel.snapped(square * Double(w))
                }
                // Weights too small to square leave the vertex where it is.
                guard count == 1 || (count > 1 && squares.x > 0) else {
                    if anew, from != now { any = true }
                    continue
                }
                // Overlapping copies agree on a direction, each counting by the square of its weight. How far the
                // vertex goes along it is settled below, from what the copies have given it between them.
                var move = count == 1 ? single : V3(sum.total / squares.x)
                let weight = count == 1 ? lone : Float(cubes.x / squares.x)
                var gain: Float = 1
                if shared {
                    let slot = amounts[p]! + (v & 255), before = slot.pointee.x, step = weight * kernel.pace
                    slot.pointee.y = max(slot.pointee.y, top)
                    if !clamps, count == 1, alone, had == before, slot.pointee.z == before {
                        // A copy that has the vertex to itself works at full weight, as it would with no symmetry.
                        slot.pointee.x = lead
                        slot.pointee.z = lead
                    } else {
                        slot.pointee.z += Float(added)
                        let next = sums ? max(before, lead, min(slot.pointee.z, slot.pointee.y)) : max(before, lead)
                        if sums, planned > 1e-12 {
                            // The copies' moves add up, cut back together to what the vertex may still take.
                            move = V3(joint.total)
                            gain = Float(Double(next - before) / planned)
                        } else {
                            gain = step > 0 ? (next - before) / step : 0
                        }
                        slot.pointee.x = next
                    }
                } else if clamps {
                    let slot = amounts[p]! + (v & 255)
                    slot.pointee.y = max(slot.pointee.y, top)
                    let next = min(slot.pointee.x + weight * kernel.pace, slot.pointee.y)
                    let step = weight * kernel.pace
                    gain = step > 0 ? max(0, next - slot.pointee.x) / step : 0
                    slot.pointee.x = max(slot.pointee.x, next)
                }
                var result = from
                switch kernel.brush {
                case .mask:
                    result.w = saturate(from.w + move.x * gain)
                case .restore:
                    let home = base_[p][v & 255]
                    result = V4(mix(from.xyz, home.xyz, move.x * gain), from.w)
                default:
                    move *= gain
                    result = V4(from.xyz + move, from.w)
                }
                target[v & 255] = result
                if result != now { any = true }
            }
            return any
        }
        commit(pages, changed)
    }

    /// Average with the neighbors, `amount` times; fractions weaken every pass.
    private func smooth(_ reach: Reach, _ frame: SculptFrame, amount: Float) {
        guard amount > 0 else { return }
        let passes = min(48, max(1, Int(amount.rounded(.up)))), step = min(1, amount / Float(passes)) * 0.7
        let source = measuresFromStart || brush.isCaptured ? start : sculpt
        let there = source.view, groups = source.groups
        let kernel = SculptKernel(stroke, frame, share: share), gate = gate, copies = copies, pivot = pivot
        let falloff = stroke.stroke.profile, hardness = stroke.stroke.hardness, pages = reach.pages
        // How far the brush reaches does not change between passes.
        let weights = scratch.weights(pages.count)
        nonisolated(unsafe) let gate_ = gate, weights_ = weights
        let workers = sculptWorkers(pages.count)
        _ = formParallelMap(pages.count, threads: workers) { slot in
            let p = pages[slot], list = reach.copies[reach.start[slot]..<reach.start[slot + 1]]
            for v in there.range(p) {
                weights_[slot * 256 + (v & 255)] = 0
                let free = 1 - there.vertex(v).w
                guard free > 0, gate_.marks == nil || gate_.marks![v] == gate_.tick,
                      gate_.open == nil || there.belongs(v, among: gate_.open!, groups) else { continue }
                if there.isBorder(v), gate_.holdBorders || there.rings(v).count == 2 { continue }
                let rest = there.position(v) - pivot
                var squares = 0.0, cubes = 0.0
                for c in list {
                    let copy = copies[c]
                    var w = kernel.weight(copy.inverse(rest) - frame.center, falloff, hardness) * free
                    guard w > 0 else { continue }
                    if gate_.frontOnly { w *= SculptKernel.ramp(dot(copy.inverse(there.normal(v)), frame.normal) / 0.35) }
                    if let homes = gate_.homeGroups, !there.belongs(v, to: homes[c], groups) { continue }
                    let square = Double(w) * Double(w)
                    squares += SculptKernel.snapped(square)
                    cubes += SculptKernel.snapped(square * Double(w))
                }
                if squares > 0 { weights_[slot * 256 + (v & 255)] = Float(cubes / squares) }
            }
        }
        for _ in 0..<passes {
            let here = sculpt.view
            nonisolated(unsafe) let out = scratch.reserve(pages.count)
            let changed = formParallelMap(pages.count, threads: workers) { slot -> Bool in
                let target = out + slot * 256
                var any = false
                for v in here.range(pages[slot]) {
                    let now = here.vertex(v), w = weights_[slot * 256 + (v & 255)]
                    target[v & 255] = now
                    guard w > 0 else { continue }
                    let next = V4(mix(now.xyz, here.average(v), w * step), now.w)
                    if next != now { any = true }
                    target[v & 255] = next
                }
                return any
            }
            commit(pages, changed)
        }
    }

    /// Copy the new values of changed pages into the sculpt and note what moved.
    private func commit(_ pages: [Int], _ changed: [Bool]) {
        let source = scratch.vertices!
        for (slot, p) in pages.enumerated() where changed[slot] {
            sculpt.vertices.own(p)
            let target = sculpt.vertices.table[p], new = source + slot * 256
            for k in 0..<sculpt.vertices.range(p).count where target[k] != new[k] {
                if target[k].xyz != new[k].xyz { scratch.moved[4 * p + k >> 6] |= 1 << UInt64(k & 63) }
                scratch.touched[p] = true
                target[k] = new[k]
            }
        }
    }

    /// Bring normals and the query tree up to date with the dab, and report it.
    private func settle(_ pages: [Int], _ update: inout SculptUpdate) {
        let touched = pages.filter { scratch.touched[$0] }
        guard !touched.isEmpty else { return }
        for p in touched { scratch.touched[p] = false }
        nonisolated(unsafe) let moved = scratch.moved
        let dirty = touched.filter { p in (0..<4).contains { moved[4 * p + $0] != 0 } }
        var change = SculptUpdate()
        change.vertexPages = touched
        if !dirty.isEmpty {
            let reach = sculpt.topology.reach(of: dirty), here = sculpt.view
            var box = RayBounds()
            for p in dirty { box.include(sculpt.boxes[sculpt.leafBase + p]) }
            // Which vertices need a new normal: those that moved and their neighbors.
            @Sendable func stale(_ v: Int) -> Bool {
                if moved[4 * (v >> 8) + (v & 255) >> 6] >> UInt64(v & 63) & 1 != 0 { return true }
                for i in here.rings(v) {
                    let u = Int(here.ring[i])
                    if moved[4 * (u >> 8) + (u & 255) >> 6] >> UInt64(u & 63) & 1 != 0 { return true }
                }
                return false
            }
            nonisolated(unsafe) let out = scratch.reserveNormals(reach.count)
            let shaded = formParallelMap(reach.count, threads: sculptWorkers(reach.count)) { slot -> Bool in
                var any = false
                for v in here.range(reach[slot]) {
                    let old = here.normal(v), new = stale(v) ? here.smoothNormal(v) : old
                    out[slot * 256 + (v & 255)] = new
                    if new != old { any = true }
                }
                return any
            }
            for (slot, p) in reach.enumerated() where shaded[slot] {
                sculpt.normals.own(p)
                sculpt.normals.table[p].update(from: out + slot * 256, count: 256)
            }
            sculpt.refit(reach)
            for p in dirty {
                box.include(sculpt.boxes[sculpt.leafBase + p])
                for k in 0..<4 { moved[4 * p + k] = 0 }
            }
            change.vertexPages = (touched + reach.indices.filter { shaded[$0] }.map { reach[$0] }).sorted().uniqued()
            change.moved = true
            change.bounds = (box.low, box.high)
        }
        update.join(change)
    }

    /// Give every face whose middle lies in the brush the stroke's group.
    private func paint(_ frame: SculptFrame, _ update: inout SculptUpdate) {
        let reach = gather(sculpt, frame), view = sculpt.view
        var pages: [Int] = []
        for (slot, p) in reach.pages.enumerated() {
            for f in view.facesOwned(p) where sculpt.groups[f] != paintGroup {
                if let open, !(Int(sculpt.groups[f]) < open.count && open[Int(sculpt.groups[f])]) { continue }
                let c = view.faces[f]
                var middle = view.position(Int(c.x)) + view.position(Int(c.y)) + view.position(Int(c.z))
                if c.w >= 0 { middle += view.position(Int(c.w)) }
                middle /= c.w < 0 ? 3 : 4
                if let marks = gate.marks, marks[Int(c.x)] != gate.tick { continue }
                let normal = view.normal(Int(c.x)) + view.normal(Int(c.y)) + view.normal(Int(c.z))
                let hit = reach.copies[reach.start[slot]..<reach.start[slot + 1]].contains { k in
                    let d = copies[k].inverse(middle - pivot) - frame.center
                    return dot(d, d) < frame.radius * frame.radius
                        && (!stroke.frontOnly || dot(copies[k].inverse(normal), frame.normal) > 0)
                        && (homeGroups == nil || sculpt.groups[f] == homeGroups![k])
                }
                if hit {
                    sculpt.groups[f] = paintGroup
                    if pages.last != f >> 8 { pages.append(f >> 8) }
                }
            }
        }
        var change = SculptUpdate()
        change.facePages = pages.sorted().uniqued()
        update.join(change)
    }
}

extension Sculpt {
    /// Apply one stroke. The same sculpt and stroke give the same bytes every time.
    @discardableResult
    public mutating func apply(_ stroke: SculptStroke, alphas: [String: Texture2D] = [:]) throws -> SculptChange {
        let session = try SculptSession(self, stroke: stroke, alphas: alphas)
        let change = session.finish()
        self = session.sculpt
        return change
    }

    /// Apply strokes in order. On an error nothing is applied and the message names the stroke.
    @discardableResult
    public mutating func apply(_ strokes: [SculptStroke], alphas: [String: Texture2D] = [:]) throws -> SculptChange {
        var copy = self
        for (i, stroke) in strokes.enumerated() {
            do { try copy.apply(stroke, alphas: alphas) } catch { throw ModelingError("Stroke \(i) (\(stroke.brush.rawValue)): \(error)") }
        }
        let change = SculptChange(from: self, to: &copy)
        self = copy
        return change
    }

    /// The surface point a dab belongs to: straight above or below the sample
    /// when the stroke has already moved the surface there, else the nearest.
    func settled(_ p: V3, facing: V3?, reach: Float, rest: Sculpt) -> Hit? {
        let near = closest(to: p, within: reach)
        if let near, near.distance < 1e-3 * reach { return near }
        guard let n = facing.map(normalized) ?? rest.closest(to: p, within: reach)?.normal, n != .zero else { return near }
        let lifted = raycast(from: p + n * reach, direction: -n, within: 2 * reach, frontOnly: true)
        guard let lifted else { return near }
        // A ray from outside can meet another part first; below the sample is then closer.
        if abs(lifted.distance - reach) > 0.5 * reach, let under = raycast(from: p, direction: -n, within: reach, frontOnly: true) { return under }
        return lifted
    }
}

/// Threads for work over a few pages: one core per four pages, so small dabs stay on this one.
func sculptWorkers(_ pages: Int) -> Int {
    min(SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount, max(1, pages / 4))
}

/// Memory a stroke reuses from dab to dab.
final class SculptScratch {
    let moved: UnsafeMutablePointer<UInt64>
    private(set) var vertices: UnsafeMutablePointer<V4>!
    private var vertexRoom = 0
    private var normals: UnsafeMutablePointer<V3>?
    private var normalRoom = 0
    private var shares: UnsafeMutablePointer<Float>?
    private var shareRoom = 0
    var touched: [Bool]
    /// Per vertex, what this stroke has given (x) and the most it may give (y); by page, where used.
    private(set) var amounts: [UnsafeMutablePointer<SIMD4<Float>>?]
    /// The same for each symmetry copy on its own, by page times the number of copies plus the copy.
    private(set) var copyAmounts: [Int: UnsafeMutablePointer<SIMD2<Float>>] = [:]
    private var markStore: UnsafeMutablePointer<UInt32>?
    private let vertexCount: Int
    private(set) var tick: UInt32 = 0
    /// Last direction the stroke went, for stamps that follow it.
    var heading = V3.zero

    init(pages: Int, vertices: Int) {
        moved = .allocate(capacity: 4 * pages)
        moved.initialize(repeating: 0, count: 4 * pages)
        touched = [Bool](repeating: false, count: pages)
        amounts = [UnsafeMutablePointer<SIMD4<Float>>?](repeating: nil, count: pages)
        vertexCount = vertices
    }

    deinit {
        moved.deallocate()
        vertices?.deallocate()
        normals?.deallocate()
        shares?.deallocate()
        markStore?.deallocate()
        for page in amounts { page?.deallocate() }
        for page in copyAmounts.values { page.deallocate() }
    }

    func reserve(_ pages: Int) -> UnsafeMutablePointer<V4> {
        if pages > vertexRoom {
            vertices?.deallocate()
            vertexRoom = pages * 3 / 2 + 8
            vertices = .allocate(capacity: vertexRoom * 256)
        }
        return vertices
    }

    func reserveNormals(_ pages: Int) -> UnsafeMutablePointer<V3> {
        if pages > normalRoom {
            normals?.deallocate()
            normalRoom = pages * 3 / 2 + 8
            normals = .allocate(capacity: normalRoom * 256)
        }
        return normals!
    }

    func weights(_ pages: Int) -> UnsafeMutablePointer<Float> {
        if pages > shareRoom {
            shares?.deallocate()
            shareRoom = pages * 3 / 2 + 8
            shares = .allocate(capacity: shareRoom * 256)
        }
        return shares!
    }

    func prepareAmounts(_ pages: [Int]) {
        for p in pages where amounts[p] == nil {
            let page = UnsafeMutablePointer<SIMD4<Float>>.allocate(capacity: 256)
            page.initialize(repeating: .zero, count: 256)
            amounts[p] = page
        }
    }

    /// Room for every copy that reaches each page: `copies[start[i]..<start[i + 1]]` reach `pages[i]`.
    func prepareCopyAmounts(_ pages: [Int], _ start: [Int], _ copies: [Int], of count: Int) {
        for (slot, p) in pages.enumerated() {
            for c in copies[start[slot]..<start[slot + 1]] where copyAmounts[p * count + c] == nil {
                let page = UnsafeMutablePointer<SIMD2<Float>>.allocate(capacity: 256)
                page.initialize(repeating: .zero, count: 256)
                copyAmounts[p * count + c] = page
            }
        }
    }

    var marks: UnsafeMutablePointer<UInt32> {
        if let markStore { return markStore }
        let store = UnsafeMutablePointer<UInt32>.allocate(capacity: vertexCount)
        store.initialize(repeating: 0, count: vertexCount)
        markStore = store
        return store
    }

    func nextTick() -> UInt32 {
        tick += 1
        return tick
    }
}
