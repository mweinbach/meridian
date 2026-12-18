import Foundation

/// The nine grooming brush tools shared by Studio and the agent operations.
public enum GroomTool: String, Codable, CaseIterable, Sendable {
    /// Move guide points along the stroke direction, keeping roots and segment lengths.
    case comb
    /// Grow or shrink guides along their own direction by a signed `amount` (meters).
    case length
    /// Cut guides where they cross the brush (in `view` when given, else in 3D).
    case cut
    /// Lift guides away from the surface near the root along the surface normal.
    case puff
    /// Relax bends inside each guide, keeping roots and segment lengths.
    case smooth
    /// Pull nearby guide tips toward their local center.
    case clump
    /// Push guides away from the stroke line on both sides.
    case part
    /// Plant new guides under the brush at `density` (guides per square meter), interpolating neighbors.
    case add
    /// Remove guides whose roots lie under the brush.
    case delete
}

/// One grooming brush stroke: tool, shared `BrushStroke` geometry, and tool-specific fields.
/// Studio and `groomStrokes` pass this exact value to `HairGroom.applying(_:on:)`.
public struct GroomStroke: Codable, Sendable, Equatable {
    public var tool: GroomTool
    public var brush: BrushStroke
    /// Signed length change in meters for `length`, or lift/push override for `puff`/`part`.
    public var amount: Float?
    /// Guides per square meter for `add`.
    public var density: Float?
    /// Optional direction override for `comb` or `part` (such as a single-point stroke).
    public var direction: V3?
    /// Optional seed for deterministic `add` placement.
    public var seed: UInt64?
    /// Optional camera view used by `cut` so guides are trimmed along the sight ray.
    public var view: InspectionView?

    public init(tool: GroomTool, brush: BrushStroke, amount: Float? = nil, density: Float? = nil,
                direction: V3? = nil, seed: UInt64? = nil, view: InspectionView? = nil) {
        self.tool = tool
        self.brush = brush
        self.amount = amount
        self.density = density
        self.direction = direction
        self.seed = seed
        self.view = view
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case tool, brush, amount, density, direction, seed, view
    }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "groom stroke")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            tool: try StrictKeys.choice(GroomTool.self, in: c, forKey: .tool, as: "groom tool"),
            brush: try c.decode(BrushStroke.self, forKey: .brush),
            amount: try c.decodeIfPresent(Float.self, forKey: .amount),
            density: try c.decodeIfPresent(Float.self, forKey: .density),
            direction: try c.decodeIfPresent(V3.self, forKey: .direction),
            seed: try c.decodeIfPresent(UInt64.self, forKey: .seed),
            view: try c.decodeIfPresent(InspectionView.self, forKey: .view)
        )
    }

    public func validate() throws {
        try brush.validate()
        if let amount, !(amount.isFinite && abs(amount) <= 1e6) {
            throw ModelingError("amount must be finite and within ±1000000 m")
        }
        if let density, !(density.isFinite && (0...1e12).contains(density)) {
            throw ModelingError("density must be 0...1000000000000 guides per square meter")
        }
        if let direction, !(direction.x.isFinite && direction.y.isFinite && direction.z.isFinite && length(direction) > 1e-12) {
            throw ModelingError("direction must be a finite nonzero vector")
        }
        if let view { try view.validate() }
    }
}

/// Outcome of applying one `GroomStroke` to a `HairGroom`.
public struct GroomStrokeResult: Sendable, Equatable {
    public let groom: HairGroom
    /// Number of existing guides whose points changed.
    public let moved: Int
    /// Number of newly planted guides.
    public let added: Int
    /// Number of removed guides.
    public let removed: Int
    public var changed: Bool { moved > 0 || added > 0 || removed > 0 }

    public init(groom: HairGroom, moved: Int, added: Int, removed: Int) {
        self.groom = groom
        self.moved = moved
        self.added = added
        self.removed = removed
    }
}

public extension HairGroom {
    /// Canonical JSON encoding with sorted keys so equal grooms produce identical bytes.
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Axis-aligned bounding box of all guide points, or nil when empty.
    var bounds: (low: V3, high: V3)? {
        var lo = V3(repeating: .infinity), hi = V3(repeating: -.infinity)
        for guide in guides {
            for p in guide.points {
                lo = pointwiseMin(lo, p)
                hi = pointwiseMax(hi, p)
            }
        }
        return lo.x <= hi.x ? (lo, hi) : nil
    }

    /// Apply a single grooming stroke to this groom on `surface`, returning the new groom.
    /// Does not modify the receiver; returns it unchanged when no guide is affected.
    func applying(_ stroke: GroomStroke, on surface: GroomSurface) throws -> GroomStrokeResult {
        try stroke.validate()
        try validate()
        guard !stroke.brush.samples.isEmpty else {
            return GroomStrokeResult(groom: self, moved: 0, added: 0, removed: 0)
        }
        var session = try GroomSession(self, stroke: stroke, on: surface)
        for sample in stroke.brush.samples {
            session.add(sample)
        }
        return try session.finish()
    }
}

/// Incremental stroke evaluator backed by `BrushSampler`, used both for live
/// dragging in Studio and by `HairGroom.applying(_:on:)` so live and replayed
/// strokes produce identical bytes.
public struct GroomSession: Sendable {
    public let stroke: GroomStroke
    private let surface: GroomSurface
    private let profile: BrushProfile
    private let hardness: Float
    private let copies: [BrushSymmetry.Copy]
    private let initial: HairGroom
    private let initialCount: Int

    private var sampler: BrushSampler
    private var guides: [HairGroom.Guide]
    private var boxLow: [V3]
    private var boxHigh: [V3]
    private var initialLength: [Float]
    private var initialSegLen: [Float]
    private var moved: [Bool]
    private var deleted: [Bool]
    private var appliedLengthWeight: [Float]
    private var rootNormals: [V3?]
    private var totalPoints: Int
    private var addedCount = 0

    // Lazily populated only for `add`.
    private var addGrid: GroomRootGrid?
    private var addBVH: RayBVH?
    private var addArcLengths: [[Float]] = []
    private var addTotalLengths: [Float] = []
    private var addMinSpacing: Double = 0

    // Reusable per-guide scratch buffers to avoid allocations inside the inner loop.
    private var scratchDelta = [V3](repeating: .zero, count: 96)
    private var scratchWeight = [Float](repeating: 0, count: 96)
    private var scratchOrig = [V3](repeating: .zero, count: 96)
    private var scratchSegLen = [Float](repeating: 0, count: 96)
    private var scratchArc = [Float](repeating: 0, count: 96)

