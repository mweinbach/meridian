import Foundation

/// Previous contact planes in a moving carrier's frame. The two bounds
/// keep a raised channel from wetting geometry beneath its floor.
struct BasinHullMark: Codable, Sendable, Equatable {
    let up: V3
    let lower, upper: Float
    var age: Float

    var isValid: Bool {
        abs(dot(up,up)-1) < 0.0001 && lower.isFinite && upper.isFinite &&
        abs(lower) <= 1e9 && abs(upper) <= 1e9 && upper > lower &&
        upper-lower <= 6_553_601 && (0...BasinState.markLifetime).contains(age)
    }
}

extension BasinState {
    static let markLifetime: Float = 16

    var validWatermarks: Bool {
        if let marks = watermarks {
            guard marks.count == cells.count, marks.allSatisfy({
                (0...6_553_600).contains($0.x) && (0...Self.markLifetime).contains($0.y)
            }) else { return false }
        }
        return hullMarks?.allSatisfy { !$0.key.isEmpty && $0.value.isValid } ?? true
    }

    mutating func rememberDepth(_ h: Float, at i: Int) {
        guard h > Self.dryDepth else { return }
        if watermarks == nil { watermarks = [V2](repeating:.zero,count:cells.count) }
        if h >= watermarks![i].x { watermarks![i] = V2(h,0) }
    }

    /// Observe the old surface immediately before a solve. The new surface
    /// is always available directly, even after an edit at the same tick.
    mutating func recordWatermarks(resting: Bool) {
        let dt = Float(Game.timeStep)
        var marks = watermarks ?? [V2](repeating:.zero,count:cells.count)
        watermarks = nil
        var retained = false
        for i in cells.indices {
            let current = cells[i].x
            if marks[i].x > current && marks[i].y < Self.markLifetime-dt {
                marks[i].y += dt
                retained = true
            } else {
                marks[i] = current > Self.dryDepth ? V2(current,dt) : .zero
            }
        }
        if !resting || retained { watermarks = marks }
    }

    /// The active waterline is sampled per fragment. Retain an independent
    /// immersion plane for a moving root and its visual children so crossing
    /// a patch of formerly wet ground never paints a dry moving object.
    mutating func trackHulls(_ roots: [Entity], tank: Entity, settings: BasinSettings,
                             elapsed: Float = Float(Game.timeStep)) {
        guard !roots.isEmpty || hullMarks != nil else { return }
        var next = [String:BasinHullMark]()
        for (key,var mark) in hullMarks ?? [:] {
            mark.age += elapsed
            if mark.age < Self.markLifetime { next[key] = mark }
        }
        for body in roots {
            let p = tank.basinPoint(SIMD2(body.position.x,body.position.z))
            guard let q = sample(at:p,settings:settings), q.depth > Self.dryDepth else { continue }
            let offset = Float(tank.position.y-body.position.y)
            let lower = offset+q.bed, upper = offset+q.elevation
            let frame = Basis(body)
            let up = V3(frame.inverse(D3(0,1,0)))
            let half = body.visualScale*0.5
            let reach = body.body?.shape == .sphere ? 0.5*body.scale.min() : dot(pointwiseMax(up,-up),half)
            guard lower < reach, upper > -reach, upper > lower else { continue }
            if let old = next[body.id], old.upper > upper { continue }
            next[body.id] = BasinHullMark(up:up,lower:lower,upper:upper,age:0)
        }
        hullMarks = next.isEmpty ? nil : next
    }
}

extension Game {
    var basinCarriers: [Entity] {
        orderedIDs.compactMap { key in
            guard let body = entities[key], carriesBasinFilm(body), body.hidden != true else { return nil }
            return presentedEntity(key)
        }
    }

    func carriesBasinFilm(_ e: Entity) -> Bool {
        e.parent == nil && !e.isFluid && e.body?.kind != .trigger &&
            (e.body?.kind == .dynamic || e.moves || slides[e.id] != nil || routes[e.id] != nil ||
             activeCutscene?.actors?[e.id] != nil)
    }
}
