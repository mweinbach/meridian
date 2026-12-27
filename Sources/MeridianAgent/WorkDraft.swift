import Foundation
import Meridian

extension AgentSession {
    func workOperation(_ op: String, _ args: Arguments) throws -> any Encodable {
        guard let project = link?.project ?? pendingProject?.project else {
            throw Fault("Link a project before coordinating work.", code: "noProject")
        }
        let store = WorkStore(project: project, scene: link?.scene ?? project.manifest.entryScene)
        switch op {
        case "workBoard": return try store.read().view(scene: store.scene, task: args.optionalString("task"))
        case "planWork": return try store.plan(args)
        case "claimWork": return try store.claim(args)
        case "stageWork": return try store.withDraft(args) { try stage(store, $0, args) }
        case "reviewWork": return try store.withDraft(args) { try review(store, $0, args) }
        case "mergeWork": return try store.withDraft(args) { try merge(store, $0, args) }
        case "releaseWork": return try store.release(args)
        default: throw Fault("Unknown work operation")
        }
    }

    private func stage(_ store: WorkStore, _ item: WorkItem, _ a: Arguments) throws -> WorkItem {
        try item.check(a)
        guard let previous = item.draft else { throw Fault("Claim the task before staging") }
        let submit = try a.bool("submit", default: false)
        let priorScript = try store.path(previous, "commands.jsonl")
        let script = try a.optionalString("script")
        guard script == nil || a.fields["commands"] == nil else { throw Fault("Provide commands or script, not both") }
        // Submitting an already reviewed version must not regenerate any files
        // or pick up external edits to a source asset between review and submit.
        if submit && script == nil && a.fields["commands"] == nil && !item.changedPaths.isEmpty {
            return try store.update { board -> WorkItem in
                let i = try board.index(item.task)
                try board.tasks[i].check(a)
                let note = try a.optionalString("note") ?? board.tasks[i].note
                board.tasks[i].status = .submitted
                board.tasks[i].expiresAt = nil
                board.tasks[i].note = note
                board.tasks[i].revision += 1
                return board.tasks[i]
            }
        }
        var commands: [(line: Int, command: JSON)] = []
        if try a.bool("append", default: false) || (script == nil && a.fields["commands"] == nil),
           FileManager.default.fileExists(atPath: priorScript.path) {
            commands = try readScript(priorScript)
        }
        if let script { commands += try readScript(scriptURL(script)) }
        if a.fields["commands"] != nil {
            commands += try a.array("commands").enumerated().map { ($0.offset + 1, $0.element) }
        }
        guard !commands.isEmpty else { throw Fault("Supply one or more scene or art commands") }

        let next = UUID(), base = try Data(contentsOf: store.path(previous, "base.scene.json"))
        var published = false
        defer { if !published { store.discard(next) } }
        let child = try AgentSession(workspace: workspace)
        if let link, base == link.disk, try game.save() == link.saved { child.game = try game.fork() }
        else { try child.game.load(base, assetRoot: store.project.root) }
        let checkout = try ProjectLink(store.project, scene: store.scene, disk: base, game: child.game)
        child.link = checkout
        let original = checkout.saved, originalAssets = child.game.meridianAssets
        try store.checkpoint(next, base: base)
        let folder = try store.path(next, "files")
        child.draftFiles = folder
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var recipe = Data()
        // A draft may author assets and scene records. Simulation, file
        // publication, nested work operations and host code are kept out.
        let allowed: Set<String> = ["view", "avatar", "locomotion", "sculpt", "replaceTerrainEdits", "placeStreet", "terrainHabitat", "camera", "environment", "environmentPreset", "shape", "shapeEdits", "asset",
            "quest",
            "put", "trigger", "cutscene", "animate", "footsteps", "constraint", "clone", "reparent", "remove",
            "mission", "assert", "importAsset", "writeMesh", "writeGroom", "growGroom", "groomStrokes", "groomPreview", "generateMaterial", "generateTexture", "bakeDetail", "generateHairAtlas", "paintTexture",
            "bakeORM", "exportModel", "refineModel", "generateMesh", "physics", "physicalMaterial", "bakeBasinBed",
            "sceneLoop", "track", "trackKey", "retimeTrack", "bakeTrack", "convertTrack",
            "inspectMesh", "repairMesh", "decimateMesh", "unwrapMesh", "booleanMesh", "retopologizeMesh", "retopologyTarget", "retopologyInfo", "remeshMesh", "transferAttributes",
            "paintSurface", "paintStrokes", "paintInfo", "flattenPaint",
            "generateForm", "formNodes", "sweepMesh", "scatter", "generateGrowth", "curveEdit", "importSVG", "fontInfo",
            "poseClip", "poseStack", "jointKey", "capturePose", "convertClip", "importBVH", "bakePose", "mirrorClip", "editClip", "faceMap", "faceTake",
            "removePoseBake", "poseTake", "editPoseStrip", "setConstraintInverse", "switchSpace", "setDriver", "removeDriver",
            "propHandoff", "removePropHandoff",
            "controlRig", "controlKey", "removeControlKey",
            "setCollection", "removeCollection", "setHUD",
            "shapeRename", "shapeRemove", "shapeDependencies", "shapeModifiers", "geometryEdit", "geometryInfo",
            "sketchEdit", "sketchInfo",
            "bodyJoint", "coupling", "ragdoll",
            "skeleton", "editSkeleton", "bind", "weights", "editWeights", "shapeKey",
            "clothBody", "rope", "softBody", "deformablePins",
            "fractureMesh", "fractureEntity", "setCellFracture", "clearCellFracture", "setForceField", "clearForceField",
            "setSmokeVolume", "clearSmokeVolume", "setSmokeEmitter", "clearSmokeEmitter",
            "setParticleSystem", "clearParticleSystem", "burstParticles",
            "setAreaLight", "clearAreaLight",
            "generateTrack", "generateClip", "generateTravel", "generateEnvironment", "captureEnvironment",
            "setGrade", "clearGrade", "gradeReport", "inspectLUT"]
        for (i, entry) in commands.enumerated() {
            do {
                let (name, args) = try child.scriptCommand(entry.command, line: entry.line, script: true)
                guard allowed.contains(name) || Catalog.sculptCommands[name] != nil else { throw Fault("\(name) is unavailable in an authoring draft") }
                if name == "bakeORM" || name == "exportModel" || name == "refineModel" {
                    guard args.fields["registerAs"] != nil else { throw Fault("Specify registerAs for a staged export") }
                }
                _ = try child.perform(name, args)
                recipe.append(try encoder.encode(entry.command))
                recipe.append(10)
            } catch {
                let reason = (error as? Fault)?.message ?? String(describing: error)
                throw Fault("Task \(item.task), command \(i + 1) on line \(entry.line) failed. \(reason)", code: "commandFailed")
            }
        }
        try child.stageSculpts(in: folder, project: store.project.root)
        let candidate = try child.game.save()
        // Measure edits against the engine's normalized snapshot, then apply
        // only those edits to the actual checkout. Explicit nulls and omitted
        // defaults in an adopted level are not concurrent changes.
        let patch = try ScenePatch(base: original, proposal: candidate, current: base)
        try patch.checkScopes(item.scopes)
        guard !patch.changes.isEmpty else { throw Fault("The draft has no scene changes") }
        let paths = try store.stagedFiles(child.game.meridianAssets, original: originalAssets, in: folder)
        let staged = try base == original ? candidate : patch.merged
        try staged.write(to: store.path(next, "candidate.scene.json"), options: .atomic)
        try recipe.write(to: store.path(next, "commands.jsonl"), options: .atomic)
        let result = try store.update { board -> WorkItem in
            let i = try board.index(item.task)
            var ticket = board.tasks[i]
            try ticket.check(a)
            ticket.draft = next
            ticket.revision += 1
            ticket.note = try a.optionalString("note") ?? ticket.note
            ticket.changedPaths = patch.changes.map(\.path)
            ticket.files = paths
            if submit {
                ticket.status = .submitted
                ticket.expiresAt = nil
            }
            board.tasks[i] = ticket
            return ticket
        }
        published = true
        store.discard(previous)
        return result
    }

