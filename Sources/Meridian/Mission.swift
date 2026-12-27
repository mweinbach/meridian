import Foundation

/// A spherical interaction zone centered on an entity's world origin. Hidden entities can
/// serve as invisible waypoints. A hide or reveal affects its whole visual subtree.
public struct MissionStep: Codable, Equatable, Sendable {
    public var target, title: String
    public var radius: Double
    public var automatic, hide: Bool
    public var reveal: String?
    public var checkpoint: Bool
    public var cutscene: String?
    public var requiresSight: Bool?
    public var state: QuestState?

    public init(target: String, title: String, radius: Double = 2, automatic: Bool = false,
                hide: Bool = false, reveal: String? = nil, checkpoint: Bool = false, cutscene: String? = nil,
                requiresSight: Bool? = nil, state: QuestState? = nil) {
        self.target = target
        self.title = title
        self.radius = radius
        self.automatic = automatic
        self.hide = hide
        self.reveal = reveal
        self.checkpoint = checkpoint
        self.cutscene = cutscene
        self.requiresSight = requiresSight
        self.state = state
    }
}

public struct MissionStatus: Codable, Equatable, Sendable {
    public let title, objective: String
    public let completedCount, total: Int
    public let finished, automatic, canInteract: Bool
    public let position: D3?
    public let distance: Double?
    public let elapsedTicks: Int
    public let target: String?
    public let quest: QuestStatus?
}

fileprivate struct Spawn: Codable, Equatable, Sendable {
    let feet: D3
    let yaw, pitch: Float

    init(_ player: CharacterController, _ camera: Camera) {
        feet = player.feet
        yaw = camera.yaw
        pitch = camera.pitch
    }

    var isValid: Bool { feet.inWorld && yaw.isFinite && abs(pitch) <= .pi / 2 }
}

public struct Mission: Codable, Equatable, Sendable {
    public static let maximumSteps = 256
    public static let maximumTitleLength = 160
    public static let radii = 0.05...1e6
    public let title: String
    public let steps: [MissionStep]
    public let quest: Quest?
    public fileprivate(set) var progress: QuestProgress?
    public fileprivate(set) var completedCount = 0
    public fileprivate(set) var elapsedTicks = 0
    public var finished: Bool { currentIndex == nil }
    public var current: MissionStep? { currentIndex.map { steps[$0] } }
    fileprivate var start, checkpoint: Spawn?
    // Keep authored nil distinct from explicit false across undo, save and restart.
    fileprivate enum Visibility: String, Codable { case inherited, hidden, visible }
    fileprivate var originals: [String: Visibility] = [:]

    init(title: String, steps: [MissionStep], quest: Quest? = nil) {
        self.title = title
        self.steps = steps
        self.quest = quest
        progress = quest.map(QuestProgress.init)
    }

