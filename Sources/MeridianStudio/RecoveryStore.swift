#if os(macOS)
import Darwin
import Foundation
import Meridian

/// A session owns one slot until Save or explicit discard. A second Studio
/// process may only offer the slot once its owner has exited.
final class RecoverySlot: Sendable {
    let folder: URL
    private let lock: FileHandle

    private init(_ folder: URL) throws {
        self.folder = folder
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw POSIXError(.ENOENT) }
        lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(.EBUSY) }
    }

    static func create(in directory: URL) throws -> RecoverySlot {
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try RecoverySlot(folder)
    }

    static func available(in directory: URL) throws -> [RecoverySlot] {
        let files = FileManager.default
        guard files.fileExists(atPath: directory.path) else { return [] }
        let entries = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        return entries.compactMap { url -> RecoverySlot? in
            guard UUID(uuidString: url.lastPathComponent) != nil, let slot = try? RecoverySlot(url) else { return nil }
            guard files.fileExists(atPath: slot.index.path) else {
                // Killed before the first publication, or after a clean save.
                try? files.removeItem(at: url)
                return nil
            }
            return slot
        }.sorted { lhs, rhs in
            let key = URLResourceKey.contentModificationDateKey
            return ((try? lhs.index.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast)
                > ((try? rhs.index.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast)
        }
    }

    /// The only commit point. An interrupted generation never displaces the last complete one.
    var index: URL { folder.appendingPathComponent("current.json") }
    var original: URL { folder.appendingPathComponent("original.json") }
    func generation(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString, isDirectory: true) }

    struct Record: Codable, Sendable {
        let id: UUID
        let date: Date
        let name: String
        let document: URL?
        let opening: CutscenePlayback?
        /// Nil for a temporary workspace. Its imports travel with the recovery image.
        let project: URL?
        let sculptKeys: [String: String]
    }

    func read() throws -> Record {
        try JSONDecoder().decode(Record.self, from: Data(contentsOf: index))
    }

    func discard() throws {
        if FileManager.default.fileExists(atPath: index.path) { try FileManager.default.removeItem(at: index) }
        try FileManager.default.removeItem(at: folder)
    }

    struct Image: Sendable {
        let record: Record
        let original: Data?
        let encode: @Sendable () throws -> Data
        let root: URL
        let files: [String: SceneAsset]
        let sculpts: [String: Sculpt]
        let multires: [String: MultiresSculpt]
    }

    /// The old generation remains readable until the editor publishes this
    /// one. Encode and write only changed sculpts, sharing unchanged files.
    @concurrent private func prepare(_ image: Image) async throws {
        let files = FileManager.default
        let record = image.record, previous = try? read()
        let next = generation(record.id), assets = next.appendingPathComponent("Assets", isDirectory: true)
        try Task.checkCancellation()
        try files.createDirectory(at: assets, withIntermediateDirectories: true)
        if let base = image.original, !files.fileExists(atPath: original.path) {
            try base.write(to: original, options: .atomic)
        }
        try image.encode().write(to: next.appendingPathComponent("scene.json"))
        // Paint layers and their masks can exist before a flattened texture is
        // registered in the scene. Only an untitled document needs private copies.
        if record.project == nil {
            let textures = image.root.appendingPathComponent("@textures", isDirectory: true)
            if files.fileExists(atPath: textures.path) {
                try files.copyItem(at: textures, to: assets.appendingPathComponent("@textures", isDirectory: true))
            }
        }
        for (key, asset) in image.files {
            try Task.checkCancellation()
            guard asset.kind == "sculpt" || record.project == nil else { continue }
            let target = try SceneAsset.resolve(asset.path, root: assets)
            if asset.kind == "sculpt" {
                try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let previous, let digest = record.sculptKeys[asset.path], previous.sculptKeys[asset.path] == digest,
                   let old = try? SceneAsset.resolve(asset.path, root: generation(previous.id).appendingPathComponent("Assets")),
                   (try? files.linkItem(at: old, to: target)) != nil { continue }
                guard let bytes = image.multires[key]?.fileData() ?? image.sculpts[key]?.fileData() else {
                    throw SceneError.missingAsset(key)
                }
                try bytes.write(to: target, options: .withoutOverwriting)
            } else {
                try SceneAsset.copy(from: SceneAsset.resolve(asset.path, root: image.root), to: target)
            }
        }
    }

    @MainActor func write(_ image: Image) async throws {
        do {
            try await prepare(image)
            // Publish on the same actor as Save, explicit discard and scene switches.
            try Task.checkCancellation()
            try JSONEncoder().encode(image.record).write(to: index, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: generation(image.record.id))
            throw error
        }
        await prune(keeping: image.record)
    }

    /// Also collect partial generations left by a process killed during prepare.
    @concurrent private func prune(keeping record: Record) async {
        guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for item in items {
            if let id = UUID(uuidString: item.lastPathComponent), id != record.id {
                try? FileManager.default.removeItem(at: item)
            }
        }
    }
}
#endif
