#if os(macOS)
import Foundation
import Meridian

/// Editor state that travels with each undo step but is not part of the saved scene.
struct EditorState: Equatable {
    var selection: Selection
    var picked: Set<Selection>
    var step: Int
    var token: UUID
    var opening: CutscenePlayback?
}

/// A complete scene image. Play, physics preview and the rare edit that touches
/// global state (mission, sequences, terrain, assets, physics settings) use this.
struct Checkpoint {
    let data: Data
    let files: [String: SceneAsset]
    var root: URL
    var state: EditorState
    /// The sculpts the scene image names by key, held so that they outlive the engine's own short memory of them.
    var sculpts: [String: Sculpt] = [:]
    var multires: [String: MultiresSculpt] = [:]
}

struct EntityDelta: Equatable {
    let id: String
    var before, after: Entity?
}

/// One shape recipe change undone in place without serialising unchanged large assets.
/// Unchanged base polygons are shared across `before` and `after`.
struct ShapeStep {
    let key: String
    let before: ShapeRecipe
    var after: ShapeRecipe
    var footprint: Int

    init(key: String, before: ShapeRecipe, after: ShapeRecipe) {
        self.key = key
        self.before = before
        self.after = after
        self.footprint = Self.estimate(key: key, before: before, after: after)
    }

    static func estimate(key: String, before: ShapeRecipe, after: ShapeRecipe) -> Int {
        var bytes = 64 + key.utf8.count
        if let base = before.base, before.base != after.base {
            bytes += base.vertexCount * 12 + base.cornerCount * 44 + base.faceCount * 16 + base.edgeCount * 8
        }
        if let base = after.base, before.base != after.base {
            bytes += base.vertexCount * 12 + base.cornerCount * 44 + base.faceCount * 16 + base.edgeCount * 8
        }
        let encoder = JSONEncoder()
        var plainBefore = before; plainBefore.base = nil
        var plainAfter = after; plainAfter.base = nil
        bytes += (try? encoder.encode(plainBefore).count) ?? 0
        bytes += (try? encoder.encode(plainAfter).count) ?? 0
        return bytes
    }
}

struct HistoryRecord {
    enum Change {
        /// Reversible in place. `residual` fingerprints everything else in the scene.
        case entities([EntityDelta], residual: UInt64)
        /// The scene to load when this record is applied next.
        case scene(Checkpoint)
        case bake(Checkpoint, TextureBakeFiles)
        /// A paint document's change, kept apart from the scene.
        case paint(PaintStep)
        /// A groom stroke, kept apart from the scene; see GroomMode.swift.
        case groom(GroomStep)
        /// A sculpt edit, undone in place; see SculptModeOperations.swift.
        case sculpt(SculptStep)
        /// A single shape recipe edit, undone in place while sharing unchanged scene assets.
        case shape(ShapeStep)
    }
    var label: String
    var change: Change
    var before, after: EditorState
    var coalesce: String?
    var time: Date

    /// Approximate retained bytes: encoded entities or the stored scene image.
    var footprint: Int {
        switch change {
        case .scene(let image): return image.data.count
        case .bake(let image, let files): return image.data.count + files.footprint
        case .paint(let step): return step.before.count + step.after.count + step.tileBytes
        case .groom(let step): return step.before.count + step.after.count
        case .sculpt(let step): return step.footprint
        case .shape(let step): return step.footprint
        case .entities(let deltas, _):
            let encoder = JSONEncoder()
            return deltas.reduce(64) { sum, delta in
                sum + delta.id.utf8.count + [delta.before, delta.after].reduce(0) { total, value in
                    total + (value.flatMap { try? encoder.encode($0).count } ?? 0)
                }
            }
        }
    }

    var isCompact: Bool { if case .entities = change { true } else { false } }
}

/// Bounded undo and redo stacks. Entity deltas are small, so the depth is high;
/// scene images count against a byte budget and are dropped oldest first.
struct History {
    static let depth = 2_000
    static let sceneBudget = 192 << 20
    /// Bytes of sculpt pages that undo steps alone hold, as `SculptStep.footprint` estimates them.
    static let sculptBudget = 1 << 30
    static let coalesceWindow: TimeInterval = 1.5

