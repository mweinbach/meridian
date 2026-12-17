#if os(macOS)
import Foundation
import Meridian

/// One lane of keys. A property channel is a single curve; the director's
/// own lists key a whole camera, actor pose, clip or sky at once. New key
/// kinds (bones, shots) add a case here and a row builder below.
enum KeyLane: Hashable, Sendable {
    case channel(AnimationTarget, String, Int)
    case camera, actor(String), clip(String), sky
    case cues, reach(String, Int)

    /// Lanes edited in their own panels are shown here but not moved.
    var readOnly: Bool {
        switch self {
        case .cues, .reach: true
        default: false
        }
    }

    var track: (target: AnimationTarget, path: String)? {
        if case .channel(let target, let path, _) = self { return (target, path) }
        return nil
    }

    /// Mute, solo and lock apply to whole tracks.
    var trackID: String {
        switch self {
        case .channel(let target, let path, _): "\(target).\(path)"
        case .camera: "camera keys"
        case .actor(let id): "actor:\(id)"
        case .clip(let id): "clip:\(id)"
        case .sky: "sky"
        case .cues: "cues"
        case .reach(let id, let i): "reach:\(id):\(i)"
        }
    }
}

struct KeyRef: Hashable, Sendable {
    var lane: KeyLane
    var tick: Double
}

struct TimelineRow: Identifiable, Equatable {
    enum Kind: Equatable { case group, track, lane }
    let id: String
    let title: String
    let symbol: String
    let depth: Int
    let kind: Kind
    let lanes: [KeyLane]
    /// Sorted, unique key ticks over the row's lanes.
    let ticks: [Double]
    var expandable = false
    var expanded = false
    /// Graph colour slot: the channel index, or nil for a summary.
    var channel: Int?
    var trackID: String? { kind == .group ? nil : lanes.first?.trackID }
}

/// A sequence, or a loop presented as one: tracks over a duration, no director keys.
typealias TimelineDocument = Cutscene

extension Cutscene {
    /// Ticks of the keys in a lane, ascending.
    func ticks(in lane: KeyLane) -> [Double] {
        switch lane {
        case .channel(let target, let path, let c):
            guard let track = tracks?.first(where: { $0.target == target && $0.path == path }),
                  track.channels.indices.contains(c) else { return [] }
            return track.channels[c].keys.map(\.tick)
        case .camera: return cameras.map { Double($0.tick) }
        case .actor(let id): return (actors?[id] ?? []).map { Double($0.tick) }
        case .clip(let id): return (clips?[id] ?? []).map { Double($0.tick) }
        case .sky: return (sky ?? []).map { Double($0.tick) }
        case .cues: return (cues ?? []).map { Double($0.tick) }
        case .reach(let id, let i):
            guard let list = reaches?[id], list.indices.contains(i) else { return [] }
            return list[i].keys.map { Double($0.tick) }
        }
    }

    func track(_ target: AnimationTarget, _ path: String) -> PropertyTrack? {
        tracks?.first { $0.target == target && $0.path == path }
    }

    /// Every lane with at least one key.
    var lanes: [KeyLane] {
        var result = [KeyLane]()
        if !cameras.isEmpty { result.append(.camera) }
        for id in (actors ?? [:]).keys.sorted() { result.append(.actor(id)) }
        for id in (clips ?? [:]).keys.sorted() { result.append(.clip(id)) }
        for id in (reaches ?? [:]).keys.sorted() { result += reaches![id]!.indices.map { .reach(id, $0) } }
        if sky?.isEmpty == false { result.append(.sky) }
        if cues?.isEmpty == false { result.append(.cues) }
        for track in tracks ?? [] { result += track.channels.indices.map { .channel(track.target, track.path, $0) } }
        return result
    }
}

enum TimelineRows {
    static func channelName(_ kind: PropertyKind?, _ c: Int) -> String {
        switch kind {
        case .vector: ["X", "Y", "Z"][c]
        case .color: ["R", "G", "B"][c]
        case .rotation: ["Yaw", "Pitch", "Roll"][c]
        default: "Value"
        }
    }

