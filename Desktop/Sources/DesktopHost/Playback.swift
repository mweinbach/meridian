import CSDL3
import Foundation
import Meridian

/// SDL requests native-rate stereo frames independently of the display loop. The
/// stream lock serializes the callback with updates; only the main thread sees Game.
package final class Playback {
    private final class Mixer {
        var sound = GameSound()
        var scratch = [Float](repeating: 0, count: 2048)
        var failure: String?
    }

    private let mixer = Mixer()
    private var stream: OpaquePointer?

    package init?(_ game: Game) {
        guard SDL_InitSubSystem(SDL_INIT_AUDIO) else {
            Self.warn(String(cString: SDL_GetError()))
            return nil
        }
        mixer.sound.update(game)
        var spec = SDL_AudioSpec(format: SDL_AUDIO_F32, channels: 2, freq: 48_000)
        let context = Unmanaged.passUnretained(mixer).toOpaque()
        stream = SDL_OpenAudioDeviceStream(MeridianPlayback, &spec, { context, stream, additional, _ in
            guard additional > 0, let context, let stream else { return }
            let mixer = Unmanaged<Mixer>.fromOpaque(context).takeUnretainedValue()
            let stride = 2 * MemoryLayout<Float>.stride
            var frames = (Int(additional) + stride - 1) / stride
            mixer.scratch.withUnsafeMutableBufferPointer { buffer in
                while frames > 0 {
                    let n = min(frames, buffer.count / 2)
                    mixer.sound.render(into: UnsafeMutableBufferPointer(rebasing: buffer.prefix(n * 2)))
                    guard SDL_PutAudioStreamData(stream, buffer.baseAddress, Int32(n * stride)) else {
                        mixer.failure = String(cString: SDL_GetError())
                        return
                    }
                    frames -= n
                }
            }
        }, context)
        guard let stream, SDL_ResumeAudioStreamDevice(stream) else {
            Self.warn(String(cString: SDL_GetError()))
            return nil
        }
    }

    package func update(_ game: Game) {
        guard let stream else { return }
        let scene = SoundScene(game)
        guard SDL_LockAudioStream(stream) else { return }
        let failure = mixer.failure
        mixer.sound.update(scene)
        SDL_UnlockAudioStream(stream)
        if let failure {
            Self.warn(failure)
            SDL_DestroyAudioStream(stream)
            self.stream = nil
        }
    }

    private static func warn(_ message: String) {
        FileHandle.standardError.write(Data("meridian-play: audio disabled: \(message)\n".utf8))
    }

    deinit {
        if let stream { SDL_DestroyAudioStream(stream) }
    }
}
