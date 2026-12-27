import Foundation

/// An edit to the mask: the weight per vertex that holds it still, 0 free and 1 held.
public struct SculptMask: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// Set every vertex to `value`.
        case fill
        case clear
        case invert
        /// Average with the neighbors, `count` times.
        case blur
        /// Steepen the edge: values above a half rise, values below fall.
        case sharpen
        /// Spread the mask one ring of vertices outward, `count` times.
        case grow
        case shrink
        /// What `selector` picks out of the surface as polygons.
        case select
        /// 0 at `from` rising evenly to 1 at `to`, by position along the line between them.
        case gradient
        /// Where the surface faces within `angle` of `direction`.
        case normal
        /// Hollows, by how far a vertex lies below its neighbors. A negative `strength` finds ridges.
        case cavity
        /// Every vertex of a face in `groups`.
        case group
        /// What lies inside `outline` as seen through `lens`, or in the picture `view` describes.
        case lasso
    }

    /// How a computed mask meets the one already there.
    public enum Combine: String, Codable, CaseIterable, Sendable { case replace, add, subtract, multiply }

    public var kind: Kind
    /// For `fill`, `select`, `gradient`, `normal`, `cavity` and `group`.
    public var combine: Combine
    /// Use one minus the computed mask.
    public var invert: Bool
    /// `fill`: 0...1. Nil is 1.
    public var value: Float?
    /// `blur`, `sharpen`, `grow`, `shrink`: passes, 1...200. Nil is 1.
    public var count: Int?
    public var selector: PolySelector?
    public var from, to: V3?
    public var direction: V3?
    /// `normal`: radians, 0...3.1416. Nil is a quarter turn.
    public var angle: Float?
    /// `cavity`: 0.01...100 either side of zero. 1 masks fully where a vertex lies a quarter of an
    /// edge below its neighbors, -1 where it stands that far above them. Nil is 1.
    public var strength: Float?
    public var groups: [Int32]?
    /// `lasso`: the corners of a closed outline in the picture, [0, 0] top left
    /// to [1, 1] bottom right, 3...4096 of them. A box is four corners.
    public var outline: [V2]?
    /// `lasso`: the eye the outline was drawn from. Give this or `view`.
    public var lens: SculptLens?
    /// `lasso`: or the preview picture the outline was read from.
    public var view: InspectionView?
    /// `lasso`: leave out surface that faces away from the eye. Nil is false.
    public var frontOnly: Bool?

    public init(_ kind: Kind, combine: Combine = .replace, invert: Bool = false, value: Float? = nil, count: Int? = nil,
                selector: PolySelector? = nil, from: V3? = nil, to: V3? = nil, direction: V3? = nil, angle: Float? = nil,
                strength: Float? = nil, groups: [Int32]? = nil, outline: [V2]? = nil, lens: SculptLens? = nil,
                view: InspectionView? = nil, frontOnly: Bool? = nil) {
        self.kind = kind
        self.combine = combine
        self.invert = invert
        self.value = value
        self.count = count
        self.selector = selector
        self.from = from
        self.to = to
        self.direction = direction
        self.angle = angle
        self.strength = strength
        self.groups = groups
        self.outline = outline
        self.lens = lens
        self.view = view
        self.frontOnly = frontOnly
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case kind, combine, invert, value, count, selector, from, to, direction, angle, strength, groups
        case outline, lens, view, frontOnly
    }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "sculpt mask")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try StrictKeys.choice(Kind.self, in: c, forKey: .kind, as: "mask kind"),
                  combine: try StrictKeys.optionalChoice(Combine.self, in: c, forKey: .combine, as: "mask combine") ?? .replace,
                  invert: try c.decodeIfPresent(Bool.self, forKey: .invert) ?? false, value: try c.decodeIfPresent(Float.self, forKey: .value),
                  count: try c.decodeIfPresent(Int.self, forKey: .count), selector: try c.decodeIfPresent(PolySelector.self, forKey: .selector),
                  from: try c.decodeIfPresent(V3.self, forKey: .from), to: try c.decodeIfPresent(V3.self, forKey: .to),
                  direction: try c.decodeIfPresent(V3.self, forKey: .direction), angle: try c.decodeIfPresent(Float.self, forKey: .angle),
                  strength: try c.decodeIfPresent(Float.self, forKey: .strength), groups: try c.decodeIfPresent([Int32].self, forKey: .groups),
                  outline: try c.decodeIfPresent([V2].self, forKey: .outline), lens: try c.decodeIfPresent(SculptLens.self, forKey: .lens),
                  view: try c.decodeIfPresent(InspectionView.self, forKey: .view), frontOnly: try c.decodeIfPresent(Bool.self, forKey: .frontOnly))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        if combine != .replace { try c.encode(combine, forKey: .combine) }
        if invert { try c.encode(true, forKey: .invert) }
        try c.encodeIfPresent(value, forKey: .value)
        try c.encodeIfPresent(count, forKey: .count)
        try c.encodeIfPresent(selector, forKey: .selector)
        try c.encodeIfPresent(from, forKey: .from)
        try c.encodeIfPresent(to, forKey: .to)
        try c.encodeIfPresent(direction, forKey: .direction)
        try c.encodeIfPresent(angle, forKey: .angle)
        try c.encodeIfPresent(strength, forKey: .strength)
        try c.encodeIfPresent(groups, forKey: .groups)
        try c.encodeIfPresent(outline, forKey: .outline)
        try c.encodeIfPresent(lens, forKey: .lens)
        try c.encodeIfPresent(view, forKey: .view)
        try c.encodeIfPresent(frontOnly, forKey: .frontOnly)
    }

    public func validate() throws {
        guard value.map({ (0...1).contains($0) }) != false else { throw ModelingError("mask value must be 0...1") }
        guard count.map({ (1...200).contains($0) }) != false else { throw ModelingError("mask count must be 1...200") }
        guard angle.map({ (0...3.1416).contains($0) }) != false else { throw ModelingError("mask angle must be 0...3.1416 radians") }
        guard strength.map({ (0.01...100).contains(abs($0)) }) != false else {
            throw ModelingError("mask strength must be 0.01...100, or as much below zero for ridges")
        }
        switch kind {
        case .select:
            guard let selector else { throw ModelingError("A select mask needs a selector") }
            try selector.validate()
        case .gradient:
            guard let from, let to, PolyBuilder.valid(from), PolyBuilder.valid(to), from != to else {
                throw ModelingError("A gradient mask needs two different points, from and to")
            }
        case .normal:
            guard let direction, PolyBuilder.valid(direction), direction != .zero else { throw ModelingError("A normal mask needs a direction") }
        case .group:
            guard let groups, !groups.isEmpty, groups.allSatisfy({ $0 >= 0 }) else { throw ModelingError("A group mask needs groups, each 0 or more") }
        case .lasso:
            guard let outline, (3...4096).contains(outline.count),
                  outline.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 16 && abs($0.y) <= 16 }) else {
                throw ModelingError("A lasso mask needs an outline of 3...4096 corners, each within ±16 pictures")
            }
            guard (lens == nil) != (view == nil) else { throw ModelingError("A lasso mask needs either the lens or the view its outline was drawn in") }
            try lens?.validate()
            try view?.validate()
        default: break
        }
    }
}

