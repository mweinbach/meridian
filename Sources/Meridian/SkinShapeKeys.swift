import Foundation

/// Where a shape key's displacement comes from.
public enum ShapeKeySource: Sendable, Equatable {
    /// Edits applied to the cage that move vertices without changing topology.
    case edits([PolyEdit])
    /// Another shape whose cage has the same topology.
    case shape(String)
    /// Offsets in meters for listed cage vertices.
    case offsets(vertices: [Int], offsets: [V3])
}

extension Game {
    private func binding(_ key: String) throws -> (SkinBinding, BoundShape) {
        guard let binding = assets.rigging.bindings[key], let built = assets.rigging.built[key] else {
            throw ModelingError("No binding named \(key)")
        }
        return (binding, built)
    }

    private func offsets(_ source: ShapeKeySource, cage: PolyMesh) throws -> (vertices: [Int], offsets: [V3]) {
        let target: [V3]
        switch source {
        case .offsets(let vertices, let offsets):
            guard vertices.count == offsets.count else { throw ModelingError("A shape key needs one offset per vertex") }
            let order = vertices.indices.sorted { vertices[$0] < vertices[$1] }
            return (order.map { vertices[$0] }, order.map { offsets[$0] })
        case .edits(let edits):
            let edited = try cage.applying(edits)
            guard edited.faceStart == cage.faceStart, edited.corners == cage.corners, edited.vertexCount == cage.vertexCount else {
                throw ModelingError("Shape key edits may move vertices but not change topology")
            }
            target = edited.positions
        case .shape(let name):
            let other = try assets.cage(of: name).cage
            guard other.faceStart == cage.faceStart, other.corners == cage.corners, other.vertexCount == cage.vertexCount else {
                throw ModelingError("Shape \(name) does not have the binding's cage topology")
            }
            target = other.positions
        }
        // Float noise from rebuilding an unmoved vertex is not a displacement.
        let moved = cage.positions.indices.filter { length(target[$0] - cage.positions[$0]) > 1e-7 }
        return (moved, moved.map { target[$0] - cage.positions[$0] })
    }

    /// Create shape key `name` on a binding, or update it. A source replaces
    /// its displacement; the other arguments replace only what they name.
    /// Pass `relativeTo: .some(nil)` to measure from the base again.
    public func setShapeKey(_ name: String, on key: String, from source: ShapeKeySource? = nil, value: Float? = nil,
                            relativeTo: String?? = nil, range: ClosedRange<Float>? = nil) throws {
        var (binding, built) = try binding(key)
        var keys = binding.keys ?? []
        let index = keys.firstIndex { $0.name == name }
        var shape = index.map { keys[$0] } ?? ShapeKey(name: name)
        guard index != nil || source != nil else { throw ModelingError("No shape key named '\(name)'; give edits, a shape or offsets to create it") }
        if let source { (shape.vertices, shape.offsets) = try offsets(source, cage: built.cage) }
        if let value { shape.value = value == 0 ? nil : value }
        if let relativeTo { shape.relativeTo = relativeTo }
        if let range {
            shape.minimum = range.lowerBound == 0 ? nil : range.lowerBound
            shape.maximum = range.upperBound == 1 ? nil : range.upperBound
        }
        if let index { keys[index] = shape } else { keys.append(shape) }
        binding.keys = keys
        try setBinding(binding, named: key)
    }

    /// Create or update shape key `name` directly from a polygon cage mesh that
    /// shares the binding's cage topology. Uses the same displacement threshold
    /// as `.edits` and `.shape`, so Studio's mesh-edit capture and agent ops
    /// share one validation and storage path.
    public func setShapeKey(_ name: String, on key: String, fromCage cage: PolyMesh, value: Float? = nil,
                            relativeTo: String?? = nil, range: ClosedRange<Float>? = nil) throws {
        let (_, built) = try binding(key)
        let base = built.cage
        guard cage.faceStart == base.faceStart, cage.corners == base.corners, cage.vertexCount == base.vertexCount else {
            throw ModelingError("Mesh-edit cage does not match binding \(key)'s cage topology")
        }
        let moved = base.positions.indices.filter { length(cage.positions[$0] - base.positions[$0]) > 1e-7 }
        let deltas = moved.map { cage.positions[$0] - base.positions[$0] }
        try setShapeKey(name, on: key, from: .offsets(vertices: moved, offsets: deltas),
                        value: value, relativeTo: relativeTo, range: range)
    }

