#if os(macOS)
import Foundation
import Meridian

enum PoseStripHandle { case body, left, right }

extension Editor {
    var stackEnd: Int { poseStackTarget == .sequence ? sequence?.duration ?? 1 : Int(Curve.tickLimit) }

    func layerSource(_ clip: String) -> PoseClip? {
        guard let source = game.poseClips[clip], source.model == posedModel else { return nil }
        return source
    }

    func layerDuration(_ clip: String) -> Double {
        if let authored = layerSource(clip) { return authored.duration }
        let seconds = posedModel.flatMap { game.model($0)?.animationDurations[clip] } ?? 0
        return Double(seconds) * 60
    }

    func newStrip(_ clip: String, at tick: Int) -> PoseLayer {
        let first = min(tick, stackEnd - 1)
        let length = Int(min(Curve.tickLimit, max(1, layerDuration(clip).rounded(.up))))
        return PoseLayer(clip: clip, inTick: first, outTick: min(stackEnd, first + length))
    }

    /// Give a legacy layer handles without changing the source frame at any retained tick.
    func boundPoseLayer(_ i: Int, enabled: Bool) {
        updatePoseLayer(i, "Layer range") { layer in
            layer.start = layer.start ?? layer.inTick ?? 0
            if enabled {
                let strip = newStrip(layer.clip, at: max(0, layer.start ?? 0))
                layer.inTick = strip.inTick
                layer.outTick = strip.outTick
            } else {
                layer.inTick = nil
                layer.outTick = nil
                layer.blendIn = nil
                layer.blendOut = nil
                layer.fadeFrom = nil
                layer.fadeTo = nil
                layer.endExclusive = nil
            }
        }
    }

    /// Always apply the total drag to its snapshot. Moving carries the source
    /// origin and weight keys. Trimming reveals the same frames at the same time.
    func adjustPoseStrip(_ i: Int, from original: PoseLayer, handle: PoseStripHandle, by ticks: Int) {
        guard let first = original.inTick, let last = original.outTick else { return }
        let layer: PoseLayer
        let fades = (original.blendIn ?? 0) + (original.blendOut ?? 0)
        let minimum = max(1, fades - (first - (original.fadeFrom ?? first)) - ((original.fadeTo ?? last) - last))
        let lower = poseStackTarget == .sequence ? 0 : -Int(Curve.tickLimit)
        switch handle {
        case .body:
            var shift = max(lower - first, min(stackEnd - last, ticks))
            for origin in [original.start, original.fadeFrom, original.fadeTo].compactMap({ $0 }) {
                let limit = Int(Curve.tickLimit)
                shift = max(-limit - origin, min(limit - origin, shift))
            }
            if let curve = original.weight, let a = curve.keys.first, let b = curve.keys.last, a.tick != 0 || b.tick != 0 {
                // Weight keys use the owner's clock and must stay inside its domain.
                shift = max(Int(ceil(Double(lower) - a.tick)), min(Int(floor(Double(stackEnd) - b.tick)), shift))
            }
            guard let moved = try? original.moved(to: first + shift) else { return }
            layer = moved
        case .left:
            let next = max(lower, min(last - minimum, first + ticks))
            guard let trimmed = try? original.trimmed(from: next, through: last) else { return }
            layer = trimmed
        case .right:
            let next = min(stackEnd, max(first + minimum, last + ticks))
            guard let trimmed = try? original.trimmed(from: first, through: next) else { return }
            layer = trimmed
        }
        updatePoseLayer(i, handle == .body ? "Move strip" : "Trim strip") { $0 = layer }
    }

    func duplicatePoseLayer(_ i: Int) {
        editPoseStack("Duplicate layer") { try $0.editStrip(i, action: .reuse) }
    }

    func splitPoseStrip(_ i: Int, at tick: Int? = nil) {
        let cut = tick ?? Int(stackTick)
        editPoseStack("Split action") { try $0.editStrip(i, action: .split, at: cut) }
    }

    func reusePoseStrip(_ i: Int, lane: Int) {
        let tick = Int(stackTick)
        editPoseStack("Reuse action") { try $0.editStrip(i, action: .reuse, at: tick, lane: lane) }
    }

    func blendPoseStrips(_ i: Int, into lane: Int, ticks: Int) {
        editPoseStack("Blend actions") { try $0.editStrip(i, action: .blend, lane: lane, ticks: ticks) }
    }
}
#endif