extension SculptView {
    /// The face on the other side of the edge that leaves corner `k` of face `f`, or -1 at an open border.
    func across(_ f: Int, _ k: Int) -> Int {
        if let dynamic {
            let tw = dynamic.twins[f >> 8][f & 255][k]
            return tw < 0 ? -1 : Int(UInt32(bitPattern: tw) / 3)
        }
        let c = faces[f], count = c.w < 0 ? 3 : 4, a = Int(c[k]), b = c[(k + 1) % count], r = rings(a)
        for i in r where ring[i] == b {
            // This face lies after `b` in the fan, so the other lies before it.
            if i > r.lowerBound { return Int(spokes[i - 1]) }
            return Int(spokes[r.upperBound - 1])
        }
        return -1
    }

    /// Mean of the neighbors' masks, the same whichever way round the ring is read.
    @inline(__always) func averageMask(_ v: Int, including own: Bool) -> Float {
        var sum = own ? (Double(vertex(v).w) * 0x1p30).rounded() : 0, count = own ? 1.0 : 0
        forEachNeighbor(v) { u, _ in
            sum += (Double(vertex(Int(u)).w) * 0x1p30).rounded()
            count += 1
        }
        return Float(sum / count * 0x1p-30)
    }
}

extension Sculpt {
    /// Edit the mask. Positions do not change.
    @discardableResult
    public mutating func apply(_ mask: SculptMask) throws -> SculptChange {
        try mask.validate()
        let before = self
        var work = self
        @Sendable func combined(_ old: Float, _ computed: Float) -> Float {
            let value = mask.invert ? 1 - computed : computed
            switch mask.combine {
            case .replace: return value
            case .add: return saturate(old + value)
            case .subtract: return saturate(old - value)
            case .multiply: return old * value
            }
        }
        func each(_ value: @escaping @Sendable (SculptView, Int, V4) -> Float) {
            let view = work.view
            _ = work.rewrite { v, old in V4(old.xyz, value(view, v, old)) }
        }
        switch mask.kind {
        case .fill:
            let value = mask.value ?? 1
            each { _, _, old in combined(old.w, value) }
        case .clear:
            each { _, _, _ in 0 }
        case .invert:
            each { _, _, old in 1 - old.w }
        case .blur:
            for _ in 0..<(mask.count ?? 1) { each { view, v, _ in view.averageMask(v, including: true) } }
        case .sharpen:
            for _ in 0..<(mask.count ?? 1) { each { _, _, old in old.w * old.w * (3 - 2 * old.w) } }
        case .grow, .shrink:
            let grows = mask.kind == .grow
            for _ in 0..<(mask.count ?? 1) {
                each { view, v, old in
                    var value = old.w
                    view.forEachNeighbor(v) { u, _ in
                        let other = view.vertex(Int(u)).w
                        value = grows ? max(value, other) : min(value, other)
                    }
                    return value
                }
            }
        case .select:
            let mesh = try polyMesh()
            let chosen = mesh.converting(try mesh.select(mask.selector!), to: .vertex).mask
            if work.isDynamicTopology {
                let compact = try work.compacted()
                each { _, _, old in
                    guard let hit = compact.closest(to: old.xyz) else { return combined(old.w, 0) }
                    return combined(old.w, chosen[Int(hit.vertices.x)] ? 1 : 0)
                }
            } else {
                each { _, v, old in combined(old.w, chosen[v] ? 1 : 0) }
            }
        case .gradient:
            let from = D3(mask.from!), span = D3(mask.to!) - from, size = (span * span).sum()
            each { _, _, old in combined(old.w, Float(min(1, max(0, ((D3(old.xyz) - from) * span).sum() / size)))) }
        case .normal:
            let direction = normalized(mask.direction!), limit = Float(SculptMath.sincos(Double(mask.angle ?? .pi / 2)).cos)
            // A soft edge a twentieth of a turn of the cosine wide, so the outline is not stepped.
            each { view, v, old in combined(old.w, SculptKernel.ramp((dot(view.normal(v), direction) - limit) / 0.1 + 0.5)) }
        case .cavity:
            let scale = 4 * (mask.strength ?? 1) / max(edgeLength, 1e-9)
            each { view, v, old in combined(old.w, saturate(dot(view.average(v) - old.xyz, view.normal(v)) * scale)) }
        case .group:
            let wanted = Set(mask.groups!), groups = groups
            each { view, v, old in
                var member = false
                view.forEachNeighbor(v) { _, f in if f >= 0 && wanted.contains(groups[Int(f)]) { member = true } }
                return combined(old.w, member ? 1 : 0)
            }
        case .lasso:
            let frame = (mask.lens ?? SculptLens(mask.view!)).frame, outline = mask.outline!, front = mask.frontOnly == true
            let low = outline.reduce(outline[0]) { pointwiseMin($0, $1) }
            let high = outline.reduce(outline[0]) { pointwiseMax($0, $1) }
            each { view, v, old in
                guard let at = frame.project(old.xyz), at.x >= low.x, at.x <= high.x, at.y >= low.y, at.y <= high.y,
                      !front || dot(view.normal(v), frame.ortho ? -frame.forward / frame.scale : frame.eye - old.xyz) > 0, SculptLens.inside(at, outline) else {
                    return combined(old.w, 0)
                }
                return combined(old.w, 1)
            }
        }
        let change = SculptChange(from: before, to: &work)
        self = work
        return change
    }