    private struct WorkReview: Encodable {
        struct Row: Encodable {
            let path, action: String
            let before, current, after: JSON?
        }
        let item: WorkItem
        let conflicts: [String]
        let changes: [Row]
        let nextOffset: Int?
        let preview: FrameMetrics?
    }

    private func review(_ store: WorkStore, _ item: WorkItem, _ a: Arguments) throws -> WorkReview {
        let draft = try store.inspect(item)
        let details = try a.bool("details", default: false)
        let offset = try a.integer("offset", default: 0), limit = try a.integer("limit", default: 40)
        guard offset >= 0 && (1...500).contains(limit) else { throw Fault("Use a nonnegative offset and a limit of 1...500") }
        let rows = draft.patch.changes.dropFirst(offset).prefix(limit).map {
            WorkReview.Row(path: $0.path, action: $0.action, before: details ? $0.before : nil,
                           current: details ? $0.current : nil, after: details ? $0.after : nil)
        }
        var frame: FrameMetrics?
        if try a.bool("preview", default: false) {
            let preview = try AgentSession(workspace: workspace)
            preview.onRender = onRender
            let bytes = try draft.load(into: preview.game, assetRoot: store.project.root)
            if let png = try a.optionalString("png") {
                let path = try store.project.manifest.expand(png)
                guard !item.files.contains(path), !preview.game.meridianAssets.values.contains(where: { $0.path == path }) else {
                    throw Fault("Choose a preview path distinct from the scene assets.", code: "mergeConflict")
                }
            }
            preview.link = try ProjectLink(store.project, scene: store.scene, disk: bytes, game: preview.game)
            let result = try preview.perform("render", a)
            frame = result as? FrameMetrics
        }
        let next = offset + rows.count
        return WorkReview(item: item, conflicts: draft.conflicts, changes: rows,
                          nextOffset: next < draft.patch.changes.count ? next : nil, preview: frame)
    }

