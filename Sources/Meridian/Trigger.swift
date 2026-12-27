import Foundation

/// A door, elevator or other prescribed translation. Destinations are absolute,
/// so re-entering midway through a return trip cannot accumulate position error.
public struct Slide: Codable, Equatable, Sendable {
    public var target: String
    public var to: D3
    public var duration: Int

    public init(target: String, to: D3, duration: Int) {
        self.target = target
        self.to = to
        self.duration = duration
    }

    /// What a slide target must be, as a clause.
    static let requirement = "a kinematic body with no parent and zero velocity"

    func validate(in entities: [String: Entity]) throws {
        guard let entity = entities[target] else {
            throw SceneError.invalidEntity(target, reason: "does not exist, so a slide cannot move it; put it first, as \(Self.requirement)")
        }
        guard entity.canSlide else { throw SceneError.invalidEntity(target, reason: "is the target of a slide, so it must be \(Self.requirement)") }
        guard to.inWorld else { throw SceneError.invalidEntity(target, reason: "slide destination must lie within 1e13 m of the origin") }
        guard (1...216000).contains(duration) else {
            throw SceneError.invalidEntity(target, reason: "slide duration is \(duration) ticks; use 1...216000")
        }
    }
}

extension Entity {
    var canSlide: Bool { body?.kind == .kinematic && parent == nil && velocity == .zero }
}

public struct SlidePlayback: Codable, Equatable, Sendable {
    public let start: D3
    public let slide: Slide
    public internal(set) var tick: Int

    var position: D3 {
        if tick == slide.duration { return slide.to }
        let t = Double(tick) / Double(slide.duration)
        return start + (slide.to - start) * (t * t * (3 - 2 * t))
    }

    /// A prescribed body's stored velocity stays zero outside the solve.
    /// Reconstruct the accepted sweep so a saved or frozen pose matches it.
    var surfaceVelocity: D3 {
        guard tick > 0 else { return .zero }
        var prior = self
        prior.tick -= 1
        return (position - prior.position) / Game.timeStep
    }

    func validate(_ id: String, in entities: [String: Entity]) throws {
        try slide.validate(in: entities)
        guard id == slide.target, start.inWorld, (0..<slide.duration).contains(tick),
              entities[id]?.position == position else {
            throw SceneError.invalidSnapshot(reason: "Slide of \(id) does not match its target, tick or current position")
        }
    }
}

public struct TriggerAction: Codable, Equatable, Sendable {
    public var show, hide, sound, cutscene: String?
    public var slide: Slide?

    public init(show: String? = nil, hide: String? = nil, sound: String? = nil,
                cutscene: String? = nil, slide: Slide? = nil) {
        self.show = show
        self.hide = hide
        self.sound = sound
        self.cutscene = cutscene
        self.slide = slide
    }

    func validate(in entities: [String: Entity], shots: [String: Cutscene], assets: Assets) throws {
        guard self != Self() else {
            throw SceneError.invalidSnapshot(reason: "A trigger action needs at least one of show, hide, sound, cutscene or slide")
        }
        guard show == nil || show != hide else {
            throw SceneError.invalidSnapshot(reason: "A trigger action cannot show and hide the same entity, \(show ?? "")")
        }
        for (key, id) in [("show", show), ("hide", hide)] {
            if let id, entities[id] == nil { throw SceneError.invalidEntity(id, reason: "does not exist, so a trigger cannot \(key) it") }
        }
        if let cutscene, shots[cutscene] == nil { throw SceneError.missingAsset(cutscene) }
        if let sound, assets.sounds[sound] == nil { throw SceneError.missingAsset(sound) }
        try slide?.validate(in: entities)
    }

    var entityTargets: [String] { [show, hide, slide?.target].compactMap { $0 } }

    func renaming(_ old: String, to new: String) -> Self {
        var next = self
        if show == old { next.show = new }
        if hide == old { next.hide = new }
        if slide?.target == old { next.slide?.target = new }
        return next
    }
}

/// Entry and exit are edges of the player's standing cylinder against an
/// actual trigger body. Being inside for many ticks fires the entry just once.
public struct TriggerBinding: Codable, Equatable, Sendable {
    public var enter, exit: TriggerAction?
    public var once: Bool
    public private(set) var inside = false
    public private(set) var finished = false

    public init(enter: TriggerAction? = nil, exit: TriggerAction? = nil, once: Bool = false) {
        self.enter = enter
        self.exit = exit
        self.once = once
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enter = try c.decodeIfPresent(TriggerAction.self, forKey: .enter)
        exit = try c.decodeIfPresent(TriggerAction.self, forKey: .exit)
        once = try c.decodeIfPresent(Bool.self, forKey: .once) ?? false
        inside = try c.decodeIfPresent(Bool.self, forKey: .inside) ?? false
        finished = try c.decodeIfPresent(Bool.self, forKey: .finished) ?? false
    }

