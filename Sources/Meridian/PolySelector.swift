import Foundation

/// A declarative selection, saved with an edit and resolved against whatever
/// mesh the earlier steps produced. Prefer geometric selectors (`normal`,
/// `box`, `nearest`, `sharp`, `coplanar`, `part`, `boundary`) and topological
/// ones derived from them (`loop`, `ring`, `linked`, `grow`) over raw `index`
/// lists: they keep meaning when a base recipe's segments or sizes change.
///
/// `element` converts the result (raising requires every vertex or edge;
/// lowering takes all). Without it each kind returns its natural element.
public struct PolySelector: Codable, Sendable, Equatable {
    public static let kinds = ["all", "index", "normal", "box", "nearest", "part", "sharp", "coplanar", "boundary",
                               "loop", "ring", "linked", "grow", "shrink", "union", "intersect", "subtract", "invert", "named",
                               "island", "uvBox", "seam"]

    public var kind: String
    public var element: PolyElement?
    /// `index`: element indices in the current mesh.
    public var indices: [Int]?
    /// `normal`: unit-free face direction, matched within `angle` radians (default 0.0175).
    public var direction: V3?
    /// `normal`, `coplanar` (default 0.0175) and `sharp` (dihedral threshold; nil uses sharp flags).
    public var angle: Float?
    /// `box`: inclusive bounds on vertex positions, edge midpoints or face centroids.
    public var low, high: V3?
    /// `nearest`: the `count` elements closest to a point (default 1).
    public var point: V3?
    public var count: Int?
    public var part: Int?
    /// `grow` and `shrink`: rings to add or remove (default 1).
    public var steps: Int?
    /// Operands of `loop`, `ring`, `linked`, `grow`, `shrink`, `coplanar` and the set operations.
    public var of: [PolySelector]?
    /// `named`: a selection saved by a `selection` stack entry (see `PolyGroup`).
    public var name: String?
    /// `uvBox`: inclusive texture coordinate bounds on face UV centers, vertex corners or edge UV midpoints.
    public var uvLow, uvHigh: V2?

    public init(kind: String, element: PolyElement? = nil, indices: [Int]? = nil, direction: V3? = nil,
                angle: Float? = nil, low: V3? = nil, high: V3? = nil, point: V3? = nil, count: Int? = nil,
                part: Int? = nil, steps: Int? = nil, of: [PolySelector]? = nil) {
        self.kind = kind
        self.element = element
        self.indices = indices
        self.direction = direction
        self.angle = angle
        self.low = low
        self.high = high
        self.point = point
        self.count = count
        self.part = part
        self.steps = steps
        self.of = of
    }

    public static func all(_ element: PolyElement) -> PolySelector { PolySelector(kind: "all", element: element) }
    public static func faces(facing direction: V3, within angle: Float? = nil) -> PolySelector {
        PolySelector(kind: "normal", direction: direction, angle: angle)
    }
    public static func nearest(_ element: PolyElement, to point: V3, count: Int? = nil) -> PolySelector {
        PolySelector(kind: "nearest", element: element, point: point, count: count)
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case kind, element, indices, direction, angle, low, high, point, count, part, steps, of, name, uvLow, uvHigh
    }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "selector")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(kind: try c.decode(String.self, forKey: .kind))
        element = try StrictKeys.optionalChoice(PolyElement.self, in: c, forKey: .element, as: "selector element")
        indices = try c.decodeIfPresent([Int].self, forKey: .indices)
        direction = try c.decodeIfPresent(V3.self, forKey: .direction)
        angle = try c.decodeIfPresent(Float.self, forKey: .angle)
        low = try c.decodeIfPresent(V3.self, forKey: .low)
        high = try c.decodeIfPresent(V3.self, forKey: .high)
        point = try c.decodeIfPresent(V3.self, forKey: .point)
        count = try c.decodeIfPresent(Int.self, forKey: .count)
        part = try c.decodeIfPresent(Int.self, forKey: .part)
        steps = try c.decodeIfPresent(Int.self, forKey: .steps)
        of = try c.decodeIfPresent([PolySelector].self, forKey: .of)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        uvLow = try c.decodeIfPresent(V2.self, forKey: .uvLow)
        uvHigh = try c.decodeIfPresent(V2.self, forKey: .uvHigh)
    }

    /// Structural checks that need no mesh. Nesting is limited to 16 levels.
    public func validate(depth: Int = 0) throws {
        guard depth < 16 else { throw ModelingError("Selectors nest at most 16 levels") }
        guard Self.kinds.contains(kind) else {
            throw ModelingError("Unknown selector kind \(kind). Use one of: \(Self.kinds.joined(separator: ", "))")
        }
        func finite(_ v: V3?) -> Bool { v.map { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite } != false }
        guard finite(direction), finite(low), finite(high), finite(point),
              angle.map({ $0.isFinite && (0...Float.pi).contains($0) }) != false,
              (indices?.count ?? 0) <= 1_048_576, indices?.allSatisfy({ $0 >= 0 }) != false,
              count.map({ (1...1_048_576).contains($0) }) != false, steps.map({ (1...64).contains($0) }) != false,
              part.map({ (0...65535).contains($0) }) != false, (of?.count ?? 0) <= 64 else {
            throw ModelingError("Selector \(kind) has an out-of-range parameter")
        }
        let operands = of?.count ?? 0
        switch kind {
        case "index": guard indices != nil, element != nil else { throw ModelingError("index needs element and indices") }
        case "normal": guard let d = direction, length(d) > 0 else { throw ModelingError("normal needs a direction") }
        case "box": guard let low, let high, low.x <= high.x, low.y <= high.y, low.z <= high.z else {
            throw ModelingError("box needs low <= high")
        }
        case "nearest": guard point != nil else { throw ModelingError("nearest needs a point") }
        case "part": guard part != nil else { throw ModelingError("part needs a part") }
        case "named": guard let name, !name.isEmpty, name.count <= 160 else { throw ModelingError("named needs the name of a saved selection") }
        case "loop", "ring", "linked", "grow", "shrink", "coplanar", "invert":
            guard operands == 1 else { throw ModelingError("\(kind) needs one selector in of") }
        case "union", "intersect", "subtract":
            guard operands >= 1 else { throw ModelingError("\(kind) needs selectors in of") }
        case "island": guard (indices != nil) != (operands == 1) else { throw ModelingError("island needs island indices or one selector in of") }
        case "uvBox":
            guard let low = uvLow, let high = uvHigh, low.x.isFinite, low.y.isFinite, high.x.isFinite, high.y.isFinite,
                  low.x <= high.x, low.y <= high.y else { throw ModelingError("uvBox needs finite uvLow <= uvHigh") }
        default: break
        }
        for operand in of ?? [] { try operand.validate(depth: depth + 1) }
    }
}

