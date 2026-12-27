import Foundation

/// What a new sculpt is made from.
public enum SculptSource: Sendable {
    /// A shape of the scene, with its edits applied. Quads stay quads.
    case shape(String)
    /// A mesh asset or a primitive, welded.
    case mesh(String)
    /// One part of a model, or with nil all of them, each keeping its part number.
    case model(String, part: ModelPartReference? = nil)
    /// A copy of another sculpt: form, masks, groups and saved base.
    case sculpt(String)
    /// Polygons from anywhere else.
    case polygons(PolyMesh)
}

/// Sculpt states that a saved scene still in memory may name. A scene's JSON
/// holds only the content key of each sculpt, so undo in an editor and the
/// rollback of a failed edit find the surface here. States share pages, so a
/// long run of strokes costs what the strokes touched. The oldest are let go
/// when the estimate passes `budget`; a host that must return to an older
/// scene keeps `Game.sculpts` beside it and hands them back with `Game.keep`.
final class SculptShelf: @unchecked Sendable {
    static let shared = SculptShelf()
    /// Bytes of pages to keep, counted as each state's difference from the one shelved before it.
    var budget = 1 << 30
    private let lock = NSLock()
    private var states: [String: (sculpt: Sculpt, cost: Int)] = [:]
    private var order: [String] = []
    private var total = 0
    private var latest: Sculpt?

    private static func cost(_ sculpt: Sculpt, after other: Sculpt?) -> Int {
        var pages = 3 * sculpt.pageCount, faces = sculpt.groups.pages.count
        if let other, other.sharesDynamicLineage(with: sculpt) {
            pages = sculpt.vertices.replaced(since: other.vertices).count + sculpt.normals.replaced(since: other.normals).count
                + sculpt.base.replaced(since: other.base).count
            faces = sculpt.groups.replaced(since: other.groups).count
            if let a = sculpt.dynamic, let b = other.dynamic {
                faces += 6 * a.faces.replaced(since: b.faces).count
            }
        }
        return 256 * (16 * pages + 4 * faces) + 1024
    }

    func keep(_ sculpt: Sculpt, key: String) {
        lock.lock()
        defer { lock.unlock() }
        if states[key] != nil {
            order.removeAll { $0 == key }
            order.append(key)
            return
        }
        let cost = Self.cost(sculpt, after: latest)
        states[key] = (sculpt, cost)
        order.append(key)
        total += cost
        latest = sculpt
        while total > budget, order.count > 4 {
            total -= states.removeValue(forKey: order.removeFirst())?.cost ?? 0
        }
    }

    func find(_ key: String) -> Sculpt? {
        lock.lock()
        defer { lock.unlock() }
        return states[key]?.sculpt
    }
}

extension Assets {
    /// Put a sculpt under its name: the surface, its drawable mesh, and every shape that reads it.
    mutating func install(_ sculpt: Sculpt, as key: String) throws {
        var kept = sculpt
        SculptShelf.shared.keep(kept, key: kept.contentKey())
        sculpts[key] = kept
        meshes[key] = kept.mesh()
        if sculptPartMaterials[key] != nil { refreshPartMeshes(for: key) }
    }