    func validate(in entities: [String: Entity], cutscenes: [String: Cutscene] = [:]) throws {
        func validText(_ text: String) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= Self.maximumTitleLength
        }
        func fail(_ reason: String) -> SceneError { .invalidSnapshot(reason: "Mission: \(reason)") }
        guard validText(title) else { throw fail("title must be nonblank and at most \(Self.maximumTitleLength) characters") }
        guard (1...Self.maximumSteps).contains(steps.count) else { throw fail("needs 1...\(Self.maximumSteps) steps") }
        try validateQuest()
        guard (0...steps.count).contains(completedCount), (0...Int.max / 2).contains(elapsedTicks),
              start?.isValid != false, checkpoint?.isValid != false,
              start != nil || (completedCount == 0 && elapsedTicks == 0),
              steps.indices.contains(where: { completed($0) && steps[$0].checkpoint }) == (checkpoint != nil)
        else { throw fail("saved progress does not match its steps, start and checkpoint") }
        var changed: Set<String> = []
        for (i, step) in steps.enumerated() {
            func stepFail(_ reason: String) -> SceneError { .invalidEntity(step.target, reason: "mission steps[\(i)] \(reason)") }
            guard entities[step.target] != nil else {
                throw SceneError.invalidEntity(step.target, reason: "does not exist, but mission steps[\(i)] names it as its target")
            }
            guard validText(step.title) else { throw stepFail("title must be nonblank and at most \(Self.maximumTitleLength) characters") }
            guard Self.radii.contains(step.radius) else {
                throw stepFail("radius is \(step.radius) m; use \(Self.radii.lowerBound)...\(Self.radii.upperBound) m")
            }
            guard !(step.hide && step.reveal == step.target) else { throw stepFail("cannot hide and reveal its own target") }
            if let reveal = step.reveal, entities[reveal] == nil {
                throw SceneError.invalidEntity(reveal, reason: "does not exist, but mission steps[\(i)] reveals it")
            }
            if let shot = step.cutscene, cutscenes[shot] == nil { throw SceneError.missingAsset(shot) }
            if completed(i) {
                if step.hide { changed.insert(step.target) }
                if let reveal = step.reveal { changed.insert(reveal) }
            }
        }
        guard changed == Set(originals.keys) else { throw fail("saved visibility does not match the completed steps") }
    }

    func references(anyOf ids: Set<String>) -> Bool {
        steps.contains { ids.contains($0.target) || ($0.reveal.map(ids.contains) ?? false) }
    }
}

extension Game {
    /// Replacing a mission is transactional. Clear it with an empty step list.
    public func setMission(title: String, steps: [MissionStep], quest: Quest? = nil) throws {
        let next = steps.isEmpty && quest == nil ? nil : Mission(title: title, steps: steps, quest: quest)
        try next?.validate(in: entities, cutscenes: cutscenes)
        restoreVisibility()
        mission = next
        hudFocus = HUDFocus()
        recordMissionStart()
    }

    public func setQuest(_ definition: QuestDefinition) throws {
        try setMission(title: definition.title, steps: definition.steps, quest: definition.quest)
    }

    func recordMissionStart() {
        if let player, mission != nil, mission?.start == nil { mission?.start = Spawn(player, camera) }
    }

    // Measure from the player's vertical axis, not from the third-person camera. This
    // lets a standing player reach objects at their feet and beside their head alike.
    private func distanceSquared(to target: D3, from player: CharacterController) -> Double {
        var delta = target - player.feet
        delta.y -= min(CharacterController.height, max(0, delta.y))
        return (delta * delta).sum()
    }

    /// Allow about a second of travel to prepare an interaction shot.
    /// Visibility and eligibility are still decided by inReach at interaction.
    func approachingCamera() -> Camera? {
        guard let step = mission?.current, let name = step.cutscene, let shot = cutscenes[name],
              let player, let target = worldEntity(step.target) else { return nil }
        let lead = step.radius + 4
        guard distanceSquared(to: target.position, from: player) <= lead * lead else { return nil }
        return sequenceCamera(shot, at: 0)
    }

    private func inReach(_ step: MissionStep, target: D3, player: CharacterController) -> Bool {
        guard distanceSquared(to: target, from: player) <= step.radius * step.radius else { return false }
        guard step.requiresSight == true else { return true }
        // Use the player's eye even when the shoulder camera can see around a
        // corner. A collider on the target or one of its children is reachable.
        let eye = player.feet + D3(0, 1.62, 0)
        var end = target
        if let hit = castSegment(from: eye, to: target) {
            var id: String? = hit.id
            while let current = id, current != step.target { id = entities[current]?.parent }
            guard id == step.target else { return false }
            end = hit.point
        }
        return terrain?.blocksSegment(from: eye, to: end) != true
    }

