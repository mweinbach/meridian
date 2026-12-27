import Foundation

public enum PoseStripAction: String, Sendable, CaseIterable {
    case split, trim, reuse, move, blend, remove
}

extension PoseLayer {
    /// Move a whole action, including its owner-clock weight envelope. Keep
    /// the full source clip, trim, looping, speed and clip-relative offset.
    public func moved(to tick: Int) throws -> Self {
        guard let first = inTick, let last = outTick else { throw TrackError("Give the layer a range before moving it") }
        let limit = Int(Curve.tickLimit)
        guard (-limit...limit).contains(tick) else { throw TrackError("Strip start is outside the clock") }
        let shift = tick - first
        var copy = self
        copy.inTick = tick
        copy.outTick = last + shift
        copy.start = start.map { $0 + shift }
        copy.fadeFrom = fadeFrom.map { $0 + shift }
        copy.fadeTo = fadeTo.map { $0 + shift }
        if var curve = weight, let a = curve.keys.first, let b = curve.keys.last, a.tick != 0 || b.tick != 0 {
            guard curve.retime(a.tick...b.tick, offset: Double(shift), pivot: 0) else {
                throw TrackError("Moving the action would move weight keys outside the clock")
            }
            copy.weight = curve
        }
        return copy
    }

    /// Owner trim only. The time origin is pinned before changing the left edge.
    public func trimmed(from first: Int, through last: Int) throws -> Self {
        guard let old = inTick, outTick != nil, first < last else { throw TrackError("Trim needs a bounded strip and in < out") }
        var copy = self
        if first != old { copy.start = start ?? old }
        copy.inTick = first
        copy.outTick = last
        if let edge = fadeFrom, first <= edge { copy.fadeFrom = nil }
        if let edge = fadeTo, last >= edge { copy.fadeTo = nil }
        return copy
    }

    /// Both halves sample the same source origin and weight function. The
    /// right half owns the cut, including for additive actions and sub-ticks.
    public func split(at tick: Int) throws -> (left: Self, right: Self) {
        guard let first = inTick, let last = outTick, first < tick, tick < last else {
            throw TrackError("Split inside a bounded strip")
        }
        var left = self, right = self
        left.outTick = tick
        left.endExclusive = true
        right.inTick = tick
        right.start = start ?? first
        if tick < (fadeFrom ?? first) + (blendIn ?? 0) {
            right.fadeFrom = fadeFrom ?? first
        } else {
            right.blendIn = nil
            right.fadeFrom = nil
        }
        if tick > (fadeTo ?? last) - (blendOut ?? 0) {
            left.fadeTo = fadeTo ?? last
        } else {
            left.blendOut = nil
            left.fadeTo = nil
        }
        // A slice wholly inside a fade needs its original far edge too.
        if (left.blendIn ?? 0) > tick - (left.fadeFrom ?? first) { left.fadeTo = fadeTo ?? last }
        if (right.blendOut ?? 0) > (right.fadeTo ?? last) - tick { right.fadeFrom = fadeFrom ?? first }
        return (left, right)
    }
}

extension PoseStack {
    /// Each ordered layer is a lane. Indices are zero-based, and a destination
    /// lane is the final index after the operation. Save via setPoseStack to
    /// validate owner bounds, animation keys and source trim on the actual rig.
    public mutating func editStrip(_ index: Int, action: PoseStripAction, at tick: Int? = nil, through end: Int? = nil,
                                   lane: Int? = nil, ticks: Int? = nil) throws {
        guard var list = layers, list.indices.contains(index) else { throw TrackError("No pose layer \(index)") }
        let source = list[index]
        if action == .split || action == .reuse {
            guard list.count < Self.maximumLayers else { throw TrackError("At most \(Self.maximumLayers) pose layers") }
        }
        switch action {
        case .split:
            guard let tick else { throw TrackError("Give a cut tick") }
            let (left, right) = try source.split(at: tick)
            list[index] = left
            list.insert(right, at: index + 1)
        case .trim:
            guard tick != nil || end != nil else { throw TrackError("Give at least one trim edge") }
            guard let first = tick ?? source.inTick, let last = end ?? source.outTick else { throw TrackError("Give the trim bounds") }
            list[index] = try source.trimmed(from: first, through: last)
        case .reuse, .move:
            let slot = lane ?? (action == .reuse ? index + 1 : index)
            let count = list.count + (action == .reuse ? 1 : 0)
            guard (0..<count).contains(slot) else { throw TrackError("Invalid destination lane \(slot)") }
            let strip = try tick.map { try source.moved(to: $0) } ?? source
            if action == .move { list.remove(at: index) }
            list.insert(strip, at: slot)
        case .blend:
            guard let lane, list.indices.contains(lane), lane > index, let ticks, ticks > 0,
                  let a = source.inTick, let b = source.outTick, let c = list[lane].inTick, let d = list[lane].outTick,
                  a < c, c <= b, ticks <= d - c - (list[lane].blendOut ?? 0), list[lane].blend != .additive else {
                throw TrackError("Blend into a later override lane starting inside or at the end of this strip. Give a positive fade that fits.")
            }
            // The incoming override already interpolates from the full pose
            // below. Fading both would expose the base animation twice.
            let handoff = c + ticks
            if handoff >= b {
                list[index].outTick = handoff
                list[index].endExclusive = nil
            }
            if (source.fadeTo ?? b) - (source.blendOut ?? 0) < handoff {
                list[index].blendOut = nil
                list[index].fadeTo = nil
            }
            list[lane].blendIn = ticks
            list[lane].fadeFrom = nil
        case .remove:
            list.remove(at: index)
        }
        layers = list.isEmpty ? nil : list
    }
}
