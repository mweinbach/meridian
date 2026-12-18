import Foundation

/// One edit to the splines of a shape, the same for the agent's `curveEdit`
/// and for Studio's curve edit mode. Points are chosen by index, or by `near`,
/// a position in the shape's own coordinates. Positions are in meters.
public struct SplineEdit: Codable, Sendable, Equatable {
    public enum Action: String, Codable, Sendable, CaseIterable {
        /// Append `position` after the last point (or before the first with `point: 0`).
        case add
        /// Insert a point at parameter `t`, or on the curve nearest `near`, keeping the shape.
        case insert
        /// Move a point to `position`, or by `by`.
        case move
        /// Remove a point, keeping the shape as near as the rest allows.
        case remove
        /// Set a point's handle kind (`kind`), or one handle's offset (`side` and `offset`).
        case handle
        case radius, tilt, weight
        case close, open, reverse
        /// Cut the spline at a point into two (an open spline) or open it there (a closed one).
        case split
        /// Join spline `other` onto this one at their nearest ends.
        case join
        /// Round a corner point with an arc of radius `value`.
        case fillet
        /// Replace the spline by its offset `value` meters to its left in the XY plane.
        case offset
        /// Add a new spline from `points`.
        case addSpline
        case removeSpline
    }

    public enum Side: String, Codable, Sendable { case `in`, out }

    public var action: Action
    public var spline: Int?
    public var point: Int?
    public var near: V3?
    public var position: V3?
    public var by: V3?
    public var t: Double?
    public var kind: SplineHandle?
    public var side: Side?
    public var offset: V3?
    public var value: Float?
    public var other: Int?
    public var points: [SplinePoint]?
    public var closed: Bool?
    /// Kind of a new spline: bezier (default), nurbs or poly.
    public var type: Spline.Kind?

    public init(_ action: Action, spline: Int? = nil, point: Int? = nil, near: V3? = nil, position: V3? = nil) {
        self.action = action
        self.spline = spline
        self.point = point
        self.near = near
        self.position = position
    }

    /// Apply to a list of splines; the result is validated. `minimumPoints` keeps sections and paths usable.
    public func apply(to splines: [Spline], label: String = "Spline") throws -> [Spline] {
        var list = splines
        if action == .addSpline {
            guard let points, !points.isEmpty else { throw ModelingError("addSpline needs points") }
            list.append(Spline(type ?? .bezier, points: points, closed: closed ?? false))
            try Spline.validate(list, label: label)
            return list
        }
        let s = try target(in: list)
        var curve = list[s]
        func pick() throws -> Int {
            if let point {
                guard curve.points.indices.contains(point) else {
                    throw ModelingError("\(label) \(s) has points 0...\(curve.points.count - 1); there is no point \(point)")
                }
                return point
            }
            guard let near else { throw ModelingError("\(action.rawValue) needs a point index or near") }
            return curve.points.indices.min {
                length(curve.points[$0].position - near) < length(curve.points[$1].position - near)
            }!
        }
        func amount() throws -> Float {
            guard let value, value.isFinite else { throw ModelingError("\(action.rawValue) needs a value") }
            return value
        }
        switch action {
        case .addSpline: break
        case .add:
            guard let position else { throw ModelingError("add needs a position") }
            let new = SplinePoint(position, handle: curve.type == .bezier ? .auto : nil)
            if point == 0 { curve.points.insert(new, at: 0) } else { curve.points.append(new) }
        case .insert:
            let at: Double
            if let t { at = t } else if let near { at = curve.nearest(to: near).t } else { throw ModelingError("insert needs t or near") }
            guard at.isFinite, (0...Double(curve.spanCount)).contains(at) else {
                throw ModelingError("insert t must be within 0...\(curve.spanCount)")
            }
            curve = try curve.inserting(at: at).spline
        case .move:
            let i = try pick()
            if let position { curve.points[i].position = position }
            else if let by { curve.points[i].position += by }
            else { throw ModelingError("move needs position or by") }
        case .remove:
            curve = try curve.removing(try pick())
        case .handle:
            let i = try pick()
            if let kind { curve = try curve.settingHandle(kind, at: i) }
            if let side, let offset {
                guard curve.type == .bezier else { throw ModelingError("Only Bézier splines have handles") }
                if curve.points[i].kind == .auto || curve.points[i].kind == .vector { curve = curve.freezing([i]) }
                let p = curve.points[i]
                switch side {
                case .in: curve.points[i].handleIn = offset
                case .out: curve.points[i].handleOut = offset
                }
                if p.kind == .aligned || (kind == .aligned) {
                    // An aligned point turns its other handle to stay opposite, keeping that handle's length.
                    let other = side == .in ? p.handleOut : p.handleIn
                    let l = other.map { length($0) } ?? length(offset)
                    let flipped = length(offset) > 0 ? -offset / length(offset) * l : (other ?? .zero)
                    if side == .in { curve.points[i].handleOut = flipped } else { curve.points[i].handleIn = flipped }
                }
            } else if kind == nil {
                throw ModelingError("handle needs a kind, or a side and an offset")
            }
        case .radius:
            let v = try amount()
            curve.points[try pick()].radius = v
        case .tilt:
            let v = try amount()
            curve.points[try pick()].tilt = v
        case .weight:
            let v = try amount()
            guard curve.type == .nurbs else { throw ModelingError("Only NURBS points have weights") }
            curve.points[try pick()].weight = v
        case .close:
            curve = try curve.closing()
        case .open:
            curve = try curve.opening()
        case .reverse:
            curve = curve.reversed()
        case .split:
            let parts = try curve.splitting(at: try pick())
            list.replaceSubrange(s...s, with: parts)
            try Spline.validate(list, label: label)
            return list
        case .join:
            guard let other, list.indices.contains(other), other != s else {
                throw ModelingError("join needs other, the index of a different spline (0...\(list.count - 1))")
            }
            list[s] = try curve.joined(list[other])
            list.remove(at: other)
            try Spline.validate(list, label: label)
            return list
        case .fillet:
            let v = try amount()
            curve = try curve.filleting(at: try pick(), radius: v)
        case .offset:
            let v = try amount()
            curve = try curve.offset(by: v)
        case .removeSpline:
            list.remove(at: s)
            try Spline.validate(list, label: label)
            return list
        }
        list[s] = curve
        try Spline.validate(list, label: label)
        return list
    }

