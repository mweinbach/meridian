import Foundation

/// A change to the whole surface at once. The mask holds what it covers, and
/// `groups` limits the work to vertices whose faces are all in those groups.
public struct SculptFilter: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// Move each vertex toward the middle of its neighbors: three quarters of the way
        /// at full strength, which is as far as a pass can go without ringing. Shrinks.
        case smooth
        /// Smooth without shrinking: each pass is followed by one that pushes back out.
        case volumeSmooth
        /// Even out the spacing of vertices while keeping the form.
        case relax
        /// Exaggerate what smoothing would remove.
        case sharpen
        /// Move along the normals by `distance`.
        case inflate
        /// Move along the normals by seeded noise.
        case noise
        /// Move toward the sphere that fits the affected vertices.
        case sphere
        /// Planarize local neighborhoods toward crisp dominant facet planes.
        case flattenFacets
    }

    public var kind: Kind
    /// 0...1. How much of the full effect each pass applies.
    public var strength: Float
    /// Passes, 1...200.
    public var count: Int
    public var groups: [Int32]?
    /// `inflate` and `noise`: meters at full strength, negative to go inward.
    /// Nil is a fiftieth of the surface's largest side.
    public var distance: Float?
    /// `noise`: size in meters of its largest features. Nil is a tenth of the surface's largest side.
    public var size: Float?
    /// `noise`: layers, each half the size and half the height of the one before, 1...8. Nil is 3.
    public var octaves: Int?
    /// `noise`: which noise. Nil is 0.
    public var seed: UInt64?

    public init(_ kind: Kind, strength: Float = 1, count: Int = 1, groups: [Int32]? = nil, distance: Float? = nil,
                size: Float? = nil, octaves: Int? = nil, seed: UInt64? = nil) {
        self.kind = kind
        self.strength = strength
        self.count = count
        self.groups = groups
        self.distance = distance
        self.size = size
        self.octaves = octaves
        self.seed = seed
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case kind, strength, count, groups, distance, size, octaves, seed }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "sculpt filter")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try StrictKeys.choice(Kind.self, in: c, forKey: .kind, as: "filter kind"), strength: try c.decodeIfPresent(Float.self, forKey: .strength) ?? 1,
                  count: try c.decodeIfPresent(Int.self, forKey: .count) ?? 1, groups: try c.decodeIfPresent([Int32].self, forKey: .groups),
                  distance: try c.decodeIfPresent(Float.self, forKey: .distance), size: try c.decodeIfPresent(Float.self, forKey: .size),
                  octaves: try c.decodeIfPresent(Int.self, forKey: .octaves), seed: try c.decodeIfPresent(UInt64.self, forKey: .seed))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        if strength != 1 { try c.encode(strength, forKey: .strength) }
        if count != 1 { try c.encode(count, forKey: .count) }
        try c.encodeIfPresent(groups, forKey: .groups)
        try c.encodeIfPresent(distance, forKey: .distance)
        try c.encodeIfPresent(size, forKey: .size)
        try c.encodeIfPresent(octaves, forKey: .octaves)
        try c.encodeIfPresent(seed, forKey: .seed)
    }

    public func validate() throws {
        guard (0...1).contains(strength) else { throw ModelingError("filter strength must be 0...1") }
        guard (1...200).contains(count) else { throw ModelingError("filter count must be 1...200") }
        guard distance.map({ abs($0) <= 1e6 }) != false else { throw ModelingError("filter distance must be within ±1000000 m") }
        guard size.map({ (1e-6...1e6).contains($0) }) != false else { throw ModelingError("filter size must be 0.000001...1000000 m") }
        guard octaves.map({ (1...8).contains($0) }) != false else { throw ModelingError("filter octaves must be 1...8") }
        guard groups.map({ !$0.isEmpty && $0.allSatisfy { $0 >= 0 } }) != false else {
            throw ModelingError("filter groups must name at least one group, each 0 or more")
        }
    }
}

extension Sculpt {
    /// Per vertex, whether every face around it is in one of `groups`. Nil when there is no limit.
    func members(of groups: [Int32]?) -> [Bool]? {
        guard let groups else { return nil }
        let wanted = Set(groups), view = view, faces = self.groups
        return formParallelMap(pageCount, threads: SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount) { p in
            view.range(p).map { v in
                guard view.isAlive(v) else { return false }
                var ok = true
                view.forEachNeighbor(v) { _, f in if f >= 0 && !wanted.contains(faces[Int(f)]) { ok = false } }
                return ok
            }
        }.flatMap { $0 }
    }

