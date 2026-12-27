import Foundation

/// Supply a writable player-data directory. Neither a scene URL nor the
/// destination of a portable build is treated as a save file.
public struct QuestSlots: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    func url(for slot: String, in quest: Quest) throws -> URL {
        guard !slot.isEmpty, slot.utf8.count <= 48, slot.utf8.allSatisfy({
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }) else {
            throw SceneError.invalidSnapshot(reason: "Slot names use 1...48 lowercase letters, digits, - or _")
        }
        return try SceneAsset.resolve(".meridian-saves/\(quest.project)/\(slot).json", root: root)
    }

    private struct Record: Codable {
        let format: Int
        let project: String
        let version: Int
        let slot: String
        let scene: Game.Snapshot
    }

    /// Capture the same simulation state as a scene save, including fixed-step
    /// replay, checkpoint, consumed items and the current cutscene playhead.
    public func save(_ slot: String, from game: Game) throws {
        guard let quest = game.mission?.quest else { throw noQuest }
        let file = try url(for: slot, in: quest)
        let record = try Record(format: 1, project: quest.project, version: quest.version, slot: slot,
                                scene: game.snapshot(startingWith: game.playback))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(record)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    /// Open the authored level first. A damaged or mismatched save never
    /// replaces it. Keep the host's clean markLevelStart for Play Again.
    public func load(_ slot: String, into game: Game) throws {
        guard let definition = game.mission?.questDefinition else { throw noQuest }
        let file = try url(for: slot, in: definition.quest)
        let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: file))
        guard record.format == 1, record.slot == slot, record.project == definition.quest.project,
              record.version == definition.quest.version, record.scene.mission?.questDefinition == definition
        else { throw SceneError.invalidSnapshot(reason: "Save slot \(slot) does not match this project, version or authored quest") }
        try game.restore(record.scene, root: nil)
    }

    private var noQuest: SceneError { .invalidSnapshot(reason: "Open a project-bound quest before using player slots") }
}

extension Game {
    /// Explicit travel between sets in the same story. The destination owns
    /// geometry, spawn and actor bindings. Choices, time and items follow the
    /// player. Normal load stays a faithful scene/undo operation.
    public func loadContinuingQuest(_ scene: Data, assetRoot: URL? = nil) throws {
        struct Destination: Decodable {
            let mission: Mission?
            let player: CharacterController?
        }
        let destination = try JSONDecoder().decode(Destination.self, from: scene)
        guard let previous = mission, let quest = previous.quest, let progress = previous.progress,
              let next = destination.mission, next.quest == quest, next.completedCount == 0,
              destination.player != nil, playback == nil, replay == nil,
              next.steps.count == previous.steps.count,
              next.steps.allSatisfy({ step in
                  guard let state = step.state else { return false }
                  return previous.steps.contains { $0.state == state && $0.checkpoint == step.checkpoint }
              }) else {
            throw SceneError.invalidSnapshot(reason: "Travel needs a fresh player scene with the same project, version, states and checkpoints")
        }
        if let assetRoot { try load(scene, assetRoot: assetRoot) }
        else { try load(scene) }
        carryQuest(from: previous, progress: progress)
    }
}
