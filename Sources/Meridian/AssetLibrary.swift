import Foundation

/// A saved reference to one reusable Meridian instance. The entities and their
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
    var prefab: LibraryPrefab? = nil

    public var scope: LibraryScope { prefab?.scope ?? .entity }
    public var bindings: [String: String] { prefab?.bindings ?? [:] }
    public var members: [String: String] {
        var result = prefab?.children.mapValues(\.id) ?? [:]
        result[prefab?.root ?? original] = base.id
        return result
    }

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
    public let scope: LibraryScope
    public let members, bindings: [String: String]
    public let removedOverrides: [String]
}

/// Compute overrides from the saved source value, including fields explicitly
/// cleared in the instance. Rotation is one authored value in two representations.
struct LibraryMerge<Value: Codable> {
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

    public static func libraryCollections(source: String, assetRoot: URL) throws -> [String] {
        let library = try LibraryScene(source, root: assetRoot)
        return (library.snapshot.collections ?? []).map(\.name).sorted()
    }

    public func assetInstance(containing member: String) -> String? {
        if assetLinks[member] != nil { return member }
        return assetLinks.first { $0.value.prefab?.children.values.contains(where: { $0.id == member }) == true }?.key
    }

    /// Refresh and relink use the same transaction as the first link. Only
    /// explicit operations consult the authoring library. Open uses the cache.
    @discardableResult
    public func linkAsset(source: String, entity: String, as name: String, assetRoot: URL,
                          scene: URL? = nil, scope: LibraryScope = .hierarchy,
                          bindings: [String: String] = [:]) throws -> AssetLink {
        guard entities[name] == nil else {
            throw ModelingError("An entity named \(name) already exists. Choose a different instance name.")
        }
        return try installLink(source: source, original: entity, name: name, root: assetRoot, scene: scene,
                               scope: scope, bindings: bindings)
    }

    @discardableResult
    public func refreshAsset(_ name: String, assetRoot: URL, scene: URL? = nil,
                             discardRemoved: Set<String> = []) throws -> AssetLink {
        guard let link = assetLinks[name] else { throw SceneError.missingAsset(name) }
        return try installLink(source: link.source, original: link.original, name: name, root: assetRoot, scene: scene,
                               scope: link.scope, bindings: link.bindings, discardRemoved: discardRemoved)
    }

    @discardableResult
    public func relinkAsset(_ name: String, source: String, entity: String? = nil,
                            assetRoot: URL, scene: URL? = nil, bindings: [String: String]? = nil) throws -> AssetLink {
        guard let link = assetLinks[name] else { throw SceneError.missingAsset(name) }
        return try installLink(source: source, original: entity ?? link.original, name: name, root: assetRoot, scene: scene,
                               scope: link.scope, bindings: bindings ?? link.bindings)
    }

    /// Every instance already owns its keys and its file revision. Keeping
    /// them and dropping provenance works even when the source is missing.
    public func makeAssetUnique(_ name: String) throws {
        guard assetLinks.removeValue(forKey: name) != nil else { throw SceneError.missingAsset(name) }
    }

    /// Studio renames by inserting the replacement before removing the old ID.
    package func moveAssetLink(from old: String, to name: String) throws {
        guard entities[name] != nil, assetLinks[name] == nil else { return }
        for (handle, var link) in assetLinks where link.members.values.contains(old) || link.bindings.values.contains(old) {
            try link.renamed(old, to: name)
            assetLinks[handle] = nil
            assetLinks[old == handle ? name : handle] = link
        }
    }

    public func assetLinkStatus(_ name: String, assetRoot root: URL, scene: URL? = nil) throws -> AssetLinkReport {
        guard let link = assetLinks[name] else { throw SceneError.missingAsset(name) }
        var overrides = try link.overrides(in: entities)
        var removed = [String]()
        for (key, base) in link.looks where assets.materials[key] != base {
            overrides.append("material/" + key)
        }
        func report(_ state: AssetLinkReport.State, _ detail: String? = nil) -> AssetLinkReport {
            AssetLinkReport(name: name, id: link.id, source: link.source, original: link.original,
                            revision: link.revision, dependencies: link.dependencies, overrides: overrides.sorted(),
                            state: state, detail: detail, scope: link.scope, members: link.members,
                            bindings: link.bindings, removedOverrides: removed)
        }
        do {
            var state = try snapshot(startingWith: playback)
            try link.verifyInstalled(in: state, root: root)
            let source = try LibraryScene(link.source, root: root, excluding: scene)
            var incoming = try LibrarySelection(source, original: link.original, name: name, id: link.id,
                                                scope: link.scope, bindings: link.bindings, previous: link)
            removed = link.baselines.compactMap { key, prior in
                prior.id != name && incoming.instances[key] == nil && entities[prior.id] != prior ? key : nil
            }.sorted()
            try incoming.stage(over: link, in: &state)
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

    private func installLink(source: String, original: String, name: String, root: URL, scene: URL?,
                             scope: LibraryScope, bindings: [String: String], discardRemoved: Set<String> = []) throws -> AssetLink {
        let previous = assetLinks[name]
        var state = try snapshot(startingWith: playback)
        try previous?.verifyInstalled(in: state, root: root)
        let library = try LibraryScene(source, root: root, excluding: scene)
        let id = previous?.id ?? UUID()
        var selection = try LibrarySelection(library, original: original, name: name, id: id,
                                            scope: scope, bindings: bindings, previous: previous)
        let looks = selection.resources.looks
        try selection.stage(over: previous, in: &state, discardRemoved: discardRemoved)
        if let previous, selection.revision == previous.revision, source == previous.source,
           original == previous.original, bindings == previous.bindings {
            return previous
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
        let link = try AssetLink(id: id, source: source, original: original, revision: selection.revision,
                                 dependencies: selection.dependencies, base: selection.base, looks: looks,
                                 installed: selection.resources.digest(root: root), prefab: selection.prefab)
        selection.resources.replace(in: &state, prefix: link.prefix)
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
