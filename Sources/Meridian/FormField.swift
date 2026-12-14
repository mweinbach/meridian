import Foundation

/// An axis-aligned box in a field's own space, in metres.
struct FormBounds: Sendable, Equatable {
    var low, high: V3

    static let empty = FormBounds(low: V3(repeating: .infinity), high: V3(repeating: -.infinity))
    static let unbounded = FormBounds(low: V3(repeating: -.infinity), high: V3(repeating: .infinity))

    var isEmpty: Bool { low.x > high.x || low.y > high.y || low.z > high.z }
    var isFinite: Bool { !isEmpty && length(low).isFinite && length(high).isFinite }
    var size: V3 { high - low }
    var center: V3 { (low + high) * 0.5 }

    func union(_ other: FormBounds) -> FormBounds {
        FormBounds(low: pointwiseMin(low, other.low), high: pointwiseMax(high, other.high))
    }

    func intersection(_ other: FormBounds) -> FormBounds {
        FormBounds(low: pointwiseMax(low, other.low), high: pointwiseMin(high, other.high))
    }

    func expanded(by amount: Float) -> FormBounds {
        isEmpty ? self : FormBounds(low: low - V3(repeating: amount), high: high + V3(repeating: amount))
    }

    func expanded(by amount: V3) -> FormBounds {
        isEmpty ? self : FormBounds(low: low - amount, high: high + amount)
    }

    /// Distance from a point to the box, zero inside it.
    func distance(to p: V3) -> Float {
        let d = pointwiseMax(pointwiseMax(low - p, p - high), .zero)
        return length(d)
    }

    /// Smallest distance between two boxes, zero when they touch.
    func distance(to other: FormBounds) -> Float {
        let d = pointwiseMax(pointwiseMax(low - other.high, other.low - high), .zero)
        return length(d)
    }

    /// The eight corners, for carrying a box through a rotation.
    var corners: [V3] {
        (0..<8).map { V3($0 & 1 == 0 ? low.x : high.x, $0 & 2 == 0 ? low.y : high.y, $0 & 4 == 0 ? low.z : high.z) }
    }

    /// Largest distance from the origin to any point of the box.
    var reach: Float {
        length(pointwiseMax(abs(low), abs(high)))
    }

    static func containing(_ points: [V3]) -> FormBounds {
        points.reduce(.empty) { FormBounds(low: pointwiseMin($0.low, $1), high: pointwiseMax($0.high, $1)) }
    }
}

@inline(__always) func abs(_ v: V3) -> V3 { V3(Swift.abs(v.x), Swift.abs(v.y), Swift.abs(v.z)) }

/// A signed distance field: negative inside the solid, positive outside, and
/// zero on its surface. Every node of a form recipe compiles to one of these.
///
/// The mesher relies on three promises. The sign is right everywhere.
/// `range` bounds the value over a ball, so a cell with no zero in its range
/// has no surface in it. And outside `guardBox`, when a field has one, the
/// value is at least the distance to that box, so a union can skip a far
/// child without changing its result.
class FormField: @unchecked Sendable {
    /// Where the surface can be.
    let bounds: FormBounds
    /// A box the field keeps its distance from, or nil when none is known.
    let guardBox: FormBounds?
    /// Index into the recipe's part list, or -1 to take the parent's part.
    var part: Int32 = -1

    init(bounds: FormBounds, guardBox: FormBounds?) {
        self.bounds = bounds
        self.guardBox = guardBox
    }

    func distance(_ p: V3) -> Float { .infinity }

    /// The least and greatest value within `radius` of `p`. The default
    /// holds for any true distance, which changes by at most a metre per metre.
    func range(_ p: V3, _ radius: Float) -> (low: Float, high: Float) {
        let d = distance(p)
        return (d - radius, d + radius)
    }

    /// A field with the same surface inside `box`. Children too far away to
    /// matter are dropped; nil means nothing of this field is near the box.
    /// `window` is how far from zero the value must stay exact for a parent's blend.
    func pruned(to box: FormBounds, window: Float) -> FormField? {
        if let guardBox, guardBox.distance(to: box) > window { return nil }
        return self
    }

    /// The part that owns the surface nearest `p`.
    func part(at p: V3, inherited: Int32) -> Int32 { part >= 0 ? part : inherited }
}

/// Smooth minimum of several values that does not depend on their order. A
/// value more than `blend` above the minimum contributes exactly nothing,
/// which is what lets a union drop far children.
@inline(__always)
func formBlend(_ values: UnsafeMutableBufferPointer<Float>, count: Int, blend: Float) -> Float {
    var low = Float.infinity, at = -1
    for i in 0..<count where values[i] < low { low = values[i]; at = i }
    guard blend > 0, count > 1, low.isFinite else { return low }
    var x: Float = 0
    for i in 0..<count where i != at {
        let h = 1 - (values[i] - low) / blend
        if h > 0 { x += h * h }
    }
    return low - 0.375 * blend * x / (1 + 0.5 * x)
}