    /// The largest side of the box around the surface.
    var extent: Float { (bounds.high - bounds.low).max() }

    /// Apply a filter to the whole surface. The same sculpt and filter give the same bytes.
    @discardableResult
    public mutating func apply(_ filter: SculptFilter) throws -> SculptChange {
        try filter.validate()
        let before = self, members = members(of: filter.groups), strength = filter.strength
        let distance = filter.distance ?? extent / 50, size = Double(filter.size ?? extent / 10)
        let octaves = filter.octaves ?? 3, edge = edgeLength
        var work = self

        /// One pass: `move` gives the offset for a vertex that is wholly free.
        func pass(_ move: @escaping @Sendable (SculptView, Int, V3) -> V3) {
            let view = work.view
            _ = work.rewrite { v, old in
                let free = 1 - old.w
                guard free > 0, members?[v] != false else { return old }
                return V4(old.xyz + move(view, v, old.xyz) * free, old.w)
            }
        }
        /// The ball that fits the vertices the filter may move, summed page by page so threads do not matter.
        func ball() -> (center: V3, radius: Float) {
            let view = work.view
            let sums = formParallelMap(work.pageCount, threads: SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount) { p -> (D3, Double) in
                var sum = D3.zero, count = 0.0
                for v in view.range(p) where view.isAlive(v) && view.vertex(v).w < 1 && members?[v] != false {
                    sum += D3(view.position(v))
                    count += 1
                }
                return (sum, count)
            }
            let total = sums.reduce((D3.zero, 0.0)) { ($0.0 + $1.0, $0.1 + $1.1) }
            guard total.1 > 0 else { return (.zero, 0) }
            let center = total.0 / total.1
            let radii = formParallelMap(work.pageCount, threads: SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount) { p -> Double in
                var sum = 0.0
                for v in view.range(p) where view.isAlive(v) && view.vertex(v).w < 1 && members?[v] != false {
                    let d = D3(view.position(v)) - center
                    sum += (d * d).sum().squareRoot()
                }
                return sum
            }
            return (V3(center), Float(radii.reduce(0, +) / total.1))
        }

        for round in 0..<filter.count {
            switch filter.kind {
            case .smooth:
                pass { view, v, p in (view.average(v) - p) * (0.75 * strength) }
            case .volumeSmooth:
                pass { view, v, p in (view.average(v) - p) * (0.6 * strength) }
                pass { view, v, p in (view.average(v) - p) * (-0.638 * strength) }
            case .relax:
                pass { view, v, p in
                    let pull = view.average(v) - p, n = view.normal(v)
                    return (pull - n * dot(pull, n)) * (0.75 * strength)
                }
            case .sharpen:
                pass { view, v, p in
                    let push = (p - view.average(v)) * (0.5 * strength), size = length(push)
                    return size > 0.5 * edge ? push * (0.5 * edge / size) : push
                }
            case .inflate:
                pass { view, v, _ in view.normal(v) * (distance * strength) }
            case .noise:
                let seed = (filter.seed ?? 0) &+ UInt64(round) &* 0x9E37_79B9_7F4A_7C15
                pass { view, v, p in
                    var value = 0.0, scale = 1.0, total = 0.0
                    for octave in 0..<octaves {
                        value += PolyMesh.valueNoise(D3(p) * (scale / size), seed: seed &+ UInt64(octave)) / scale
                        total += 1 / scale
                        scale *= 2
                    }
                    return view.normal(v) * (distance * strength * Float(value / total))
                }
            case .sphere:
                let fit = ball()
                guard fit.radius > 0 else { break }
                pass { _, _, p in
                    let out = normalized(p - fit.center)
                    return out == .zero ? .zero : (fit.center + out * fit.radius - p) * strength
                }
            case .flattenFacets:
                guard strength > 0 else { break }
                let view = work.view
                let slots = work.faceSlotCount
                let isDyn = work.isDynamicTopology
                let areaSnap = view.areaSnap
                let threads = SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount
                let blocks = (slots + 255) / 256
                let faceData = formParallelMap(blocks, threads: max(1, min(threads, blocks))) { block -> [(V3, Float, V3)] in
                    let start = block * 256, end = min(slots, start + 256)
                    var out: [(V3, Float, V3)] = []
                    out.reserveCapacity(end - start)
                    for f in start..<end {
                        if let dv = view.dynamic {
                            let t = dv.tri(f)
                            guard t.x >= 0 else { out.append((.zero, 0, .zero)); continue }
                            let a = view.position(Int(t.x)), b = view.position(Int(t.y)), c = view.position(Int(t.z))
                            let cr = cross(b - a, c - a), area = 0.5 * length(cr)
                            guard area > 1e-12 else { out.append((.zero, 0, .zero)); continue }
                            out.append((cr * (0.5 / area), area, (a + b + c) * (1.0 / 3.0)))
                        } else {
                            let c = view.faces[f]
                            let a = view.position(Int(c.x)), b = view.position(Int(c.y)), d = view.position(Int(c.z))
                            if c.w < 0 {
                                let cr = cross(b - a, d - a), area = 0.5 * length(cr)
                                guard area > 1e-12 else { out.append((.zero, 0, .zero)); continue }
                                out.append((cr * (0.5 / area), area, (a + b + d) * (1.0 / 3.0)))
                            } else {
                                let e = view.position(Int(c.w))
                                let cr = cross(d - a, e - b), area = 0.5 * length(cr)
                                guard area > 1e-12 else { out.append((.zero, 0, .zero)); continue }
                                out.append((cr * (0.5 / area), area, (a + b + d + e) * 0.25))
                            }
                        }
                    }
                    return out
                }.flatMap { $0 }
                let invTwoSigma2: Float = 8.0
                let filtered = formParallelMap(blocks, threads: max(1, min(threads, blocks))) { block -> [V3] in
                    let start = block * 256, end = min(slots, start + 256)
                    var out: [V3] = []
                    out.reserveCapacity(end - start)
                    for f in start..<end {
                        let (nf, af, _) = faceData[f]
                        guard af > 0 else { out.append(.zero); continue }
                        var sum = SculptSum(snap: areaSnap)
                        sum.add(nf * af)
                        let sides = isDyn ? 3 : (view.faces[f].w < 0 ? 3 : 4)
                        for k in 0..<sides {
                            let g = view.across(f, k)
                            guard g >= 0, g < slots else { continue }
                            let (ng, ag, _) = faceData[g]
                            guard ag > 0 else { continue }
                            let diff = nf - ng
                            let d2 = dot(diff, diff)
                            let w = ag * expf(-d2 * invTwoSigma2)
                            sum.add(ng * w)
                        }
                        let total = sum.total
                        let len2 = (total * total).sum()
                        out.append(len2 > 1e-24 ? V3(total / len2.squareRoot()) : nf)
                    }
                    return out
                }.flatMap { $0 }
                let cap = edge > 0 ? 0.5 * edge : Float.greatestFiniteMagnitude
                pass { vView, v, p in
                    var projSum = SculptSum(snap: areaSnap)
                    var wSum = 0.0
                    vView.forEachNeighbor(v) { _, fIdx in
                        let f = Int(fIdx)
                        guard f >= 0, f < slots else { return }
                        let af = faceData[f].1
                        guard af > 0 else { return }
                        let nf = filtered[f], cf = faceData[f].2
                        let signedDist = dot(nf, cf - p)
                        projSum.add(nf * (signedDist * af))
                        wSum += SculptKernel.snapped(Double(af))
                    }
                    guard wSum > 1e-18 else { return .zero }
                    var delta = V3(projSum.total / wSum) * strength
                    let mag = length(delta)
                    guard mag.isFinite else { return .zero }
                    if mag > cap { delta *= cap / mag }
                    return delta
                }
            }
        }
        let change = SculptChange(from: before, to: &work)
        self = work
        return change
    }
}

