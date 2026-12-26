#if os(macOS)
import Foundation
import Meridian

enum KeyState: Equatable { case none, animated, keyed }

/// Keying writes what the author sees at the playhead. A property that
/// already has a track keys on every edit, as in a compositor; auto-key also
/// starts tracks for properties that have none. A physics.kinematic control
/// gives the transform to the solver during playback.
extension Editor {
    var keyingActive: Bool { showingTimeline && !playing && timelineDocument != nil }
    var keyTick: Double { Double(playhead) }

    /// The entity as the timeline stages it at the playhead.
    func shown(_ item: Entity) -> Entity {
        guard keyingActive, let doc = timelineDocument else { return item }
        return doc.staging(item, at: keyTick)
    }

    var shownEnvironment: SceneEnvironment {
        guard keyingActive, let doc = timelineDocument else { return game.environment }
        return doc.staging(game.environment, at: keyTick)
    }

    func currentValue(_ target: AnimationTarget, _ path: String) -> [Double]? {
        if path == AnimationRegistry.kinematic.path, case .entity = target {
            return timelineDocument?.track(target, path)?.sample(at: keyTick) ?? [1]
        }
        return switch target {
        case .entity(let id): game.entities[id].flatMap { AnimationRegistry.value(path, of: shown($0)) }
        case .light(let i): shownEnvironment.lights.indices.contains(i) ? AnimationRegistry.value(path, of: shownEnvironment.lights[i]) : nil
        case .environment: AnimationRegistry.value(path, of: shownEnvironment)
        case .camera: AnimationRegistry.value(path, of: game.camera)
        case .material(let name): shownMaterial(name).flatMap { AnimationRegistry.value(path, of: $0) }
        }
    }

    /// The track that keys a path: rotation and its Euler angles share one.
    func keyedPath(_ target: AnimationTarget, _ path: String, in doc: TimelineDocument) -> String {
        let euler = ["yaw", "pitch", "roll"]
        if path == "rotation", doc.track(target, "rotation") == nil, euler.contains(where: { doc.track(target, $0) != nil }) {
            return "yaw"
        }
        if euler.contains(path), doc.track(target, path) == nil, doc.track(target, "rotation") != nil { return "rotation" }
        return path
    }

    func keyState(_ target: AnimationTarget, _ path: String) -> KeyState {
        guard keyingActive, let doc = timelineDocument else { return .none }
        let track = doc.track(target, keyedPath(target, path, in: doc))
        guard let track else { return .none }
        return track.channels.contains { $0.keys.contains { $0.tick == keyTick } } ? .keyed : .animated
    }

    /// Insert a key with the shown value, or remove the key at the playhead.
    func toggleKey(_ target: AnimationTarget, _ path: String) {
        guard let doc = timelineDocument else { return }
        let keyed = keyedPath(target, path, in: doc), t = keyTick
        if keyState(target, path) == .keyed {
            editTimeline("Remove \(keyed) key") { $0.unkeying(target, keyed, at: t) }
        } else {
            guard let value = currentValue(target, keyed) else { return }
            keyValues([(target, keyed, value)], label: "Key \(keyed)")
        }
    }

    /// Write values at the playhead as one step, converting an actor's legacy keys first.
    func keyValues(_ values: [(target: AnimationTarget, path: String, value: [Double])], label: String) {
        let t = keyTick
        editTimeline(label) { doc in try keyed(doc, values, at: t) }
    }

    func keyed(_ doc: TimelineDocument, _ values: [(target: AnimationTarget, path: String, value: [Double])],
               at t: Double) throws -> TimelineDocument {
        var next = doc
        for (target, path, value) in values {
            if case .entity(let id) = target, next.actors?[id] != nil, let base = game.entities[id],
               ["position", "rotation", "yaw", "pitch", "roll", "hidden"].contains(path),
               let converted = try? next.convertingActor(id, base: base) {
                next = converted
            }
            next = try next.keying(target, path, value, at: t)
        }
        return next
    }

