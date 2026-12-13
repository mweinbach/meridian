#if os(macOS)
import AppKit
import Meridian

/// Small software renders of shots and clips, made off the main thread. The
/// scene is posed and flattened on the main thread (cheap); only the raster
/// runs in the background. Results are keyed by what they show and the
/// document token, so an edit to the scene re-renders on next request.
@MainActor final class ShotThumbnails: ObservableObject {
    static let width = 128, height = 72
    @Published private(set) var images: [String: CGImage] = [:]
    private var pending: Set<String> = []
    private var token: UUID?
    private let raster = SoftwareRenderer()

    static func key(sequence: String, shot: String?, tick: Int) -> String { "\(sequence)/\(shot ?? "")@\(tick)" }

    /// The thumbnail of a sequence at a tick with a shot pinned, rendering it if needed.
    func image(sequence: String, shot: String?, tick: Int, in game: Game, token: UUID) -> CGImage? {
        if self.token != token {
            self.token = token
            pending.removeAll()
            // Keep stale images on screen until their replacements arrive.
            stale = images
            images.removeAll()
        }
        let key = Self.key(sequence: sequence, shot: shot, tick: tick)
        if let image = images[key] { return image }
        if !pending.contains(key) { render(key, sequence: sequence, shot: shot, tick: tick, game: game, token: token) }
        return stale[key]
    }
    private var stale: [String: CGImage] = [:]

    private func render(_ key: String, sequence: String, shot: String?, tick: Int, game: Game, token: UUID) {
        guard let settings = try? RenderSettings(width: Self.width, height: Self.height), let copy = try? game.fork(),
              (try? copy.playCutscene(sequence, at: tick)) != nil else { return }
        try? copy.pinShot(shot)
        copy.pauseCutscene()
        let scene = copy.scene(from: nil, aspect: settings.renderAspect), raster = raster
        pending.insert(key)
        Task.detached(priority: .utility) {
            let rgba = raster.render(scene, settings: settings).rgba8(settings: settings)
            await MainActor.run {
                guard self.token == token else { return }
                self.pending.remove(key)
                if let image = Editor.image(rgba, width: Self.width, height: Self.height) { self.images[key] = image }
            }
        }
    }
}
#endif
