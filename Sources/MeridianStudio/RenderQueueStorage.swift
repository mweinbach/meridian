#if os(macOS)
import Foundation
import Meridian

/// The small index is replaced atomically at queue transitions. The potentially
/// large scene is written only once, before publishing its row. Restoring the
/// queue never opens a document, loads assets or starts a render.
struct RenderQueueStorage: Sendable {
    struct Row: Codable {
        let id: UUID
        let item: RenderJobItem
        let base: URL
        let snapshot: Snapshot
        let status: RenderEntry.Status
        let frame, frames, written, skipped: Int
        let renderSeconds: Double

        @MainActor init(_ entry: RenderEntry, snapshot: Snapshot) {
            id = entry.id
            item = entry.plan.item
            base = entry.base
            self.snapshot = snapshot
            status = entry.status
            frame = entry.frame
            frames = entry.frames
            written = entry.written
            skipped = entry.skipped
            renderSeconds = entry.renderSeconds
        }
    }

    private struct Index: Codable {
        let version: Int
        let rows: [Row]
    }

    struct Snapshot: Codable, Sendable {
        let assetRoot: URL
        let assetKey: String
        let sceneKey: String
    }

    let directory: URL
    private var index: URL { directory.appendingPathComponent("queue.json") }
    private func folder(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }

    func read() throws -> [Row] {
        guard FileManager.default.fileExists(atPath: index.path) else { return [] }
        let saved = try JSONDecoder().decode(Index.self, from: Data(contentsOf: index))
        guard saved.version == 1 else { throw RenderJobError("Unsupported render queue version \(saved.version)") }
        return saved.rows
    }

    @MainActor func write(_ entries: [RenderEntry]) throws {
        let rows = try entries.map { entry in
            guard let snapshot = entry.snapshot else { throw RenderJobError("Missing queued scene for \(entry.plan.name)") }
            return Row(entry, snapshot: snapshot)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(Index(version: 1, rows: rows)).write(to: index, options: .atomic)
    }

    /// Save unpublished sculpts and assets from Studio's temporary project.
    /// Large project assets stay in place and must still match on retry.
    @MainActor func capture(_ entry: RenderEntry, game: Game, root: URL, copyAssets: Bool) throws -> Snapshot {
        let folder = folder(entry.id)
        let assets = folder.appendingPathComponent("Assets", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let data = try game.renderSnapshot()
            try data.write(to: folder.appendingPathComponent("scene.json"), options: .atomic)
            try game.writeSculpts(assetRoot: assets)
            if copyAssets {
                for asset in game.meridianAssets.values where asset.kind != "sculpt" {
                    try SceneAsset.copy(from: SceneAsset.resolve(asset.path, root: root),
                                        to: SceneAsset.resolve(asset.path, root: assets))
                }
            }
            return Snapshot(assetRoot: copyAssets ? assets : root,
                            assetKey: try game.renderAssetKey(entry.plan, base: entry.base),
                            sceneKey: RenderDigest.of(data))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    func remove(_ id: UUID) throws {
        let url = folder(id)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    @concurrent func restore(_ snapshot: Snapshot, id: UUID, plan: RenderJobPlan, base: URL) async throws -> sending Game {
        let folder = folder(id)
        let data = try Data(contentsOf: folder.appendingPathComponent("scene.json"))
        guard RenderDigest.of(data) == snapshot.sceneKey else { throw RenderJobError("The queued scene is damaged.") }
        let scene = Game(terrain: false)
        try scene.restoreRenderSnapshot(data, root: snapshot.assetRoot, overlay: folder.appendingPathComponent("Assets"))
        guard try scene.renderAssetKey(plan, base: base) == snapshot.assetKey else {
            throw RenderJobError("Assets changed after queueing. Restore the original files or queue a new shot.")
        }
        return scene
    }
}
#endif
