import Foundation

/// The prefix is a span of the *whole* fixed-step world. A rope can wake its
/// carrier, water can push that carrier back and smoke can drag it. There is
/// no safe way to splice independently stepped tracks at different times.
struct SimulationPrefix {
    var count = 0
    var reason: String

    static func plan(_ reader: SimulationCacheReader, current: SimulationCacheManifest,
                     start: SimulationColumns, game: Game, target: Int) throws -> Self {
        let old = reader.manifest
        guard reader.finalized, reader.frameCount > 1 else { return Self(reason: "No finalized checkpoint") }
        guard let name = current.source.sequence, current.source == old.source, current.source.shot == nil,
              current.gameplayStart != nil, current.gameplayStart == old.gameplayStart else {
            return Self(reason: "A matching whole sequence with gameplay events is required")
        }
        guard let inputs = old.continuationKey, inputs == current.continuationKey else {
            return Self(reason: "Missing or changed asset and solver inputs")
        }
        guard old.quality == current.quality, old.floatBits == nil, current.floatBits == nil,
              old.keyInterval == current.keyInterval else {
            return Self(reason: "Reusing an edit requires lossless frames and matching solver and key settings")
        }
        guard game.particleSystemCount == 0 else { return Self(reason: "Particles require live history") }
        let first = try reader.columns(at: 0)
        guard try SimulationCacheKey.key(start: first, source: old.source, quality: old.quality, floatBits: nil) == old.key else {
            return Self(reason: "Frame zero does not match the source manifest")
        }
        var before = try first.decode(Game.Snapshot.self)
        guard let original = before.cutscenes?[name], let edited = game.cutscenes[name],
              let boundary = try original.unchangedTicks(untilEditIn: edited) else {
            return Self(reason: "Sequence structure or a dependency without a bounded influence changed")
        }
        // This is a byte comparison of the entire input, not a comparison of
        // diagnostic section hashes. The named sequence is the only exception.
        before.cutscenes?[name] = edited
        guard try SimulationColumns.encode(before) == start else {
            return Self(reason: "Another start input changed with the sequence")
        }
        let count = min(boundary, reader.frameCount, target)
        guard count > 1 else { return Self(reason: "Interpolation reaches the start of the sequence") }
        // Only the terminal SMCK is exact. The intervening grids are display
        // samples, even in a lossless file. Never hand them to an integrator.
        if game.smokeVolumeCount > 0 {
            guard count == reader.frameCount,
                  let checkpoint = reader.readSmokeCheckpoint(for: count - 1, matching: game) else {
                return Self(reason: "Smoke needs a matching Float32 checkpoint before the edit")
            }
            let snapshot = try reader.columns(at: count - 1).decode(Game.Snapshot.self)
            guard let smoke = snapshot.smokeStates, Set(checkpoint.keys) == Set(smoke.keys) else {
                return Self(reason: "The exact smoke checkpoint does not cover all active domains")
            }
        }
        return Self(count: count, reason: "Reuse through tick \(count - 1), continue at \(count)")
    }
}

private extension Cutscene {
    /// First unsafe frame. A solver can sample the next pose for a sweep or a
    /// velocity, so leave a tick before the first changed interval as well.
    /// Never assume a new channel, constraint, binding or time warp is local.
    func unchangedTicks(untilEditIn new: Self) throws -> Int? {
        var normalized = self
        normalized.cameras = new.cameras
        normalized.actors = new.actors
        normalized.sky = new.sky
        normalized.tracks = new.tracks
        normalized.clips = new.clips
        guard try SimulationColumns.encode(normalized) == SimulationColumns.encode(new),
              Set((actors ?? [:]).keys) == Set((new.actors ?? [:]).keys),
              Set((clips ?? [:]).keys) == Set((new.clips ?? [:]).keys),
              (tracks ?? []).count == (new.tracks ?? []).count else { return nil }

        var end = duration
        func compare<Key: TimelineKey & Encodable>(_ a: [Key], _ b: [Key]) throws {
            let i = try commonPrefix(a, b)
            if i == a.count && i == b.count { return }
            guard i > 0 else { end = 0; return }
            let previous = a[i - 1]
            if previous.interpolation == .cut {
                if i < a.count { end = min(end, a[i].tick) }
                if i < b.count { end = min(end, b[i].tick) }
            } else {
                end = min(end, previous.tick)
            }
        }
        try compare(cameras, new.cameras)
        try compare(sky ?? [], new.sky ?? [])
        for (id, keys) in actors ?? [:] { try compare(keys, new.actors?[id] ?? []) }
        for (id, keys) in clips ?? [:] {
            let other = new.clips?[id] ?? []
            let i = try commonPrefix(keys, other)
            if i < keys.count { end = min(end, keys[i].tick) }
            if i < other.count { end = min(end, other[i].tick) }
        }
        for (a, b) in zip(tracks ?? [], new.tracks ?? []) {
            guard a.target == b.target, a.path == b.path, a.channels.count == b.channels.count else { return nil }
            for (x, y) in zip(a.channels, b.channels) {
                if try SimulationColumns.encode(x) == SimulationColumns.encode(y) { continue }
                guard x.before == y.before, x.after == y.after, (x.before ?? .hold) == .hold else { return nil }
                let i = try commonPrefix(x.keys, y.keys)
                guard i > 0 else { return 0 }
                // Neighbour-derived handles and quaternion tangents can
                // reach back two segments. Linear segments need only one.
                var segment = i - 1
                if x.keys[segment].shape == .constant && (segment == 0 || x.keys[segment - 1].shape != .bezier) {
                    if i < x.keys.count { end = min(end, Int(x.keys[i].tick.rounded(.down))) }
                    if i < y.keys.count { end = min(end, Int(y.keys[i].tick.rounded(.down))) }
                    continue
                }
                if segment > 0, x.keys[segment - 1].shape == .bezier { segment -= 1 }
                end = min(end, Int(x.keys[segment].tick.rounded(.down)))
            }
        }
        return max(0, end - 1)
    }

    /// The same bit representation the cache uses, including signed zero.
    func commonPrefix<K: Encodable>(_ a: [K], _ b: [K]) throws -> Int {
        var i = 0
        while i < a.count, i < b.count, try SimulationColumns.encode(a[i]) == SimulationColumns.encode(b[i]) { i += 1 }
        return i
    }
}