    static func title(_ target: AnimationTarget) -> String {
        switch target {
        case .entity(let id): id
        case .light(let i): "Point light \(i + 1)"
        case .environment: "Environment"
        case .camera: "Camera"
        case .material(let name): "Material · \(name)"
        }
    }

    static func symbol(_ target: AnimationTarget) -> String {
        switch target {
        case .entity: "cube"
        case .light: "lightbulb"
        case .environment: "sun.max"
        case .camera: "video"
        case .material: "circle.lefthalf.filled"
        }
    }

    private static func merged(_ lists: [[Double]]) -> [Double] { Array(Set(lists.joined())).sorted() }

    /// Director lanes first, then property tracks grouped by target in first-use order.
    static func build(_ doc: TimelineDocument, expanded: Set<String>) -> [TimelineRow] {
        var rows = [TimelineRow]()
        func lane(_ lane: KeyLane, _ title: String, _ symbol: String) {
            rows.append(TimelineRow(id: lane.trackID, title: title, symbol: symbol, depth: 0, kind: .lane,
                                    lanes: [lane], ticks: doc.ticks(in: lane)))
        }
        if !doc.cameras.isEmpty { lane(.camera, "Camera keys", "video") }
        for id in (doc.actors ?? [:]).keys.sorted() { lane(.actor(id), "Actor · \(id)", "figure.walk") }
        for id in (doc.clips ?? [:]).keys.sorted() { lane(.clip(id), "Clips · \(id)", "figure.run") }
        for id in (doc.reaches ?? [:]).keys.sorted() {
            for (i, reach) in doc.reaches![id]!.enumerated() { lane(.reach(id, i), "Reach · \(id) · \(reach.end)", "hand.point.up") }
        }
        if doc.sky?.isEmpty == false { lane(.sky, "Sky", "cloud.sun") }
        if doc.cues?.isEmpty == false { lane(.cues, "Captions & audio", "waveform") }
        func poseTitle(_ lane: PoseLane, _ target: AnimationTarget) -> String {
            let stack = target.entityID.flatMap { doc.poses?[$0] }
            return lane.title(layers: stack?.layers ?? [], constraints: stack?.constraints ?? [])
        }
        var order = [AnimationTarget]()
        for track in doc.tracks ?? [] where !order.contains(track.target) { order.append(track.target) }
        for target in order {
            let tracks = (doc.tracks ?? []).filter { $0.target == target }
            let lanes = tracks.flatMap { t in t.channels.indices.map { KeyLane.channel(t.target, t.path, $0) } }
            let groupID = "\(target)"
            let open = expanded.contains(groupID)
            rows.append(TimelineRow(id: groupID, title: title(target), symbol: symbol(target), depth: 0, kind: .group,
                                    lanes: lanes, ticks: merged(lanes.map(doc.ticks)), expandable: true, expanded: open))
            guard open else { continue }
            for track in tracks {
                let channels = track.channels.indices.map { KeyLane.channel(track.target, track.path, $0) }
                let id = "\(target).\(track.path)", multi = channels.count > 1, show = expanded.contains(id)
                rows.append(TimelineRow(id: id, title: track.poseLane.map { poseTitle($0, target) } ?? track.path, symbol: "point.topleft.down.to.point.bottomright.curvepath",
                                        depth: 1, kind: .track, lanes: channels, ticks: merged(channels.map(doc.ticks)),
                                        expandable: multi, expanded: show, channel: multi ? nil : 0))
                guard multi && show else { continue }
                for (c, lane) in channels.enumerated() {
                    rows.append(TimelineRow(id: "\(id)#\(c)", title: channelName(track.channelKind, c), symbol: "",
                                            depth: 2, kind: .lane, lanes: [lane], ticks: doc.ticks(in: lane), channel: c))
                }
            }
        }
        return rows
    }
}
#endif