    /// Read a sculpt's file while registering it as an asset.
    mutating func loadSculpt(_ url: URL, as key: String, path: String) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        if MultiresSculpt.isMultiresFile(data) {
            try loadMultires(data, as: key, path: path)
            return
        }
        multires[key] = nil
        do { try install(Sculpt(file: data), as: key) }
        catch let error as ModelingError { throw ModelingError("Sculpt \(key) (\(path)): \(error)") }
    }

    /// Content keys by name, as a saved scene records them. Nil without sculpts.
    mutating func sculptKeys() -> [String: String]? {
        guard !sculpts.isEmpty else { return nil }
        var keys: [String: String] = [:]
        for name in sculpts.keys { keys[name] = multires[name]?.contentKey() ?? sculpts[name]!.contentKey() }
        return keys
    }

    /// Bring every sculpt to the state a saved scene names. A sculpt just read
    /// from its file is right already unless the scene is a later state still in memory.
    mutating func restoreSculpts(_ keys: [String: String], fromFiles: Bool) throws {
        func corrupt(_ reason: String) -> SceneError { .invalidSnapshot(reason: "The saved scene is invalid: \(reason)") }
        let names = Set(files.filter { $0.value.kind == "sculpt" }.keys)
        guard Set(keys.keys).isSubset(of: names) else {
            throw corrupt("it names sculpt \(Set(keys.keys).subtracting(names).sorted()[0]), which is not among its assets")
        }
        for name in keys.keys.sorted() {
            let wanted = keys[name]!
            guard wanted.utf8.count == 32 else { throw corrupt("sculpt \(name) has a content key that is not 32 hexadecimal digits") }
            if multires[name]?.contentKey() == wanted || (multires[name] == nil && sculpts[name]?.contentKey() == wanted) { continue }
            if let state = MultiresShelf.shared.find(wanted) {
                try install(state, as: name)
                try rebuildDependants(of: name)
            } else if let state = SculptShelf.shared.find(wanted) {
                multires[name] = nil
                try install(state, as: name)
                try rebuildDependants(of: name)
            } else if !fromFiles {
                throw corrupt("sculpt \(name) was in state \(wanted), which is no longer in memory. Load the scene from its folder")
            }
        }
    }

    /// Take the landmarks and stroke counts a saved scene holds, once its sculpts are in place.
    mutating func restoreSculptNotes(_ notes: [String: SculptNotes]) throws {
        func corrupt(_ reason: String) -> SceneError { .invalidSnapshot(reason: "The saved scene is invalid: \(reason)") }
        for name in notes.keys.sorted() {
            guard let sculpt = sculpts[name] else { throw corrupt("it has notes for sculpt \(name), which is not among its sculpts") }
            do { try notes[name]!.validate(on: sculpt) } catch { throw corrupt("sculpt \(name): \(error)") }
        }
        sculptNotes = notes.filter { !$0.value.isEmpty }
    }
}

extension Game {
    /// Sculpts by name. Copies share storage with the scene's, so holding them costs little.
    public var sculpts: [String: Sculpt] { assets.sculpts }

    public func sculpt(_ name: String) -> Sculpt? { assets.sculpts[name] }

    /// Keep sculpt states findable by the scenes that name them. A host calls
    /// this with the sculpts it saved beside a scene before loading that scene
    /// from memory; see `SculptShelf`.
    public static func keep(sculpts: [String: Sculpt]) {
        for var sculpt in sculpts.values { SculptShelf.shared.keep(sculpt, key: sculpt.contentKey()) }
    }

    /// The surface a source names, before any subdivision.
    private func sculptStart(_ source: SculptSource, subdivide levels: Int) throws -> Sculpt {
        switch source {
        case .polygons(let mesh): return try Sculpt(mesh, subdivide: levels)
        case .shape(let name):
            guard let recipe = assets.shapes[name] else { throw ModelingError("No shape named \(name)") }
            guard recipe.kind != "hair" else { throw ModelingError("Shape \(name) is hair and has no surface to sculpt") }
            return try Sculpt(shapePolygons(name), subdivide: levels)
        case .mesh(let name):
            guard assets.grooms[name] == nil, let mesh = assets.meshes[name] else { throw ModelingError("No mesh named \(name)") }
            return try Sculpt(mesh).subdivided(levels: levels)
        case .model(let name, let part):
            guard let model = assets.models[name] else { throw ModelingError("No model named \(name)") }
            if let part {
                let index = try part.resolve(in: model, named: name)
                return try Sculpt(model.parts[index].mesh, part: 0).subdivided(levels: levels)
            }
            guard model.parts.count <= Int(UInt16.max) else { throw ModelingError("Model \(name) has more parts than a sculpt can number") }
            return try Sculpt.build(model.parts.enumerated().map { ($0.element.mesh, $0.offset) }).subdivided(levels: levels)
        case .sculpt(let name):
            guard let sculpt = assets.sculpts[name] else { throw ModelingError("No sculpt named \(name)") }
            return try sculpt.subdivided(levels: levels)
        }
    }