    private func merge(_ store: WorkStore, _ item: WorkItem, _ a: Arguments) throws -> WorkItem {
        try item.check(a, workerRequired: false)
        guard item.status == .submitted else { throw Fault("Submit the draft before merging", code: "notSubmitted") }
        if let link, try game.save() != link.saved {
            throw Fault("Save or reload the editor session before integrating agent work.", code: "unsavedChanges")
        }
        // Concurrent merges would each decode the same geometry, lose the
        // scene comparison and repeat. Queue them separately from the project
        // lock so claims, staging and editor saves can continue during validation.
        return try GameProject.withDirectoryLock(store.project.resolve(".meridian")) {
            try integrate(item, store: store, args: a)
        }
    }

    private func integrate(_ item: WorkItem, store: WorkStore, args a: Arguments) throws -> WorkItem {
        let board = try store.read()
        try board.tasks[board.index(item.task)].check(a, workerRequired: false)
        guard board.waiting(item).isEmpty else { throw Fault("Merge prerequisite work first", code: "workBusy") }
        let sceneURL = try store.project.resolve(store.scene)
        // A direct save during validation gives the patch a new live base.
        for _ in 0..<8 {
            let draft = try store.inspect(item)
            guard draft.conflicts.isEmpty else {
                throw Fault("Conflict with newer work at " + draft.conflicts.prefix(12).joined(separator: ", "), code: "mergeConflict")
            }
            let next = Game(terrain: false)
            let bytes = try draft.load(into: next, assetRoot: store.project.root)
            let refreshed = try ProjectLink(store.project, scene: store.scene, disk: bytes, game: next)
            let result = try store.update { board -> WorkItem? in
                let i = try board.index(item.task)
                var ticket = board.tasks[i]
                try ticket.check(a, workerRequired: false)
                guard ticket.status == .submitted && ticket.draft == item.draft else { throw Fault("Draft changed during review") }
                guard board.waiting(ticket).isEmpty else { throw Fault("Merge prerequisite work first", code: "workBusy") }
                guard try Data(contentsOf: sceneURL) == draft.live else { return nil }
                try store.publish(ticket.files, from: draft.folder, scene: bytes, to: sceneURL)
                ticket.status = .merged
                ticket.revision += 1
                ticket.draft = nil
                board.tasks[i] = ticket
                return ticket
            }
            guard let result else { continue }
            game = next
            link = refreshed
            clearSceneHistory()
            store.discard(item.draft)
            return result
        }
        throw Fault("Concurrent edits continued during integration. The proposal is still available.", code: "sceneConflict")
    }
}

extension WorkStore {
    // Reading a draft does not block another worker from handing it back.
    // If its files disappeared during a read, report the superseding revision.
    func withDraft<T>(_ args: Arguments, _ body: (WorkItem) throws -> T) throws -> T {
        let snapshot = try item(args)
        do { return try body(snapshot) }
        catch {
            if let current = try? item(args) { try current.checkRevision(snapshot.revision) }
            throw error
        }
    }

    struct Review {
        let folder: URL, live: Data
        let patch: ScenePatch
        let conflicts: [String]

        func load(into game: Game, assetRoot: URL) throws -> Data {
            let bytes = try patch.merged
            do {
                try game.load(bytes, assetRoot: assetRoot, overlay: folder)
            } catch let error as SceneError {
                throw Fault("The combined scene is invalid. Check references against the saved level. \(error)", code: "mergeConflict")
            }
            // A material worker and a placement worker can merge in either
            // order. Publish the resolved mass of any affected instances.
            return game.physicalMaterials.isEmpty && !game.meridianAssets.values.contains(where: { $0.physicalMaterial != nil })
                ? bytes : try game.save()
        }
    }

