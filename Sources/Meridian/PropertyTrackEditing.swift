import Foundation

extension PropertyTrack {
    /// First to last key over all channels.
    public var span: ClosedRange<Double> {
        let ticks = channels.flatMap { [$0.keys.first?.tick, $0.keys.last?.tick].compactMap { $0 } }
        return (ticks.min() ?? 0)...(ticks.max() ?? 0)
    }

    /// Insert a key on every channel without changing the evaluated motion.
    /// Rotation keys take the sampled orientation; a slerp segment splits
    /// exactly, while a smooth rotation spline is only approximately kept.
    public mutating func insertKey(at tick: Double) {
        guard let kind = property?.kind, let values = sample(at: tick) else { return }
        switch kind {
        case .rotation, .toggle:
            let lead = channels[0]
            let template = lead.keys.isEmpty ? CurveKey(tick: tick, value: 0) : lead.keys[lead.segment(containing: tick)]
            for c in channels.indices {
                channels[c].setKey(CurveKey(tick: tick, value: values[c], interpolation: template.interpolation,
                                            handleMode: template.handleMode))
            }
        default:
            for c in channels.indices { channels[c].insertKey(at: tick) }
        }
    }

    /// Linear keys at regular samples of the evaluated track, toggles held.
    /// Rotations sample the interpolated orientation, so a later linear
    /// slerp between close samples follows the original path.
    public func baked(from start: Double, through end: Double, step: Double) -> PropertyTrack? {
        guard let kind = property?.kind, step > 0, step.isFinite, end >= start else { return nil }
        let count = Int(((end - start) / step).rounded(.down)) + 1
        guard count <= Curve.maximumKeys else { return nil }
        let samples = (0..<count).compactMap { i -> (tick: Double, value: [Double])? in
            let t = start + Double(i) * step
            return sample(at: t).map { (t, $0) }
        }
        guard samples.count == count else { return nil }
        var values = samples
        if kind == .rotation {
            // Keep successive Euler angles continuous for curve editors.
            for c in 0..<kind.channels {
                let unwrapped = unwrappedAngles(values.map { $0.value[c] })
                for i in values.indices { values[i].value[c] = unwrapped[i] }
            }
        }
        return PropertyTrack(target: target, path: path, keys: values, interpolation: kind == .toggle ? .constant : .linear)
    }
}
