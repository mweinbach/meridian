#if os(macOS)
import Foundation
import Meridian

/// The scene names flattened maps, but a document can also exist without any
/// registered maps. Discover these on disk, including closed documents.
struct PaintDocumentTransfer {
    private(set) var folders: [String: String] = [:]
    private(set) var maps: [String: String] = [:]
    private var files: [(source: URL, target: URL)] = []

    mutating func include(_ document: SurfacePaint, from folder: String, root: URL,
                          to destination: String, in target: URL, assets: [String: SceneAsset]) throws {
        try document.validate()
        let name = document.name
        folders[name] = destination
        var paths = Set(document.allLayers.flatMap { [$0.pixels, $0.mask?.pixels] }.compactMap { $0 })
        for map in Game.paintMapKinds.keys {
            let file = map + ".png", key = name + "/" + map
            let path = folder + "/" + file
            if assets[key]?.path == path { maps[key] = destination + "/" + file }
            else if !FileManager.default.fileExists(atPath: try SceneAsset.resolve(path, root: root).path) { continue }
            paths.insert(file)
        }
        // Only named inputs travel with the document. The replay cache is disposable.
        for file in paths.sorted() + ["paint.json"] {
            let source = try SceneAsset.resolve(folder + "/" + file, root: root)
            let output = try SceneAsset.resolve(destination + "/" + file, root: target)
            guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw SceneError.invalidAsset(source.path)
            }
            if FileManager.default.fileExists(atPath: output.path) {
                guard FileManager.default.contentsEqual(atPath: source.path, andPath: output.path) else {
                    throw StudioError.message("A different \(output.path) already exists. Choose another destination.")
                }
            } else {
                files.append((source, output))
            }
        }
    }

    /// Publish the document after its tiles. If the scene fails to save, remove
    /// only files created by this transfer, never a pre-existing destination.
    func copy(_ save: () throws -> Void) throws {
        var copied: [URL] = []
        do {
            for (source, target) in files {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: source, to: target)
                copied.append(target)
            }
            try save()
        } catch {
            for file in copied.reversed() { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }
}

extension Editor {
    func paintTransfer(to destination: URL, project: GameProject?) throws -> PaintDocumentTransfer {
        let base = try project?.manifest.expand("@textures") ?? "@textures"
        var transfer = PaintDocumentTransfer()
        let assets = game.meridianAssets
        for name in try listedPaintDocuments() {
            guard let folder = try? paintFolder(name) else { continue }
            let file = try SceneAsset.resolve(folder + "/paint.json", root: root)
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            let document = try SurfacePaint.decode(data)
            guard name == document.name else { throw StudioError.message("Unexpected document name in \(file.path)") }
            guard game.mesh(document.source) != nil || game.model(document.source) != nil else { continue }
            let copy = try SceneAsset.resolve(base + "/" + name + "/paint.json", root: destination)
            guard copy.resolvingSymlinksInPath() != file.resolvingSymlinksInPath() else {
                throw StudioError.message("The two projects share \(file.path). Choose an independent texture folder.")
            }
            try transfer.include(document, from: folder, root: root, to: base + "/" + name, in: destination, assets: assets)
        }
        for open in paintBook.open {
            guard transfer.folders[open.name] != nil, open.stroke == nil,
                  readPaintFile(open.folder + "/paint.json", root: root) == open.bytes else {
                throw StudioError.message("Finish painting or reload \(open.name) before saving a copy.")
            }
        }
        return transfer
    }
}
#endif
