import Foundation

/// One change to a binding's weights over a selection of cage vertices.
/// Every kind leaves the touched vertices normalised with at most four
/// influences, so a binding is always valid between edits.
public struct WeightEdit: Codable, Sendable, Equatable {
    public static let kinds = ["set", "add", "subtract", "smooth", "normalize", "mirror", "prune", "limit"]
    public static let falloffs = ["smooth", "linear", "sharp", "root", "constant"]

    public var kind: String
    /// The joint that `set`, `add` and `subtract` change. `smooth`, `prune`
    /// and `mirror` work on every joint without one.
    public var joint: String?
    /// Cage vertices to change; every vertex when absent.
    public var select: PolySelector?
    /// `set`: the weight. `add`, `subtract`: how much. `smooth`: how far
    /// toward the neighbours' mean (default 0.5). `prune`: the threshold
    /// below which a weight is dropped (default 0.01).
    public var amount: Float?
    /// `smooth`: passes (default 1). `limit`: influences to keep (default 4).
    public var count: Int?
    /// A brush: strength falls from one at `point` to zero at `radius`.
    /// With a radius alone, vertices outside the selection follow by their
    /// distance to it, as the `transform` edit does.
    public var point: V3?
    public var radius: Float?
    public var falloff: String?
    /// `mirror`: the axis to reflect across (default x) and the side copied
    /// from, `positive` (default) or `negative`.
    public var axis: String?
    public var side: String?
    /// Rebalance other joints to sum to 1 after `set`, `add`, `subtract` and
    /// `smooth` (default true). Pass false to edit the target joint directly
    /// without renormalising the remaining joints on each dab.
    public var autoNormalize: Bool?