    func validate(_ id: String, in entities: [String: Entity], shots: [String: Cutscene], assets: Assets) throws {
        guard let entity = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist; put it with body trigger first") }
        guard entity.body?.kind == .trigger else {
            throw SceneError.invalidEntity(id, reason: "needs body trigger to take a trigger binding; it has " + (entity.body.map { "body \($0.kind.rawValue)" } ?? "no body"))
        }
        guard enter != nil || exit != nil else { throw SceneError.invalidEntity(id, reason: "a trigger binding needs an enter or an exit action") }
        guard !finished || (once && !inside) else {
            throw SceneError.invalidEntity(id, reason: "a finished trigger must fire once and have the player outside")
        }
        try enter?.validate(in: entities, shots: shots, assets: assets)
        try exit?.validate(in: entities, shots: shots, assets: assets)
    }

    func references(_ ids: Set<String>) -> Bool {
        [enter, exit].compactMap { $0 }.contains { $0.entityTargets.contains(where: ids.contains) }
    }

    public func renaming(_ old: String, to new: String) -> Self {
        var next = self
        next.enter = enter?.renaming(old, to: new)
        next.exit = exit?.renaming(old, to: new)
        return next
    }

    mutating func cross(_ nowInside: Bool) -> TriggerAction? {
        guard !finished && nowInside != inside else { return nil }
        inside = nowInside
        if !inside && once { finished = true }
        return inside ? enter : exit
    }
}

extension Game {
    public func setTrigger(_ binding: TriggerBinding?, on volume: String) throws {
        try binding?.validate(volume, in: entities, shots: cutscenes, assets: assets)
        let old = triggers[volume]
        if old?.enter != binding?.enter || old?.exit != binding?.exit { worldPager = nil }
        if old?.enter?.slide?.target != binding?.enter?.slide?.target ||
            old?.exit?.slide?.target != binding?.exit?.slide?.target { invalidateOcean() }
        triggers[volume] = binding
    }

    public func slide(_ motion: Slide) throws {
        try motion.validate(in: entities)
        guard !isKeyframed(motion.target) else {
            throw SceneError.invalidEntity(motion.target, reason: "release physics.kinematic before starting a slide")
        }
        startSlide(motion)
    }

    public func stopSlide(_ id: String) {
        guard slides.removeValue(forKey: id) != nil else { return }
        spatialIndex = nil
        invalidateOceanFrame()
        refreshRestingShore(id)
    }

    /// Only a manual slide can take a fixed surface out of the bed and
    /// return it. Bound doors already remain outside it for their lifetime.
    func refreshRestingShore(_ id: String) {
        if cachedBreakerBeds != nil, let e = entities[id], isFixedShore(e) { invalidateOcean() }
    }

    private func startSlide(_ slide: Slide) {
        guard let start = entities[slide.target]?.position else { return }
        if start == slide.to { stopSlide(slide.target); return }
        invalidateOceanFrame()
        refreshRestingShore(slide.target)
        slides[slide.target] = SlidePlayback(start: start, slide: slide, tick: 0)
        spatialIndex = nil
        // Move the whole supported stack on the next step. Leave distant
        // islands asleep, including those on the same static foundation.
        wakeIsland(of: slide.target)
    }

    func advanceTriggers() {
        guard !triggers.isEmpty || !logic.isEmpty, playback == nil else { return }
        let needsCrossings = !triggers.isEmpty || logic.values.contains(where: \.requiresTrigger)
        let overlapping = needsCrossings ? Set(playerTriggers) : []
        // Stable scene-ID order resolves simultaneous crossings. The first
        // sequence owns the director while all other actions still run.
        for id in triggers.keys.sorted() {
            guard let action = triggers[id]?.cross(overlapping.contains(id)) else { continue }
            performTrigger(action, from: id)
        }
        if !logic.isEmpty { advanceLogic(overlapping) }
    }

    @discardableResult func performTrigger(_ action: TriggerAction, from id: String) -> String {
        var result = ""
        if let hide = action.hide { setVisibility(hide, hidden: true) }
        if let show = action.show { setVisibility(show, hidden: false) }
        if let slide = action.slide {
            if isKeyframed(slide.target) { result = "slide blocked by animation" }
            else { startSlide(slide) }
        }
        if let key = action.sound, let origin = worldEntity(id)?.position {
            let sound = SoundEmitter(clip: key, referenceDistance: 2, loop: false, doppler: false, startTick: tick)
            enqueueSound(sound, at: origin)
        }
        if let name = action.cutscene {
            guard playback == nil else { return "sequence busy" }
            beginPlayback(name)
        }
        return result
    }
}