/// Reject misspelled fields in saved edits instead of silently ignoring them.
enum StrictKeys {
    struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    static func check(_ decoder: Decoder, _ allowed: [String], in type: String) throws {
        let c = try decoder.container(keyedBy: Key.self)
        for key in c.allKeys where !allowed.contains(key.stringValue) {
            throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "Unknown \(type) field: \(key.stringValue)")
        }
    }
}

extension PolyMesh {
    /// Resolve a selector against this mesh.
    public func select(_ selector: PolySelector) throws -> PolySelection {
        try selector.validate()
        let result = try resolve(selector)
        return selector.element.map { converting(result, to: $0) } ?? result
    }

    private func resolve(_ s: PolySelector) throws -> PolySelection {
        func operand(_ i: Int = 0) throws -> PolySelection { try select(s.of![i]) }
        switch s.kind {
        case "all": return PolySelection(s.element ?? .face, [Bool](repeating: true, count: count(of: s.element ?? .face)))
        case "index":
            let element = s.element!, n = count(of: element)
            var mask = [Bool](repeating: false, count: n)
            for i in s.indices! {
                guard i < n else { throw ModelingError("\(element) \(i) does not exist; the mesh has \(n)") }
                mask[i] = true
            }
            return PolySelection(element, mask)
        case "normal":
            let d = normalized(s.direction!), limit = cosf(s.angle ?? 0.0175)
            return selection(.face) { dot(faceNormal($0), d) >= limit }
        case "box":
            let element = s.element ?? .vertex, low = s.low!, high = s.high!
            return selection(element) {
                let p = position(of: element, $0)
                return all(p .>= low) && all(p .<= high)
            }
        case "nearest":
            let element = s.element ?? .vertex, point = s.point!
            let distances: [Float] = (0..<count(of: element)).map { length(position(of: element, $0) - point) }
            let order = distances.indices.sorted { a, b in
                distances[a] != distances[b] ? distances[a] < distances[b] : a < b
            }
            var mask = [Bool](repeating: false, count: count(of: element))
            for i in order.prefix(s.count ?? 1) { mask[i] = true }
            return PolySelection(element, mask)
        case "part": return selection(.face) { parts[$0] == s.part! }
        case "island", "uvBox", "seam": return try resolveUV(s) { try operand() }
        case "sharp":
            if let angle = s.angle { return selection(.edge) { (dihedral($0) ?? 0) > angle } }
            return PolySelection(.edge, sharp)
        case "boundary": return selection(.edge) { isBoundary(edge: $0) }
        case "named": return try recalled(s.name!)
        case "coplanar": return coplanar(converting(try operand(), to: .face), angle: s.angle ?? 0.0175)
        case "loop": return loops(converting(try operand(), to: .edge))
        case "ring": return rings(converting(try operand(), to: .edge))
        case "linked": return linked(try operand())
        case "grow", "shrink":
            var result = try operand()
            for _ in 0..<(s.steps ?? 1) { result = s.kind == "grow" ? grown(result) : shrunk(result) }
            return result
        case "invert":
            let base = try operand()
            return PolySelection(base.element, base.mask.map { !$0 })
        default:
            var result = try operand()
            for i in 1..<s.of!.count {
                let other = converting(try operand(i), to: result.element)
                for j in result.mask.indices {
                    switch s.kind {
                    case "union": result.mask[j] = result.mask[j] || other.mask[j]
                    case "intersect": result.mask[j] = result.mask[j] && other.mask[j]
                    default: result.mask[j] = result.mask[j] && !other.mask[j]
                    }
                }
            }
            return result
        }
    }
}