    public init(_ groom: HairGroom, stroke: GroomStroke, on surface: GroomSurface) throws {
        try groom.validate()
        try stroke.validate()
        self.stroke = stroke
        self.surface = surface
        self.profile = stroke.brush.profile
        self.hardness = stroke.brush.hardness
        self.copies = stroke.brush.symmetry.copies
        self.initial = groom
        self.initialCount = groom.guides.count
        self.sampler = BrushSampler(stroke.brush)
        self.guides = groom.guides
        let n = groom.guides.count
        var low = [V3](repeating: .zero, count: n)
        var high = [V3](repeating: .zero, count: n)
        var lengths = [Float](repeating: 0, count: n)
        var segLens = [Float](repeating: 0, count: n)
        var total = 0
        for g in 0..<n {
            let pts = groom.guides[g].points
            total += pts.count
            var lo = pts[0], hi = pts[0]
            var arc: Float = 0
            for i in 1..<pts.count {
                let p = pts[i]
                lo = pointwiseMin(lo, p)
                hi = pointwiseMax(hi, p)
                arc += length(p - pts[i - 1])
            }
            low[g] = lo
            high[g] = hi
            lengths[g] = arc
            segLens[g] = arc / Float(max(1, pts.count - 1))
        }
        self.boxLow = low
        self.boxHigh = high
        self.initialLength = lengths
        self.initialSegLen = segLens
        self.moved = [Bool](repeating: false, count: n)
        self.deleted = [Bool](repeating: false, count: n)
        self.appliedLengthWeight = [Float](repeating: 0, count: n)
        self.rootNormals = [V3?](repeating: nil, count: n)
        self.totalPoints = total

        if stroke.tool == .add {
            let r = Double(stroke.brush.radius)
            let density = Double(stroke.density ?? Float(16.0 / (Double.pi * r * r)))
            if density > 0 {
                // Random sequential addition jams near density * s^2 = 0.696.
                let spacing = 0.78 / density.squareRoot()
                self.addMinSpacing = spacing
                var grid = GroomRootGrid(cellSize: spacing)
                var items: [RayPrimitive] = []
                items.reserveCapacity(n)
                var arcs = [[Float]]()
                arcs.reserveCapacity(n)
                for g in 0..<n {
                    let pts = groom.guides[g].points
                    let root = pts[0]
                    grid.insert(root)
                    var box = RayBounds()
                    box.include(root)
                    items.append(RayPrimitive(box: box, index: g))
                    var frac = [Float](repeating: 0, count: pts.count)
                    let inv = lengths[g] > 0 ? 1 / lengths[g] : 1
                    var acc: Float = 0
                    for i in 1..<pts.count {
                        acc += length(pts[i] - pts[i - 1])
                        frac[i] = acc * inv
                    }
                    frac[pts.count - 1] = 1
                    arcs.append(frac)
                }
                self.addGrid = grid
                self.addBVH = RayBVH(&items, leafSize: 4)
                self.addArcLengths = arcs
                self.addTotalLengths = lengths
            }
        }
    }

    /// Current live preview groom, omitting guides marked for deletion (keeping
    /// at least one guide so the preview remains buildable while dragging).
    public var previewGroom: HairGroom {
        if stroke.tool != .delete {
            return HairGroom(origin: initial.origin, guides: guides, surface: initial.surface)
        }
        var kept: [HairGroom.Guide] = []
        kept.reserveCapacity(guides.count)
        for g in 0..<guides.count where !deleted[g] { kept.append(guides[g]) }
        if kept.isEmpty, let first = initial.guides.first { kept.append(first) }
        return HairGroom(origin: initial.origin, guides: kept, surface: initial.surface)
    }

    /// Feed one sample into the stroke sampler and apply every generated dab.
    public mutating func add(_ sample: BrushSample) {
        let dabs = sampler.add(sample)
        for dab in dabs { applyDab(dab) }
    }

    /// Finalize the stroke, remove deleted guides, and validate the result.
    public func finish() throws -> GroomStrokeResult {
        var movedCount = 0
        var removedCount = 0
        for g in 0..<initialCount {
            if deleted[g] { removedCount += 1 }
            else if moved[g] { movedCount += 1 }
        }
        guard movedCount > 0 || addedCount > 0 || removedCount > 0 else {
            return GroomStrokeResult(groom: initial, moved: 0, added: 0, removed: 0)
        }
        let finalGuides: [HairGroom.Guide]
        if removedCount > 0 {
            var kept: [HairGroom.Guide] = []
            kept.reserveCapacity(guides.count - removedCount)
            for g in 0..<guides.count where !deleted[g] { kept.append(guides[g]) }
            guard !kept.isEmpty else {
                throw ModelingError("Cannot delete every guide; a groom needs at least one guide")
            }
            finalGuides = kept
        } else {
            finalGuides = guides
        }
        let result = HairGroom(origin: initial.origin, guides: finalGuides, surface: initial.surface)
        try result.validate()
        return GroomStrokeResult(groom: result, moved: movedCount, added: addedCount, removed: removedCount)
    }

    // MARK: Dab dispatch

    private mutating func applyDab(_ dab: BrushDab) {
        guard dab.radius > 0, dab.strength > 0 else { return }
        switch stroke.tool {
        case .comb: applyComb(dab)
        case .length: applyLength(dab)
        case .cut: applyCut(dab)
        case .puff: applyPuff(dab)
        case .smooth: applySmooth(dab)
        case .clump: applyClump(dab)
        case .part: applyPart(dab)
        case .add: applyAdd(dab)
        case .delete: applyDelete(dab)
        }
    }

    @inline(__always)
    private static func boxDistSq(_ lo: V3, _ hi: V3, _ p: V3) -> Float {
        let d = pointwiseMax(pointwiseMax(lo - p, p - hi), .zero)
        return dot(d, d)
    }

    @inline(__always)
    private mutating func prepareGuideArc(_ pts: [V3]) -> Int {
        let count = pts.count
        var acc: Float = 0
        scratchArc[0] = 0
        scratchOrig[0] = pts[0]
        for i in 1..<count {
            let p = pts[i]
            scratchOrig[i] = p
            let l = length(p - pts[i - 1])
            scratchSegLen[i - 1] = l
            acc += l
            scratchArc[i] = acc
        }
        if acc > 0 {
            let inv = 1 / acc
            for i in 1..<count { scratchArc[i] *= inv }
        }
        return count
    }

    @inline(__always)
    private mutating func updateBounds(_ g: Int) {
        let pts = guides[g].points
        var lo = pts[0], hi = pts[0]
        for i in 1..<pts.count {
            let p = pts[i]
            lo = pointwiseMin(lo, p)
            hi = pointwiseMax(hi, p)
        }
        boxLow[g] = lo
        boxHigh[g] = hi
    }

