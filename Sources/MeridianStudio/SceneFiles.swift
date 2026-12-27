#if os(macOS)
import AppKit
import Foundation
import Meridian
import SwiftUI
import UniformTypeIdentifiers

extension Editor {
    func confirmDiscard() -> Bool {
        focusViewport()
        finishGesture()
        guard dirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Save changes to “\(sceneName)”?"
        alert.informativeText = "If you don’t save, your edits will be lost."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Don’t Save")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if playing { togglePlay() }
            return save()
        case .alertThirdButtonReturn:
            recovery?.discard(for: self)
            return true
        default: return false
        }
    }

    func makeNew(_ template: Template) {
        guard !playing, confirmDiscard() else { return }
        do { try newScene(template) } catch { report(error) }
    }

    func openPanel() {
        guard !playing else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = true
        panel.title = "Open Meridian Scene or Project"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        prepareToOpen(url)
    }

    func cancelSceneLoad() {
        loadTask?.cancel()
        loadTask = nil
        loadingScene = nil
    }

    func prepareToOpen(_ url: URL) {
        cancelSceneLoad()
        loadingScene = url.lastPathComponent
        loadTask = Task { [weak self] in
            do {
                let scene = try GameProject.locate(url).scene
                let result = try await Game.prepareScene(at: scene)
                try Task.checkCancellation()
                guard let self else { return }
                self.loadTask = nil
                self.loadingScene = nil
                // The document may have changed while assets were decoding.
                guard !self.playing, self.confirmDiscard() else { return }
                self.install(result.game, url: scene, root: result.assetRoot, name: scene.deletingPathExtension().lastPathComponent,
                             selection: result.game.entities.keys.sorted().first.map(Selection.entity) ?? .world)
            } catch {
                if Task.isCancelled { return }
                self?.loadingScene = nil
                self?.loadTask = nil
                self?.report(error)
            }
        }
    }

    func open(_ input: URL) throws {
        let url = try GameProject.locate(input).scene
        let next = Game(terrain: false)
        let directory = try next.openScene(at: url)
        install(next, url: url, root: directory, name: url.deletingPathExtension().lastPathComponent,
                selection: next.entities.keys.sorted().first.map(Selection.entity) ?? .world)
    }

    @discardableResult func save(as newFile: Bool = false) -> Bool {
        guard !playing else { return false }
        focusViewport()
        finishGesture()
        var destination = document
        if destination == nil || newFile {
            let panel = NSSavePanel()
            panel.title = "Save Meridian Scene"
            panel.nameFieldStringValue = sceneName + ".json"
            panel.allowedContentTypes = [.json]
            guard panel.runModal() == .OK else { return false }
            destination = panel.url
        }
        guard let destination else { return false }
        do {
            try writeScene(to: destination)
            return true
        } catch { report(error); return false }
    }

    /// A level in Examples/ may already reference Examples/Textures from
    /// its project root. Preserve that base for saves and new imports.
    private func projectPrefix(for url: URL) -> String? {
        let folder = url.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL,
              !game.meridianAssets.isEmpty else { return nil }
        let prefix = folder.lastPathComponent + "/"
        return game.meridianAssets.values.allSatisfy { $0.path.hasPrefix(prefix) } ? prefix : nil
    }

    func writeScene(to destination: URL) throws {
        try withFreeCamera {
            if let project = try GameProject.locate(destination).project {
                try project.withExclusiveAccess { try commitScene(to: destination, project: project) }
            } else {
                try commitScene(to: destination, project: nil)
            }
        }
    }

    private func commitScene(to destination: URL, project: GameProject?) throws {
        guard destination.lastPathComponent != GameProject.filename else {
            throw StudioError.message("Choose a scene filename. The project manifest stores project settings.")
        }
        if destination.standardizedFileURL == document?.standardizedFileURL,
           let documentBytes, (try? Data(contentsOf: destination)) != documentBytes {
            throw StudioError.message("The scene changed on disk. Reload it or use Save As to keep both versions.")
        }
        let folder = project?.root ?? (projectPrefix(for: destination) == nil ? destination.deletingLastPathComponent() : root)
        let moving = folder.standardizedFileURL != root.standardizedFileURL
        var transfer = moving ? try paintTransfer(to: folder, project: project) : PaintDocumentTransfer()
        let oldPaths = game.meridianAssets.filter { transfer.maps[$0.key] != nil }.mapValues(\.path)
        if moving {
            try transfer.files.include(game, from: root, to: folder, for: .saveAs(paintMaps: transfer.maps))
        }
        game.relocatePaintMaps(transfer.maps)
        do {
            let data = try game.save(startingWith: opening)
            try transfer.files.copy {
                try game.writeSculpts(assetRoot: folder)
                try data.write(to: destination, options: .atomic)
            }
        } catch {
            game.relocatePaintMaps(oldPaths)
            throw error
        }
        if moving {
            game.relocateAssetRoots(to: folder)
            updateHistory { $0.followCopy(to: folder, assets: game.meridianAssets) }
            for open in paintBook.open {
                guard let path = transfer.folders[open.name] else { continue }
                open.folder = path
                open.root = folder
            }
        }
        didSave(destination, root: folder)
        savePaintCaches(missingOnly: moving)
    }

    func importPanel(kind: String = "mesh", motionOnly: Bool = false, assign: Bool = true,
                     relinkVideo: String? = nil, replace: Bool = false) {
        guard !playing else { return }
        let geometry = kind == "mesh"
        let panel = NSOpenPanel()
        let extensions = kind == "environment" ? ["hdr", "exr"] : kind == "audio" ? ["wav"] : motionOnly ? ["glb", "gltf"] : geometry ? ["obj", "glb", "gltf", "json"] : ["png", "ppm", "exr"]
        let types = kind == "video" ? ["mov", "mp4", "m4v"] : extensions
        panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
        panel.title = kind == "environment" ? "Import HDR or EXR panorama" : kind == "audio" ? "Import WAV audio" : motionOnly ? "Import animated glTF" : geometry ? "Import OBJ, glTF or groom" : "Import \(kind.uppercased()) map"
        if kind == "video" { panel.title = "Import MOV or MP4 footage" }
        if let relinkVideo { panel.title = (replace ? "Replace footage for " : "Relink original for ") + relinkVideo }
        guard panel.runModal() == .OK, let source = panel.url else { return }
        importAsset(source, kind: kind, motionOnly: motionOnly, assign: assign, relinkVideo: relinkVideo, replace: replace)
    }

    func importAsset(_ source: URL, kind: String, motionOnly: Bool = false, assign: Bool = true,
                     relinkVideo: String? = nil, replace: Bool = false) {
        guard !playing else { return }
        let geometry = kind == "mesh"
        let isGroom = geometry && source.lastPathComponent.lowercased().hasSuffix(".groom.json")
        let type = isGroom ? "groom" : geometry && source.pathExtension.lowercased() != "obj" ? "model" : kind
        let stem = source.deletingPathExtension().lastPathComponent
        let key = relinkVideo ?? name(stem, asset: true)
        do {
            let folder: String
            if let project = try? GameProject(opening: root) {
                let role = geometry ? "models" : kind == "environment" ? "environments" : (kind == "audio" ? "audio" : "textures")
                folder = try project.manifest.expand(kind == "video" ? "@video" : "@" + role)
            } else { folder = (document.flatMap { projectPrefix(for: $0) } ?? "") + "Assets" }
            let relative = folder + "/\(UUID().uuidString)/\(source.lastPathComponent)"
            let destination = try SceneAsset.resolve(relative, root: root)
            defer {
                // This UUID directory belongs to this import alone. A failed
                // decoder or rejected rig must not leave a copied asset tree.
                if game.meridianAssets[key]?.path != relative {
                    try? FileManager.default.removeItem(at: destination.deletingLastPathComponent())
                }
            }
            try SceneAsset.copy(from: source, to: destination)
            edit { game in
                if let relinkVideo {
                    try game.relinkVideo(relinkVideo, to: relative, root: root, allowReplacement: replace)
                } else {
                    let asset = kind == "video" ? try SceneAsset.video(path: relative, root: root)
                                                : SceneAsset(kind: type, path: relative)
                    try game.register(asset, as: key, assetRoot: root)
                }
                if motionOnly {
                    guard let model = game.model(key), !model.animations.isEmpty, !model.jointNames.isEmpty else {
                        throw StudioError.message("Choose a skinned glTF with at least one animation clip.")
                    }
                } else if geometry { try insert(mesh: key) }
                else if kind == "environment" { game.environment.skyLight = SkyLight(map: key) }
                else if assign, kind != "video", var item = entity {
                    switch type {
                    case "audio": item.audio = SoundEmitter(clip: key, startTick: game.tick)
                    case "texture": item.texture = key
                    case "normal": item.normalMap = key
                    default: item.orm = key
                    }
                    try game.upsert(item)
                }
            }
        } catch { report(error) }
    }

    func exportMesh(_ key: String) {
        guard let mesh = game.mesh(key) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = key + ".obj"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do { try mesh.exportOBJ().write(to: destination, atomically: true, encoding: .utf8) }
        catch { report(error) }
    }

    @available(macOS 26, *)
    func exportMovie(_ renderer: AppleRenderer, height: Int, fps: Int, fpsDenominator: Int = 1) {
        focusViewport()
        finishGesture()
        guard !playing, exportTask == nil, let sequence else { return }
        let panel = NSSavePanel()
        panel.title = "Export sequence"
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie]
        panel.nameFieldStringValue = sequenceName.replacingOccurrences(of: "/", with: "-") + ".mp4"
        let selection = MovieShutterSelection(fps: fps, fpsDenominator: fpsDenominator)
        let accessory = NSHostingView(rootView: MovieShutterControl(selection: selection))
        accessory.setFrameSize(accessory.fittingSize)
        panel.accessoryView = accessory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let name = sequenceName, source = game, exposure = exposure, shutter = selection.degrees
        let grade = Compositor.activeGrade(item: nil, shot: nil, environment: source.environment.grade)
        let view = DisplayTransform.selected(grade: grade)
        guard view.isSDR else {
            report(StudioError.message("Quick Export uses an SDR movie. Choose Render Queue for HDR or linear EXR."))
            return
        }
        let assetRoot = root
        exportProgress = 0
        exportTask = Task {
            defer { exportProgress = nil; exportTask = nil }
            do {
                let settings = try RenderSettings(width: height * 16 / 9, height: height,
                                                  scale: renderer.metalFX ? 0.75 : 1, exposure: exposure)
                try await AppleMovie.export(source, to: url, renderer: renderer, settings: settings,
                                            ticks: sequence.duration, fps: fps, fpsDenominator: fpsDenominator, shutter: shutter,
                                            transform: view, assetRoot: assetRoot) { tick, game in
                    if tick == 0 { try game.playCutscene(name) }
                    if tick.isMultiple(of: 12) { self.exportProgress = Double(tick) / Double(sequence.duration) }
                    return Input()
                }
            } catch is CancellationError {
                return
            } catch { report(error) }
        }
    }
}
#endif