    /// Active sculpt undo byte budget for this history; defaults to `Self.sculptBudget` (1 GiB).
    var sculptBudget = Self.sculptBudget
    private(set) var undo = [HistoryRecord]()
    private(set) var redo = [HistoryRecord]()
    /// Total sculpt undo steps dropped oldest-first since the history was last cleared.
    private(set) var droppedSculptSteps = 0
    /// Named session checkpoints per sculpt: label -> undo count (0...undo.count + redo.count). Not saved.
    private(set) var checkpoints: [String: [String: Int]] = [:]

    var isEmpty: Bool { undo.isEmpty && redo.isEmpty }

    /// Never restore the source root or swap files in the source project after
    /// Save As. Keep history up to the first step needing files outside the copy.
    mutating func followCopy(to root: URL, assets: [String: SceneAsset]) {
        func portable(_ records: inout [HistoryRecord]) -> Int {
            for index in records.indices.reversed() {
                switch records[index].change {
                case .scene(var image):
                    guard image.files.allSatisfy({ assets[$0.key] == $0.value }) else { return index + 1 }
                    image.root = root
                    records[index].change = .scene(image)
                case .bake:
                    // Old recipes and superseded maps are outside the scene's dependencies.
                    return index + 1
                default: continue
                }
            }
            return 0
        }
        let count = portable(&undo)
        _ = dropOldest(count)
        let future = portable(&redo)
        redo.removeFirst(future)
        let limit = undo.count + redo.count
        checkpoints = checkpoints.compactMapValues { marks in
            let remaining = marks.filter { $0.value <= limit }
            return remaining.isEmpty ? nil : remaining
        }
    }

    mutating func clear() {
        undo.removeAll()
        redo.removeAll()
        checkpoints.removeAll()
        droppedSculptSteps = 0
    }

    mutating func setCheckpoint(_ label: String, for sculpt: String) {
        checkpoints[sculpt, default: [:]][label] = undo.count
    }

    mutating func removeCheckpoint(_ label: String, for sculpt: String) {
        checkpoints[sculpt]?.removeValue(forKey: label)
        if checkpoints[sculpt]?.isEmpty == true { checkpoints.removeValue(forKey: sculpt) }
    }

    func checkpoint(_ label: String, for sculpt: String) -> Int? { checkpoints[sculpt]?[label] }

    func checkpointLabels(at index: Int) -> [String] {
        checkpoints.values.flatMap { $0.compactMap { $0.value == index ? $0.key : nil } }.sorted()
    }

    /// Merge a continuous adjustment of the same objects into the previous step.
    /// Returns the number of oldest sculpt undo steps dropped to stay within budget.
    @discardableResult
    mutating func push(_ record: HistoryRecord) -> Int {
        redo.removeAll(keepingCapacity: true)
        checkpoints = checkpoints.compactMapValues { table in
            let kept = table.filter { $0.value <= undo.count }
            return kept.isEmpty ? nil : kept
        }
        if let key = record.coalesce, var last = undo.last, last.coalesce == key,
           record.time.timeIntervalSince(last.time) < Self.coalesceWindow,
           case .entities(let old, let residual) = last.change,
           case .entities(let new, let next) = record.change, residual == next {
            var merged = old
            for delta in new {
                if let i = merged.firstIndex(where: { $0.id == delta.id }) { merged[i].after = delta.after }
                else { merged.append(delta) }
            }
            last.change = .entities(merged.filter { $0.before != $0.after }, residual: residual)
            last.after = record.after
            last.time = record.time
            undo[undo.count - 1] = last
            return 0
        }
        // A continuous scene-level edit, such as dragging a shared material's colour,
        // keeps the oldest image so one undo returns to before the whole adjustment.
        if let key = record.coalesce, var last = undo.last, last.coalesce == key,
           record.time.timeIntervalSince(last.time) < Self.coalesceWindow,
           case .scene = last.change, case .scene = record.change {
            last.after = record.after
            last.time = record.time
            undo[undo.count - 1] = last
            return 0
        }
        // A continuous change of one paint layer setting, such as dragging its opacity, keeps the first state.
        if let key = record.coalesce, let last = undo.last, last.coalesce == key,
           record.time.timeIntervalSince(last.time) < Self.coalesceWindow,
           case .paint(let old) = last.change, case .paint(let new) = record.change, old.name == new.name {
            var merged = last
            merged.change = .paint(PaintStep(name: new.name, before: old.before, after: new.after,
                                             revisions: old.revisions.flatMap { a in new.revisions.map { (a.before, $0.after) } },
                                             tileBytes: old.tileBytes + new.tileBytes))
            merged.after = record.after
            merged.time = record.time
            undo[undo.count - 1] = merged
            return 0
        }
        undo.append(record)
        return trim()
    }

