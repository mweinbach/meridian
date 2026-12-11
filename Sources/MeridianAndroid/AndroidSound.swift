#if os(Android)
import CAndroidApp
import Foundation
import Dispatch
import Meridian

/// AAudio has one owning writer. The game thread only updates the mixer's control
/// state. No waits on audio hardware on the input or the rendering thread.
final class AndroidSound: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Meridian.sound", qos: .userInitiated)
    private let lock = NSLock()
    private var mixer = GameSound()
    private var active = false
    private var running = false
    private var muted = false

    func update(_ game: Game) {
        let scene = SoundScene(game)
        lock.lock()
        guard !muted else { lock.unlock(); return }
        mixer.update(scene)
        active = true
        let start = !running
        running = true
        lock.unlock()
        if start { queue.async { self.play() } }
    }

    func suspend() {
        lock.lock()
        active = false
        muted = false
        lock.unlock()
    }

    private func play() {
        // A failed device remains muted until the next focus change. Never retry
        // an unsupported output format on every game frame.
        var failed = true
        defer {
            lock.lock()
            running = false
            if active && failed { muted = true }
            lock.unlock()
        }
        var builder: OpaquePointer?
        guard AAudio_createStreamBuilder(&builder) == 0, let builder else { return }
        AAudioStreamBuilder_setFormat(builder, Int32(AAUDIO_FORMAT_PCM_FLOAT))
        AAudioStreamBuilder_setChannelCount(builder, 2)
        AAudioStreamBuilder_setSampleRate(builder, 48_000)
        var output: OpaquePointer?
        let opened = AAudioStreamBuilder_openStream(builder, &output)
        AAudioStreamBuilder_delete(builder)
        guard opened == 0, let output else { return }
        defer { AAudioStream_close(output) }
        guard AAudioStream_requestStart(output) == 0 else { return }
        defer { AAudioStream_requestStop(output) }
        let frames = 480
        var samples = [Float](repeating: 0, count: frames * 2)
        while true {
            lock.lock()
            guard active else { failed = false; lock.unlock(); return }
            samples.withUnsafeMutableBufferPointer { mixer.render(into: $0) }
            lock.unlock()
            var offset = 0
            while offset < frames {
                let count = samples.withUnsafeBufferPointer { buffer in
                    AAudioStream_write(output, buffer.baseAddress!.advanced(by: offset * 2), Int32(frames - offset), 100_000_000)
                }
                guard count > 0 else { return }
                offset += Int(count)
            }
        }
    }
}
#endif
