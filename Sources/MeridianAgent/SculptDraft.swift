import Foundation
import Meridian

extension Catalog {
    /// Sculpt operations that can return a picture.
    static let sculptMedia = Set(sculptCommands.filter { $0.value.fields["preview"] != nil || $0.key == "sculptCompare" }.keys)
}

extension AgentSession {
    /// Write into a draft's folder the file of each sculpt that is new or no
    /// longer what the project's file holds. A sculpt keeps its path while it
    /// is edited, so its asset record does not show the change; the content
    /// key the scene saves for it does.
    func stageSculpts(in folder: URL, project: URL) throws {
        for name in game.sculpts.keys.sorted() {
            guard let asset = game.meridianAssets[name], var sculpt = game.sculpt(name) else { continue }
            let key = sculpt.contentKey()
            if let handle = try? FileHandle(forReadingFrom: SceneAsset.resolve(asset.path, root: project)) {
                let header = (try? handle.read(upToCount: Sculpt.fileHeader)) ?? nil
                try? handle.close()
                if let header, Sculpt.fileKey(header) == key { continue }
            }
            let url = try SceneAsset.resolve(asset.path, root: folder)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try sculpt.encodeFile().write(to: url, options: .atomic)
        }
    }
}