    @inline(__always)
    private mutating func rootNormal(of g: Int) -> V3 {
        if let cached = rootNormals[g] { return cached }
        let root = guides[g].points[0]
        let n: V3
        if let hit = surface.tree.closest(to: root) {
            n = surface.normal(at: hit)
        } else {
            let d = guides[g].points[1] - root
            n = length(d) > 1e-8 ? normalized(d) : V3(0, 1, 0)
        }
        rootNormals[g] = n
        return n
    }

    /// Enforce each segment's original length from root (`points[0]`, pinned) to tip.
    @inline(__always)
    private static func enforceLengths(into pts: inout [V3], orig: [V3], segLen: [Float], count: Int) {
        pts.withUnsafeMutableBufferPointer { buf in
            for i in 1..<count {
                let prev = buf[i - 1]
                let d = buf[i] - prev
                let len = length(d)
                let target = segLen[i - 1]
                if len > target * 1e-9 {
                    buf[i] = prev + d * (target / len)
                } else {
                    let od = orig[i] - orig[i - 1]
                    let olen = length(od)
                    let dir = olen > 0 ? od / olen : V3(0, 1, 0)
                    buf[i] = prev + dir * target
                }
            }
        }
    }

    // MARK: Comb

    private mutating func applyComb(_ dab: BrushDab) {
        let travelLen = length(dab.travel)
        let hasTravel = travelLen > dab.radius * 1e-12
        let moveBase: V3
        if let dir = stroke.direction {
            moveBase = normalized(dir) * (hasTravel ? travelLen : dab.radius * 0.5)
        } else if hasTravel {
            moveBase = dab.travel
        } else {
            return
        }
        let r = dab.radius, r2 = r * r, invR = 1 / r
        let copyCount = copies.count
        var copyPos = [V3](repeating: .zero, count: copyCount)
        var copyMove = [V3](repeating: .zero, count: copyCount)
        for c in 0..<copyCount {
            let copy = copies[c]
            copyPos[c] = copy.point(dab.position)
            copyMove[c] = copy.direction(moveBase) * dab.strength
        }
        let n = guides.count
        for g in 0..<n {
            if deleted[g] { continue }
            var anyHit = false
            let lo = boxLow[g], hi = boxHigh[g]
            for c in 0..<copyCount {
                if Self.boxDistSq(lo, hi, copyPos[c]) < r2 { anyHit = true; break }
            }
            if !anyHit { continue }
            let count = prepareGuideArc(guides[g].points)
            var touched = false
            for i in 1..<count { scratchDelta[i] = .zero }
            for c in 0..<copyCount {
                let center = copyPos[c]
                if Self.boxDistSq(lo, hi, center) >= r2 { continue }
                let mv = copyMove[c]
                for i in 1..<count {
                    let d = scratchOrig[i] - center
                    let d2 = dot(d, d)
                    if d2 >= r2 { continue }
                    let w = profile.weight(at: d2.squareRoot() * invR, hardness: hardness) * scratchArc[i]
                    if w > 0 {
                        scratchDelta[i] += mv * w
                        touched = true
                    }
                }
            }
            if !touched { continue }
            guides[g].points.withUnsafeMutableBufferPointer { buf in
                for i in 1..<count { buf[i] += scratchDelta[i] }
            }
            Self.enforceLengths(into: &guides[g].points, orig: scratchOrig, segLen: scratchSegLen, count: count)
            updateBounds(g)
            moved[g] = true
        }
    }

    // MARK: Length

    private mutating func applyLength(_ dab: BrushDab) {
        let amount = stroke.amount ?? (stroke.brush.radius * 0.5)
        guard amount != 0 else { return }
        let r = dab.radius, r2 = r * r, invR = 1 / r
        let copyPos = copies.map { $0.point(dab.position) }
        for g in 0..<guides.count {
            if deleted[g] { continue }
            let lo = boxLow[g], hi = boxHigh[g]
            var anyHit = false
            for cp in copyPos { if Self.boxDistSq(lo, hi, cp) < r2 { anyHit = true; break } }
            if !anyHit { continue }
            let pts = guides[g].points
            var sumW: Float = 0
            for cp in copyPos {
                var best: Float = 0
                for p in pts {
                    let d2 = dot(p - cp, p - cp)
                    if d2 < r2 {
                        let w = profile.weight(at: d2.squareRoot() * invR, hardness: hardness)
                        if w > best { best = w }
                    }
                }
                sumW += best * dab.strength
            }
            let effW = min(1, sumW)
            let prevW = appliedLengthWeight[g]
            guard effW > prevW + 1e-7 else { continue }
            appliedLengthWeight[g] = effW
            let delta = amount * (effW - prevW)
            let initLen = initialLength[g]
            let targetSeg = max(initialSegLen[g], initLen * 0.01)
            // A share of the guide's own length, so a groom at any scale shrinks alike; the floor only keeps
            // the last segment well above the 1e-7 m that validate() refuses.
            let minLen = max(initLen * 0.05, 1e-6)
            if delta > 0 {
                growGuide(g, by: delta, targetSeg: targetSeg)
            } else {
                shrinkGuide(g, by: -delta, minLen: minLen, targetSeg: targetSeg)
            }
        }
    }

    private mutating func growGuide(_ g: Int, by amount: Float, targetSeg: Float) {
        var pts = guides[g].points
        let oldCount = pts.count
        var tipDir = pts[oldCount - 1] - pts[oldCount - 2]
        let lastLen = length(tipDir)
        guard lastLen > 1e-12 else { return }
        tipDir /= lastLen
        let headRoom = max(0, 9999 - length(pts[oldCount - 1]))
        let addLen = min(amount, headRoom)
        guard addLen > 1e-12 else { return }
        let roomForPoints = min(96 - oldCount, 131_072 - totalPoints)
        let combined = lastLen + addLen
        if combined <= targetSeg * 1.5 || roomForPoints <= 0 {
            pts[oldCount - 1] += tipDir * addLen
        } else {
            let needed = min(roomForPoints, max(1, Int((combined / targetSeg).rounded()) - 1))
            let start = pts[oldCount - 2]
            let step = combined / Float(needed + 1)
            pts.removeLast()
            for k in 1...(needed + 1) {
                pts.append(start + tipDir * (step * Float(k)))
            }
        }
        totalPoints += pts.count - oldCount
        guides[g].points = pts
        updateBounds(g)
        moved[g] = true
    }