    private mutating func dropOldest(_ count: Int) -> Int {
        guard count > 0 else { return 0 }
        let droppedSculpt = undo.prefix(count).reduce(0) { total, record in
            if case .sculpt = record.change { return total + 1 }
            return total
        }
        droppedSculptSteps += droppedSculpt
        undo.removeFirst(count)
        checkpoints = checkpoints.compactMapValues { table in
            let kept = table.compactMapValues { $0 >= count ? $0 - count : nil }
            return kept.isEmpty ? nil : kept
        }
        return droppedSculpt
    }

    private mutating func trim() -> Int {
        var dropped = 0
        if undo.count > Self.depth { dropped += dropOldest(undo.count - Self.depth) }
        var bytes = 0, sculpt = 0
        for (i, record) in undo.enumerated().reversed() {
            switch record.change {
            case .scene(let image): bytes += image.data.count
            case .bake: bytes += record.footprint
            case .paint(let step): bytes += step.tileBytes
            case .groom(let step): bytes += step.before.count + step.after.count
            case .sculpt(let step): sculpt += step.footprint
            case .shape(let step): bytes += step.footprint
            case .entities: continue
            }
            if bytes > Self.sceneBudget || sculpt > sculptBudget {
                dropped += dropOldest(i + 1)
                return dropped
            }
        }
        return dropped
    }

    mutating func popUndo() -> HistoryRecord? { undo.popLast() }
    mutating func popRedo() -> HistoryRecord? { redo.popLast() }
    mutating func pushRedo(_ record: HistoryRecord) { redo.append(record) }
    mutating func pushUndo(_ record: HistoryRecord) { undo.append(record) }

    var footprint: Int { (undo + redo).reduce(0) { $0 + $1.footprint } }

    /// Estimated bytes held by sculpt undo and redo steps alone.
    var sculptFootprint: Int {
        (undo + redo).reduce(0) { total, record in
            if case .sculpt(let step) = record.change { return total + step.footprint }
            return total
        }
    }
}

extension EntityDelta {
    /// Every entity whose stored value differs between two scene states.
    static func diff(_ old: [String: Entity], _ new: [String: Entity]) -> [EntityDelta] {
        var result = [EntityDelta]()
        for (id, value) in new where old[id] != value { result.append(EntityDelta(id: id, before: old[id], after: value)) }
        for (id, value) in old where new[id] == nil { result.append(EntityDelta(id: id, before: value, after: nil)) }
        return result.sorted { $0.id < $1.id }
    }
}

extension Game {
    /// Install the given values. Parents are written before children so every upsert
    /// validates against a consistent hierarchy; removals then run leaves first.
    func apply(_ targets: [(id: String, value: Entity?)]) throws {
        var final = entities
        for target in targets { final[target.id] = target.value }
        func depth(_ id: String) -> Int {
            var count = 0, key = final[id]?.parent ?? entities[id]?.parent
            while let parent = key, count < 64 { count += 1; key = final[parent]?.parent }
            return count
        }
        let ordered = targets.map { ($0, depth($0.id)) }
        for (target, _) in ordered.filter({ $0.0.value != nil }).sorted(by: { $0.1 < $1.1 }) {
            try upsert(target.value!)
        }
        for (target, _) in ordered.filter({ $0.0.value == nil }).sorted(by: { $0.1 > $1.1 })
        where entities[target.id] != nil {
            guard remove(target.id) else { throw SceneError.invalidEntity(target.id, reason: "is still used by the avatar, the mission, a trigger, a joint, a deformable pin, a sequence, a loop, a pose constraint or a camera focus; remove that use first") }
        }
    }
}
#endif
