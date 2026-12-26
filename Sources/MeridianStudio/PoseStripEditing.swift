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
            }
        }
    }

    /// Always apply the total drag to its snapshot. Moving carries the source
    /// origin and weight keys. Trimming reveals the same frames at the same time.
    func adjustPoseStrip(_ i: Int, from original: PoseLayer, handle: PoseStripHandle, by ticks: Int) {
        guard let first = original.inTick, let last = original.outTick else { return }
        var layer = original
        let minimum = max(1, (layer.blendIn ?? 0) + (layer.blendOut ?? 0))
        let lower = poseStackTarget == .sequence ? 0 : -Int(Curve.tickLimit)
        switch handle {
        case .body:
            var shift = max(lower - first, min(stackEnd - last, ticks))
            if let origin = layer.start {
                let limit = Int(Curve.tickLimit)
                shift = max(-limit - origin, min(limit - origin, shift))
            }
            if var curve = layer.weight, let a = curve.keys.first, let b = curve.keys.last, a.tick != 0 || b.tick != 0 {
                // Weight keys use the owner's clock and must stay inside its domain.
                shift = max(Int(ceil(Double(lower) - a.tick)), min(Int(floor(Double(stackEnd) - b.tick)), shift))
                guard curve.retime(a.tick...b.tick, offset: Double(shift)) else { return }
                layer.weight = curve
            }
            layer.inTick = first + shift
            layer.outTick = last + shift
            if let start = original.start { layer.start = start + shift }
        case .left:
            let next = max(lower, min(last - minimum, first + ticks))
            if next != first { layer.start = original.start ?? first }
            layer.inTick = next
        case .right:
            layer.outTick = min(stackEnd, max(first + minimum, last + ticks))
        }
        updatePoseLayer(i, handle == .body ? "Move strip" : "Trim strip") { $0 = layer }
    }

    func duplicatePoseLayer(_ i: Int) {
        editPoseStack("Duplicate layer") { stack in
            guard var layers = stack.layers, layers.indices.contains(i) else { return }
            guard layers.count < PoseStack.maximumLayers else { throw KeyEditError("At most \(PoseStack.maximumLayers) layers") }
            let copy = layers[i]
            layers.insert(copy, at: i + 1)
            stack.layers = layers
        }
    }
}
#endif