    /// The I key: key the keying set on every selected object and light.
    func insertKeys(_ set: KeyingSet? = nil) {
        guard keyingActive, let doc = timelineDocument else {
            message = "Open the timeline on a sequence or loop to insert keys."
            return
        }
        let chosen = set ?? timeline.keyingSet
        var values = [(target: AnimationTarget, path: String, value: [Double])]()
        for id in selectedIDs.sorted() {
            let target = AnimationTarget.entity(id)
            let paths = chosen == .available
                ? (doc.tracks ?? []).filter { $0.target == target }.map(\.path)
                : chosen.paths.map { keyedPath(target, $0, in: doc) }
            for path in Set(paths).sorted() {
                if path == "scale", doc.track(target, AnimationRegistry.kinematic.path) != nil { continue }
                if path == "yaw" && chosen != .available {
                    for angle in ["yaw", "pitch", "roll"] {
                        if let v = currentValue(target, angle) { values.append((target, angle, v)) }
                    }
                } else if let v = currentValue(target, path) { values.append((target, path, v)) }
            }
        }
        for index in selectedLights.sorted() where chosen != .rotation && chosen != .scale {
            let target = AnimationTarget.light(index)
            if chosen == .available && doc.track(target, "position") == nil { continue }
            if let v = currentValue(target, "position") { values.append((target, "position", v)) }
        }
        guard !values.isEmpty else { message = "Select objects or lights to key."; return }
        keyValues(values, label: values.count == 1 ? "Key \(values[0].path)" : "Insert \(values.count) keys")
    }

    /// Key the viewport camera into the sequence's camera tracks.
    func keyCamera() {
        guard timeline.loop == nil else { return }
        let paths = ["position", "yaw", "pitch", "fovY"]
        keyValues(paths.compactMap { p in AnimationRegistry.value(p, of: game.camera).map { (.camera, p, $0) } }, label: "Key camera")
    }

    /// Decide per path whether a change keys or edits the stored value. Returns
    /// the stored entity and the keys to write. `start` is what the edit began from.
    func split(_ id: String, base: Entity, start: Entity, result: Entity, doc: TimelineDocument,
               paths: [String]? = nil) -> (stored: Entity, keys: [(target: AnimationTarget, path: String, value: [Double])]) {
        let target = AnimationTarget.entity(id)
        let euler = ["yaw", "pitch", "roll"].contains { doc.track(target, $0) != nil }
        var stored = result, keys = [(target: AnimationTarget, path: String, value: [Double])]()
        let driven = doc.track(target, AnimationRegistry.kinematic.path) != nil
        let transformable = driven || !carriesCollider(id)
        for property in AnimationRegistry.properties(for: target) + AnimationRegistry.shapeKeyProperties(of: base) {
            let path = property.path
            if paths.map({ !$0.contains(path) }) == true { continue }
            if path == "rotation" ? euler : (["yaw", "pitch", "roll"].contains(path) && !euler) { continue }
            guard let from = AnimationRegistry.value(path, of: start), let to = AnimationRegistry.value(path, of: result),
                  let rest = AnimationRegistry.value(path, of: base) else { continue }
            let animated = doc.track(target, path) != nil
                || (path == "hidden" || ["position", "rotation", "yaw", "pitch", "roll"].contains(path)) && doc.actors?[id] != nil
            let movable = !AnimationRegistry.transformPathSet.contains(path) || (transformable && !(driven && path == "scale"))
            if from != to, animated || timeline.autoKey, movable {
                keys.append((target, path, to))
                AnimationRegistry.set(rest, path, on: &stored)
            } else if from == to, from != rest {
                AnimationRegistry.set(rest, path, on: &stored)
            }
        }
        return (stored, keys)
    }

    /// A visual parent can drive one or many solid fixtures.
    func carriesCollider(_ id: String) -> Bool {
        game.entities.values.contains { item in
            guard item.solid == true || item.body != nil else { return false }
            var key: String? = item.id
            while let current = key {
                if current == id { return true }
                key = game.entities[current]?.parent
            }
            return false
        }
    }

    func keyColliderControl(_ id: String, driven: Bool) {
        let target = AnimationTarget.entity(id), path = AnimationRegistry.kinematic.path, time = keyTick
        editTimeline(driven ? "Drive colliders" : "Release to physics") { doc in
            var next = doc
            // A curve holds its first key backwards. Keep earlier frames live
            // when the first capture is in the middle of the sequence.
            if driven, time > 0, doc.track(target, path) == nil {
                next = try next.keying(target, path, [0], at: 0)
            }
            return try next.keying(target, path, [driven ? 1 : 0], at: time)
        }
    }