    func target(in list: [Spline]) throws -> Int {
        guard !list.isEmpty else { throw ModelingError("There is no spline to edit; add one with addSpline") }
        if let spline {
            guard list.indices.contains(spline) else { throw ModelingError("There are splines 0...\(list.count - 1); there is no spline \(spline)") }
            return spline
        }
        guard let near else { return 0 }
        return list.indices.min { list[$0].nearest(to: near).distance < list[$1].nearest(to: near).distance }!
    }
}

/// Which splines of a shape an edit reaches.
public enum SplineTarget: String, Codable, Sendable, CaseIterable {
    /// A curve shape's splines.
    case splines
    /// A curve shape's custom bevel section.
    case bevel
    /// A text shape's path.
    case path
    /// A loft's sections, or its rail.
    case sections, rail

    /// The default target of a recipe's kind.
    public static func `default`(for kind: String) -> SplineTarget? {
        switch kind {
        case "curve": .splines
        case "text": .path
        case "loft": .sections
        default: nil
        }
    }

    /// The splines of `recipe` this target names.
    public func splines(in recipe: ShapeRecipe) throws -> [Spline] {
        switch (self, recipe.kind) {
        case (.splines, "curve"): return recipe.curve?.splines ?? []
        case (.bevel, "curve"): return recipe.curve?.bevel?.curve.map { [$0] } ?? []
        case (.path, "text"): return recipe.text?.path.map { [$0] } ?? []
        case (.sections, "loft"): return recipe.loft?.sections ?? []
        case (.rail, "loft"): return recipe.loft?.rail.map { [$0] } ?? []
        default: throw ModelingError("A \(recipe.kind) shape has no \(rawValue) to edit")
        }
    }

    /// `recipe` with this target's splines replaced.
    public func setting(_ splines: [Spline], in recipe: ShapeRecipe) throws -> ShapeRecipe {
        var next = recipe
        let single: Spline?
        switch self {
        case .splines, .sections: single = nil
        default:
            guard splines.count <= 1 else { throw ModelingError("The \(rawValue) is one spline; this edit would make \(splines.count)") }
            single = splines.first
        }
        switch self {
        case .splines: next.curve?.splines = splines
        case .bevel:
            // A drawn section replaces a round or profile one.
            var bevel = recipe.curve?.bevel ?? CurveBevel()
            bevel.radius = nil
            bevel.sides = nil
            bevel.profile = nil
            bevel.curve = single
            next.curve?.bevel = single == nil ? nil : bevel
        case .path: next.text?.path = single
        case .sections: next.loft?.sections = splines
        case .rail: next.loft?.rail = single
        }
        return next
    }
}

extension Game {
    /// Apply one spline edit to shape `key` and rebuild it; on failure the scene is unchanged.
    public func editCurve(_ key: String, _ edit: SplineEdit, target: SplineTarget? = nil) throws {
        guard let recipe = shapes[key] else { throw ModelingError("No shape named \(key)") }
        guard let target = target ?? SplineTarget.default(for: recipe.kind) else {
            throw ModelingError("Shape \(key) is a \(recipe.kind); curve edits reach curve, text and loft shapes")
        }
        let label = target == .splines ? "Spline" : target == .sections ? "Section" : target.rawValue.capitalized
        let edited = try edit.apply(to: try target.splines(in: recipe), label: label)
        try modelShape(try target.setting(edited, in: recipe), as: key)
    }
}
