#if os(macOS)
import Foundation
import Meridian

/// Director keys sit on whole ticks.
protocol TickKeyed { var tick: Int { get set } }
extension CameraKey: TickKeyed {}
extension ActorKey: TickKeyed {}
extension AnimationKey: TickKeyed {}
extension SkyKey: TickKeyed {}

struct KeyEditError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Copied keys relative to the earliest one.
struct KeyClipboard: Equatable {
    enum Payload: Equatable {
        case curve(CurveKey), camera(CameraKey), actor(ActorKey), clip(AnimationKey), sky(SkyKey)
    }
    struct Item: Equatable {
        var lane: KeyLane
        var offset: Double
        var payload: Payload
    }
    var items: [Item]
}

/// Selection edits on a timeline document. Each returns the edited document
/// and the selection after the edit, or throws without changing anything.
extension Cutscene {
    /// Rotation channels share key times, so a key on one selects all three.
    func normalized(_ refs: Set<KeyRef>) -> Set<KeyRef> {
        var result = Set<KeyRef>()
        for ref in refs where !ref.lane.readOnly {
            if case .channel(let target, let path, _) = ref.lane, let track = track(target, path),
               track.isRotation {
                for c in track.channels.indices { result.insert(KeyRef(lane: .channel(target, path, c), tick: ref.tick)) }
            } else { result.insert(ref) }
        }
        return result.filter { ticks(in: $0.lane).contains($0.tick) }
    }

    private func grouped(_ refs: Set<KeyRef>) -> [KeyLane: Set<Double>] {
        Dictionary(grouping: normalized(refs), by: \.lane).mapValues { Set($0.map(\.tick)) }
    }

    /// Move or scale keys; `map` gives each selected key its new tick and `stretch` scales handles.
    func retimed(_ refs: Set<KeyRef>, stretch: Double = 1, map: (Double) -> Double) throws -> (Cutscene, Set<KeyRef>) {
        var shot = self, selection = Set<KeyRef>()
        for (lane, chosen) in grouped(refs) {
            try shot.edit(lane) { keys, whole in
                func moved(_ t: Double) -> Double { whole ? map(t).rounded() : map(t) }
                guard chosen.allSatisfy({ moved($0).isFinite }) else { throw KeyEditError("Keys need finite times.") }
                let kept = keys.indices.filter { !chosen.contains(keys.tick($0)) }.map { keys.tick($0) }
                let landing = chosen.map(moved)
                guard Set(landing).count == landing.count, Set(kept).isDisjoint(with: landing) else {
                    throw KeyEditError("Keys would land on other keys. Move them further or delete the others first.")
                }
                keys.remap { chosen.contains($0) ? moved($0) : $0 }
                if stretch != 1 { keys.scaleHandles(of: Set(landing), by: stretch) }
                selection.formUnion(landing.map { KeyRef(lane: lane, tick: $0) })
            }
        }
        return (shot, selection)
    }

    func moving(_ refs: Set<KeyRef>, by delta: Double) throws -> (Cutscene, Set<KeyRef>) {
        try retimed(refs) { $0 + delta }
    }

    func scaling(_ refs: Set<KeyRef>, by factor: Double, about pivot: Double) throws -> (Cutscene, Set<KeyRef>) {
        guard factor > 0, factor.isFinite else { throw KeyEditError("Scale keys by a positive factor.") }
        return try retimed(refs, stretch: factor) { pivot + ($0 - pivot) * factor }
    }

    /// Remove keys. A channel left empty removes its whole track; the first camera key stays.
    func deleting(_ refs: Set<KeyRef>) throws -> Cutscene {
        var shot = self
        for (lane, chosen) in grouped(refs) {
            if lane == .camera, chosen.contains(0) {
                throw KeyEditError("The first camera key holds the opening shot. Move other keys instead.")
            }
            try shot.edit(lane, allowEmpty: true) { keys, _ in keys.remap { chosen.contains($0) ? nil : $0 } }
        }
        shot.dropEmptyLanes()
        return shot
    }

    func copying(_ refs: Set<KeyRef>) -> KeyClipboard? {
        let chosen = normalized(refs)
        guard let origin = chosen.map(\.tick).min() else { return nil }
        let items = chosen.compactMap { ref -> KeyClipboard.Item? in
            payload(ref).map { KeyClipboard.Item(lane: ref.lane, offset: ref.tick - origin, payload: $0) }
        }
        return KeyClipboard(items: items.sorted { ($0.offset, $0.lane.trackID) < ($1.offset, $1.lane.trackID) })
    }

    /// Paste at a tick into the lanes the keys came from, replacing keys at the same times.
    func pasting(_ clip: KeyClipboard, at tick: Double) throws -> (Cutscene, Set<KeyRef>) {
        var shot = self, selection = Set<KeyRef>()
        for item in clip.items {
            let t = tick + item.offset
            guard shot.lanes.contains(item.lane) else { continue }
            try shot.insert(item.payload, in: item.lane, at: t)
            selection.insert(KeyRef(lane: item.lane, tick: item.payload.whole ? t.rounded() : t))
        }
        guard !selection.isEmpty else { throw KeyEditError("The copied keys' tracks are not in this timeline.") }
        return (shot, selection)
    }

