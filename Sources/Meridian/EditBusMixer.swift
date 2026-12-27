import Foundation

/// Linear stereo sample peaks before and after the peak limiter for one
/// 800-frame block. A peak of 1 is 0 dBFS.
public struct EditAudioMeter: Equatable, Sendable {
    public private(set) var peak: V2 = .zero
    public private(set) var beforeLimit: Float = 0
    public var level: Float { max(peak.x, peak.y) }
    public var dBFS: Float { 20 * log10f(max(0.000001, level)) }

    mutating func observe(_ sample: V2, inputPeak: Float) {
        peak.x = max(peak.x, abs(sample.x))
        peak.y = max(peak.y, abs(sample.y))
        beforeLimit = max(beforeLimit, inputPeak)
    }
}

/// EQ and dynamics live on the record timeline, independently of clip
/// lifetimes. A checkpoint shares delay blocks until their slots are reused.
struct EditAudioHistory {
    struct Channel {
        var bass = V2.zero
        var treble = V2.zero
        var compression: Float = 1
        var delay: [[Float]] = []
    }

    var buses: [Channel]
    var master = Channel()

    init(_ mix: EditAudioMix) {
        let silence = [Float](repeating: 0, count: EditAudioMixer.framesPerTick * 2)
        buses = mix.buses.map { Channel(delay: Array(repeating: silence, count: $0.delayTicks ?? 0)) }
    }
}

private struct AudioStrip {
    private let bus: EditAudioBus
    private let gainCurve, panCurve: AudioAutomation
    private let bass, treble, threshold, exponent: Float
    let hasHistory: Bool

    init(_ bus: EditAudioBus) {
        self.bus = bus
        gainCurve = AudioAutomation(bus.gainCurve)
        panCurve = AudioAutomation(bus.panCurve)
        bass = powf(10, (bus.lowDB ?? 0) / 20) - 1
        treble = powf(10, (bus.highDB ?? 0) / 20) - 1
        threshold = powf(10, (bus.compressor?.thresholdDB ?? 0) / 20)
        exponent = 1 / (bus.compressor?.ratio ?? 1) - 1
        hasHistory = bass != 0 || treble != 0 || exponent != 0 || bus.delayTicks != nil
    }

    // Matched one-pole coefficients at 48 kHz. No coefficient calculations
    // or temporary arrays in the sample loop.
    private static let low = 1 - expf(-2 * .pi * 200 / 48_000)
    private static let high = 1 - expf(-2 * .pi * 4_500 / 48_000)
    private static let attack = 1 - expf(-1 / (0.005 * 48_000))
    private static let release = 1 - expf(-1 / (0.100 * 48_000))

    func process(_ block: inout [Float], tick: Int, state: inout EditAudioHistory.Channel,
                 audible: Bool = true) -> EditAudioMeter {
        let frames = EditAudioMixer.framesPerTick
        var meter = EditAudioMeter()
        guard audible, bus.mute != true else {
            block.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
            return meter
        }
        if let delay = bus.delayTicks { swap(&state.delay[tick % delay], &block) }
        let level = Double(bus.gain ?? 1), balance = bus.pan ?? 0
        for frame in 0..<frames {
            let i = frame * 2
            var sample = V2(block[i], block[i + 1])
            let time = Double(tick) + (Double(frame) + 0.5) / Double(frames)
            if bass != 0 || treble != 0 {
                state.bass += (sample - state.bass) * Self.low
                state.treble += (sample - state.treble) * Self.high
                sample += state.bass * bass + (sample - state.treble) * treble
            }
            if exponent != 0 {
                let peak = max(abs(sample.x), abs(sample.y))
                let target: Float = peak > threshold ? powf(peak / threshold, exponent) : 1
                let rate = target < state.compression ? Self.attack : Self.release
                state.compression += (target - state.compression) * rate
                sample *= state.compression
            }
            let gain = Float(min(4, max(0, level * gainCurve.value(at: time, or: 1))))
            let pan = balance + Float(panCurve.value(at: time, or: 0))
            sample = EditAudioMixer.balance(sample * gain, pan: pan)
            let peak = max(abs(sample.x), abs(sample.y))
            if let ceiling = bus.ceiling, peak > ceiling {
                sample *= ceiling / peak
                // The rounded scale can land one float above the requested cap.
                sample.x = min(ceiling, max(-ceiling, sample.x))
                sample.y = min(ceiling, max(-ceiling, sample.y))
            }
            meter.observe(sample, inputPeak: peak)
            block[i] = sample.x
            block[i + 1] = sample.y
        }
        return meter
    }
}