/// Union, intersection or difference of fields, each with an optional blend.
/// Intersection and difference are unions of negated fields, so one routine
/// serves all three: a difference is its first child cut by all the others.
final class FormCombine: FormField, @unchecked Sendable {
    enum Mode: Sendable { case union, intersection, difference }
    let mode: Mode
    let children: [FormField]
    let blend: Float

    init(_ mode: Mode, _ children: [FormField], blend: Float) {
        self.mode = mode
        self.children = children
        self.blend = blend
        let grow = blend * 0.75
        var box: FormBounds, shield: FormBounds?
        switch mode {
        case .union:
            box = children.reduce(FormBounds.empty) { $0.union($1.bounds) }.expanded(by: grow)
            let shields = children.compactMap(\.guardBox)
            shield = shields.count == children.count ? shields.reduce(FormBounds.empty) { $0.union($1) }.expanded(by: grow) : nil
        case .intersection:
            box = children.reduce(FormBounds.unbounded) { $0.intersection($1.bounds) }
            // Any one child's box is a valid shield. Take the smallest.
            shield = children.compactMap(\.guardBox).filter(\.isFinite).min { a, b in
                a.size.x * a.size.y * a.size.z < b.size.x * b.size.y * b.size.z
            }
        case .difference:
            box = children.first?.bounds ?? .empty
            shield = children.first?.guardBox
        }
        super.init(bounds: box, guardBox: shield)
    }

    override func distance(_ p: V3) -> Float {
        let count = children.count
        if count == 1 { return children[0].distance(p) }
        return withUnsafeTemporaryAllocation(of: Float.self, capacity: count) { values in
            var kept = 0, low = Float.infinity
            for (i, child) in children.enumerated() {
                let negated = mode == .intersection || (mode == .difference && i == 0)
                // A child farther than the running minimum plus the blend cannot change it.
                // Inside its box the child promises nothing, so it is always measured there.
                if !negated, let box = child.guardBox {
                    let clear = box.distance(to: p)
                    if clear > 0, clear >= low + blend { continue }
                }
                let d = negated ? -child.distance(p) : child.distance(p)
                values[kept] = d
                kept += 1
                low = min(low, d)
            }
            if kept == 0 { return .infinity }
            let value = formBlend(values, count: kept, blend: blend)
            return mode == .union ? value : -value
        }
    }

    override func range(_ p: V3, _ radius: Float) -> (low: Float, high: Float) {
        var low = Float.infinity, high = Float.infinity
        for (i, child) in children.enumerated() {
            let negated = mode == .intersection || (mode == .difference && i == 0)
            // A child the whole ball stays clear of by more than the running
            // minimum cannot lower it. Skipping can only leave `high` too
            // large, which is the safe side.
            if !negated, let box = child.guardBox {
                let clear = box.distance(to: p) - radius
                if clear > 0, clear >= low { continue }
            }
            let r = child.range(p, radius)
            low = min(low, negated ? -r.high : r.low)
            high = min(high, negated ? -r.low : r.high)
        }
        if children.count > 1 { low -= 0.75 * blend }
        return mode == .union ? (low, high) : (-high, -low)
    }

    override func pruned(to box: FormBounds, window: Float) -> FormField? {
        if let guardBox, guardBox.distance(to: box) > window { return nil }
        let inner = window + 2 * blend
        var kept: [FormField] = []
        kept.reserveCapacity(children.count)
        var changed = false
        for (i, child) in children.enumerated() {
            let next = child.pruned(to: box, window: inner)
            if next !== child { changed = true }
            if let next { kept.append(next); continue }
            switch mode {
            case .union: break
            case .intersection: return nil
            case .difference: if i == 0 { return nil }
            }
        }
        if kept.isEmpty { return nil }
        if !changed { return self }
        let result = FormCombine(mode, kept, blend: blend)
        result.part = part
        return result
    }

    override func part(at p: V3, inherited: Int32) -> Int32 {
        let own = part >= 0 ? part : inherited
        var best = Float.infinity, pick: FormField?
        for (i, child) in children.enumerated() {
            var d = child.distance(p)
            switch mode {
            case .union: break
            case .intersection: d = -d
            case .difference: if i == 0 { d = -d }
            }
            if d < best { best = d; pick = child }
        }
        return pick?.part(at: p, inherited: own) ?? own
    }
}
