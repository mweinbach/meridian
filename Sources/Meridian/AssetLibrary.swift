import Foundation

/// A saved reference to one reusable Meridian entity. The entity and its
/// private assets remain ordinary scene data, even with the library offline.
public struct AssetLink: Codable, Equatable, Sendable {
    public let id: UUID
    public let source: String
    public let original: String
    public let revision: String
    public let dependencies: [String]
    var base: Entity
    let looks: [String: VisualMaterial]
    let installed: String

    var prefix: String { id.uuidString + "/" }
}

public struct AssetLinkReport: Encodable, Sendable {
    public enum State: String, Encodable, Sendable {
        case current, changed, missing, cycle, conflict, invalid
    }

    public let name: String
    public let id: UUID
    public let source, original, revision: String
    public let dependencies, overrides: [String]
    public let state: State
    public let detail: String?
}

/// Compute overrides from the saved source value, including fields explicitly
/// cleared in the instance. Rotation is one authored value in two representations.
private struct LibraryMerge<Value: Codable> {
    let local: [String: NSObject]
    let fields: [String]

    init(_ base: Value, _ current: Value) throws {
        let previous = try Self.properties(base)
        let local = try Self.properties(current)
        self.local = local
        var changes = Set(previous.keys).union(local.keys).filter { previous[$0] != local[$0] }
        let rotation = ["orientation", "pitch", "roll", "yaw"]
        if !changes.isDisjoint(with: rotation) { changes.formUnion(rotation) }
        fields = changes.sorted()
    }

    private static func properties(_ value: Value) throws -> [String: NSObject] {
        let data = try JSONEncoder().encode(value)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: NSObject] else {
            throw SceneError.invalidSnapshot
        }
        return object
    }

    func apply(to incoming: Value) throws -> Value {
        guard !fields.isEmpty else { return incoming }
        var properties = try Self.properties(incoming)
        for key in fields { properties[key] = local[key] }
        return try JSONDecoder().decode(Value.self, from: JSONSerialization.data(withJSONObject: properties))
    }
}

extension Game {
    /// Inspect a library without importing its files or changing either scene.
    public static func libraryEntities(source: String, assetRoot: URL) throws -> [String] {
        let library = try LibraryScene(source, root: assetRoot)
        return library.snapshot.entities.map(\.id).sorted()
    }

    /// Refresh and relink use the same transaction as the first link. Only
    /// explicit operations consult the authoring library. Open uses the cache.
    @discardableResult
    public func linkAsset(source: String, entity: String, as name: String, assetRoot: URL,
                          scene: URL? = nil) throws -> AssetLink {
        guard entities[name] == nil else {
            throw ModelingError("An entity named \(name) already exists. Choose a different instance name.")
        }
        return try installLink(source: source, original: entity, name: name, root: assetRoot, scene: scene)
    }

    @discardableResult
    public func refreshAsset(_ name: String, assetRoot: URL, scene: URL? = nil) throws -> AssetLink {
        guard let link = assetLinks[name] else { throw SceneError.missingAsset(name) }
        return try installLink(source: link.source, original: link.original, name: name, root: assetRoot, scene: scene)
    }

    @discardableResult
    public func relinkAsset(_ name: String, source: String, entity: String? = nil,
                            assetRoot: URL, scene: URL? = nil) throws -> AssetLink {
        guard let link = assetLinks[name] else { throw SceneError.missingAsset(name) }
        return try installLink(source: source, original: entity ?? link.original, name: name, root: assetRoot, scene: scene)
    }

    /// Every instance already owns its keys and its file revision. Keeping
    /// them and dropping provenance works even when the source is missing.
    public func makeAssetUnique(_ name: String) throws {
        guard assetLinks.removeValue(forKey: name) != nil else { throw SceneError.missingAsset(name) }
    }

    /// Studio renames by inserting the replacement before removing the old ID.
    package func moveAssetLink(from old: String, to name: String) {
        guard var link = assetLinks[old], entities[name] != nil, assetLinks[name] == nil else { return }
        link.base.id = name
        assetLinks[old] = nil
        assetLinks[name] = link
    }