/// Moves, turns and sizes the part of the surface the mask leaves free. A
/// vertex that is half masked gets half of the move, turn and change of size.
public struct SculptTransform: Codable, Sendable, Equatable {
    public var move: V3
    /// The turn's axis; any length but zero.
    public var axis: V3
    /// Radians about `axis` through `pivot`, counterclockwise seen against the axis, ±100.
    public var angle: Float
    /// Per axis, 0.001...1000.
    public var scale: V3
    public var pivot: V3
    /// Work only the vertices whose faces are all in these groups. Nil works every group.
    public var groups: [Int32]?
    /// Optional per-axis scale of the entity's displayed frame. When set, the turn
    /// is performed in the scaled frame and mapped back so non-uniformly scaled
    /// objects turn rigidly around the viewer's axis instead of shearing.
    public var spaceScale: V3?

    public init(move: V3 = .zero, axis: V3 = V3(0, 1, 0), angle: Float = 0, scale: V3 = V3(repeating: 1), pivot: V3 = .zero,
                groups: [Int32]? = nil, spaceScale: V3? = nil) {
        self.move = move
        self.axis = axis
        self.angle = angle
        self.scale = scale
        self.pivot = pivot
        self.groups = groups
        self.spaceScale = spaceScale == V3(repeating: 1) ? nil : spaceScale
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case move, axis, angle, scale, pivot, groups, spaceScale }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "sculpt transform")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(move: try c.decodeIfPresent(V3.self, forKey: .move) ?? .zero, axis: try c.decodeIfPresent(V3.self, forKey: .axis) ?? V3(0, 1, 0),
                  angle: try c.decodeIfPresent(Float.self, forKey: .angle) ?? 0, scale: try c.decodeIfPresent(V3.self, forKey: .scale) ?? V3(repeating: 1),
                  pivot: try c.decodeIfPresent(V3.self, forKey: .pivot) ?? .zero,
                  groups: try c.decodeIfPresent([Int32].self, forKey: .groups),
                  spaceScale: try c.decodeIfPresent(V3.self, forKey: .spaceScale))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(move, forKey: .move)
        try c.encode(axis, forKey: .axis)
        try c.encode(angle, forKey: .angle)
        try c.encode(scale, forKey: .scale)
        try c.encode(pivot, forKey: .pivot)
        try c.encodeIfPresent(groups, forKey: .groups)
        if let spaceScale, spaceScale != V3(repeating: 1) { try c.encode(spaceScale, forKey: .spaceScale) }
    }

    public func validate() throws {
        guard groups.map({ !$0.isEmpty && $0.allSatisfy { $0 >= 0 } }) != false else {
            throw ModelingError("transform groups must name at least one group, each 0 or more")
        }
        guard PolyBuilder.valid(move), PolyBuilder.valid(pivot) else { throw ModelingError("transform move and pivot must be within ±1000000 m") }
        guard PolyBuilder.valid(axis), axis != .zero else { throw ModelingError("transform axis must be a direction, not zero") }
        guard abs(angle) <= 100 else { throw ModelingError("transform angle must be within ±100 radians") }
        guard (0..<3).allSatisfy({ (0.001...1000).contains(scale[$0]) }) else { throw ModelingError("transform scale must be 0.001...1000 on each axis") }
        if let spaceScale {
            guard (0..<3).allSatisfy({ spaceScale[$0].isFinite && abs(spaceScale[$0]) >= 1e-6 && abs(spaceScale[$0]) <= 1e9 }) else {
                throw ModelingError("transform spaceScale must be finite with magnitude 1e-6...1e9 on each axis")
            }
        }
    }
}