    /// How large a sculpt `createSculpt` would make from a source after
    /// `subdivide` levels, without making it: each level turns every face
    /// into one quad a corner and adds a vertex for every edge and face.
    public func sculptSize(from source: SculptSource, subdivide: Int = 0) throws -> (vertices: Int, faces: Int) {
        guard (0...6).contains(subdivide) else { throw ModelingError("subdivide must be 0...6 levels") }
        let start = try sculptStart(source, subdivide: 0)
        var vertices = start.vertexCount, faces = start.faceCount, corners = 0, open = 0
        if let d = start.dynamic {
            corners = 3 * faces
            for v in 0..<d.vertexSlotCount where d.vertexCorner[v] >= 0 && d.isBorder(v) { open += 1 }
        } else {
            let topology = start.topology
            for f in 0..<faces { corners += topology.faces[f].w < 0 ? 3 : 4 }
            for v in 0..<vertices where topology.isBorder(v) { open += 1 }
        }
        var edges = (corners + open) / 2
        for _ in 0..<subdivide {
            (vertices, faces, edges, corners) = (vertices + edges + faces, corners, 2 * edges + corners, 4 * corners)
        }
        return (vertices, faces)
    }

    /// Why `path` cannot hold a sculpt, or nil.
    func sculptPathFault(_ path: String, for name: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.contains(":"), !path.contains("\\"), !path.utf8.contains(0),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasSuffix(" ") && !$0.hasSuffix(".") }) else {
            return "The path \(path) must be relative to the project, with plain folder and file names"
        }
        guard path.lowercased().hasSuffix("." + Sculpt.fileExtension), parts.last!.count > Sculpt.fileExtension.count + 1 else {
            return "A sculpt is stored in a .\(Sculpt.fileExtension) file; \(path) is not one"
        }
        if let owner = assets.files.first(where: { $0.key != name && $0.value.path.caseInsensitiveCompare(path) == .orderedSame }) {
            return "The path \(path) already belongs to asset \(owner.key)"
        }
        return nil
    }

    /// Add a sculpt made from a shape, mesh, model or another sculpt, after
    /// `subdivide` levels of Catmull-Clark (0...6). `path` is where its file
    /// will be written, relative to the project and ending in `.sculpt`.
    /// The source stays as it is. Nothing changes on failure.
    @discardableResult
    public func createSculpt(_ name: String, from source: SculptSource, subdivide: Int = 0, path: String) throws -> Sculpt {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 160 else {
            throw ModelingError("A sculpt needs a name of 1...160 characters")
        }
        guard assets.meshes[name] == nil, assets.models[name] == nil, assets.textures[name] == nil, assets.sounds[name] == nil,
              assets.files[name] == nil, assets.shapes[name] == nil, assets.grooms[name] == nil, assets.probes[name] == nil else {
            throw ModelingError("An asset named \(name) already exists")
        }
        guard (0...6).contains(subdivide) else { throw ModelingError("subdivide must be 0...6 levels") }
        if let fault = sculptPathFault(path, for: name) { throw ModelingError(fault) }
        let sculpt = try sculptStart(source, subdivide: subdivide)
        let captured = try assets.capturedMaterials(for: source)
        var updated = assets
        try updated.install(sculpt, as: name)
        updated.files[name] = SceneAsset(kind: "sculpt", path: path)
        if let captured { updated.setSculptMaterials(captured.saved, live: captured.live, for: name) }
        // A copy of a sculpt keeps its landmarks, on the nearest points when subdividing renumbered it.
        if case .sculpt(let from) = source, let notes = assets.sculptNotes[from], !notes.landmarks.isEmpty {
            let kept = subdivide == 0 ? notes : notes.moved(from: assets.sculpts[from]!, to: sculpt)
            updated.sculptNotes[name] = SculptNotes(landmarks: kept.landmarks)
        }
        assets = updated
        return sculpt
    }

    /// Replace a sculpt's surface. Shapes that read it are rebuilt, and every
    /// collider and deformable made from it or from them is checked first, so
    /// nothing changes on failure.
    public func setSculpt(_ sculpt: Sculpt, named name: String) throws {
        guard var old = assets.sculpts[name] else { throw ModelingError("No sculpt named \(name)") }
        if var multi = assets.multires[name] {
            var next = sculpt
            guard next.contentKey() != old.contentKey() else {
                assets.sculpts[name] = next
                return
            }
            try multi.commit(next)
            try setMultires(multi, named: name)
            return
        }
        try setPlainSculpt(sculpt, named: name)
    }

    /// Explicit replacement for a conversion, snapshot restore or undo across a hierarchy boundary.
    package func setPlainSculpt(_ sculpt: Sculpt, named name: String) throws {
        guard var old = assets.sculpts[name] else { throw ModelingError("No sculpt named \(name)") }
        var next = sculpt
        guard assets.multires[name] != nil || next.contentKey() != old.contentKey() else {
            // The same surface: keep this copy, whose pages the caller's undo steps name.
            assets.sculpts[name] = next
            return
        }
        var updated = assets
        updated.multires[name] = nil
        try updated.install(next, as: name)
        // A rebuilt or topologically edited surface moves landmarks to the nearest points of the new one.
        if !old.sharesTopology(with: next), let notes = updated.sculptNotes[name] { updated.sculptNotes[name] = notes.moved(from: old, to: next) }
        try updated.rebuildDependants(of: name)
        try updated.prepareVibrations(in: entities, materials: physicalMaterials)
        let rebuilt = [name] + ShapeDependencies.dependants(of: name, in: updated.shapes)
        for id in entities.keys.sorted() where rebuilt.contains(entities[id]!.mesh) {
            try validateCollider(entities[id]!, in: entities, assets: updated)
        }
        try validateDeformables(using: rebuilt, assets: updated)
        try installShapes(updated, changed: name)
        for key in rebuilt {
            invalidateDeformations(using: key)
            refreshColliders(using: key)
        }
    }

    /// Change a sculpt in place: strokes, filters, mask and group edits, or a
    /// whole new surface. The scene takes the result when `body` returns, and
    /// keeps the old one when it throws. The state before stays alive only in
    /// the pages that changed, so a stroke on a large sculpt costs a stroke.
    @discardableResult
    public func editSculpt<Result>(_ name: String, _ body: (inout Sculpt) throws -> Result) throws -> Result {
        guard var sculpt = assets.sculpts[name] else { throw ModelingError("No sculpt named \(name)") }
        let result = try body(&sculpt)
        try setSculpt(sculpt, named: name)
        return result
    }

    /// Take a sculpt out of the scene. Refuses while a shape or an entity uses
    /// it, naming them. Its file is left on disk.
    public func removeSculpt(_ name: String) throws {
        guard assets.sculpts[name] != nil else { throw ModelingError("No sculpt named \(name)") }
        let readers = shapeDependants(of: name).filter { assets.shapes[$0]?.dependencies.contains(name) == true }, users = meshUsers(of: name)
        guard readers.isEmpty, users.isEmpty else {
            throw ModelingError("Sculpt \(name) is still used by "
                + [readers.isEmpty ? nil : "shapes " + readers.joined(separator: ", "),
                   users.isEmpty ? nil : "entities " + users.joined(separator: ", ")].compactMap { $0 }.joined(separator: " and "))
        }
        var updated = assets
        updated.sculpts[name] = nil
        updated.multires[name] = nil
        updated.sculptNotes[name] = nil
        updated.sculptCheckpoints[name] = nil
        updated.clearSculptMaterials(for: name)
        updated.meshes[name] = nil
        updated.files[name] = nil
        assets = updated
    }

    /// Write the file of every sculpt under `assetRoot`, skipping those whose
    /// file already holds this content. Returns the paths written, sorted.
    @discardableResult
    public func writeSculpts(assetRoot: URL) throws -> [String] {
        var written: [String] = []
        for name in assets.sculpts.keys.sorted() {
            guard let asset = assets.files[name], let key = sculptFileKey(name) else { continue }
            let url = try SceneAsset.resolve(asset.path, root: assetRoot)
            if let handle = try? FileHandle(forReadingFrom: url) {
                let header = (try? handle.read(upToCount: Sculpt.fileHeader)) ?? nil
                try? handle.close()
                if let header, Self.anySculptFileKey(header) == key { continue }
            }
            guard let bytes = sculptFileData(name) else { continue }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url, options: .atomic)
            written.append(asset.path)
        }
        return written
    }
}
