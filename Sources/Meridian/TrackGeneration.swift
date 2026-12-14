import Foundation

/// Where generated keys go: a sequence's tracks or a scene loop's. A loop
/// that does not exist yet is created with `duration` ticks.
public enum TrackPlace: Sendable, Equatable {
    case sequence(String)
    case loop(String, duration: Int?)
}

/// One `generateTrack` call: recipes layered in order over a tick range,
/// for one target or staggered across several.
public struct TrackGeneration: Sendable {
    public var place: TrackPlace
    public var targets: [AnimationTarget]
    public var path: String
    public var recipes: [TrackRecipe]
    public var from, to: Double?
    public var fit: KeyFit
    public var stagger: RecipeStagger?
    /// Ignore the existing track's values and keys and start from the property's resting value.
    public var fresh: Bool

    public init(place: TrackPlace, targets: [AnimationTarget], path: String, recipes: [TrackRecipe], from: Double? = nil,
                to: Double? = nil, fit: KeyFit = KeyFit(), stagger: RecipeStagger? = nil, fresh: Bool = false) {
        self.place = place
        self.targets = targets
        self.path = path
        self.recipes = recipes
        self.from = from
        self.to = to
        self.fit = fit
        self.stagger = stagger
        self.fresh = fresh
    }
}

extension Game {
    /// Evaluate recipes over a tick range and write the result as ordinary
    /// keys into each target's track, keeping the track's keys outside the
    /// range. Every target is validated together and nothing is stored if
    /// one fails.
    @discardableResult
    public func generateTrack(_ request: TrackGeneration) throws -> [GeneratedTrack] {
        guard !request.recipes.isEmpty, request.recipes.count <= 32 else { throw RecipeError("Give 1...32 recipes") }
        guard !request.targets.isEmpty, request.targets.count <= 256 else { throw RecipeError("Give 1...256 targets") }
        var list: [PropertyTrack], span: ClosedRange<Double>, shot: Cutscene?
        switch request.place {
        case .sequence(let name):
            guard let found = cutscenes[name] else { throw SceneError.missingAsset(name) }
            shot = found
            list = found.tracks ?? []
            span = 0...Double(found.duration)
        case .loop(let name, let duration):
            let loop = animations[name]
            guard let length = loop?.duration ?? duration else { throw RecipeError("Give duration to create the loop \(name)") }
            list = loop?.tracks ?? []
            span = 0...Double(length)
        }
        let first = request.from ?? span.lowerBound, last = request.to ?? span.upperBound
        guard span.contains(first), span.contains(last), first < last else {
            throw RecipeError("Range \(first)...\(last) must lie within \(span.lowerBound)...\(span.upperBound)")
        }
        let step = request.fit.resolvedStep
        guard step >= 1e-3, step.isFinite else { throw RecipeError("fit.step must be at least 0.001 ticks") }
        let count = Int(((last - first) / step).rounded(.down)) + 1
        guard count <= 216_001 else { throw RecipeError("At most 216001 samples; raise fit.step") }
        var ticks = (0..<count).map { first + Double($0) * step }
        if ticks.last! < last - 1e-9 { ticks.append(last) }

        var results: [GeneratedTrack] = []
        for (k, target) in request.targets.enumerated() {
            guard let property = AnimationRegistry.property(request.path, on: target) else {
                let known = AnimationRegistry.properties(for: target).map(\.path).joined(separator: ", ")
                throw RecipeError("Unknown property '\(request.path)' on \(target). Animatable: \(known)")
            }
            let existing = list.firstIndex { $0.target == target && $0.path == request.path }
            let rest = animatableValues(of: target)?.first { $0.property.path == request.path }?.value
            let working = list
            func cameraAt(_ t: Double) -> D3? {
                if let track = working.first(where: { $0.target == .camera && $0.path == "position" }), let v = track.sample(at: t) {
                    return D3(v[0], v[1], v[2])
                }
                guard let keys = shot?.cameras, !keys.isEmpty else { return nil }
                return (keys.last { Double($0.tick) <= t } ?? keys[0]).position
            }
            var base = ticks.map { t -> [Double] in
                if !request.fresh, let existing, let v = list[existing].sample(at: t) { return v }
                if target == .camera, request.path == "position", let p = cameraAt(t) { return [p.x, p.y, p.z] }
                return rest ?? Array(repeating: property.kind == .vector && request.path == "scale" ? 1 : 0, count: property.kind.channels)
            }
            var shift = 0.0, gain = 1.0
            if let stagger = request.stagger {
                let variation = min(1, max(0, stagger.variation ?? 0)), seed = stagger.seed ?? 1
                shift = stagger.delay * Double(k) + variation * stagger.delay * (2 * GeneratorSignal.unit(seed, 2 * k) - 1)
                gain = 1 + variation * (2 * GeneratorSignal.unit(seed, 2 * k + 1) - 1)
            }
            for recipe in request.recipes {
                let context = RecipeContext(
                    ticks: ticks.map { $0 - shift }, origin: first, end: last, base: base, channels: property.kind.channels, path: request.path, target: target,
                    source: { source, t in
                        guard let from = AnimationTarget(source.target) else { throw RecipeError("Unknown source target '\(source.target)'") }
                        if let track = working.first(where: { $0.target == from && $0.path == source.path }), let v = track.sample(at: t) { return v }
                        if let v = self.animatableValues(of: from)?.first(where: { $0.property.path == source.path })?.value { return v }
                        throw RecipeError("No track or property \(source.target).\(source.path) to read")
                    },
                    position: { id, t in
                        if let track = working.first(where: { $0.target == .entity(id) && $0.path == "position" }), let v = track.sample(at: t) {
                            return D3(v[0], v[1], v[2])
                        }
                        return self.entities[id].map { D3($0.position) }
                    },
                    ground: { x, z in self.groundHeight(x: x, z: z) }, camera: cameraAt,
                    fovY: Double(shot?.cameras.first?.fovY ?? 1.05), seedOffset: request.stagger == nil ? 0 : UInt64(k) &* 7919)
                let made = try recipe.values(context)
                let w = (recipe.weight ?? 1) * gain
                let blend = recipe.resolvedBlend(path: request.path)
                base = base.indices.map { i in
                    (0..<property.kind.channels).map { c in
                        let b = base[i][c], r = made[i][min(c, made[i].count - 1)]
                        let mixed: Double = switch blend {
                        case .replace, .mix: r
                        case .add: b + r
                        case .multiply: b * r
                        }
                        return b + w * (mixed - b)
                    }
                }
            }
            for i in base.indices { for c in base[i].indices {
                guard base[i][c].isFinite else { throw RecipeError("Recipe produced a non-finite value at tick \(ticks[i])") }
                base[i][c] = min(property.maximum, max(property.minimum, base[i][c]))
            } }
            let (curves, error) = try KeyFitting.fit(base, ticks: ticks, kind: property.kind, request.fit)
            var track = existing.map { list[$0] } ?? PropertyTrack(target: target, path: request.path, channels: curves.map { _ in Curve(keys: []) })
            for c in track.channels.indices {
                var kept = track.channels[c].keys.filter { $0.tick < first || $0.tick > last }
                kept.append(contentsOf: curves[c].keys)
                kept.sort { $0.tick < $1.tick }
                track.channels[c].keys = kept
            }
            if let existing { list[existing] = track } else { list.append(track) }
            results.append(GeneratedTrack(target: "\(target)", path: request.path, keys: curves.map(\.keys.count),
                                          samples: ticks.count, maxError: error))
        }
        switch request.place {
        case .sequence(let name):
            var updated = shot!
            updated.tracks = list
            try setCutscene(updated, named: name)
        case .loop(let name, let duration):
            var loop = animations[name] ?? SceneLoop(duration: duration ?? 60, tracks: [])
            loop.tracks = list
            try setLoop(loop, named: name)
        }
        return results
    }
}