    /// Duplicate an existing shape key under `copyName`, preserving its offsets,
    /// resting value, `relativeTo` reference and slider range.
    public func duplicateShapeKey(_ name: String, as copyName: String, on key: String) throws {
        let (binding, _) = try binding(key)
        guard let source = binding.keys?.first(where: { $0.name == name }) else {
            throw ModelingError("No shape key named '\(name)'")
        }
        guard binding.keys?.contains(where: { $0.name == copyName }) != true else {
            throw ModelingError("A shape key named '\(copyName)' already exists")
        }
        try setShapeKey(copyName, on: key, from: .offsets(vertices: source.vertices, offsets: source.offsets),
                        value: source.value ?? 0, relativeTo: .some(source.relativeTo), range: source.range)
    }

    /// Remove a key. Fails while an entity sets it or another key is relative to it.
    public func removeShapeKey(_ name: String, on key: String) throws {
        var (binding, _) = try binding(key)
        guard let index = binding.keys?.firstIndex(where: { $0.name == name }) else { throw ModelingError("No shape key named '\(name)'") }
        let path = AnimationRegistry.shapeKeyPrefix + name
        if let list = drivers, list.contains(where: { d in
            let matchesTarget: Bool
            switch d.target {
            case .shapeKey(let e, let k): matchesTarget = entities[e]?.mesh == key && k == name
            case .property(let t, let p, _): matchesTarget = t.entityID.flatMap({ entities[$0]?.mesh }) == key && p == path
            case .joint: matchesTarget = false
            }
            if matchesTarget { return true }
            return d.variables.contains { v in
                (v.entity.flatMap({ entities[$0]?.mesh }) == key && v.shapeKey == name)
                    || (v.target?.entityID.flatMap({ entities[$0]?.mesh }) == key && v.path == path)
            }
        }) {
            throw ModelingError("A property driver references shape key '\(name)' on \(key); remove the driver first")
        }
        binding.keys!.remove(at: index)
        if binding.keys!.isEmpty { binding.keys = nil }
        try setBinding(binding, named: key)
    }

    /// Move a key to `index` in the list; exporters write targets in list order.
    public func moveShapeKey(_ name: String, to index: Int, on key: String) throws {
        var (binding, _) = try binding(key)
        guard let from = binding.keys?.firstIndex(where: { $0.name == name }) else { throw ModelingError("No shape key named '\(name)'") }
        guard binding.keys!.indices.contains(index) else { throw ModelingError("Shape key index must be 0...\(binding.keys!.count - 1)") }
        binding.keys!.insert(binding.keys!.remove(at: from), at: index)
        try setBinding(binding, named: key)
    }

