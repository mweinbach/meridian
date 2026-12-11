#if canImport(AVFoundation)
import AVFoundation
import os

/// The engine serializes renders of a source node. Only its callback owns this
/// DSP state; the game thread publishes value snapshots through the mailbox.
private final class SoundSource: @unchecked Sendable {
    private var sound = GameSound()

    func render(_ frames: Int, _ output: UnsafeMutablePointer<AudioBufferList>,
                _ mailbox: OSAllocatedUnfairLock<SoundScene?>) -> OSStatus {
        let buffers = UnsafeMutableAudioBufferListPointer(output)
        guard buffers.count == 2, let l = buffers[0].mData, let r = buffers[1].mData else { return kAudio_ParamError }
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

/// Live playback of the same mix used for offline capture. The main mixer
/// converts from 48 kHz stereo to the current output device's format.
@MainActor public final class AppleSound {
    private enum Failure: Error { case unavailableOutput }
    private let engine = AVAudioEngine()
    private let mailbox = OSAllocatedUnfairLock<SoundScene?>(initialState: nil)
    private var source: AVAudioSourceNode?

    public init() throws {
        let device = engine.outputNode.outputFormat(forBus: 0)
        guard device.sampleRate > 0, device.channelCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2) else {
            throw Failure.unavailableOutput
        }
        let generator = SoundSource()
        let node = AVAudioSourceNode(format: format) { @Sendable [mailbox] _, _, frames, buffers in
            generator.render(Int(frames), buffers, mailbox)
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

    public func stop() {
        guard let source else { return }
        engine.stop()
        engine.detach(source)
        self.source = nil
    }
}
#endif