    private mutating func shrinkGuide(_ g: Int, by amount: Float, minLen: Float, targetSeg: Float) {
        var pts = guides[g].points
        let oldCount = pts.count
        var currentLen: Float = 0
        for i in 1..<oldCount { currentLen += length(pts[i] - pts[i - 1]) }
        let allowed = min(amount, max(0, currentLen - minLen))
        guard allowed > 1e-12 else { return }
        var remaining = allowed
        while pts.count > 2 {
            let a = pts[pts.count - 2], b = pts[pts.count - 1]
            let seg = length(b - a)
            if remaining >= seg {
                remaining -= seg
                pts.removeLast()
            } else {
                let frac = remaining / seg
                pts[pts.count - 1] = mix(b, a, frac)
                remaining = 0
                break
            }
        }
        if remaining > 0, pts.count == 2 {
            let a = pts[0], b = pts[1]
            let seg = length(b - a)
            if seg > minLen {
                let nextLen = max(minLen, seg - remaining)
                pts[1] = a + (b - a) * (nextLen / seg)
            }
        }
        // Collapse a tiny trailing stub if one remains and the guide still has interior points.
        while pts.count > 2 {
            let tail = length(pts[pts.count - 1] - pts[pts.count - 2])
            if tail < max(targetSeg * 0.2, 1e-6) {
                let tip = pts.removeLast()
                if length(tip - pts[pts.count - 2]) > 1e-6 {
                    pts[pts.count - 1] = tip
                }
            } else {
                break
            }
        }
        totalPoints += pts.count - oldCount
        guides[g].points = pts
        updateBounds(g)
        moved[g] = true
    }

    // MARK: Cut

    /// Smallest `t in [0, 1]` where segment `(a, b)` enters the sphere `(center, radius)`.
    private static func segmentSphereEntry(_ a: V3, _ b: V3, center: V3, radius: Float) -> Float? {
        let ax = Double(a.x - center.x), ay = Double(a.y - center.y), az = Double(a.z - center.z)
        let r = Double(radius), r2 = r * r
        let c = ax * ax + ay * ay + az * az - r2
        if c <= 0 { return 0 }
        let vx = Double(b.x - a.x), vy = Double(b.y - a.y), vz = Double(b.z - a.z)
        let qa = vx * vx + vy * vy + vz * vz
        guard qa > 0 else { return nil }
        let qb = ax * vx + ay * vy + az * vz
        let disc = qb * qb - qa * c
        guard disc >= 0 else { return nil }
        let t = (-qb - disc.squareRoot()) / qa
        return (0...1).contains(t) ? Float(t) : nil
    }

    /// Smallest `t in [0, 1]` where segment `(a, b)` enters the forward cone
    /// from `eye` along unit `dir` with half-angle tangent `slope`.
    private static func segmentConeEntry(_ a: V3, _ b: V3, eye: V3, dir: V3, slope: Double) -> Float? {
        let ux = Double(a.x - eye.x), uy = Double(a.y - eye.y), uz = Double(a.z - eye.z)
        let vx = Double(b.x - a.x), vy = Double(b.y - a.y), vz = Double(b.z - a.z)
        let dx = Double(dir.x), dy = Double(dir.y), dz = Double(dir.z)
        let uDot = ux * dx + uy * dy + uz * dz
        let vDot = vx * dx + vy * dy + vz * dz
        if uDot <= 0 && uDot + vDot <= 0 { return nil }
        let k2 = slope * slope
        let upx = ux - uDot * dx, upy = uy - uDot * dy, upz = uz - uDot * dz
        let vpx = vx - vDot * dx, vpy = vy - vDot * dy, vpz = vz - vDot * dz
        let qc = upx * upx + upy * upy + upz * upz - k2 * uDot * uDot
        if qc <= 0 && uDot > 0 { return 0 }
        let qa = vpx * vpx + vpy * vpy + vpz * vpz - k2 * vDot * vDot
        let qb = upx * vpx + upy * vpy + upz * vpz - k2 * uDot * vDot
        var best: Double?
        func consider(_ t: Double) {
            guard t >= 0 && t <= 1, uDot + t * vDot > 0 else { return }
            if best == nil || t < best! { best = t }
        }
        if abs(qa) < 1e-18 {
            if abs(qb) > 1e-18 { consider(-qc / (2 * qb)) }
        } else {
            let disc = qb * qb - qa * qc
            if disc >= 0 {
                let s = disc.squareRoot()
                consider((-qb - s) / qa)
                consider((-qb + s) / qa)
            }
        }
        return best.map(Float.init)
    }

    private mutating func applyCut(_ dab: BrushDab) {
        let r = dab.radius
        struct Cone { let eye, dir: V3; let slope: Double; let depth: Float }
        var cones: [Cone]?
        if let view = stroke.view {
            var list: [Cone] = []
            for copy in copies {
                let eye = copy.point(view.eye)
                let center = copy.point(dab.position)
                let axis = center - eye
                let depth = length(axis)
                if depth > 1e-12 {
                    list.append(Cone(eye: eye, dir: axis / depth, slope: Double(r) / Double(depth), depth: depth))
                }
            }
            if !list.isEmpty { cones = list }
        }
        let copyPos = copies.map { $0.point(dab.position) }
        let r2 = r * r
        for g in 0..<guides.count {
            if deleted[g] { continue }
            if cones == nil {
                var anyHit = false
                for cp in copyPos { if Self.boxDistSq(boxLow[g], boxHigh[g], cp) <= r2 { anyHit = true; break } }
                if !anyHit { continue }
            }
            let pts = guides[g].points
            var bestSeg = pts.count
            var bestT: Float = 2
            var bestPoint = pts[pts.count - 1]
            if let cones {
                let center = (boxLow[g] + boxHigh[g]) * 0.5
                let bRad = Double(length(boxHigh[g] - boxLow[g]) * 0.5)
                for cone in cones {
                    let depth = Double(dot(center - cone.eye, cone.dir))
                    if depth + bRad <= 0 { continue }
                    let perp = center - cone.eye - cone.dir * Float(depth)
                    let maxAllowed = max(0, depth + bRad) * cone.slope + bRad * (1 + cone.slope * cone.slope).squareRoot()
                    if Double(length(perp)) > maxAllowed { continue }
                    for i in 0..<(pts.count - 1) {
                        guard let t = Self.segmentConeEntry(pts[i], pts[i + 1], eye: cone.eye, dir: cone.dir, slope: cone.slope) else { continue }
                        if i > bestSeg || (i == bestSeg && t >= bestT) { break }
                        let hit = mix(pts[i], pts[i + 1], t)
                        if surface.tree.blocks(from: cone.eye, to: hit, margin: max(1e-6, cone.depth * 1e-4)) { continue }
                        bestSeg = i
                        bestT = t
                        bestPoint = hit
                        break
                    }
                }
            } else {
                for cp in copyPos {
                    for i in 0..<(pts.count - 1) {
                        guard let t = Self.segmentSphereEntry(pts[i], pts[i + 1], center: cp, radius: r) else { continue }
                        if i > bestSeg || (i == bestSeg && t >= bestT) { break }
                        bestSeg = i
                        bestT = t
                        bestPoint = mix(pts[i], pts[i + 1], t)
                        break
                    }
                }
            }
            guard bestSeg < pts.count - 1 else { continue }
            var cut = Array(pts.prefix(bestSeg + 1))
            // A share of the guide's own length, so a groom at any scale cuts alike; the floor only keeps
            // the stub well above the 1e-7 m segment that validate() refuses.
            let minLen = max(initialLength[g] * 0.01, 1e-6)
            let lastDist = length(bestPoint - cut[cut.count - 1])
            if cut.count == 1 {
                if lastDist >= minLen {
                    cut.append(bestPoint)
                } else {
                    let dir = normalized(pts[1] - pts[0])
                    let stub = pts[0] + (dir == .zero ? V3(0, 1, 0) : dir) * min(minLen, length(pts[1] - pts[0]))
                    cut.append(stub)
                }
            } else if lastDist > max(initialSegLen[g] * 0.1, 1e-6) {
                cut.append(bestPoint)
            } else {
                cut[cut.count - 1] = bestPoint
            }
            // Enforce total length >= minLen.
            var arc: Float = 0
            for i in 1..<cut.count { arc += length(cut[i] - cut[i - 1]) }
            if arc < minLen {
                let dir = normalized(pts[1] - pts[0])
                cut = [pts[0], pts[0] + (dir == .zero ? V3(0, 1, 0) : dir) * min(minLen, initialLength[g])]
            }
            if cut == pts { continue }
            totalPoints += cut.count - pts.count
            guides[g].points = cut
            updateBounds(g)
            moved[g] = true
        }
    }

