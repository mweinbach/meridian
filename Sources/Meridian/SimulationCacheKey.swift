import Foundation

/// What a cache simulates: a sequence from its first tick with an optional
/// pinned shot, or the scene as it stands. Frame 0 is that start state and
/// frame n follows n ticks later, so one cache serves every shot render,
/// edit clip and tick range that plays the same source.
public struct SimulationCacheSource: Codable, Equatable, Hashable, Sendable {
    public var sequence: String?
    public var shot: String?

    public init(sequence: String? = nil, shot: String? = nil) {
        self.sequence = sequence
        self.shot = shot
    }

    var label: String { [sequence, shot].compactMap { $0 }.joined(separator: ".") }
}

extension Game {
    /// Everything `save()` would write, as columns, plus compact half-float smoke grids when active.
    func simulationColumns(gameplay: Bool = false, hostRemainder: Double? = nil) throws -> SimulationColumns {
        var snap = try snapshot(startingWith: playback)
        if let hostRemainder { snap.remainder = hostRemainder }
        if smokeVolumeCount > 0 { snap.smokeStates = encodedSmokeStates() }
        if gameplay { snap.gameplay = BakedTick(self) }
        return try SimulationColumns.encode(snap)
    }

    /// Restore a cached state with the scene's own validation. The asset
    /// library and built shapes are shared when the cache's match them.
    /// `blended` marks a state made between two ticks. Its quaternions were
    /// turned or slerped on their own, so the angles renderers read are
    /// mirrored from them again rather than taken from the lerped values.
    @discardableResult
    func restoreSimulation(_ columns: SimulationColumns, blended: Bool = false, resumingBake: Bool = false) throws -> Set<String> {
        var snapshot: Snapshot
        do { snapshot = try columns.decode(Snapshot.self) }
        catch { throw SimulationCacheError.corrupt("a cached frame does not decode as scene state: \(error)") }
        let cachedSmoke = snapshot.smokeStates
        if blended {
            for i in snapshot.entities.indices {
                if let q = snapshot.entities[i].orientation { snapshot.entities[i].orientation = q }
            }
        }
        do { try restore(snapshot, root: nil, sharedShapes: true) }
        catch { throw SimulationCacheError.corrupt("a cached frame does not fit this scene: \(error)") }
        if resumingBake, let state = snapshot.gameplay { restoreSolverOutputs(state) }
        if let cachedSmoke { restoreCachedSmokeStates(cachedSmoke) }
        return cachedSmoke.map { Set($0.keys) } ?? []
    }

    /// A fork at the source's start: its sequence playing from tick 0, its shot pinned.
    func cacheStart(_ source: SimulationCacheSource) throws -> Game {
        let game = try fork()
        if let name = source.sequence {
            guard game.cutscenes[name] != nil else { throw SimulationCacheError.invalid("No sequence named \(name)") }
            try game.playCutscene(name)
            if let shot = source.shot {
                guard game.cutscenes[name]?.shot(named: shot) != nil else {
                    throw SimulationCacheError.invalid("\(name) has no shot \(shot)")
                }
                try game.pinShot(shot)
            }
        } else if source.shot != nil {
            throw SimulationCacheError.invalid("A shot needs its sequence")
        }
        return game
    }
}