    public init(kind: String, joint: String? = nil, select: PolySelector? = nil, amount: Float? = nil, count: Int? = nil,
                point: V3? = nil, radius: Float? = nil, falloff: String? = nil, axis: String? = nil, side: String? = nil,
                autoNormalize: Bool? = nil) {
        self.kind = kind
        self.joint = joint
        self.select = select
        self.amount = amount
        self.count = count
        self.point = point
        self.radius = radius
        self.falloff = falloff
        self.axis = axis
        self.side = side
        self.autoNormalize = autoNormalize
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case kind, joint, select, amount, count, point, radius, falloff, axis, side, autoNormalize }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "weight edit")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(kind: try c.decode(String.self, forKey: .kind))
        joint = try c.decodeIfPresent(String.self, forKey: .joint)
        select = try c.decodeIfPresent(PolySelector.self, forKey: .select)
        amount = try c.decodeIfPresent(Float.self, forKey: .amount)
        count = try c.decodeIfPresent(Int.self, forKey: .count)
        point = try c.decodeIfPresent(V3.self, forKey: .point)
        radius = try c.decodeIfPresent(Float.self, forKey: .radius)
        falloff = try c.decodeIfPresent(String.self, forKey: .falloff)
        axis = try c.decodeIfPresent(String.self, forKey: .axis)
        side = try c.decodeIfPresent(String.self, forKey: .side)
        autoNormalize = try c.decodeIfPresent(Bool.self, forKey: .autoNormalize)
    }

    /// What an edit touched.
    public struct Report: Codable, Sendable, Equatable {
        /// Vertices whose weights changed.
        public var changed = 0
        /// `mirror`: vertices with no counterpart across the plane, left alone.
        public var unmatched = 0
    }

    func validate() throws {
        guard Self.kinds.contains(kind) else {
            throw ModelingError("Unknown weight edit \(kind); use \(Self.kinds.joined(separator: ", "))")
        }
        if ["set", "add", "subtract"].contains(kind) {
            guard joint != nil, let amount, (0...1).contains(amount) else { throw ModelingError("\(kind) needs a joint and an amount within 0...1") }
        }
        guard amount.map({ (0...1).contains($0) }) != false else { throw ModelingError("\(kind) amount must be within 0...1") }
        let counts = ["smooth": 1...32, "limit": 1...SkinBinding.maximumInfluences]
        guard count == nil || counts[kind]?.contains(count!) == true else { throw ModelingError("\(kind) count is out of range") }
        guard radius.map({ $0 > 0 && $0 <= 1e6 }) != false, point?.within(1e6) != false, point == nil || radius != nil else {
            throw ModelingError("A brush needs a finite point and a positive radius")
        }
        guard falloff.map(Self.falloffs.contains) != false else {
            throw ModelingError("falloff must be one of \(Self.falloffs.joined(separator: ", "))")
        }
        guard axis.map({ ["x", "y", "z"].contains($0) }) != false, side.map({ ["positive", "negative"].contains($0) }) != false else {
            throw ModelingError("mirror takes axis x, y or z and side positive or negative")
        }
    }

    /// Falloff factor for a distance in `0...radius`.
    @inline(__always)
    static func falloffFactor(distance: Float, radius: Float, falloff: String?) -> Float {
        let x = 1 - min(1, distance / radius)
        switch falloff ?? "smooth" {
        case "linear": return x
        case "sharp": return x * x
        case "root": return x.squareRoot()
        case "constant": return x > 0 ? 1 : 0
        default: return x * x * (3 - 2 * x)
        }
    }

    /// Build the ordered brush edit(s) for a dab at `point`, expanding across
    /// `mirrorAxes` (`x`, `y`, `z`) via `BrushSymmetry` and swapping left/right
    /// joint names on reflected copies using the same rule as `mirror`.
    public static func brushDab(kind: String, joint: String?, amount: Float, count: Int? = nil,
                                point: V3, radius: Float, falloff: String = "smooth",
                                mirrorAxes: [String] = [], joints: [String] = [],
                                autoNormalize: Bool = true) -> [WeightEdit] {
        let norm: Bool? = autoNormalize ? nil : false
        let canonical = ["x", "y", "z"].filter { mirrorAxes.contains($0) }
        let copies = canonical.isEmpty ? BrushSymmetry.none.copies : BrushSymmetry(mirror: canonical).copies
        let swappedJoint: String? = joint.map { name in
            Skeleton.mirroredName(name).flatMap { joints.contains($0) ? $0 : nil } ?? name
        }
        return copies.map { copy in
            let targetJoint = copy.reflected ? swappedJoint : joint
            return WeightEdit(kind: kind, joint: targetJoint, amount: amount, count: count,
                              point: copy.point(point), radius: radius, falloff: falloff,
                              autoNormalize: norm)
        }
    }

    /// Strength of the edit at each cage vertex, 0...1.
    func strengths(_ cage: PolyMesh) throws -> [Float] {
        let chosen = try select.map { cage.converting(try cage.select($0), to: .vertex).mask }
            ?? [Bool](repeating: true, count: cage.vertexCount)
        guard let radius else { return chosen.map { $0 ? 1 : 0 } }
        let kind = falloff
        if let point {
            return cage.positions.indices.map {
                chosen[$0] ? Self.falloffFactor(distance: length(cage.positions[$0] - point), radius: radius, falloff: kind) : 0
            }
        }
        let picked = chosen.indices.filter { chosen[$0] }.map { cage.positions[$0] }
        return cage.positions.indices.map { v in
            chosen[v] ? 1 : Self.falloffFactor(distance: picked.reduce(Float.infinity) { min($0, length($1 - cage.positions[v])) },
                                               radius: radius, falloff: kind)
        }
    }
}

extension WeightTable {
    /// Keep the edited joint and the strongest others within the cap, then
    /// let the others share what the edited joint leaves.
    mutating func settle(_ v: Int, keeping j: Int?, normalize shouldNormalize: Bool = true) {
        if let j, self[v, j] > 0 {
            let others = joints.indices.filter { $0 != j && self[v, $0] > 0 }
                .sorted { self[v, $0] > self[v, $1] || (self[v, $0] == self[v, $1] && $0 < $1) }
            for extra in others.dropFirst(SkinBinding.maximumInfluences - 1) { self[v, extra] = 0 }
            if shouldNormalize { normalize(v, keeping: j) }
        } else {
            limit(v, to: SkinBinding.maximumInfluences)
            if shouldNormalize { normalize(v) }
        }
    }