    // MARK: Puff

    private mutating func applyPuff(_ dab: BrushDab) {
        let lift = stroke.amount ?? (dab.radius * 0.25)
        guard lift != 0 else { return }
        let r = dab.radius, r2 = r * r, invR = 1 / r
        let copyPos = copies.map { $0.point(dab.position) }
        for g in 0..<guides.count {
            if deleted[g] { continue }
            let lo = boxLow[g], hi = boxHigh[g]
            var anyHit = false
            for cp in copyPos { if Self.boxDistSq(lo, hi, cp) < r2 { anyHit = true; break } }
            if !anyHit { continue }
            let count = prepareGuideArc(guides[g].points)
            var touched = false
            for i in 1..<count { scratchWeight[i] = 0 }
            for cp in copyPos {
                if Self.boxDistSq(lo, hi, cp) >= r2 { continue }
                let rootD2 = dot(scratchOrig[0] - cp, scratchOrig[0] - cp)
                let rootFalloff = rootD2 < r2 ? profile.weight(at: rootD2.squareRoot() * invR, hardness: hardness) : 0
                for i in 1..<count {
                    let d2 = dot(scratchOrig[i] - cp, scratchOrig[i] - cp)
                    let ptFalloff = d2 < r2 ? profile.weight(at: d2.squareRoot() * invR, hardness: hardness) : 0
                    let falloff = max(rootFalloff, ptFalloff)
                    if falloff > 0 {
                        scratchWeight[i] += falloff * dab.strength
                        touched = true
                    }
                }
            }
            if !touched { continue }
            let normal = rootNormal(of: g)
            guides[g].points.withUnsafeMutableBufferPointer { buf in
                for i in 1..<count {
                    let w = min(1, scratchWeight[i]) * (1 - scratchArc[i])
                    if w > 0 { buf[i] += normal * (lift * w) }
                }
            }
            Self.enforceLengths(into: &guides[g].points, orig: scratchOrig, segLen: scratchSegLen, count: count)
            updateBounds(g)
            moved[g] = true
        }
    }

    // MARK: Smooth

    private mutating func applySmooth(_ dab: BrushDab) {
        let r = dab.radius, r2 = r * r, invR = 1 / r
        let copyPos = copies.map { $0.point(dab.position) }
        for g in 0..<guides.count {
            if deleted[g] { continue }
            let ptsCount = guides[g].points.count
            if ptsCount < 3 { continue }
            let lo = boxLow[g], hi = boxHigh[g]
            var anyHit = false
            for cp in copyPos { if Self.boxDistSq(lo, hi, cp) < r2 { anyHit = true; break } }
            if !anyHit { continue }
            let count = prepareGuideArc(guides[g].points)
            var touched = false
            for i in 1..<(count - 1) { scratchWeight[i] = 0 }
            for cp in copyPos {
                if Self.boxDistSq(lo, hi, cp) >= r2 { continue }
                for i in 1..<(count - 1) {
                    let d = scratchOrig[i] - cp
                    let d2 = dot(d, d)
                    if d2 >= r2 { continue }
                    let w = profile.weight(at: d2.squareRoot() * invR, hardness: hardness) * dab.strength
                    if w > 0 {
                        scratchWeight[i] += w
                        touched = true
                    }
                }
            }
            if !touched { continue }
            guides[g].points.withUnsafeMutableBufferPointer { buf in
                for i in 1..<(count - 1) {
                    let w = min(1, scratchWeight[i]) * 0.5
                    guard w > 0 else { continue }
                    let left = scratchSegLen[i - 1], right = scratchSegLen[i]
                    let span = left + right
                    let avg = span > 0 ? (scratchOrig[i - 1] * right + scratchOrig[i + 1] * left) / span
                                       : (scratchOrig[i - 1] + scratchOrig[i + 1]) * 0.5
                    buf[i] = mix(scratchOrig[i], avg, w)
                }
            }
            Self.enforceLengths(into: &guides[g].points, orig: scratchOrig, segLen: scratchSegLen, count: count)
            updateBounds(g)
            moved[g] = true
        }
    }

    // MARK: Clump