    public var missionStatus: MissionStatus? {
        guard let mission else { return nil }
        let step = mission.current
        let position = step.flatMap { worldEntity($0.target)?.position }
        let squared = position.flatMap { p in player.map { distanceSquared(to: p, from: $0) } }
        let eligible: Bool
        if playback == nil, let step, !step.automatic, let position, let player {
            eligible = inReach(step, target: position, player: player)
        } else { eligible = false }
        let dialogue = mission.status(inReach: eligible)
        let canInteract = eligible && dialogue?.choices.isEmpty != false
        return MissionStatus(title: mission.title, objective: step?.title ?? "Expedition complete",
                             completedCount: mission.completedCount, total: mission.finished ? mission.completedCount : mission.steps.count,
                             finished: mission.finished, automatic: step?.automatic ?? false, canInteract: canInteract,
                             position: position, distance: squared?.squareRoot(), elapsedTicks: mission.elapsedTicks,
                             target: step?.target, quest: dialogue)
    }

    func advanceMission() {
        guard mission?.finished == false else { return }
        mission?.elapsedTicks += 1
        if mission?.current?.automatic == true { _ = completeObjective(automatic: true) }
    }

    /// Consume exactly one interaction. Holding a button never skips a second objective.
    @discardableResult public func interact() -> Bool {
        if playback != nil { return skipCutscene() }
        let accepted = acceptLogicInteraction()
        return completeObjective(automatic: false) || accepted
    }

    func completeObjective(automatic: Bool, choice: String? = nil) -> Bool {
        guard let step = mission?.current, step.automatic == automatic, let player,
              let target = worldEntity(step.target), inReach(step, target: target.position, player: player)
        else { return false }
        if let state = step.state {
            guard var progress = mission?.progress, state.advance(&progress, choice: choice) else { return false }
            mission?.progress = progress
        }
        applyVisibility(step)
        if step.checkpoint { mission?.checkpoint = Spawn(player, camera) }
        mission?.completedCount += 1
        if let name = step.cutscene { beginPlayback(name) }
        return true
    }

    /// Travel rebinds mission-owned visibility to the destination in journal
    /// order, without playing a shot, running an interaction or granting items.
    func carryQuest(from previous: Mission, progress: QuestProgress) {
        guard let destination = mission else { return }
        mission?.progress = progress
        mission?.completedCount = previous.completedCount
        mission?.elapsedTicks = previous.elapsedTicks
        if previous.checkpoint != nil { mission?.checkpoint = destination.start }
        for visit in progress.history {
            if let step = destination.steps.first(where: { $0.state?.id == visit.state }) { applyVisibility(step) }
        }
    }

    private func applyVisibility(_ step: MissionStep) {
        func change(_ id: String, hidden: Bool) {
            if mission?.originals[id] == nil {
                mission?.originals[id] = entities[id]?.hidden.map { $0 ? .hidden : .visible } ?? .inherited
            }
            setVisibility(id, hidden: hidden)
        }
        if step.hide { change(step.target, hidden: true) }
        if let reveal = step.reveal { change(reveal, hidden: false) }
    }

    private func restoreVisibility() {
        guard let mission else { return }
        for (id, state) in mission.originals {
            setVisibility(id, hidden: state == .inherited ? nil : state == .hidden)
        }
    }

    /// Restore position and look direction without rolling back the clock or inventory.
    @discardableResult public func respawn() -> Bool {
        guard playback == nil, let spawn = mission?.checkpoint ?? mission?.start else { return false }
        camera.yaw = spawn.yaw
        camera.pitch = spawn.pitch
        setView(viewMode == .fly ? .thirdPerson : viewMode, at: spawn.feet)
        return true
    }

    /// Reset mission-owned state only. Physics, animation and the world clock continue.
    @discardableResult public func restartMission() -> Bool {
        guard playback == nil, let previous = mission else { return false }
        restoreVisibility()
        mission = Mission(title: previous.title, steps: previous.steps, quest: previous.quest)
        hudFocus = HUDFocus()
        mission?.start = previous.start
        if previous.start != nil { respawn() }
        return true
    }
}