    /// Rename a key everywhere it is used: keys relative to it, the values
    /// entities set, and the tracks that animate it.
    public func renameShapeKey(_ name: String, to new: String, on key: String) throws {
        var (binding, _) = try binding(key)
        guard let index = binding.keys?.firstIndex(where: { $0.name == name }) else { throw ModelingError("No shape key named '\(name)'") }
        if new == name { return }
        guard binding.keys?.contains(where: { $0.name == new }) != true else { throw ModelingError("A shape key named '\(new)' already exists") }
        binding.keys![index].name = new
        for i in binding.keys!.indices where binding.keys![i].relativeTo == name { binding.keys![i].relativeTo = new }
        let users = entities.values.filter {
            $0.mesh == key && ($0.shapeKeys?[name] != nil || $0.faceMap?.contains(where: { $0.shape == name }) == true)
        }.sorted { $0.id < $1.id }
        let allMeshUsers = Set(entities.values.filter { $0.mesh == key }.map(\.id))
        let ids = Set(users.map(\.id)), saved = (assets, cutscenes, animations, drivers)
        let old = AnimationRegistry.shapeKeyPrefix + name, path = AnimationRegistry.shapeKeyPrefix + new
        func renamed(_ tracks: [PropertyTrack]) -> [PropertyTrack] {
            tracks.map { track in
                var copy = track
                if track.path == old, track.target.entityID.map(ids.contains) == true { copy.path = path }
                return copy
            }
        }
        do {
            // Model and entities carry both names while tracks change over,
            // so every intermediate state is one the scene accepts.
            var both = binding
            both.keys!.append(ShapeKey(name: name))
            try setBinding(both, named: key)
            for var entity in users {
                if let value = entity.shapeKeys?[name] { entity.shapeKeys?[new] = value }
                try upsert(entity)
            }
            for id in cutscenes.keys.sorted() { cutscenes[id]!.tracks = cutscenes[id]!.tracks.map(renamed) }
            for id in animations.keys.sorted() { animations[id]!.tracks = renamed(animations[id]!.tracks) }
            renameDriverShapeKey(name, to: new, onEntities: allMeshUsers)
            for var entity in users {
                if let value = entity.shapeKeys?.removeValue(forKey: name) { entity.shapeKeys?[new] = value }
                if var map = entity.faceMap {
                    for i in map.indices where map[i].shape == name { map[i].shape = new }
                    entity.faceMap = map
                }
                try upsert(entity)
            }
            try setBinding(binding, named: key)
        } catch {
            installPoseLibrary(saved.0)
            (cutscenes, animations, drivers) = (saved.1, saved.2, saved.3)
            rebuildDriverPlan()
            for entity in users { try? upsert(entity) }
            throw error
        }
    }

    /// Reflect a key across a plane through the origin, in place or as key
    /// `new`. Returns how many moved vertices had no counterpart.
    @discardableResult
    public func mirrorShapeKey(_ name: String, on key: String, as new: String? = nil, axis: Int = 0) throws -> Int {
        var (binding, built) = try binding(key)
        guard let index = binding.keys?.firstIndex(where: { $0.name == name }), (0..<3).contains(axis) else {
            throw ModelingError("No shape key named '\(name)'")
        }
        let cage = built.cage, source = binding.keys![index]
        var low = V3(repeating: .infinity), high = V3(repeating: -.infinity)
        for p in cage.positions {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        let tolerance = max(1e-6, 1e-4 * length(high - low)), grid = PointGrid(cage.positions, cell: tolerance * 4)
        var moved: [Int: V3] = [:], unmatched = 0
        for (v, offset) in zip(source.vertices, source.offsets) {
            var p = cage.positions[v], o = offset
            p[axis] = -p[axis]
            o[axis] = -o[axis]
            if let twin = grid.nearest(p, within: tolerance) { moved[twin] = o } else { unmatched += 1 }
        }
        var mirrored = source
        mirrored.name = new ?? name
        mirrored.vertices = moved.keys.sorted()
        mirrored.offsets = mirrored.vertices.map { moved[$0]! }
        if let new {
            guard !binding.keys!.contains(where: { $0.name == new }) else { throw ModelingError("A shape key named '\(new)' already exists") }
            binding.keys!.append(mirrored)
        } else {
            binding.keys![index] = mirrored
        }
        try setBinding(binding, named: key)
        return unmatched
    }

    /// Set a key's value: on one entity, or the resting value every entity
    /// without its own starts from. `nil` on an entity returns it to the
    /// resting value; tracks need the entity to carry a value.
    public func setShapeKeyValue(_ name: String, _ value: Float?, on key: String, entity id: String? = nil) throws {
        guard let id else {
            guard let value else { throw ModelingError("A resting value is a number") }
            return try setShapeKey(name, on: key, value: value)
        }
        guard var entity = entities[id], entity.mesh == key else { throw ModelingError("Entity \(id) does not draw \(key)") }
        if value == nil {
            // A track reads and writes the entity's own value.
            let path = AnimationRegistry.shapeKeyPrefix + name
            let tracks = cutscenes.values.flatMap { $0.tracks ?? [] } + animations.values.flatMap(\.tracks)
            guard !tracks.contains(where: { $0.path == path && $0.target.entityID == id }) else {
                throw ModelingError("A track animates shape key '\(name)' on \(id); remove the track first")
            }
        }
        var values = entity.shapeKeys ?? [:]
        values[name] = value
        entity.shapeKeys = values.isEmpty ? nil : values
        try upsert(entity)
    }
}