    private mutating func applyClump(_ dab: BrushDab) {
        let r = dab.radius, r2 = r * r, invR = 1 / r
        let copyCount = copies.count
        let copyPos = copies.map { $0.point(dab.position) }
        var sumTarget = [Int: V3]()
        var sumWeight = [Int: Float]()
        var candidates: [(g: Int, w: Float)] = []
        for c in 0..<copyCount {
            let center = copyPos[c]
            candidates.removeAll(keepingCapacity: true)
            var tipSum = V3.zero
            var wSum: Float = 0
            for g in 0..<guides.count {
                if deleted[g] { continue }
                if Self.boxDistSq(boxLow[g], boxHigh[g], center) >= r2 { continue }
                let pts = guides[g].points
                var bestD2 = r2
                for p in pts {
                    let d2 = dot(p - center, p - center)
                    if d2 < bestD2 { bestD2 = d2 }
                }
                guard bestD2 < r2 else { continue }
                let w = profile.weight(at: bestD2.squareRoot() * invR, hardness: hardness)
                guard w > 0 else { continue }
                candidates.append((g, w))
                tipSum += pts[pts.count - 1] * w
                wSum += w
            }
            guard candidates.count >= 2, wSum > 0 else { continue }
            let localCenter = tipSum / wSum
            for (g, w) in candidates {
                let eff = w * dab.strength
                sumTarget[g, default: .zero] += localCenter * eff
                sumWeight[g, default: 0] += eff
            }
        }
        guard !sumWeight.isEmpty else { return }
        for g in sumWeight.keys.sorted() {
            let wTotal = sumWeight[g]!
            guard wTotal > 0 else { continue }
            let targetCenter = sumTarget[g]! / wTotal
            let factor = min(1, wTotal) * 0.5
            let count = prepareGuideArc(guides[g].points)
            let tip = scratchOrig[count - 1]
            let delta = (targetCenter - tip) * factor
            guard length(delta) > initialLength[g] * 1e-9 else { continue }
            guides[g].points.withUnsafeMutableBufferPointer { buf in
                for i in 1..<count {
                    let t = scratchArc[i]
                    buf[i] += delta * (t * t)
                }
            }
            Self.enforceLengths(into: &guides[g].points, orig: scratchOrig, segLen: scratchSegLen, count: count)
            updateBounds(g)
            moved[g] = true
        }
    }

    // MARK: Part

    private mutating func applyPart(_ dab: BrushDab) {
        let alongBase: V3
        if length(dab.travel) > dab.radius * 1e-12 {
            alongBase = normalized(dab.travel)
        } else if let dir = stroke.direction {
            alongBase = normalized(dir)
        } else {
            return
        }
        let normalBase: V3
        if let n = dab.normal, length(n) > 1e-8 {
            normalBase = normalized(n)
        } else if let hit = surface.tree.closest(to: dab.position) {
            normalBase = surface.normal(at: hit)
        } else {
            normalBase = V3(0, 1, 0)
        }
        let r = dab.radius, r2 = r * r, invR = 1 / r
        let push = stroke.amount ?? (r * 0.25)
        let copyCount = copies.count
        var copyPos = [V3](repeating: .zero, count: copyCount)
        var copyAcross = [V3](repeating: .zero, count: copyCount)
        for c in 0..<copyCount {
            let copy = copies[c]
            copyPos[c] = copy.point(dab.position)
            let along = normalized(copy.direction(alongBase))
            let normal = normalized(copy.direction(normalBase))
            let across = cross(normal, along)
            copyAcross[c] = length(across) > 1e-6 ? normalized(across) : RayFrame(along).x
        }
        for g in 0..<guides.count {
            if deleted[g] { continue }
            let lo = boxLow[g], hi = boxHigh[g]
            var anyHit = false
            for c in 0..<copyCount { if Self.boxDistSq(lo, hi, copyPos[c]) < r2 { anyHit = true; break } }
            if !anyHit { continue }
            let count = prepareGuideArc(guides[g].points)
            var touched = false
            for i in 1..<count {
                scratchDelta[i] = .zero
                scratchWeight[i] = 0
            }
            let root = scratchOrig[0]
            for c in 0..<copyCount {
                let center = copyPos[c]
                if Self.boxDistSq(lo, hi, center) >= r2 { continue }
                let across = copyAcross[c]
                let rootSide = dot(root - center, across)
                for i in 1..<count {
                    let p = scratchOrig[i]
                    let d2 = dot(p - center, p - center)
                    if d2 >= r2 { continue }
                    let side = abs(rootSide) > r * 1e-6 ? rootSide : dot(p - center, across)
                    guard abs(side) > r * 1e-6 else { continue }
                    let sign: Float = side > 0 ? 1 : -1
                    let w = profile.weight(at: d2.squareRoot() * invR, hardness: hardness) * dab.strength
                    if w > 0 {
                        scratchDelta[i] += across * (sign * w)
                        scratchWeight[i] += w
                        touched = true
                    }
                }
            }
            if !touched { continue }
            guides[g].points.withUnsafeMutableBufferPointer { buf in
                for i in 1..<count {
                    let w = scratchWeight[i]
                    guard w > 0 else { continue }
                    let scale = push * scratchArc[i] * (w > 1 ? 1 / w : 1)
                    buf[i] += scratchDelta[i] * scale
                }
            }
            Self.enforceLengths(into: &guides[g].points, orig: scratchOrig, segLen: scratchSegLen, count: count)
            updateBounds(g)
            moved[g] = true
        }
    }

    // MARK: Add