    /// The masked faces as a mesh of their own: every face whose corners are
    /// all masked a half or more. With a thickness the patch becomes a closed
    /// shell that far out along the normals, or in for a negative one; with
    /// none it is a single sheet.
    public func extractMask(thickness: Float = 0) throws -> PolyMesh {
        if dynamic != nil { return try compacted().extractMask(thickness: thickness) }
        guard thickness.isFinite, abs(thickness) <= 1e6 else { throw ModelingError("thickness must be within ±1000000 m") }
        let view = view
        func held(_ f: Int) -> Bool {
            let c = view.faces[f]
            return view.vertex(Int(c.x)).w >= 0.5 && view.vertex(Int(c.y)).w >= 0.5 && view.vertex(Int(c.z)).w >= 0.5
                && (c.w < 0 || view.vertex(Int(c.w)).w >= 0.5)
        }
        let chosen = (0..<faceCount).filter(held)
        guard !chosen.isEmpty else { throw ModelingError("No face is fully masked: paint or set a mask before extracting it") }
        // Patches that meet in a single vertex each get their own copy of it, or the walls of the shell would
        // share an edge four ways. A copy is named by where its run of masked faces starts in the vertex's fan.
        func fan(_ f: Int, at v: Int) -> Int {
            let r = view.rings(v), closed = view.spokes[r.upperBound - 1] >= 0
            guard var i = r.first(where: { Int(view.spokes[$0]) == f }) else { return r.lowerBound }
            for _ in 0..<r.count {
                let previous = i > r.lowerBound ? i - 1 : (closed ? r.upperBound - 1 : -1)
                guard previous >= 0, view.spokes[previous] >= 0, held(Int(view.spokes[previous])) else { return i }
                i = previous
            }
            return r.lowerBound
        }
        var slots: [SIMD2<Int32>: Int] = [:], kept: [Int] = [], faces: [[Int]] = []
        for f in chosen {
            faces.append(corners(f).map { v in
                let key = SIMD2(Int32(v), Int32(fan(f, at: v)))
                if let slot = slots[key] { return slot }
                slots[key] = kept.count
                kept.append(v)
                return kept.count - 1
            })
        }
        // The skin the patch was lifted from, then its copy a thickness away.
        var builder = PolyBuilder(positions: kept.map(position))
        if thickness != 0 { for v in kept { builder.positions.append(position(v) + normal(v) * thickness) } }
        let outer = thickness > 0 ? kept.count : 0, inner = thickness > 0 ? 0 : kept.count
        let uvs = topology.uvs
        for (i, f) in chosen.enumerated() {
            let c = faces[i], coordinates = uvs.count > 0 ? (0..<c.count).map { uvs[4 * f + $0] } : [V2](repeating: .zero, count: c.count)
            builder.face(c.map { $0 + outer }, coordinates, part: part(f))
            guard thickness != 0 else { continue }
            builder.face(c.reversed().map { $0 + inner }, coordinates.reversed(), part: part(f))
            for k in 0..<c.count {
                let other = view.across(f, k)
                guard other < 0 || !held(other) else { continue }
                let a = c[k], b = c[(k + 1) % c.count]
                builder.face([b + outer, a + outer, a + inner, b + inner], [V2](repeating: .zero, count: 4), part: part(f))
            }
        }
        return try builder.build(splittingFans: true)
    }
}