/// One instance per EditPlayer. Inputs feed named buses in document order,
/// never other clips. Empty blocks still run through the inserts after a cut.
final class EditBusMixer {
    private final class Channel {
        let strip: AudioStrip
        let audible: Bool
        var block = [Float](repeating: 0, count: EditAudioMixer.framesPerTick * 2)
        var meter = EditAudioMeter()

        init(_ bus: EditAudioBus, soloing: Bool) {
            strip = AudioStrip(bus)
            audible = !soloing || bus.solo == true
        }
    }

    private let mix: EditAudioMix
    private let buses: [Channel]
    private let master: AudioStrip
    private let indices: [String: Int]
    let needsHistory: Bool
    private(set) var masterMeter = EditAudioMeter()
    private(set) var history: EditAudioHistory
    private(set) var nextTick = 0

    /// EditTimeline has checked every destination and name before construction.
    init(_ mix: EditAudioMix) {
        self.mix = mix
        let soloing = mix.buses.contains { $0.solo == true }
        let channels = mix.buses.map { Channel($0, soloing: soloing) }
        buses = channels
        master = AudioStrip(mix.master)
        needsHistory = master.hasHistory || channels.contains { $0.strip.hasHistory }
        indices = Dictionary(uniqueKeysWithValues: mix.buses.enumerated().map { ($0.element.name, $0.offset) })
        history = EditAudioHistory(mix)
    }

    func restore(_ saved: EditAudioHistory?, at tick: Int) {
        history = saved ?? EditAudioHistory(mix)
        nextTick = tick
        clearMeters()
    }

    func clearMeters() {
        masterMeter = EditAudioMeter()
        for channel in buses { channel.meter = EditAudioMeter() }
    }

    func stem(_ name: String) -> [Float]? { indices[name].map { buses[$0].block } }
    func meter(_ name: String) -> EditAudioMeter? { indices[name].map { buses[$0].meter } }

    func render(_ tracks: [EditAudioClip]?, at tick: Int, duration: Int, rate: PictureRate? = nil, into output: inout [Float],
                sound: (String) -> AudioClip?) {
        for channel in buses { channel.block.withUnsafeMutableBufferPointer { $0.update(repeating: 0) } }
        // Keep the scene's stereo sum intact, including retiming and equal-power dissolves.
        swap(&buses[indices[mix.defaultBus]!].block, &output)
        for track in tracks ?? [] {
            guard tick + 1 >= track.start, let clip = sound(track.audio), !clip.frames.isEmpty else { continue }
            let destination = buses[indices[track.bus ?? mix.defaultBus]!]
            let send = track.send.map { buses[indices[$0.bus]!] }
            let level = track.send?.gain ?? 0
            EditAudioMixer.render(track, clip: clip, at: tick, editDuration: duration, pictureRate: rate) { i, sample in
                destination.block[i] += sample.x
                destination.block[i + 1] += sample.y
                if let send {
                    send.block[i] += sample.x * level
                    send.block[i + 1] += sample.y * level
                }
            }
        }
        for (i, channel) in buses.enumerated() {
            channel.meter = channel.strip.process(&channel.block, tick: tick,
                                                   state: &history.buses[i], audible: channel.audible)
            for j in output.indices { output[j] += channel.block[j] }
        }
        masterMeter = master.process(&output, tick: tick, state: &history.master)
        nextTick = tick + 1
    }
}