    private mutating func applyAdd(_ dab: BrushDab) {
        guard var grid = addGrid, let bvh = addBVH else { return }
        guard guides.count < 4096, totalPoints + 2 <= 131_072 else { return }
        let r = dab.radius, r2 = r * r, invR = 1 / r
        let density = Double(stroke.density ?? Float(16.0 / (Double.pi * Double(stroke.brush.radius) * Double(stroke.brush.radius))))
        guard density > 0 else { return }
        let tris = surface.tree.triangles(within: r, of: dab.position)
        guard !tris.isEmpty else { return }
        let dabDiskArea = Double.pi * Double(r) * Double(r)
        let positions = surface.tree.positions
        let triangles = surface.tree.triangles
        let dabNormal = dab.normal.flatMap { length($0) > 1e-8 ? normalized($0) : nil }

        var small: [(t: Int, cdf: Double)] = []
        var smallArea: Double = 0
        var large: [(t: Int, a: V3, b: V3, c: V3, n: V3, center: V3, rad: Double)] = []
        for t in tris {
            let tri = triangles[t]
            let a = positions[Int(tri.x)], b = positions[Int(tri.y)], c = positions[Int(tri.z)]
            let crossVec = cross(b - a, c - a)
            let doubleArea = length(crossVec)
            guard doubleArea > 0 else { continue }
            let n = crossVec / doubleArea
            if let dabNormal, dot(n, dabNormal) < -0.2 { continue }
            let area = 0.5 * Double(doubleArea)
            if area > dabDiskArea * 4 {
                let planeDist = dot(dab.position - a, n)
                let rem = Double(r2) - Double(planeDist) * Double(planeDist)
                guard rem > 0 else { continue }
                large.append((t, a, b, c, n, dab.position - n * planeDist, rem.squareRoot()))
            } else {
                smallArea += area
                small.append((t, smallArea))
            }
        }

        let seed = GroomRandom.mix(stroke.seed ?? 0, UInt64(dab.index) &+ 1)
        var rng = GroomRandom(seed)
        let spacing = addMinSpacing
        let oversample = 8.0
        let maxDarts = 262_144

        func tryPlant(triangle t: Int, weights w: V3, point p: V3, geoNormal: V3) {
            guard guides.count < 4096 else { return }
            let d2 = dot(p - dab.position, p - dab.position)
            guard d2 < r2 else { return }
            let falloff = profile.weight(at: d2.squareRoot() * invR, hardness: hardness)
            let eff = falloff * dab.strength
            guard eff > 0 else { return }
            if eff < 1, rng.unitFloat() > eff { return }
            if grid.hasNeighbor(within: spacing, of: p) { return }
            let normal = surface.normal(triangle: t, weights: w, fallback: geoNormal)
            guard let primary = interpolateGuide(at: p, normal: normal, radius: r, bvh: bvh) else { return }
        var mirrors: [(guide: HairGroom.Guide, normal: V3, root: V3)] = []
        if copies.count > 1 {
            guard guides.count + copies.count <= 4096,
                  totalPoints + copies.count * primary.points.count <= 131_072 else { return }
            for copy in copies.dropFirst() {
                let mp = copy.point(p)
                if Double(length(mp - p)) < spacing * 0.5 { return }
                if grid.hasNeighbor(within: spacing * 0.5, of: mp) { return }
                guard let hit = surface.tree.closest(to: mp, within: r) else { return }
                if mirrors.contains(where: { Double(length($0.root - hit.position)) < spacing * 0.5 }) { return }
                let shift = hit.position - mp
                var mirrored = primary.points.map { copy.point($0) + shift }
                mirrored[0] = hit.position
                var copyGuide = primary
                copyGuide.points = mirrored
                mirrors.append((copyGuide, surface.normal(at: hit), hit.position))
            }
        }
        guard totalPoints + primary.points.count <= 131_072 else { return }
        guides.append(primary)
        boxLow.append(primary.points.reduce(primary.points[0], pointwiseMin))
        boxHigh.append(primary.points.reduce(primary.points[0], pointwiseMax))
        initialLength.append(0)
        initialSegLen.append(0)
        moved.append(false)
        deleted.append(false)
        appliedLengthWeight.append(0)
        rootNormals.append(normal)
        totalPoints += primary.points.count
        addedCount += 1
        grid.insert(p)

        for m in mirrors {
            guides.append(m.guide)
            boxLow.append(m.guide.points.reduce(m.guide.points[0], pointwiseMin))
            boxHigh.append(m.guide.points.reduce(m.guide.points[0], pointwiseMax))
            initialLength.append(0)
            initialSegLen.append(0)
            moved.append(false)
            deleted.append(false)
            appliedLengthWeight.append(0)
            rootNormals.append(m.normal)
            totalPoints += m.guide.points.count
            addedCount += 1
            grid.insert(m.root)
        }
        }

        if smallArea > 0 {
            let darts = min(maxDarts, max(8, Int((smallArea * density * oversample).rounded(.up))))
            for _ in 0..<darts {
                guard guides.count < 4096, totalPoints + 2 <= 131_072 else { break }
                let key = rng.unit() * smallArea
                var lo = 0, hi = small.count - 1
                while lo < hi {
                    let mid = (lo + hi) >> 1
                    if small[mid].cdf < key { lo = mid + 1 } else { hi = mid }
                }
                let t = small[lo].t
                let r1 = rng.unit().squareRoot()
                let r2u = rng.unit()
                let w = V3(Float(1 - r1), Float(r1 * (1 - r2u)), Float(r1 * r2u))
                let tri = triangles[t]
                let a = positions[Int(tri.x)], b = positions[Int(tri.y)], c = positions[Int(tri.z)]
                let p = a * w.x + b * w.y + c * w.z
                let geoN = normalized(cross(b - a, c - a))
                tryPlant(triangle: t, weights: w, point: p, geoNormal: geoN)
            }
        }

        for entry in large {
            let circleArea = Double.pi * entry.rad * entry.rad
            let darts = min(maxDarts, max(8, Int((circleArea * density * oversample).rounded(.up))))
            let (tx, ty) = BrushSample.tangentFrame(normal: entry.n)
            var localRng = GroomRandom(GroomRandom.mix(seed, UInt64(entry.t) &+ 0x9e37))
            for _ in 0..<darts {
                guard guides.count < 4096, totalPoints + 2 <= 131_072 else { break }
                let rad = entry.rad * localRng.unit().squareRoot()
                let angle = Float(localRng.unit() * 2 * Double.pi)
                let offset = tx * Float(rad * Double(cosf(angle))) + ty * Float(rad * Double(sinf(angle)))
                let candidate = entry.center + offset
                guard let w = Self.barycentricInside(candidate, entry.a, entry.b, entry.c) else { continue }
                let p = entry.a * w.x + entry.b * w.y + entry.c * w.z
                tryPlant(triangle: entry.t, weights: w, point: p, geoNormal: entry.n)
            }
        }

        self.addGrid = grid
    }

    private static func barycentricInside(_ p: V3, _ a: V3, _ b: V3, _ c: V3) -> V3? {
        let v0 = b - a, v1 = c - a, v2 = p - a
        let d00 = dot(v0, v0), d01 = dot(v0, v1), d11 = dot(v1, v1)
        let d20 = dot(v2, v0), d21 = dot(v2, v1)
        let denom = d00 * d11 - d01 * d01
        guard abs(denom) > 1e-24 else { return nil }
        let inv = 1 / denom
        let v = (d11 * d20 - d01 * d21) * inv
        let w = (d00 * d21 - d01 * d20) * inv
        let u = 1 - v - w
        guard u >= -1e-5 && v >= -1e-5 && w >= -1e-5 else { return nil }
        let su = max(0, u), sv = max(0, v), sw = max(0, w)
        let sum = su + sv + sw
        return sum > 0 ? V3(su / sum, sv / sum, sw / sum) : nil
    }

    private static func rotateVector(_ v: V3, from a: V3, to b: V3) -> V3 {
        let d = dot(a, b)
        if d > 0.999999 { return v }
        if d < -0.999999 {
            var axis = cross(V3(1, 0, 0), a)
            if length(axis) < 1e-4 { axis = cross(V3(0, 1, 0), a) }
            axis = normalized(axis)
            return axis * (2 * dot(axis, v)) - v
        }
        let axis = cross(a, b)
        let denom = 1 + d
        let c = cross(axis, v)
        return v + c + cross(axis, c) / denom
    }