/// An edit to the face groups: the number each face carries, which brushes
/// and filters can be limited to.
public struct SculptGroups: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// Each face takes the number of its part.
        case parts
        /// Each separate shell becomes a group, numbered from 0 in order of first vertex.
        case shells
        /// Faces whose corners are all masked a half or more become `group`.
        case mask
        /// Faces joined across edges that bend less than `angle` share a group, numbered from 0.
        case flood
        /// `group` takes the faces that touch it along an edge, `count` times.
        case grow
        /// `group` gives its outermost faces to the groups they touch.
        case shrink
        /// Every face, or every face of the groups in `from`, becomes `group`.
        case set
    }

    public var kind: Kind
    /// Nil is the lowest number above those in use, for `mask`; `grow`, `shrink` and `set` need one.
    public var group: Int32?
    /// `flood`: radians, 0...3.1416. Nil is 0.5.
    public var angle: Float?
    /// `grow` and `shrink`: steps, 1...1000. Nil is 1.
    public var count: Int?
    public var from: [Int32]?

    public init(_ kind: Kind, group: Int32? = nil, angle: Float? = nil, count: Int? = nil, from: [Int32]? = nil) {
        self.kind = kind
        self.group = group
        self.angle = angle
        self.count = count
        self.from = from
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case kind, group, angle, count, from }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "sculpt groups")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try StrictKeys.choice(Kind.self, in: c, forKey: .kind, as: "group kind"), group: try c.decodeIfPresent(Int32.self, forKey: .group),
                  angle: try c.decodeIfPresent(Float.self, forKey: .angle), count: try c.decodeIfPresent(Int.self, forKey: .count),
                  from: try c.decodeIfPresent([Int32].self, forKey: .from))
    }

    public func validate() throws {
        guard group.map({ $0 >= 0 }) != false, from?.allSatisfy({ $0 >= 0 }) != false else { throw ModelingError("A group number must be 0 or more") }
        guard angle.map({ (0...3.1416).contains($0) }) != false else { throw ModelingError("groups angle must be 0...3.1416 radians") }
        guard count.map({ (1...1000).contains($0) }) != false else { throw ModelingError("groups count must be 1...1000") }
        if [.grow, .shrink, .set].contains(kind), group == nil { throw ModelingError("\(kind.rawValue) needs the group to work on") }
    }
}

