import Foundation
#if os(macOS)
import AppKit
import Meridian
import SwiftUI

private let usage = "Usage: meridian-studio [--version] [--project FOLDER | --scene PATH.json | --new] [--world | --mission | --director | --sculpt | --select NAME [--pose BONE]] [--smoke PATH.png [--sequence NAME | --physics] [--ticks N] [--probe U,V]] [--raytrace [--samples N]] [--metalfx]"

private struct Options {
    var scene: URL?
    var smoke: URL?
    var world = false
    var physics = false
    var mission = false
    var director = false
    var sequence: String?
    var ticks: Int?
    var probe: V2?
    var sculpt = false
    var selection: String?
    var pose: String?
    var raytrace = false
    var samples: Int?
    var metalFX = false

    init() throws {
        var fresh = false
        var args = CommandLine.arguments.dropFirst().makeIterator()
        while let flag = args.next() {
            switch flag {
            case "--scene", "--project", "--smoke":
                guard let path = args.next(), !path.isEmpty else { throw StudioError.message(usage) }
                let url = URL(fileURLWithPath: path)
                if flag == "--smoke" { smoke = url }
                else if scene == nil { scene = url }
                else { throw StudioError.message(usage) }
            case "--new": fresh = true
            case "--world": world = true
            case "--physics": physics = true
            case "--mission": mission = true
            case "--director": director = true
            case "--sequence":
                guard let name = args.next(), !name.isEmpty else { throw StudioError.message(usage) }
                sequence = name
                director = true
            case "--ticks":
                guard let text = args.next(), let n = Int(text), n >= 0 else { throw StudioError.message(usage) }
                ticks = n
            case "--probe":
                guard let pair = args.next()?.split(separator:",",omittingEmptySubsequences:false), pair.count == 2,
                      let u = Float(pair[0]), let v = Float(pair[1]), (0...1).contains(u), (0...1).contains(v)
                else { throw StudioError.message("Use --probe U,V with two normalized screen coordinates.") }
                probe = V2(u,v)
            case "--sculpt": sculpt = true
            case "--select":
                guard let name = args.next(), !name.isEmpty else { throw StudioError.message(usage) }
                selection = name
            case "--pose":
                guard let name = args.next(), !name.isEmpty else { throw StudioError.message(usage) }
                pose = name
            case "--raytrace": raytrace = true
            case "--samples":
                guard let text = args.next(), let n = Int(text), ViewportRenderSettings.sampleRange.contains(n) else {
                    throw StudioError.message("Use --samples N with an integer in \(ViewportRenderSettings.sampleRange).")
                }
                samples = n
            case "--metalfx": metalFX = true
            case "--version": print("meridian-studio \(MeridianVersion.current)"); exit(EXIT_SUCCESS)
            case "--help", "-h": print(usage); exit(EXIT_SUCCESS)
            default: throw StudioError.message(usage)
            }
        }
        if [world, mission, director, sculpt, selection != nil].filter({ $0 }).count > 1 { throw StudioError.message(usage) }
        if pose != nil && selection == nil { throw StudioError.message(usage) }
        if samples != nil && !raytrace { throw StudioError.message(usage) }
        let capturing = sequence != nil || physics
        if capturing && smoke == nil || (probe != nil || ticks != nil) && !capturing ||
            physics && (mission || director || sculpt) {
            throw StudioError.message(usage)
        }
        if physics && (ticks ?? 0) > 216_000 {
            throw StudioError.message("Physics preview supports at most 216,000 ticks.")
        }
        if fresh && scene != nil { throw StudioError.message(usage) }
        if !fresh && scene == nil && !sculpt {
            // Finder launches the packaged editor with an unrelated working
            // directory. Look beside dist first, then at the CLI workspace.
            let folder = Bundle.main.bundleURL.deletingLastPathComponent()
            var locations = [URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)]
            if folder.lastPathComponent == "dist" { locations.insert(folder.deletingLastPathComponent(), at: 0) }
            for url in locations {
                if let project = try? GameProject.linked(in: url) {
                    scene = project.root
                    break
                }
            }
        }
    }
}

private func fail(_ error: Error) -> Never {
    let reason = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    FileHandle.standardError.write(Data("meridian-studio: \(reason)\n".utf8))
    exit(EXIT_FAILURE)
}