    private mutating func interpolateGuide(at root: V3, normal: V3, radius: Float, bvh: RayBVH) -> HairGroom.Guide? {
        let k = min(4, initialCount)
        guard k > 0 else { return nil }
        var bestIdx = [Int](repeating: -1, count: k)
        var bestD2 = [Float](repeating: .infinity, count: k)
        var limit = Float.infinity
        let src = initial.guides
        bvh.visit(near: root, limit: &limit) { g, lim in
            let d = src[g].points[0] - root
            let d2 = dot(d, d)
            let last = k - 1
            if d2 < bestD2[last] || (d2 == bestD2[last] && g < bestIdx[last]) {
                bestD2[last] = d2
                bestIdx[last] = g
                var pos = last
                while pos > 0 {
                    let prev = pos - 1
                    if bestD2[pos] < bestD2[prev] || (bestD2[pos] == bestD2[prev] && bestIdx[pos] < bestIdx[prev]) {
                        bestD2.swapAt(pos, prev)
                        bestIdx.swapAt(pos, prev)
                        pos = prev
                    } else { break }
                }
                lim = bestD2[last] * (1 + 4 * Float.ulpOfOne)
            }
        }
        let eps = Double(radius) * 1e-4
        var weights = [Double](repeating: 0, count: k)
        var wSum: Double = 0
        for i in 0..<k {
            guard bestIdx[i] >= 0 else { continue }
            let d = Double(bestD2[i]).squareRoot()
            let w = 1.0 / ((d + eps) * (d + eps))
            weights[i] = w
            wSum += w
        }
        guard wSum > 0 else { return nil }
        for i in 0..<k { weights[i] /= wSum }

        let nearest = src[bestIdx[0]]
        let budget = 131_072 - totalPoints
        let outCount = max(2, min(96, min(budget, nearest.points.count)))
        guard outCount >= 2 else { return nil }

        var targetLen: Float = 0
        var width: Float = 0
        var hasPinned = false, pinned: Float = 0
        var hasResponse = false, response: Float = 0
        var hasRoll = false, roll: Float = 0
        var hasTwist = false, twist: Float = 0
        var hasTaper = false, taper: Float = 0
        for i in 0..<k where bestIdx[i] >= 0 {
            let g = bestIdx[i], guide = src[g], wf = Float(weights[i])
            targetLen += addTotalLengths[g] * wf
            width += guide.width * wf
            if let v = guide.pinned { hasPinned = true; pinned += v * wf }
            if let v = guide.response { hasResponse = true; response += v * wf }
            else { response += 0.45 * wf }
            if let v = guide.roll { hasRoll = true; roll += v * wf }
            if let v = guide.twist { hasTwist = true; twist += v * wf }
            if let v = guide.taper { hasTaper = true; taper += v * wf }
            else { taper += 0.72 * wf }
        }
        width = min(100, max(0.00001, width))

        var neighborNormals = [V3](repeating: V3(0, 1, 0), count: k)
        for i in 0..<k where bestIdx[i] >= 0 { neighborNormals[i] = rootNormal(of: bestIdx[i]) }
        var rel = [V3](repeating: .zero, count: outCount)
        for s in 1..<outCount {
            let u = Float(s) / Float(outCount - 1)
            var sum = V3.zero
            for i in 0..<k where bestIdx[i] >= 0 {
                let g = bestIdx[i], guide = src[g], frac = addArcLengths[g]
                let sample = Self.samplePolyline(guide.points, arc: frac, at: u) - guide.points[0]
                let rotated = Self.rotateVector(sample, from: neighborNormals[i], to: normal)
                sum += rotated * Float(weights[i])
            }
            rel[s] = sum
        }
        var rawLen: Float = 0
        for s in 1..<outCount { rawLen += length(rel[s] - rel[s - 1]) }
        var pts = [V3](repeating: root, count: outCount)
        if rawLen > targetLen * 1e-4, targetLen > 0 {
            let scale = targetLen / rawLen
            var valid = true
            for s in 1..<outCount {
                let p = root + rel[s] * scale
                if length(p - pts[s - 1]) <= 2e-7 { valid = false; break }
                pts[s] = p
            }
            if !valid {
                let step = max(targetLen, Float(outCount) * 1e-6) / Float(outCount - 1)
                let dir = length(normal) > 1e-6 ? normal : V3(0, 1, 0)
                for s in 1..<outCount { pts[s] = root + dir * (step * Float(s)) }
            }
        } else {
            let step = max(targetLen, Float(outCount) * 1e-6) / Float(outCount - 1)
            let dir = length(normal) > 1e-6 ? normal : V3(0, 1, 0)
            for s in 1..<outCount { pts[s] = root + dir * (step * Float(s)) }
        }
        return HairGroom.Guide(
            points: pts,
            width: width,
            column: nearest.column,
            pinned: hasPinned ? saturate(pinned) : nil,
            response: hasResponse ? saturate(response) : nil,
            roll: hasRoll ? roll : nil,
            twist: hasTwist ? twist : nil,
            taper: hasTaper ? saturate(taper) : nil,
            origin: nearest.origin
        )
    }

    private static func samplePolyline(_ pts: [V3], arc: [Float], at u: Float) -> V3 {
        if u <= 0 { return pts[0] }
        if u >= 1 { return pts[pts.count - 1] }
        var lo = 0, hi = arc.count - 1
        while lo + 1 < hi {
            let mid = (lo + hi) >> 1
            if arc[mid] <= u { lo = mid } else { hi = mid }
        }
        let span = arc[hi] - arc[lo]
        let t = span > 0 ? (u - arc[lo]) / span : 0
        return mix(pts[lo], pts[hi], t)
    }

    // MARK: Delete

    private mutating func applyDelete(_ dab: BrushDab) {
        let r2 = dab.radius * dab.radius
        let copyPos = copies.map { $0.point(dab.position) }
        for g in 0..<guides.count {
            if deleted[g] { continue }
            let root = guides[g].points[0]
            for cp in copyPos {
                let d = root - cp
                if dot(d, d) <= r2 {
                    deleted[g] = true
                    break
                }
            }
        }
    }
}

public extension Game {
    /// Replace a registered groom asset in memory and clear cached hair motion for it.
    func setGroom(_ groom: HairGroom, named key: String) throws {
        guard assets.files[key]?.kind == "groom" || assets.grooms[key] != nil else {
            throw ModelingError("No groom named \(key)")
        }
        let bound = try BoundGroom(groom)
        var updated = assets
        updated.grooms[key] = bound
        updated.meshes[key] = bound.full.mesh
        assets = updated
        invalidateDeformations(using: key)
    }
}