extension Sculpt {
    /// Edit the face groups. Positions and the mask do not change.
    @discardableResult
    public mutating func apply(_ edit: SculptGroups) throws -> SculptChange {
        try edit.validate()
        let before = self
        var work = self
        let view = view, topology = topology, dyn = dynamic
        let slots = faceSlotCount
        switch edit.kind {
        case .parts:
            if let dyn {
                _ = work.regroup { f, _ in dyn.parts.count > 0 ? Int32(dyn.parts[f]) : 0 }
            } else {
                _ = work.regroup { f, _ in topology.parts.count > 0 ? Int32(topology.parts[f]) : 0 }
            }
        case .shells:
            let shells = dyn?.shells() ?? topology.shells
            _ = work.regroup { f, _ in
                if let dv = view.dynamic { return shells[Int(dv.tri(f).x)] }
                return shells[Int(view.faces[f].x)]
            }
        case .mask:
            let group = edit.group ?? (faceGroups.max() ?? -1) + 1
            _ = work.regroup { f, old in
                if let dv = view.dynamic {
                    let t = dv.tri(f)
                    let held = view.vertex(Int(t.x)).w >= 0.5 && view.vertex(Int(t.y)).w >= 0.5 && view.vertex(Int(t.z)).w >= 0.5
                    return held ? group : old
                }
                let c = view.faces[f]
                let held = view.vertex(Int(c.x)).w >= 0.5 && view.vertex(Int(c.y)).w >= 0.5 && view.vertex(Int(c.z)).w >= 0.5
                    && (c.w < 0 || view.vertex(Int(c.w)).w >= 0.5)
                return held ? group : old
            }
        case .set:
            let group = edit.group!, from = edit.from.map(Set.init)
            _ = work.regroup { _, old in from?.contains(old) == false ? old : group }
        case .flood:
            let limit = Float(SculptMath.sincos(Double(edit.angle ?? 0.5)).cos)
            let normals = formParallelMap(slots, threads: SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount) { f -> V3 in
                if let dv = view.dynamic {
                    let t = dv.tri(f)
                    guard t.x >= 0 else { return .zero }
                    let a = view.position(Int(t.x)), b = view.position(Int(t.y)), d = view.position(Int(t.z))
                    return normalized(cross(b - a, d - a))
                }
                let c = view.faces[f], a = view.position(Int(c.x)), b = view.position(Int(c.y)), d = view.position(Int(c.z))
                return normalized(c.w < 0 ? cross(b - a, d - a) : cross(d - a, view.position(Int(c.w)) - b))
            }
            // Join faces across flat edges, always toward the lower number so the answer does not depend on the order.
            var root = Array(0..<slots)
            func find(_ f: Int) -> Int {
                var f = f
                while root[f] != f {
                    root[f] = root[root[f]]
                    f = root[f]
                }
                return f
            }
            for f in 0..<slots where isFaceAlive(f) {
                let sides = dyn != nil ? 3 : (view.faces[f].w < 0 ? 3 : 4)
                for k in 0..<sides {
                    let other = view.across(f, k)
                    guard other > f, dot(normals[f], normals[other]) >= limit else { continue }
                    let a = find(f), b = find(other)
                    if a != b { root[max(a, b)] = min(a, b) }
                }
            }
            var number = [Int32](repeating: -1, count: slots), next: Int32 = 0
            for f in 0..<slots where isFaceAlive(f) {
                let r = find(f)
                if number[r] < 0 {
                    number[r] = next
                    next += 1
                }
                number[f] = number[r]
            }
            let numbers = number
            _ = work.regroup { f, _ in numbers[f] }
        case .grow, .shrink:
            let group = edit.group!, grows = edit.kind == .grow
            let isDyn = dyn != nil
            for _ in 0..<(edit.count ?? 1) {
                let groups = work.groups, key = work.groups.pages.map { ObjectIdentifier($0) }
                _ = work.regroup { f, old in
                    guard (old == group) != grows else { return old }
                    var taken: Int32?
                    let sides = isDyn ? 3 : (view.faces[f].w < 0 ? 3 : 4)
                    for k in 0..<sides {
                        let other = view.across(f, k)
                        guard other >= 0 else { continue }
                        let theirs = groups[other]
                        if grows ? theirs == group : theirs != group { taken = min(taken ?? theirs, theirs) }
                    }
                    return taken ?? old
                }
                // Nothing left to take.
                if work.groups.pages.map({ ObjectIdentifier($0) }) == key { break }
            }
        }
        let change = SculptChange(from: before, to: &work)
        self = work
        return change
    }
}
