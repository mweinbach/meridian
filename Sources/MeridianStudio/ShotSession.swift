#if os(macOS)
import AppKit
import Meridian

/// Session state of the shot, camera and edit tools. Like the timeline's,
/// none of it is saved with the scene; it shapes the view and editing only.
struct ShotSession: Equatable {
    struct Guides: Equatable {
        var mask = true
        var aspect = 16.0 / 9
        var composition = CameraCompositionGuides()
        var focus = true

        var safe: Bool {
            get { composition.actionSafe || composition.titleSafe }
            set {
                composition.actionSafe = newValue
                composition.titleSafe = newValue
            }
        }

        var thirds: Bool {
            get { composition.thirds }
            set { composition.thirds = newValue }
        }
    }

    /// Camera entity the viewport looks through, if any.
    var camera: String?
    /// Navigation moves the looked-through camera instead of leaving it.
    var lockToView = false
    var guides = Guides()
    /// The shot held while working on it alone: its camera and look for every tick.
    var pinned: String?
    /// Camera whose focus target the next viewport click picks.
    var pickingFocus: String?
    var showingShots = false
    var showingEdit = false
    /// The edit open in the edit panel, its playhead and picked clip.
    var edit: String?
    var editTick = 0
    var clip: Int?
    /// The viewport shows the edit at its playhead.
    var previewEdit = true
    var playingEdit = false
    /// Edit play is silent, or starts over at the end.
    var muteEdit = false
    var loopEdit = false
    var playingLoop = false
    /// Camera move tool parameters, and whether its path shows in the viewport.
    var move = CameraMoveDraft()
    var previewMove = false
    var pictureInPicture = true
}

/// Cache key for precomputed deterministic waveform peak strips in `EditPanel`.
struct WaveformCacheKey: Hashable {
    let audio: String
    let buckets: Int
    let trimBits: UInt64
    let durationBits: UInt64
    let loop: Bool
}

/// Caches behind the session: never compared, never saved.
@MainActor final class ShotCache {
    /// The free view to return to after looking through a camera.
    var freeCamera: Camera?
    let thumbnails = ShotThumbnails()
    var transport: Timer?
    var lastTransport: CFTimeInterval?
    var preview: EditPreview?
    var soundOutput: (any EditSoundOutput)?
    var makeSoundOutput: () throws -> any EditSoundOutput = { try AppleSound() }
    var flyEnd: Task<Void, Never>?
    var path: (key: String, points: [D3])?
    var pip: (image: CGImage, camera: String, time: CFTimeInterval)?
    private var waveformToken: UUID?
    private var waveforms: [WaveformCacheKey: [WaveformPeak]] = [:]

    func waveformPeaks(for clip: AudioClip, audio: String, buckets: Int,
                       trimStart: Double, durationSeconds: Double?, loop: Bool,
                       token: UUID) -> [WaveformPeak] {
        if waveformToken != token {
            waveforms.removeAll(keepingCapacity: true)
            waveformToken = token
        }
        let key = WaveformCacheKey(audio: audio, buckets: buckets,
                                   trimBits: trimStart.bitPattern,
                                   durationBits: (durationSeconds ?? -1).bitPattern,
                                   loop: loop)
        if let cached = waveforms[key] { return cached }
        if waveforms.count >= 256 { waveforms.removeAll(keepingCapacity: true) }
        let peaks = EditWaveform.peaks(for: clip, buckets: buckets,
                                       trimStart: trimStart, durationSeconds: durationSeconds,
                                       loop: loop)
        waveforms[key] = peaks
        return peaks
    }
}

struct CameraMoveDraft: Equatable {
    var kind = CameraMove.Kind.dolly
    var distance = 1.0, height = 1.0, degrees = 45.0
    var rail = [D3(1, 1, 4), D3(2, 1, 3), D3(3, 1, 2)]
    var offset: D3 = .zero
    var rollAmplitude = 0.0
    var target: String?
    var damping = 0.0
    var amplitude = 0.5, frequency = 2.0
    var seed: UInt64 = 1
    var step: Int?
    var linear = false
    /// Range in sequence ticks; nil uses the active shot, else the whole sequence.
    var from: Int?, to: Int?

    func move(from start: Int, to end: Int, camera: String?) -> CameraMove {
        var move = CameraMove(kind: kind, from: start, to: end)
        move.camera = camera
        move.step = step
        switch kind {
        case .dolly: move.distance = distance
        case .crane: move.height = height; move.target = target
        case .rail: move.rail = rail; move.target = target
        case .bank: move.degrees = degrees
        case .orbit: move.degrees = degrees; move.target = target
        case .lookAt, .follow: move.target = target; move.damping = damping > 0 ? damping : nil
        case .shake:
            move.amplitude = amplitude; move.frequency = frequency; move.seed = seed
            move.rollAmplitude = rollAmplitude
        case .focusPull: move.target = target
        }
        if move.target != nil && offset != .zero { move.offset = offset }
        if linear { move.easing = .linear }
        return move
    }

    var needsTarget: Bool { [.orbit, .lookAt, .follow, .focusPull].contains(kind) }
}

extension Editor {
    /// Run the shared 60 Hz transport for edit and loop playback.
    func runTransport() {
        guard shotCache.transport == nil else { return }
        shotCache.lastTransport = nil
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.transportTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        shotCache.transport = timer
    }

    func stopTransport() {
        shotCache.transport?.invalidate()
        shotCache.transport = nil
        shotCache.lastTransport = nil
    }

    /// Whole ticks of wall time since the last call, at most a quarter second.
    private func elapsedTicks() -> Int {
        let now = CACurrentMediaTime()
        defer { if shotCache.lastTransport == nil { shotCache.lastTransport = now } }
        guard let last = shotCache.lastTransport else { return 0 }
        let ticks = Int(((now - last) * 60).rounded(.down))
        if ticks > 0 { shotCache.lastTransport = last + Double(ticks) / 60 }
        return min(ticks, 15)
    }

    private func transportTick() {
        let ticks = elapsedTicks()
        guard ticks > 0 else { return }
        if shots.playingLoop { advanceLoop(by: ticks) }
        if shots.playingEdit { advanceEdit(by: ticks) }
        if !shots.playingLoop && !shots.playingEdit { stopTransport() }
    }
}
#endif