    func inspect(_ item: WorkItem) throws -> Review {
        guard let id = item.draft, !item.changedPaths.isEmpty else { throw Fault("No staged revision for \(item.task)") }
        let base = try Data(contentsOf: path(id, "base.scene.json"))
        let proposed = try Data(contentsOf: path(id, "candidate.scene.json"))
        let current = try Data(contentsOf: project.resolve(scene))
        let patch = try ScenePatch(base: base, proposal: proposed, current: current)
        try patch.checkScopes(item.scopes)
        let folder = try path(id, "files")
        let files = FileManager.default
        var conflicts = patch.conflicts
        for path in item.files {
            let src = try SceneAsset.resolve(path, root: folder), dest = try project.resolve(path)
            if !files.fileExists(atPath: src.path) ||
                (files.fileExists(atPath: dest.path) && !path.hasSuffix(".sculpt") && !files.contentsEqual(atPath: src.path, andPath: dest.path)) {
                conflicts.append("file:" + path)
            }
        }
        return Review(folder: folder, live: current, patch: patch, conflicts: conflicts)
    }

    /// The overlay must contain exactly the files that will be published.
    /// Otherwise an intermediate output can shadow an unrelated live asset
    /// during review and validation, then disappear when the draft is removed.
    func stagedFiles(_ assets: [String: SceneAsset], original: [String: SceneAsset], in dir: URL) throws -> [String] {
        let manager = FileManager.default
        let outputs = Set(try manager.subpathsOfDirectory(atPath: dir.path))
        guard !outputs.isEmpty else { return [] }
        let roots = ["models", "textures", "audio", "environments"].compactMap { project.manifest.folders[$0] }
        var result = Set<String>(), unchanged = Set<String>()
        for (key, asset) in assets where outputs.contains(asset.path) {
            guard original[key] != asset || asset.kind == "sculpt" else {
                unchanged.insert(asset.path)
                continue
            }
            let src = try SceneAsset.resolve(asset.path, root: dir)
            guard roots.contains(where: { asset.path.hasPrefix($0 + "/") }) else {
                throw Fault("Draft assets must use a configured art or sound folder: \(asset.path)", code: "outsideScope")
            }
            result.insert(asset.path)
            let prefix = String(asset.path.dropLast(src.lastPathComponent.count))
            if asset.kind == "model" {
                for path in try SceneAsset.dependencies(of: src) { result.insert(prefix + path) }
            }
            if src.lastPathComponent == "color.png", outputs.contains(prefix + "material.json") {
                result.insert(prefix + "material.json")
            }
            // A paint document, its cache and stored layers travel with the maps flattenPaint registered.
            if outputs.contains(prefix + "paint.json") { result.formUnion(outputs.filter { $0.hasPrefix(prefix + "paint.") || ($0.hasPrefix(prefix + "layers/") && $0.hasSuffix(".tiles")) }) }
            // A float map from generateTexture keeps the PNG written beside it.
            let sibling = String(asset.path.dropLast(3)) + "png"
            if asset.path.hasSuffix(".exr"), outputs.contains(sibling), outputs.contains(prefix + "material.json") { result.insert(sibling) }
        }
        for path in outputs.subtracting(result) {
            let url = try SceneAsset.resolve(path, root: dir)
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            if unchanged.contains(path), !manager.contentsEqual(atPath: url.path, andPath: try project.resolve(path).path) {
                throw Fault("File changed at \(path). Register the new version at a different path.", code: "mergeConflict")
            }
            try manager.removeItem(at: url)
        }
        return result.sorted()
    }

    func publish(_ paths: [String], from root: URL, scene: Data, to url: URL) throws {
        let manager = FileManager.default
        var created: [URL] = [], replaced: [(URL, Data)] = []
        do {
            for path in paths {
                let source = try SceneAsset.resolve(path, root: root)
                let target = try project.resolve(path)
                if manager.fileExists(atPath: target.path) {
                    guard manager.contentsEqual(atPath: source.path, andPath: target.path) else {
                        // A sculpt is edited under its own path; the scene names the state, which is where a conflict shows.
                        guard path.hasSuffix(".sculpt") else { throw Fault("File changed at \(path)", code: "mergeConflict") }
                        replaced.append((target, try Data(contentsOf: target)))
                        try Data(contentsOf: source).write(to: target, options: .atomic)
                        continue
                    }
                } else {
                    try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try manager.copyItem(at: source, to: target)
                    created.append(target)
                }
            }
            try scene.write(to: url, options: .atomic)
        } catch {
            for path in created { try? manager.removeItem(at: path) }
            for (target, bytes) in replaced { try? bytes.write(to: target, options: .atomic) }
            throw error
        }
    }
}
