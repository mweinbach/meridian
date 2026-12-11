import Foundation

private struct SampleVoice: Sendable {
    var source: SpatialSource
    var cursor: Double
    private var gain = V2.zero, filtered = V2.zero
    private var rate, targetRate, filter: Float
    var releasing = false
    var silent: Bool { releasing && gain.sum() < 0.00001 }

    init(_ source: SpatialSource) {
        self.source = source
        cursor = source.offset
        rate = source.rate
        targetRate = rate
        filter = source.filter
    }

    mutating func update(_ next: SpatialSource, ticks: Int) {
        targetRate = next.rate
        if next.doppler && ticks > 0 {
            // Measure actual radial motion, including moving parents and the
            // listener. A discontinuous cut is not a supersonic pass-by.
            let radial = (next.distance - source.distance) * (60 / Float(ticks))
            let speed = next.soundSpeed
            if abs(radial) < speed * 0.5 { targetRate *= min(2, max(0.5, speed / (speed + radial))) }
        }
        source = next
        releasing = false
    }

    mutating func sample() -> V2 {
        guard cursor < source.end, !silent else { return .zero }
        let i = Int(cursor), alpha = Float(cursor - Double(i))
        let clip = source.clip
        let j = i + 1 < clip.frames.count ? i + 1 : (source.loop ? 0 : i)
        var pair = clip.frames[i] + (clip.frames[j] - clip.frames[i]) * alpha
        if source.spatial { pair = V2(repeating: pair.sum() * 0.5) }
        gain += ((releasing ? .zero : source.gain) - gain) * 0.008
        filter += (source.filter - filter) * 0.003
        filtered += (pair - filtered) * filter
        rate += (targetRate - rate) * 0.0015
        let tail = source.loop ? 1 : min(1, Float(source.end - cursor) / (96 * rate))
        cursor += Double(rate)
        if source.loop && cursor >= source.end { cursor.formTruncatingRemainder(dividingBy: source.end) }
        return filtered * gain * tail
    }
}

/// Bounded polyphony, independent phase per source, no asset lookup, sample
/// allocation, locking or contact queries inside the inner render loop.
struct SampleMixer: Sendable {
    private var voices = [SampleVoice]()
    private var tick: Int?

    init() { voices.reserveCapacity(SpatialSource.limit) }

    mutating func reset() {
        voices.removeAll(keepingCapacity: true)
        tick = nil
    }

    mutating func update(_ targets: [SpatialSource], tick: Int) {
        let elapsed = tick - (self.tick ?? tick)
        self.tick = tick
        if elapsed < 0 { voices.removeAll(keepingCapacity: true) }
        if voices.isEmpty && targets.isEmpty { return }
        // Mark survivors before claiming slots so a new source cannot steal
        // a louder voice that also appears later in the same snapshot.
        for i in voices.indices {
            let prior = voices[i].source
            if let next = targets.first(where: { $0.id == prior.id && $0.clip === prior.clip }) {
                voices[i].update(next, ticks: elapsed)
            } else {
                voices[i].releasing = true
            }
        }
        voices.removeAll { $0.silent || ($0.releasing && $0.cursor >= $0.source.end) }
        for target in targets {
            if voices.contains(where: { !$0.releasing && $0.source.id == target.id }) { continue }
            if voices.count < SpatialSource.limit {
                voices.append(SampleVoice(target))
            } else if let slot = voices.lastIndex(where: { $0.releasing }) {
                voices[slot] = SampleVoice(target)
            }
        }
    }

    mutating func sample(send: inout V2) -> V2 {
        var result = V2.zero
        for i in voices.indices {
            let pair = voices[i].sample()
            if voices[i].source.sendToRoom { send += pair }
            result += pair
        }
        return result
    }
}
