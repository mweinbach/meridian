#if canImport(AVFoundation)
import AVFoundation
import os

/// The engine serializes renders of a source node. Only its callback owns this
/// DSP state; the game thread publishes value snapshots through the mailbox.
private final class SoundSource: @unchecked Sendable {
    private var sound = GameSound()
    private var stream = SampleStream()

    func render(_ frames: Int, _ output: UnsafeMutablePointer<AudioBufferList>,
                _ mailbox: OSAllocatedUnfairLock<SoundScene?>, _ samples: OSAllocatedUnfairLock<SampleStream.Delivery>) -> OSStatus {
        let buffers = UnsafeMutableAudioBufferListPointer(output)
        guard buffers.count == 2, let l = buffers[0].mData, let r = buffers[1].mData else { return kAudio_ParamError }
        if let delivery = samples.withLockIfAvailable({ delivery in
            defer { delivery = SampleStream.Delivery() }
            return delivery
        }) { stream.receive(delivery) }
        if stream.render(frames, l.assumingMemoryBound(to: Float.self), r.assumingMemoryBound(to: Float.self)) { return noErr }
        // Never wait on the game thread. If publication overlaps a render, use
        // the existing state until the next block rather than dropping samples.
        let pending = mailbox.withLockIfAvailable { snapshot in
            defer { snapshot = nil }
            return snapshot
        }
        if let scene = pending ?? nil { sound.update(scene) }
        sound.render(frames: frames, left: l.assumingMemoryBound(to: Float.self),
                     right: r.assumingMemoryBound(to: Float.self), stride: 1)
        return noErr
    }
}

/// Stereo a host mixed itself, such as an edit's soundtrack, queued ahead of
/// the output. Draining ramps out what is queued so a pause never clicks.
struct SampleStream {
    /// What the host published since the last render.
    struct Delivery: Sendable {
        var samples = [Float]()
        var latest = Int.max
        var drain: Int?
    }

    private var samples = [Float]()
    private var read = 0
    private var fade = 0, fadeLength = 0
    private var active = false

    var queuedFrames: Int { (samples.count - read) / 2 }

    /// A drain comes before any samples queued after it in the same delivery.
    mutating func receive(_ delivery: Delivery) {
        if read > 0 {
            samples.removeFirst(read)
            read = 0
        }
        if let frames = delivery.drain {
            fadeLength = min(frames, queuedFrames)
            fade = fadeLength
            samples.removeSubrange((fadeLength * 2)...)
        }
        guard !delivery.samples.isEmpty else { return }
        samples += delivery.samples
        active = true
        // Keep the newest frames, so a stall cannot leave sound trailing the picture.
        let excess = queuedFrames - delivery.latest
        if excess > 0 {
            read = excess * 2
            fadeLength = 0
        }
    }

    /// Fill the output from the queue, with silence past its end. False
    /// while the host has queued nothing, so a game's mix plays instead.
    mutating func render(_ frames: Int, _ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>) -> Bool {
        guard active else { return false }
        for i in 0..<frames {
            guard read + 1 < samples.count else { left[i] = 0; right[i] = 0; continue }
            var gain: Float = 1
            if fadeLength > 0 {
                gain = Float(fade) / Float(fadeLength)
                fade -= 1
            }
            left[i] = samples[read] * gain
            right[i] = samples[read + 1] * gain
            read += 2
            if fadeLength > 0 && fade == 0 { fadeLength = 0 }
        }
        return true
    }
}

/// Live playback of the same mix used for offline capture. The main mixer
/// converts from 48 kHz stereo to the current output device's format.
@MainActor public final class AppleSound {
    private enum Failure: Error { case unavailableOutput }
    private let engine = AVAudioEngine()
    private let mailbox = OSAllocatedUnfairLock<SoundScene?>(initialState: nil)
    private let delivery = OSAllocatedUnfairLock(initialState: SampleStream.Delivery())
    private var source: AVAudioSourceNode?

    public init() throws {
        let device = engine.outputNode.outputFormat(forBus: 0)
        guard device.sampleRate > 0, device.channelCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2) else {
            throw Failure.unavailableOutput
        }
        let generator = SoundSource()
        let node = AVAudioSourceNode(format: format) { @Sendable [mailbox, delivery] _, _, frames, buffers in
            generator.render(Int(frames), buffers, mailbox, delivery)
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        try engine.start()
        source = node
    }

    public func update(_ game: Game, paused: Bool = false, solo: String? = nil,
                       waterOnly: Bool = false, receiverOnly: Bool = false, oceanContacts: Set<String>? = nil) {
        guard source != nil else { return }
        let scene = SoundScene(game, paused: paused, solo: solo, waterOnly: waterOnly, receiverOnly: receiverOnly,
                               oceanContacts: oceanContacts)
        mailbox.withLock { $0 = scene }
    }

    /// Play interleaved 48 kHz stereo the host mixed, in place of a game's
    /// sound. At most `latest` frames stay queued, dropping the oldest.
    public func enqueue(_ samples: [Float], latest: Int = 4_800) {
        guard source != nil else { return }
        delivery.withLock {
            $0.samples += samples
            $0.latest = latest
        }
    }

    /// Ramp out what is queued over at most `frames` (5 ms) and fall silent.
    public func drain(over frames: Int = 240) {
        delivery.withLock {
            $0.samples.removeAll()
            $0.drain = frames
        }
    }

    public func stop() {
        guard let source else { return }
        engine.stop()
        engine.detach(source)
        self.source = nil
    }
}
#endif