@MainActor private final class StudioHost: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private let options: Options
    private let renderer: AppleRenderer
    private let editor: Editor
    private let window: NSWindow
    private let agentConnections = AgentConnectionsWindow()
    private var keyMonitor: Any?
    private var closed = false

    init(_ options: Options) throws {
        self.options = options
        renderer = try AppleRenderer(metalFX: options.metalFX)
        if options.smoke != nil {
            editor = try Editor(url: options.scene, audioEnabled: false)
        } else {
            editor = try SceneRecovery().launch(url: options.scene, decide: SceneRecovery.prompt)
            let support = URL.applicationSupportDirectory.appendingPathComponent("Meridian Studio/Render Queue", isDirectory: true)
            editor.renders.restore(from: support)
        }
        if options.world || (options.physics && options.selection == nil) {
            editor.showingMission = false
            editor.choose(.world)
        }
        if options.mission { editor.showMission() }
        if options.director { editor.toggleDirector() }
        if let name = options.sequence {
            guard let shot = editor.game.cutscenes[name] else { throw StudioError.message("Unknown sequence: \(name)") }
            guard (options.ticks ?? 0) < shot.duration else { throw StudioError.message("Tick must be inside the sequence.") }
            editor.sequenceName = name
        }
        // A recovered document can differ from the scene targeted by CLI tools.
        if options.sculpt && !editor.dirty {
            guard editor.game.terrainEnabled else { throw StudioError.message("Sculpt requires a landscape scene.") }
            editor.activate(.sculpt)
        }
        if let name = options.selection, !editor.dirty {
            guard editor.game.entities[name] != nil else { throw StudioError.message("Unknown object: \(name)") }
            editor.showingMission = false
            editor.choose(.entity(name))
            editor.activate(.select)
            if let bone = options.pose {
                editor.enterPoseMode()
                guard editor.posed != nil, editor.presentedRig()?[bone] != nil else { throw StudioError.message("\(name) has no bone \(bone)") }
                editor.frameBones()
                editor.clickBone(bone, mode: .replace)
                editor.activate(.rotate)
            }
        }
        if options.metalFX { editor.renderScale = 0.75 }
        if options.raytrace {
            let count = options.samples ?? (options.smoke == nil ? 64 : ViewportRenderSettings.defaultSmokeSamples)
            editor.viewportRender = ViewportRenderSettings(mode: .pathTrace, samples: count)
        }
        let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let width = min(1470, max(1060, visible.width - 70))
        let height = min(925, max(640, visible.height - 82))
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        editor.window = window
        window.isDocumentEdited = editor.dirty
        window.title = "\(editor.sceneName) — Meridian Studio"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 1060, height: 640)
        window.appearance = NSAppearance(named: .darkAqua)
        window.delegate = self
        let hosting = NSHostingView(rootView: Workspace(editor: editor, renderer: renderer))
        hosting.sizingOptions = []
        hosting.frame = frame
        window.contentView = hosting
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenus()
        window.center()
        if let url = options.smoke {
            window.contentView?.layoutSubtreeIfNeeded()
            if options.raytrace { editor.viewport?.setDisplayPaused(true) }
            Task { [weak self] in
                do {
                    try await Task.sleep(for:.milliseconds(650))
                    guard let self else { return }
                    if options.physics {
                        guard let stage = editor.viewport else { throw StudioError.message("Missing preview viewport.") }
                        try stage.preparePhysicsCapture(ticks: options.ticks ?? 0, probe: options.probe)
                        print("Physics · tick \(editor.game.tick)")
                        await Task.yield()
                        window.contentView?.layoutSubtreeIfNeeded()
                    } else if options.sequence != nil {
                        let tick = options.ticks ?? 0
                        editor.previewSequence(at:tick,paused:true)
                        await editor.sequenceSeek?.value
                        guard editor.game.playback?.tick == tick, editor.game.playback?.paused == true,
                              editor.message == nil else {
                            throw StudioError.message(editor.message ?? "Could not prepare the requested preview.")
                        }
                        await Task.yield()
                        window.contentView?.layoutSubtreeIfNeeded()
                        if let uv = options.probe {
                            guard let view = editor.viewport else { throw StudioError.message("Missing preview viewport.") }
                            view.inspectWater(at:uv*V2(Float(view.bounds.width),Float(view.bounds.height)))
                            guard let reading = view.waterReading else { throw StudioError.message("No surface at the requested point.") }
                            print(reading.text)
                        }
                    }
                    try await capture(url)
                    let label = options.raytrace && !editor.playing
                        ? "Metal path tracing · \(editor.viewportRender.samples) spp"
                        : renderer.name
                    print("Meridian Studio · \(label) · \(url.path)")
                    NSApp.terminate(nil)
                } catch { fail(error) }
            }
        } else {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                let mods = event.modifierFlags.intersection([.command, .option, .control])
                if event.keyCode == 99 && mods.isEmpty && !event.isARepeat {
                    self.editor.toggleCommandPalette()
                    return nil
                }
                return event
            }
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            DispatchQueue.main.async { [weak self] in self?.editor.focusViewport() }
        }
    }

    private func capture(_ url: URL) async throws {
        guard let content = window.contentView else { throw StudioError.message("No editor window.") }
        guard let stage = editor.viewport, !stage.bounds.isEmpty else {
            throw StudioError.message("Editor viewport failed to lay out.")
        }
        let frame = try stage.renderCapture()
        await Task.yield()
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
        guard let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
            throw StudioError.message("Could not allocate the editor capture.")
        }
        if options.sculpt { stage.previewBrush() }
        content.cacheDisplay(in: content.bounds, to: bitmap)
        try stage.composite(in: content, bitmap: bitmap, prepared:frame)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw StudioError.message("Could not encode editor PNG.")
        }
        try png.write(to: url, options: .atomic)
    }

    func windowDidResignKey(_ notification: Notification) { editor.viewport?.releaseKeys() }
    func windowDidBecomeKey(_ notification: Notification) { editor.invalidate() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { editor.confirmDiscard() }
    func windowWillClose(_ notification: Notification) { closed = true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        closed || editor.confirmDiscard() ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        editor.cancelSceneLoad()
        editor.cancelSequenceSeek()
        editor.exportTask?.cancel()
        editor.textureGraphWindow.close()
        editor.geometryGraphWindow.close()
        editor.viewport?.stop()
        if FileManager.default.fileExists(atPath: editor.staging.path) {
            try? FileManager.default.removeItem(at: editor.staging)
        }
    }

    private func installMenus() {
        let root = NSMenu()
        func submenu(_ name: String) -> NSMenu {
            let item = NSMenuItem()
            let menu = NSMenu(title: name)
            root.addItem(item)
            item.submenu = menu
            return menu
        }
        func item(_ parent: NSMenu, _ name: String, _ key: String, _ action: Selector, shift: Bool = false,
                  option: Bool = false, tag: Int = 0) {
            let command = parent.addItem(withTitle: name, action: action, keyEquivalent: key)
            if shift { command.keyEquivalentModifierMask = [.shift, .command] }
            if option { command.keyEquivalentModifierMask = key.isEmpty ? [] : [.option, .command] }
            command.target = self
            command.tag = tag
        }
        let app = submenu("Meridian Studio")
        item(app, "Connect Agents…", "", #selector(connectAgents))
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Meridian Studio", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Meridian Studio", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = submenu("File")
        for template in Editor.Template.allCases {
            let key = template == .blank ? "n" : ""
            let entry = file.addItem(withTitle: "New \(template.rawValue)", action: #selector(makeNew(_:)), keyEquivalent: key)
            entry.representedObject = template.rawValue
            entry.target = self
        }
        item(file, "Open Scene or Project…", "o", #selector(openScene))
        item(file, "Reload Scene from Disk", "r", #selector(reloadScene), shift: true)
        item(file, "Save", "s", #selector(saveScene))
        item(file, "Save As…", "s", #selector(saveAs), shift: true)
        file.addItem(.separator())
        item(file, "Import OBJ / glTF…", "i", #selector(importModel))
        item(file, "Import WAV…", "i", #selector(importAudio), shift: true)
        editor.materialStudio.menu.install(in: file, editor: editor)
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = submenu("Edit")
        item(edit, "Undo", "z", #selector(undo))
        item(edit, "Redo", "z", #selector(redo), shift: true)
        item(edit, "Undo History…", "z", #selector(history), option: true)
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        item(edit, "Duplicate", "d", #selector(duplicate))
        item(edit, "Group", "g", #selector(group))
        item(edit, "Unparent, Keep Transform", "p", #selector(unparent), option: true)
        let select = submenu("Select")
        item(select, "Deselect All", "a", #selector(selectNone), shift: true)
        item(select, "Invert Selection", "i", #selector(invertSelection))
        select.items.last?.keyEquivalentModifierMask = [.control, .command]
        select.addItem(.separator())
        item(select, "Select Children", "", #selector(selectChildren))
        item(select, "Select Hierarchy", "", #selector(selectHierarchy))
        select.addItem(.separator())
        let arrange = NSMenu(title: "Align & Distribute")
        for axis in 0..<3 {
            for (i, edge) in AlignEdge.allCases.enumerated() {
                item(arrange, "Align \(["X", "Y", "Z"][axis]) · \(edge.rawValue)", "", #selector(align(_:)), tag: axis * 4 + i)
            }
            arrange.addItem(.separator())
        }
        for axis in 0..<3 { item(arrange, "Distribute along \(["X", "Y", "Z"][axis])", "", #selector(distribute(_:)), tag: axis) }
        select.addItem(withTitle: "Align & Distribute", action: nil, keyEquivalent: "").submenu = arrange
        item(select, "Cursor to Selection", "", #selector(cursorToSelection))
        item(edit, "Frame Selection", "f", #selector(frameSelection))
        item(edit, "Add Selection to Mission", "m", #selector(addObjective), shift: true)
        item(edit, "Sequences", "k", #selector(director), shift: true)
        item(edit, "Timeline", "t", #selector(timeline), shift: true)
        item(edit, "Texture Graph…", "g", #selector(textureGraph), option: true)
        item(edit, "Render Queue…", "r", #selector(renderQueue), option: true)
        item(edit, "Look Through Camera", "c", #selector(lookThroughCamera), option: true)
        item(edit, "Lock Camera to View", "", #selector(lockCameraToView))
        item(edit, "Shots", "", #selector(shotList))
        item(edit, "Edit", "", #selector(editPanel))
        item(edit, "Play / Stop", "\r", #selector(play))
        let view = submenu("View")
        item(view, "Command Palette…", "k", #selector(commandPalette))
        view.addItem(.separator())
        item(view, "Quad-View", "q", #selector(quadView))
        view.items.last?.keyEquivalentModifierMask = [.control, .option]
        item(view, "Asset Browser", "b", #selector(assetBrowser), option: true)
        view.addItem(.separator())
        item(view, "New Collection", "", #selector(newCollection))
        item(view, "Move to Collection…", "", #selector(moveToCollection))
        let workspace = submenu("Workspace")
        for preset in WorkspacePreset.allCases {
            let entry = workspace.addItem(withTitle: preset.title, action: #selector(selectWorkspacePreset(_:)), keyEquivalent: "")
            entry.representedObject = preset.rawValue
            entry.target = self
        }
        NSApp.mainMenu = root
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(play): return editor.loadingScene == nil
        case #selector(renderQueue), #selector(connectAgents): return true
        case #selector(textureGraph): return !editor.playing
        case #selector(reloadScene): return !editor.playing && editor.document != nil && editor.loadingScene == nil
        case #selector(undo): return editor.textureGraphWindow.isKey ? (editor.textureGraphWindow.state?.canUndo == true) : editor.canUndo
        case #selector(redo): return editor.textureGraphWindow.isKey ? (editor.textureGraphWindow.state?.canRedo == true) : editor.canRedo
        case #selector(saveScene): return editor.textureGraphWindow.isKey ? true : !editor.playing
        case #selector(addObjective): return !editor.playing && editor.entity != nil
        case #selector(duplicate): return editor.textureGraphWindow.isKey ? !(editor.textureGraphWindow.state?.selection.isEmpty ?? true) : (!editor.playing && editor.selection != .world)
        case #selector(frameSelection): return editor.textureGraphWindow.isKey ? true : (!editor.playing && editor.selection != .world)
        case #selector(history): return !editor.playing && !editor.history.isEmpty
        case #selector(group), #selector(cursorToSelection): return !editor.playing && editor.canTransform
        case #selector(align(_:)), #selector(distribute(_:)): return !editor.playing && editor.picked.count > 1
        case #selector(assetBrowser):
            menuItem.state = editor.showingAssetBrowser ? .on : .off
            return !editor.playing
        case #selector(commandPalette):
            return true
        case #selector(quadView):
            menuItem.state = editor.quadView ? .on : .off
            return !editor.playing
        case #selector(selectWorkspacePreset(_:)):
            if let raw = menuItem.representedObject as? String, let preset = WorkspacePreset(rawValue: raw) {
                menuItem.state = editor.activeWorkspacePreset == preset ? .on : .off
            }
            return !editor.playing
        case #selector(newCollection): return !editor.playing
        case #selector(moveToCollection): return !editor.playing && !editor.selectedIDs.isEmpty
        default: return !editor.playing
        }
    }
    @objc private func makeNew(_ sender: NSMenuItem) {
        if let key = sender.representedObject as? String, let template = Editor.Template(rawValue: key) { editor.makeNew(template) }
    }
    @objc private func connectAgents() { agentConnections.show() }
    @objc private func openScene() { editor.openPanel() }
    @objc private func reloadScene() {
        if let url = editor.document { editor.prepareToOpen(url) }
    }
    @objc private func saveScene() {
        if editor.textureGraphWindow.isKey, let graph = editor.textureGraphWindow.state { graph.saveGraph() }
        else { editor.save() }
    }
    @objc private func saveAs() { editor.save(as: true) }
    @objc private func importModel() { editor.importPanel() }
    @objc private func importAudio() { editor.importPanel(kind: "audio", assign: false) }
    @objc private func director() { editor.toggleDirector() }
    @objc private func timeline() { editor.toggleTimeline() }
    @objc private func textureGraph() { editor.openTextureGraph() }
    @objc private func renderQueue() { editor.showingRenders = true }
    @objc private func lookThroughCamera() { editor.toggleLookThrough() }
    @objc private func lockCameraToView() { editor.shots.lockToView.toggle() }
    @objc private func shotList() { editor.shots.showingShots.toggle() }
    @objc private func editPanel() { editor.shots.showingEdit.toggle() }
    @objc private func undo() {
        if editor.textureGraphWindow.isKey, let graph = editor.textureGraphWindow.state { graph.undo() }
        else { editor.undo() }
    }
    @objc private func redo() {
        if editor.textureGraphWindow.isKey, let graph = editor.textureGraphWindow.state { graph.redo() }
        else { editor.redo() }
    }
    @objc private func duplicate() {
        if editor.textureGraphWindow.isKey, let graph = editor.textureGraphWindow.state { graph.duplicateSelection() }
        else { editor.duplicate() }
    }
    @objc private func history() { editor.showingHistory = true }
    @objc private func group() { editor.groupSelection() }
    @objc private func unparent() { editor.unparentSelection() }
    @objc private func selectNone() { editor.selectNone() }
    @objc private func invertSelection() { editor.invertSelection() }
    @objc private func selectChildren() { editor.selectChildren() }
    @objc private func selectHierarchy() { editor.selectHierarchy() }
    @objc private func cursorToSelection() { editor.cursorToSelection() }
    @objc private func align(_ sender: NSMenuItem) { editor.align(axis: sender.tag / 4, to: AlignEdge.allCases[sender.tag % 4]) }
    @objc private func distribute(_ sender: NSMenuItem) { editor.distribute(axis: sender.tag) }
    @objc private func frameSelection() {
        if editor.textureGraphWindow.isKey, let graph = editor.textureGraphWindow.state { graph.fitView(in: graph.lastCanvasSize) }
        else { editor.focus() }
    }
    @objc private func addObjective() {
        editor.focusViewport()
        if let id = editor.entity?.id { editor.addObjective(id) }
    }
    @objc private func play() { editor.togglePlay() }
    @objc private func commandPalette() { editor.toggleCommandPalette() }
    @objc private func quadView() { editor.toggleQuadView() }
    @objc private func selectWorkspacePreset(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let preset = WorkspacePreset(rawValue: raw) {
            editor.applyWorkspacePreset(preset)
        }
    }
    @objc private func assetBrowser() { editor.toggleAssetBrowser() }
    @objc private func newCollection() { editor.createCollection(entities: editor.selectedIDs) }
    @objc private func moveToCollection() { editor.showingMoveToCollection = true }
}

@main @MainActor private struct StudioApp {
    static func main() {
        do {
            let options = try Options()
            let app = NSApplication.shared
            app.setActivationPolicy(options.smoke == nil ? .regular : .accessory)
            let host = try StudioHost(options)
            app.delegate = host
            withExtendedLifetime(host) { app.run() }
        } catch { fail(error) }
    }
}
#else
@main private struct StudioApp {
    static func main() {
        FileHandle.standardError.write(Data("For SDL3 Studio on Linux or Windows, run swift run --package-path Desktop meridian-studio-desktop from the repository root.\n".utf8))
        exit(EXIT_FAILURE)
    }
}
#endif