    /// An inspector edit while the timeline is open: shown values in, keys and stored values out.
    func modifyKeyed(_ item: Entity, _ change: (inout Entity) -> Void) -> Bool {
        guard keyingActive, let doc = timelineDocument else { return false }
        let start = doc.staging(item, at: keyTick)
        var result = start
        change(&result)
        guard result != start else { return true }
        let (stored, keys) = split(item.id, base: item, start: start, result: result, doc: doc)
        let t = keyTick
        edit(keys.isEmpty ? nil : keys.count == 1 ? "Key \(keys[0].path)" : "Key \(item.id)") { game in
            if game.entities[item.id] != stored { try game.upsert(stored) }
            if !keys.isEmpty { try storeTimeline(try keyed(doc, keys, at: t)) }
        }
        return true
    }

    /// Scene lights and environment values, keyed the same way.
    func environmentKeyed(_ change: (inout SceneEnvironment) -> Void) -> Bool {
        guard keyingActive, let doc = timelineDocument else { return false }
        let base = game.environment, start = doc.staging(base, at: keyTick)
        var result = start
        change(&result)
        guard result.lights.count == start.lights.count else { return false }
        guard result != start else { return true }
        var stored = result, keys = [(target: AnimationTarget, path: String, value: [Double])]()
        func decide(_ target: AnimationTarget, _ path: String, _ from: [Double]?, _ to: [Double]?, _ rest: [Double]?,
                    restore: ([Double]) -> Void) {
            guard let from, let to, let rest else { return }
            if from != to, doc.track(target, path) != nil || timeline.autoKey { keys.append((target, path, to)); restore(rest) }
            else if from == to, from != rest { restore(rest) }
        }
        for property in AnimationRegistry.properties(for: .environment) {
            let p = property.path
            decide(.environment, p, AnimationRegistry.value(p, of: start), AnimationRegistry.value(p, of: result),
                   AnimationRegistry.value(p, of: base)) { AnimationRegistry.set($0, p, on: &stored) }
        }
        for i in result.lights.indices {
            for property in AnimationRegistry.properties(for: .light(i)) {
                let p = property.path
                decide(.light(i), p, AnimationRegistry.value(p, of: start.lights[i]), AnimationRegistry.value(p, of: result.lights[i]),
                       AnimationRegistry.value(p, of: base.lights[i])) { AnimationRegistry.set($0, p, on: &stored.lights[i]) }
            }
        }
        guard stored.isValid else { message = "Check light values, wind speed, fog and the order of the daylight keys."; return true }
        let t = keyTick
        edit(keys.isEmpty ? nil : "Key \(keys.map(\.path).joined(separator: ", "))") { game in
            if game.environment != stored { game.environment = stored }
            if !keys.isEmpty { try storeTimeline(try keyed(doc, keys, at: t)) }
        }
        return true
    }

    /// Objects a transform starts from: as shown, when the timeline keys them.
    var transformEntities: [String: Entity] {
        guard keyingActive, let doc = timelineDocument, doc.tracks != nil || doc.actors != nil else { return game.entities }
        var result = game.entities
        for id in movableIDs { if let item = result[id] { result[id] = doc.staging(item, at: keyTick) } }
        return result
    }

    /// Split a transform step into stored values and keys, measured from the gesture's origin document.
    func keyTransform(_ items: [Entity], lights: [(index: Int, position: D3)]) throws
        -> ([Entity], [(index: Int, position: D3)]) {
        guard keyingActive, let base = pending?.entities, let origin = timelineOrigin?.doc else { return (items, lights) }
        let sky = game.environment
        var keys = [(target: AnimationTarget, path: String, value: [Double])](), stored = [Entity]()
        let paths = ["position", "rotation", "yaw", "pitch", "roll", "scale"]
        for item in items {
            guard let rest = base[item.id] else { stored.append(item); continue }
            let start = origin.staging(rest, at: keyTick)
            let split = split(item.id, base: rest, start: start, result: item, doc: origin, paths: paths)
            stored.append(split.stored)
            keys += split.keys
        }
        // Scene lights move only their position; a keyed one keeps its stored place.
        let shownLights = origin.staging(sky, at: keyTick).lights
        var placed = [(index: Int, position: D3)]()
        for light in lights {
            let target = AnimationTarget.light(light.index)
            let start = shownLights.indices.contains(light.index) ? shownLights[light.index].position : light.position
            if origin.track(target, "position") != nil || (timeline.autoKey && start != light.position) {
                keys.append((target, "position", [light.position.x, light.position.y, light.position.z]))
            } else { placed.append(light) }
        }
        try storeTimeline(keys.isEmpty ? origin : try keyed(origin, keys, at: keyTick))
        return (stored, placed)
    }
}

extension AnimationRegistry {
    static let transformPathSet: Set<String> = ["position", "rotation", "yaw", "pitch", "roll", "scale"]
}
#endif