    /// Copies land with the earliest at `tick`, or just after the selection if that would overlap it.
    func duplicating(_ refs: Set<KeyRef>, to tick: Double, step: Double) throws -> (Cutscene, Set<KeyRef>) {
        let chosen = normalized(refs)
        guard let clip = copying(chosen), let first = chosen.map(\.tick).min(), let last = chosen.map(\.tick).max() else {
            throw KeyEditError("Select keys to duplicate.")
        }
        let start = tick >= first && tick <= last ? last + step : tick
        return try pasting(clip, at: start)
    }

    private func payload(_ ref: KeyRef) -> KeyClipboard.Payload? {
        let whole = Int(ref.tick)
        switch ref.lane {
        case .channel(let target, let path, let c):
            return track(target, path)?.channels[c].keys.first { $0.tick == ref.tick }.map { .curve($0) }
        case .camera: return cameras.first { $0.tick == whole }.map { .camera($0) }
        case .actor(let id): return actors?[id]?.first { $0.tick == whole }.map { .actor($0) }
        case .clip(let id): return clips?[id]?.first { $0.tick == whole }.map { .clip($0) }
        case .sky: return sky?.first { $0.tick == whole }.map { .sky($0) }
        case .cues, .reach: return nil
        }
    }

    private mutating func insert(_ payload: KeyClipboard.Payload, in lane: KeyLane, at t: Double) throws {
        func place<K: TickKeyed>(_ key: K, _ list: inout [K]) {
            var key = key
            key.tick = Int(t.rounded())
            list.removeAll { $0.tick == key.tick }
            list.insert(key, at: list.firstIndex { $0.tick > key.tick } ?? list.count)
        }
        switch (payload, lane) {
        case (.curve(var key), .channel(let target, let path, let c)):
            guard let i = tracks?.firstIndex(where: { $0.target == target && $0.path == path }) else { return }
            key.tick = t
            tracks![i].channels[c].setKey(key)
        case (.camera(let key), .camera): place(key, &cameras)
        case (.actor(let key), .actor(let id)): place(key, &actors![id]!)
        case (.clip(let key), .clip(let id)): place(key, &clips![id]!)
        case (.sky(let key), .sky): place(key, &sky!)
        default: throw KeyEditError("Keys can only be pasted into the same kind of track.")
        }
    }

    /// Apply an edit to a lane through a uniform key list.
    mutating func edit(_ lane: KeyLane, allowEmpty: Bool = false, _ change: (inout AnyKeys, _ whole: Bool) throws -> Void) throws {
        func run<K: TickKeyed>(_ list: inout [K]) throws {
            var keys = AnyKeys.director(list.map { $0 as any TickKeyed })
            try change(&keys, true)
            guard case .director(let result) = keys else { return }
            list = result.map { $0 as! K }
            guard allowEmpty || !list.isEmpty else { throw KeyEditError("A track needs at least one key.") }
        }
        switch lane {
        case .channel(let target, let path, let c):
            guard let i = tracks?.firstIndex(where: { $0.target == target && $0.path == path }) else { return }
            var keys = AnyKeys.curve(tracks![i].channels[c].keys)
            try change(&keys, false)
            guard case .curve(let result) = keys else { return }
            guard allowEmpty || !result.isEmpty else { throw KeyEditError("A track needs at least one key.") }
            tracks![i].channels[c].keys = result
        case .camera: try run(&cameras)
        case .actor(let id): if actors?[id] != nil { try run(&actors![id]!) }
        case .clip(let id): if clips?[id] != nil { try run(&clips![id]!) }
        case .sky: if sky != nil { try run(&sky!) }
        case .cues, .reach: throw KeyEditError("Edit captions and reaches in the Sequences panel.")
        }
    }

    mutating func dropEmptyLanes() {
        tracks?.removeAll { $0.channels.contains { $0.keys.isEmpty } }
        if tracks?.isEmpty == true { tracks = nil }
        actors = actors?.filter { !$0.value.isEmpty }
        if actors?.isEmpty == true { actors = nil }
        clips = clips?.filter { !$0.value.isEmpty }
        if clips?.isEmpty == true { clips = nil }
        if sky?.isEmpty == true { sky = nil }
    }
}

extension KeyClipboard.Payload {
    var whole: Bool { if case .curve = self { false } else { true } }
}

/// Keys of any lane, ordered by time after every change.
enum AnyKeys {
    case curve([CurveKey])
    case director([any TickKeyed])

    var count: Int {
        switch self {
        case .curve(let k): k.count
        case .director(let k): k.count
        }
    }

    func tick(_ i: Int) -> Double {
        switch self {
        case .curve(let k): k[i].tick
        case .director(let k): Double(k[i].tick)
        }
    }

    var indices: Range<Int> { 0..<count }

    /// Give each key a new tick or drop it with nil, then sort.
    mutating func remap(_ next: (Double) -> Double?) {
        switch self {
        case .curve(let keys):
            self = .curve(keys.compactMap { key in next(key.tick).map { var k = key; k.tick = $0; return k } }
                .sorted { $0.tick < $1.tick })
        case .director(let keys):
            self = .director(keys.compactMap { key in
                next(Double(key.tick)).map { var k = key; k.tick = Int($0.rounded()); return k }
            }.sorted { $0.tick < $1.tick })
        }
    }

    mutating func scaleHandles(of ticks: Set<Double>, by factor: Double) {
        guard case .curve(var keys) = self else { return }
        for i in keys.indices where ticks.contains(keys[i].tick) {
            keys[i].inHandle?.ticks *= factor
            keys[i].outHandle?.ticks *= factor
        }
        self = .curve(keys)
    }
}
#endif