    public func assetLinkStatus(_ name: String, assetRoot root: URL, scene: URL? = nil) throws -> AssetLinkReport {
        guard let link = assetLinks[name], let instance = entities[name] else { throw SceneError.missingAsset(name) }
        var overrides = try LibraryMerge(link.base, instance).fields
        for (key, base) in link.looks where assets.materials[key] != base {
            overrides.append("material/" + key)
        }
        func report(_ state: AssetLinkReport.State, _ detail: String? = nil) -> AssetLinkReport {
            AssetLinkReport(name: name, id: link.id, source: link.source, original: link.original,
                            revision: link.revision, dependencies: link.dependencies, overrides: overrides.sorted(),
                            state: state, detail: detail)
        }
        do {
            try verifyInstalled(link, root: root)
            let source = try LibraryScene(link.source, root: root, excluding: scene)
            let incoming = try LibrarySelection(source, entity: link.original, name: name, id: link.id)
            for (key, base) in link.looks where assets.materials[key] != base && incoming.resources.looks[key] == nil {
                return report(.conflict, "The source removed locally edited material \(key). Make Unique first.")
            }
            return report(incoming.revision == link.revision ? .current : .changed)
        } catch let issue as LibraryIssue {
            return report(issue.state, issue.description)
        } catch SceneError.missingAsset(let key) {
            return report(.missing, "A library dependency is missing: " + key)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return report(.missing, error.localizedDescription)
        } catch {
            return report(.invalid, String(describing: error))
        }
    }

    private func verifyInstalled(_ link: AssetLink, root: URL) throws {
        guard entities[link.base.id]?.mesh == link.base.mesh else {
            throw LibraryIssue(.conflict, "The local mesh assignment changed. Make Unique before editing geometry.")
        }
        let state = try snapshot(startingWith: playback)
        let current = LibraryResources(state, prefix: link.prefix)
        guard try current.digest(root: root) == link.installed else {
            throw LibraryIssue(.conflict, "Linked geometry or files were edited locally. Make Unique to keep your edits.")
        }
        let ownedMaterials = Set(assets.materials.keys.filter { $0.hasPrefix(link.prefix) })
        guard ownedMaterials == Set(link.looks.keys) else {
            throw LibraryIssue(.conflict, "The local material library changed names. Make Unique to keep that change.")
        }
    }

    private func installLink(source: String, original: String, name: String, root: URL, scene: URL?) throws -> AssetLink {
        let previous = assetLinks[name]
        if let previous { try verifyInstalled(previous, root: root) }
        let library = try LibraryScene(source, root: root, excluding: scene)
        let id = previous?.id ?? UUID()
        var selection = try LibrarySelection(library, entity: original, name: name, id: id)
        let base = selection.instance
        let looks = selection.resources.looks
        if let previous, let local = entities[name] {
            selection.instance = try LibraryMerge(previous.base, local).apply(to: base)
            for (key, prior) in previous.looks {
                guard let current = assets.materials[key], current != prior else { continue }
                guard let updated = looks[key] else {
                    throw LibraryIssue(.conflict, "The source removed locally edited material \(key). Make Unique first.")
                }
                selection.resources.looks[key] = try LibraryMerge(prior, current).apply(to: updated)
            }
            if selection.revision == previous.revision, source == previous.source, original == previous.original {
                return previous
            }
        }

        // Immutable file revisions keep checkpoints and the last on-disk
        // scene valid until a successful save. No library path is a write target.
        let cache = "LinkedAssets/" + id.uuidString + "/" + selection.fileRevision
        let directory = try SceneAsset.resolve(cache, root: root)
        let manager = FileManager.default
        var published = false
        let creating = !selection.resources.files.isEmpty && !manager.fileExists(atPath: directory.path)
        if creating {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        defer { if !published && creating { try? manager.removeItem(at: directory) } }
        try selection.resources.cache(from: library.root, to: directory, prefix: cache)
        var state = try snapshot(startingWith: playback)
        let link = try AssetLink(id: id, source: source, original: original, revision: selection.revision,
                                 dependencies: selection.dependencies, base: base, looks: looks,
                                 installed: selection.resources.digest(root: root))
        selection.resources.replace(in: &state, prefix: link.prefix)
        state.entities.removeAll { $0.id == name }
        state.entities.append(selection.instance)
        var links = assetLinks
        links[name] = link
        state.assetLinks = links
        // Normal scene restoration checks all consumers, including local
        // objects that use the linked asset. It installs only on success.
        try restore(state, root: root, reuseUnchangedFiles: true)
        published = true
        return link
    }
}

struct LibraryIssue: Error, CustomStringConvertible, LocalizedError {
    let state: AssetLinkReport.State
    let description: String
    var errorDescription: String? { description }
    init(_ state: AssetLinkReport.State, _ message: String) {
        self.state = state
        description = message
    }
}