extension Sculpt {
    /// Transform what the mask leaves free.
    @discardableResult
    public mutating func apply(_ transform: SculptTransform) throws -> SculptChange {
        try transform.validate()
        let axis = normalized(transform.axis), t = transform, members = members(of: transform.groups), view = view
        let next = formParallelMap(pageCount, threads: SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount) { [vertices] p in
            vertices.range(p).map { v -> V4 in
                let old = vertices[v], w = 1 - old.w
                guard view.isAlive(v), w > 0, members?[v] != false else { return old }
                var q = (old.xyz - t.pivot) * (V3(repeating: 1) + (t.scale - 1) * w)
                if t.angle != 0 {
                    if let s = t.spaceScale {
                        q = SculptMath.turn(q * s, about: axis, by: Double(t.angle) * Double(w)) / s
                    } else {
                        q = SculptMath.turn(q, about: axis, by: Double(t.angle) * Double(w))
                    }
                }
                return V4(t.pivot + q + t.move * w, old.w)
            }
        }
        guard next.allSatisfy({ $0.allSatisfy { PolyBuilder.valid($0.xyz) } }) else {
            throw ModelingError("The transform would move the surface beyond ±1000000 meters")
        }
        return rewrite { v, _ in next[v >> 8][v & 255] }
    }
}