    /// Apply one edit. `cage` supplies positions and neighbours; `skeleton`
    /// the left and right joint names for `mirror`.
    mutating func apply(_ edit: WeightEdit, cage: PolyMesh, skeleton: Skeleton) throws -> WeightEdit.Report {
        try edit.validate()
        let j = try edit.joint.map(skeleton.joint)
        let before = self
        var report = WeightEdit.Report()
        if edit.kind == "mirror" {
            report.unmatched = try mirror(edit, joint: j, cage: cage, skeleton: skeleton)
        } else {
            let strength = try edit.strengths(cage)
            let touched = strength.indices.filter { strength[$0] > 0 }
            switch edit.kind {
            case "set": for v in touched { self[v, j!] += (edit.amount! - self[v, j!]) * strength[v] }
            case "add": for v in touched { self[v, j!] = min(1, self[v, j!] + edit.amount! * strength[v]) }
            case "subtract": for v in touched { self[v, j!] = max(0, self[v, j!] - edit.amount! * strength[v]) }
            case "smooth":
                let neighbours = touched.map(cage.neighbors), columns = j.map { [$0] } ?? Array(joints.indices)
                for _ in 0..<(edit.count ?? 1) {
                    let old = self
                    for (i, v) in touched.enumerated() where !neighbours[i].isEmpty {
                        for c in columns {
                            let mean = neighbours[i].reduce(Float(0)) { $0 + old[$1, c] } / Float(neighbours[i].count)
                            self[v, c] += (mean - old[v, c]) * (edit.amount ?? 0.5) * strength[v]
                        }
                    }
                }
            case "prune":
                for v in touched { for c in j.map({ [$0] }) ?? Array(joints.indices) where self[v, c] < (edit.amount ?? 0.01) { self[v, c] = 0 } }
            case "limit": for v in touched { limit(v, to: edit.count ?? SkinBinding.maximumInfluences) }
            default: break
            }
            // Smoothing one joint lets the others rebalance around it; pruning never keeps the pruned joint.
            let kept = ["set", "add", "subtract", "smooth"].contains(edit.kind) ? j : nil
            let shouldNormalize = edit.kind == "normalize" || edit.autoNormalize != false
            for v in touched { settle(v, keeping: kept, normalize: shouldNormalize) }
        }
        report.changed = (0..<count).filter { v in joints.indices.contains { self[v, $0] != before[v, $0] } }.count
        return report
    }

    /// Copy weights across a plane through the origin. Each destination
    /// vertex takes its counterpart's weights with left and right joints
    /// swapped; a vertex on the plane averages itself with its own swap.
    private mutating func mirror(_ edit: WeightEdit, joint: Int?, cage: PolyMesh, skeleton: Skeleton) throws -> Int {
        let axis = ["x": 0, "y": 1, "z": 2][edit.axis ?? "x"]!, sign: Float = edit.side == "negative" ? -1 : 1
        let chosen = try edit.strengths(cage)
        var low = V3(repeating: .infinity), high = V3(repeating: -.infinity)
        for p in cage.positions {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        let tolerance = max(1e-6, 1e-4 * length(high - low))
        let swap = joints.indices.map { i in Skeleton.mirroredName(joints[i]).flatMap(skeleton.index(of:)) ?? i }
        if let joint, swap[joint] == joint, Skeleton.mirroredName(joints[joint]) != nil {
            throw ModelingError("Joint '\(joints[joint])' has no counterpart named '\(Skeleton.mirroredName(joints[joint])!)'")
        }
        let grid = PointGrid(cage.positions, cell: tolerance * 4)
        let source = self
        var unmatched = 0
        for (v, p) in cage.positions.enumerated() where chosen[v] > 0 && p[axis] * sign <= tolerance {
            var reflected = p
            reflected[axis] = -p[axis]
            guard let twin = grid.nearest(reflected, within: tolerance) else {
                unmatched += 1
                continue
            }
            let onPlane = abs(p[axis]) <= tolerance
            for c in joints.indices where joint == nil || c == joint || c == swap[joint!] {
                let mirrored = source[twin, swap[c]]
                self[v, c] = onPlane ? 0.5 * (source[v, c] + mirrored) : mirrored
            }
            settle(v, keeping: nil)
        }
        return unmatched
    }
}

/// Points binned for exact nearest lookups within a small distance.
struct PointGrid {
    private let points: [V3]
    private let cell: Float
    private var cells: [SIMD3<Int64>: [Int]] = [:]

    init(_ points: [V3], cell: Float) {
        self.points = points
        self.cell = cell
        for (i, p) in points.enumerated() { cells[key(p), default: []].append(i) }
    }

    private func key(_ p: V3) -> SIMD3<Int64> {
        SIMD3(Int64((p.x / cell).rounded(.down)), Int64((p.y / cell).rounded(.down)), Int64((p.z / cell).rounded(.down)))
    }

    /// The nearest point within `reach` (at most one cell); ties go to the lower index.
    func nearest(_ p: V3, within reach: Float) -> Int? {
        var best: Int?, least = reach
        let home = key(p)
        for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
            for i in cells[home &+ SIMD3(Int64(dx), Int64(dy), Int64(dz))] ?? [] {
                let d = length(points[i] - p)
                if d < least || (d == least && best.map({ i < $0 }) != false) { (best, least) = (i, d) }
            }
        } } }
        return best
    }
}
