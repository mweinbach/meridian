#if os(macOS)
import Foundation
import Meridian

/// What I inserts for the selection.
enum KeyingSet: String, CaseIterable, Sendable {
    case location = "Location", rotation = "Rotation", scale = "Scale"
    case locationRotation = "Location & Rotation", all = "Location, Rotation & Scale", available = "Available"

    var paths: [String] {
        switch self {
        case .location: ["position"]
        case .rotation: ["rotation"]
        case .scale: ["scale"]
        case .locationRotation: ["position", "rotation"]
        case .all: ["position", "rotation", "scale"]
        case .available: []
        }
    }
}

struct TimelineMarker: Equatable, Hashable, Sendable {
    var tick: Int
    var name: String
}

/// Session state of the timeline. Mute, solo, lock and markers belong to the
/// session, not the saved scene; they shape the preview and editing only.
struct TimelineState: Equatable {
    enum Mode: String, CaseIterable { case dopeSheet = "Dope Sheet", graph = "Graph" }
    struct LoopDraft: Equatable { var name: String; var duration: Int }

    var rate = FrameRate(fps: 30)
    var mode = Mode.dopeSheet
    /// Edit this world-clock loop instead of the sequence.
    var loop: String?
    /// A named loop that exists once its first key is set; the core needs a track.
    var draft: LoopDraft?
    var loopTick = 0
    var selection = Set<KeyRef>()
    var expanded = Set<String>()
    /// Rows picked in the track list; the graph shows their channels.
    var rows = Set<String>()
    var hidden = Set<KeyLane>()
    var muted = Set<String>(), soloed = Set<String>(), locked = Set<String>()
    var markers = [String: [TimelineMarker]]()
    var autoKey = false
    var keyingSet = KeyingSet.all
    var normalized = false
    var lookThrough = false
    var height: Double = 250

    static let heights = 150.0...720.0

    /// A lane is audible unless muted, or another track is soloed.
    func plays(_ trackID: String) -> Bool { !muted.contains(trackID) && (soloed.isEmpty || soloed.contains(trackID)) }
}

extension Cutscene {
    /// The sequence as mute and solo let it play. The first camera key always stays.
    func mixed(_ state: TimelineState) -> Cutscene {
        guard !state.muted.isEmpty || !state.soloed.isEmpty else { return self }
        var shot = self
        if !state.plays(KeyLane.camera.trackID) { shot.cameras = Array(cameras.prefix(1)) }
        shot.actors = actors?.filter { state.plays(KeyLane.actor($0.key).trackID) }
        shot.clips = clips?.filter { state.plays(KeyLane.clip($0.key).trackID) }
        if !state.plays(KeyLane.sky.trackID) { shot.sky = nil }
        if !state.plays(KeyLane.cues.trackID) { shot.cues = nil }
        shot.tracks = tracks?.filter { state.plays("\($0.target).\($0.path)") }
        for (id, list) in reaches ?? [:] {
            let kept = list.indices.filter { state.plays(KeyLane.reach(id, $0).trackID) }.map { list[$0] }
            shot.reaches?[id] = kept.isEmpty ? nil : kept
        }
        if shot.actors?.isEmpty == true { shot.actors = nil }
        if shot.clips?.isEmpty == true { shot.clips = nil }
        if shot.reaches?.isEmpty == true { shot.reaches = nil }
        if shot.tracks?.isEmpty == true { shot.tracks = nil }
        return shot
    }
}

extension TimelineState {
    /// A new scene keeps display preferences and drops everything tied to the old one.
    mutating func reset() {
        var fresh = TimelineState()
        fresh.rate = rate
        fresh.mode = mode
        fresh.autoKey = autoKey
        fresh.keyingSet = keyingSet
        fresh.normalized = normalized
        fresh.height = height
        self = fresh
    }
}
#endif