enum SimulationCacheKey {
    static func key(start: SimulationColumns, source: SimulationCacheSource, quality: SimulationQuality?,
                    floatBits: Int?) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var sha = SHA256Digest()
        sha.update("meridian-simulation-cache-\(SimulationCacheManifest.format)")
        sha.update(Array(try encoder.encode(source)))
        sha.update(Array(try encoder.encode(quality?.isExact == false ? quality : nil)))
        sha.update("\(floatBits ?? 0)")
        sha.update(start.shape)
        sha.update(values: start.floats)
        sha.update(values: start.doubles)
        sha.update(values: start.ints)
        sha.update(start.bytes)
        return sha.finish()
    }

    /// FNV-1a digests of each top-level part of the state and of each entity.
    static func sections(_ columns: SimulationColumns) throws -> [String: String] {
        let reader = try ColumnReader(columns)
        guard reader.tag(0) == .keyed else { return [:] }
        var out: [String: String] = [:]
        var j = 1
        let end = Int(reader.tokens[0].a)
        while j < end {
            let name = reader.string(j), value = j + 1, next = try reader.skip(value)
            if name == "entities", reader.tag(value) == .unkeyed {
                var e = value + 1
                while e < next - 1 {
                    let after = try reader.skip(e)
                    out["entity \(entityID(reader, e) ?? "#\(out.count)")"] = digest(reader, e..<after)
                    e = after
                }
            } else if !["tick", "remainder", "camera"].contains(name) {
                out[name] = digest(reader, value..<next)
            }
            j = next
        }
        return out
    }

    private static func entityID(_ reader: ColumnReader, _ i: Int) -> String? {
        guard reader.tag(i) == .keyed else { return nil }
        var j = i + 1
        while j < Int(reader.tokens[i].a) {
            if reader.string(j) == "id", reader.tag(j + 1) == .string { return reader.string(j + 1) }
            guard let next = try? reader.skip(j + 1) else { return nil }
            j = next
        }
        return nil
    }

    private static func digest(_ reader: ColumnReader, _ range: Range<Int>) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ v: UInt64) {
            for b in 0..<8 { h = (h ^ ((v >> (8 * UInt64(b))) & 0xff)) &* 0x100_0000_01b3 }
        }
        let c = reader.columns
        for i in range {
            let t = reader.tokens[i]
            mix(UInt64(t.tag))
            switch reader.tag(i) {
            case .string, .key: for b in c.shape[Int(t.a)..<Int(t.a + t.b)] { mix(UInt64(b)) }
            case .float: mix(UInt64(c.floats[Int(t.a)]))
            case .double: mix(c.doubles[Int(t.a)])
            case .int, .uint: mix(c.ints[Int(t.a)])
            case .data: for b in c.bytes[Int(t.a)..<Int(t.a + t.b)] { mix(UInt64(b)) }
            default: break
            }
        }
        return String(h, radix: 16)
    }

    /// Plain words for what differs between a cache's start and the scene's.
    static func reasons(cached: SimulationCacheManifest, current: SimulationCacheManifest) -> [String] {
        var out = [String]()
        if let inputs = cached.continuationKey, inputs != current.continuationKey {
            out.append("referenced simulation assets or exact starting state changed")
        }
        if cached.source != current.source { out.append("it plays \(cached.source.label.isEmpty ? "the scene" : cached.source.label), not \(current.source.label.isEmpty ? "the scene" : current.source.label)") }
        if (cached.quality?.isExact == false ? cached.quality : nil) != (current.quality?.isExact == false ? current.quality : nil) {
            out.append("it was baked with different simulation quality")
        }
        if cached.floatBits != current.floatBits { out.append("it was baked with different float precision") }
        let keys = Set(cached.sections.keys).union(current.sections.keys).sorted()
        var changed = [String](), added = [String](), removed = [String]()
        for k in keys {
            switch (cached.sections[k], current.sections[k]) {
            // Settings sections are absent at their defaults, so only entities are added or removed.
            case (nil, _?): if k.hasPrefix("entity ") { added.append(k) } else { changed.append(k) }
            case (_?, nil): if k.hasPrefix("entity ") { removed.append(k) } else { changed.append(k) }
            case let (a?, b?) where a != b: changed.append(k)
            default: break
            }
        }
        func list(_ names: [String], _ verb: String) {
            guard !names.isEmpty else { return }
            let shown = names.prefix(8).joined(separator: ", ")
            out.append("\(shown)\(names.count > 8 ? " and \(names.count - 8) more" : "") \(verb)")
        }
        list(changed, "changed")
        list(added, "added")
        list(removed, "removed")
        if out.isEmpty && cached.key != current.key { out.append("the scene's start state changed") }
        return out
    }
}
