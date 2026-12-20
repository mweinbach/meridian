#if os(macOS)
import AppKit
import Foundation
import Meridian
import SwiftUI

/// One searchable action exposed inside the Studio Command Palette.
struct CommandPaletteItem: Identifiable, Sendable {
    let id: String
    let title: String
    let category: String
    let keywords: [String]
    let shortcutLabel: String?
    let isEnabled: Bool
    let action: @MainActor @Sendable () -> Void

    init(id: String, title: String, category: String, keywords: [String] = [],
         shortcutLabel: String? = nil, isEnabled: Bool = true,
         action: @escaping @MainActor @Sendable () -> Void = {}) {
        self.id = id
        self.title = title
        self.category = category
        self.keywords = keywords
        self.shortcutLabel = shortcutLabel
        self.isEnabled = isEnabled
        self.action = action
    }
}

/// Deterministic subsequence and token fuzzy matcher for `CommandPaletteItem`.
enum CommandPaletteMatcher {
    static let maximumRecents = 12

    /// Rank `items` matching `query`. When `query` is empty, recently invoked items
    /// appear first in `recentIDs` order, followed by remaining enabled then disabled
    /// items sorted deterministically by category, title, and id.
    static func rank(query: String, items: [CommandPaletteItem],
                     recentIDs: [String] = []) -> [CommandPaletteItem] {
        var recentRank = [String: Int]()
        for (index, id) in recentIDs.enumerated() where recentRank[id] == nil {
            recentRank[id] = index
        }
        let tokens = query
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        if tokens.isEmpty {
            return items.sorted { a, b in
                let ra = recentRank[a.id]
                let rb = recentRank[b.id]
                switch (ra, rb) {
                case let (ia?, ib?):
                    if ia != ib { return ia < ib }
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    break
                }
                if a.isEnabled != b.isEnabled { return a.isEnabled }
                let catA = a.category.lowercased(), catB = b.category.lowercased()
                if catA != catB { return catA < catB }
                let titleA = a.title.lowercased(), titleB = b.title.lowercased()
                if titleA != titleB { return titleA < titleB }
                return a.id < b.id
            }
        }

        let recentCount = max(1, recentRank.count)
        let fullQuery = tokens.joined(separator: " ")
        var scored = [(item: CommandPaletteItem, score: Int)]()
        scored.reserveCapacity(items.count)

        for item in items {
            guard var total = matchScore(tokens: tokens, fullQuery: fullQuery, item: item) else { continue }
            if let r = recentRank[item.id] {
                total += (recentCount - r) * 30
            }
            if item.isEnabled { total += 40 }
            scored.append((item, total))
        }

        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.item.isEnabled != b.item.isEnabled { return a.item.isEnabled }
            let titleA = a.item.title.lowercased(), titleB = b.item.title.lowercased()
            if titleA != titleB { return titleA < titleB }
            let catA = a.item.category.lowercased(), catB = b.item.category.lowercased()
            if catA != catB { return catA < catB }
            return a.item.id < b.item.id
        }
        return scored.map(\.item)
    }

    static func matchScore(tokens: [String], fullQuery: String, item: CommandPaletteItem) -> Int? {
        let title = item.title.lowercased()
        let category = item.category.lowercased()
        let keywords = item.keywords.map { $0.lowercased() }
        var total = 0

        if title == fullQuery { total += 800 }
        else if title.hasPrefix(fullQuery) { total += 350 }
        else if title.contains(fullQuery) { total += 180 }

        for token in tokens {
            var best: Int?
            if let s = tokenScore(token, in: title) {
                best = max(best ?? Int.min, s * 3)
            }
            for kw in keywords {
                if let s = tokenScore(token, in: kw) {
                    best = max(best ?? Int.min, s * 2)
                }
            }
            if let s = tokenScore(token, in: category) {
                best = max(best ?? Int.min, s)
            }
            guard let tokenBest = best else { return nil }
            total += tokenBest
        }
        return total
    }

    private static func isBoundary(_ c: Character) -> Bool {
        c == " " || c == "/" || c == "-" || c == "_" || c == ":" || c == "." || c == "(" || c == "&"
    }

    private static func tokenScore(_ token: String, in text: String) -> Int? {
        guard !token.isEmpty, !text.isEmpty else { return nil }
        if text == token { return 500 }
        if text.hasPrefix(token) { return 360 - min(60, text.count - token.count) }
        if let range = text.range(of: token) {
            let offset = text.distance(from: text.startIndex, to: range.lowerBound)
            let boundary = offset == 0 || isBoundary(text[text.index(before: range.lowerBound)])
            return (boundary ? 290 : 210) - min(80, offset * 2)
        }
        // Ordered subsequence match.
        let tChars = Array(token)
        let sChars = Array(text)
        var ti = 0
        var prevMatch = -2
        var consecutive = 0
        var score = 100
        for si in sChars.indices where ti < tChars.count {
            if sChars[si] == tChars[ti] {
                if si == prevMatch + 1 {
                    consecutive += 1
                    score += 18 * min(4, consecutive)
                } else {
                    consecutive = 0
                    if prevMatch >= 0 { score -= min(18, (si - prevMatch - 1) * 3) }
                }
                if si == 0 || isBoundary(sChars[si - 1]) { score += 28 }
                if ti == 0 { score -= min(30, si * 2) }
                prevMatch = si
                ti += 1
            }
        }
        guard ti == tChars.count else { return nil }
        return max(10, score - min(40, max(0, sChars.count - tChars.count)))
    }
}

extension Editor {
    func toggleCommandPalette() {
        showingCommandPalette.toggle()
    }

    func openCommandPalette() {
        showingCommandPalette = true
    }

    func closeCommandPalette() {
        guard showingCommandPalette else { return }
        showingCommandPalette = false
        focusViewport()
    }

    func recordCommand(_ id: String) {
        recentCommandIDs.removeAll { $0 == id }
        recentCommandIDs.insert(id, at: 0)
        if recentCommandIDs.count > CommandPaletteMatcher.maximumRecents {
            recentCommandIDs.removeLast(recentCommandIDs.count - CommandPaletteMatcher.maximumRecents)
        }
    }

    func executeCommand(_ item: CommandPaletteItem) {
        guard item.isEnabled else { return }
        showingCommandPalette = false
        recordCommand(item.id)
        item.action()
    }
}

/// Builds the live list of real Studio commands for the Command Palette.
@MainActor enum CommandPaletteCatalog {
    static func items(for editor: Editor) -> [CommandPaletteItem] {
        let idle = !editor.playing
        let hasSelection = editor.selection != .world || !editor.selectedIDs.isEmpty
        let hasHidden = editor.game.entities.values.contains { $0.hidden == true }
        let isPathTrace = editor.viewportRender.mode == .pathTrace
        let anyEditMode = editor.meshEdit != nil || editor.sculptMode != nil || editor.paintMode != nil
            || editor.poseMode != nil || editor.boneEdit != nil || editor.weightPaint != nil
            || editor.groomMode != nil || editor.curveEdit != nil

        var list = [CommandPaletteItem]()
        func add(_ id: String, _ title: String, _ category: String,
                 keywords: [String] = [], shortcut: String? = nil,
                 enabled: Bool = true, _ action: @escaping @MainActor (Editor) -> Void) {
            list.append(CommandPaletteItem(
                id: id, title: title, category: category, keywords: keywords,
                shortcutLabel: shortcut, isEnabled: enabled,
                action: { [weak editor] in
                    guard let editor else { return }
                    action(editor)
                }
            ))
        }

        // File
        for template in Editor.Template.allCases {
            add("file.new.\(template.rawValue.lowercased())", "New \(template.rawValue) Scene", "File",
                keywords: ["new", "template", template.rawValue.lowercased()],
                shortcut: template == .blank ? "⌘N" : nil, enabled: idle) { $0.makeNew(template) }
        }
        add("file.open", "Open Scene or Project", "File", keywords: ["load", "browse"], shortcut: "⌘O", enabled: idle) { $0.openPanel() }
        add("file.save", "Save Scene", "File", keywords: ["write"], shortcut: "⌘S", enabled: idle) { $0.save() }
        add("file.saveAs", "Save Scene As", "File", keywords: ["export", "duplicate"], shortcut: "⇧⌘S", enabled: idle) { $0.save(as: true) }
        add("file.import", "Import OBJ / glTF", "File", keywords: ["model", "mesh"], shortcut: "⌘I", enabled: idle) { $0.importPanel() }

        // Edit
        add("edit.undo", "Undo", "Edit", keywords: ["revert"], shortcut: "⌘Z", enabled: editor.canUndo) { $0.undo() }
        add("edit.redo", "Redo", "Edit", keywords: ["repeat"], shortcut: "⇧⌘Z", enabled: editor.canRedo) { $0.redo() }
        add("edit.duplicate", "Duplicate Selection", "Edit", keywords: ["clone", "copy"], shortcut: "⌘D", enabled: idle && hasSelection) { $0.duplicate() }
        add("edit.delete", "Delete Selection", "Edit", keywords: ["remove", "erase"], shortcut: "⌫", enabled: idle && hasSelection) { $0.deleteSelection() }
        add("edit.hide", "Hide Selection", "Edit", keywords: ["visibility", "invisible"], shortcut: "H", enabled: idle && !editor.selectedIDs.isEmpty) { $0.setHidden(true) }
        add("edit.unhide", "Unhide All Objects", "Edit", keywords: ["show", "reveal", "visibility"], shortcut: "⌥H", enabled: idle && hasHidden) { $0.setHidden(false) }
        add("edit.selectAll", "Select All", "Edit", keywords: ["everything"], shortcut: "⌘A", enabled: idle) { $0.selectAll() }
        add("edit.deselectAll", "Deselect All", "Edit", keywords: ["clear", "none"], shortcut: "⇧⌘A", enabled: idle && hasSelection) { $0.selectNone() }
        add("edit.invertSelection", "Invert Selection", "Edit", keywords: ["flip"], shortcut: "⌃⌘I", enabled: idle) { $0.invertSelection() }
        add("edit.group", "Group Selection", "Edit", keywords: ["parent", "hierarchy"], shortcut: "⌘G", enabled: idle && editor.canTransform) { $0.groupSelection() }
        add("edit.unparent", "Unparent, Keep Transform", "Edit", keywords: ["detach", "hierarchy"], shortcut: "⌥⌘P", enabled: idle && editor.selectedIDs.contains { editor.game.entities[$0]?.parent != nil }) { $0.unparentSelection() }

        // Create
        add("create.cube", "Add Cube", "Create", keywords: ["box", "mesh", "primitive"], enabled: idle) { $0.create("box") }
        add("create.sphere", "Add Sphere", "Create", keywords: ["ball", "mesh", "primitive"], enabled: idle) { $0.create("sphere") }
        add("create.plane", "Add Plane", "Create", keywords: ["quad", "ground", "mesh"], enabled: idle) { $0.create("plane") }
        add("create.cylinder", "Add Cylinder", "Create", keywords: ["tube", "mesh", "primitive"], enabled: idle) { $0.create("cylinder") }
        add("create.cone", "Add Cone", "Create", keywords: ["mesh", "primitive"], enabled: idle) { $0.create("cone") }
        add("create.torus", "Add Torus", "Create", keywords: ["ring", "donut", "mesh"], enabled: idle) { $0.create("torus") }
        add("create.roundedBox", "Add Rounded Box", "Create", keywords: ["bevel", "cube", "mesh"], enabled: idle) { $0.create("roundedBox") }
        add("create.light", "Add Point Light", "Create", keywords: ["lamp", "lighting", "light"], enabled: idle) { $0.addLight() }
        add("create.areaLight", "Add Area Light", "Create", keywords: ["softbox", "panel", "lighting"], enabled: idle) { $0.addAreaLight() }
        add("create.camera", "Add Camera", "Create", keywords: ["lens", "shot", "rig"], enabled: idle) { $0.addCamera() }
        add("create.forceField", "Add Force Field", "Create", keywords: ["wind", "vortex", "physics"], enabled: idle) { $0.addForceField() }
        add("create.smokeDomain", "Add Smoke Domain", "Create", keywords: ["volume", "fluid", "fog"], enabled: idle) { $0.addSmokeDomain() }
        add("create.smokeEmitter", "Add Smoke Emitter", "Create", keywords: ["volume", "fluid", "fire"], enabled: idle) { $0.addSmokeEmitter() }
        add("create.particles", "Add Particle System", "Create", keywords: ["sparks", "emitter", "fx"], enabled: idle) { $0.addParticleSystem() }
        add("create.wall", "Add Breakable Wall", "Create", keywords: ["fracture", "destruction"], enabled: idle) { $0.addWall() }
        add("create.collection", "New Collection", "Create", keywords: ["folder", "group", "outliner", "add collection"], enabled: idle) {
            _ = $0.createCollection(entities: $0.selectedIDs)
        }

        // Modes
        add("mode.object", "Switch to Object Mode", "Mode", keywords: ["exit", "leave", "default"], enabled: idle && anyEditMode) { $0.leaveActiveEditModes() }
        add("mode.mesh", editor.meshEdit == nil ? "Enter Mesh Edit Mode" : "Exit Mesh Edit Mode", "Mode",
            keywords: ["edit", "poly", "vertex", "edge", "face"], shortcut: "Tab",
            enabled: idle && (editor.meshEdit != nil || editor.canEnterMeshEdit)) { $0.toggleMeshEdit() }
        add("mode.sculpt", editor.sculptMode == nil ? "Enter Sculpt Mode" : "Exit Sculpt Mode", "Mode",
            keywords: ["brush", "clay", "multires"],
            enabled: idle && (editor.sculptMode != nil || editor.canSculpt)) { $0.toggleSculptMode() }
        add("mode.paint", editor.paintMode == nil ? "Enter Surface Paint Mode" : "Exit Surface Paint Mode", "Mode",
            keywords: ["texture", "brush"], shortcut: "B",
            enabled: idle && (editor.paintMode != nil || editor.canPaint)) { $0.togglePaintMode() }
        add("mode.pose", editor.poseMode == nil ? "Enter Pose Mode" : "Exit Pose Mode", "Mode",
            keywords: ["rig", "armature", "animation"], shortcut: "P",
            enabled: idle && (editor.poseMode != nil || editor.canPose)) { $0.togglePoseMode() }
        add("mode.bone", editor.boneEdit == nil ? "Enter Bone Edit Mode" : "Exit Bone Edit Mode", "Mode",
            keywords: ["skeleton", "joint", "rig"],
            enabled: idle && (editor.boneEdit != nil || editor.canEditBones)) { $0.toggleBoneEdit() }
        add("mode.weight", editor.weightPaint == nil ? "Enter Weight Paint Mode" : "Exit Weight Paint Mode", "Mode",
            keywords: ["skin", "vertex", "rig", "paint"],
            enabled: idle && (editor.weightPaint != nil || editor.selectedBinding != nil)) { $0.toggleWeightPaint() }
        add("mode.groom", editor.groomMode == nil ? "Enter Groom Mode" : "Exit Groom Mode", "Mode",
            keywords: ["hair", "fur", "comb"], shortcut: "⇧G",
            enabled: idle && (editor.groomMode != nil || editor.canGroom)) { $0.toggleGroomMode() }
        add("mode.curve", editor.curveEdit == nil ? "Enter Curve Edit Mode" : "Exit Curve Edit Mode", "Mode",
            keywords: ["spline", "bezier", "path"],
            enabled: idle && (editor.curveEdit != nil || editor.canEditCurves)) { $0.toggleCurveEdit() }
        add("mode.uv", "Toggle UV Editor", "Mode", keywords: ["unwrap", "texcoord", "panel"], enabled: idle) { ed in
            let next = !UserDefaults.standard.bool(forKey: UVEditorPanel.key)
            UserDefaults.standard.set(next, forKey: UVEditorPanel.key)
            if next && ed.meshEdit == nil && ed.canEnterMeshEdit { ed.enterMeshEdit() }
            ed.objectWillChange.send()
        }

        // Render
        add("render.toggleMode", isPathTrace ? "Switch Viewport to Raster" : "Switch Viewport to Rendered", "Render",
            keywords: ["viewport", "raster", "rendered", "path trace", "raytrace", "shading"], shortcut: "⇧Z",
            enabled: idle) { $0.toggleViewportPathTrace() }
        add("render.raster", "Viewport Render: Raster", "Render",
            keywords: ["realtime", "shaded"], enabled: idle) { $0.viewportRender.mode = .raster }
        add("render.pathTrace", "Viewport Render: Rendered", "Render",
            keywords: ["path trace", "raytrace", "cycles"], enabled: idle) { $0.viewportRender.mode = .pathTrace }
        add("render.liveGrade", editor.viewportRender.liveGrade ? "Disable Live Grade" : "Enable Live Grade", "Render",
            keywords: ["compositor", "color", "lut"], enabled: idle) { $0.viewportRender.liveGrade.toggle() }

        // Panels
        add("panel.inspector", editor.showingInspector ? "Hide Inspector" : "Show Inspector", "Panels",
            keywords: ["sidebar", "properties", "right"], enabled: true) { $0.showingInspector.toggle() }
        add("panel.outliner", editor.showingOutliner ? "Hide Outliner" : "Show Outliner", "Panels",
            keywords: ["hierarchy", "collections", "sidebar", "left"], enabled: true) { $0.showingOutliner.toggle() }
        add("panel.assetBrowser", editor.showingAssetBrowser ? "Hide Asset Browser" : "Show Asset Browser", "Panels",
            keywords: ["assets", "library", "drawer"], shortcut: "⌥⌘B", enabled: idle) { $0.toggleAssetBrowser() }
        add("panel.timeline", editor.showingTimeline ? "Hide Timeline" : "Show Timeline", "Panels",
            keywords: ["dope sheet", "keyframes", "animation"], shortcut: "⇧⌘T", enabled: idle) { $0.toggleTimeline() }
        add("panel.graphEditor", (editor.showingTimeline && editor.timeline.mode == .graph) ? "Hide Graph Editor" : "Show Graph Editor", "Panels",
            keywords: ["curves", "fcurve", "timeline", "animation"], enabled: idle) { ed in
                if ed.showingTimeline && ed.timeline.mode == .graph {
                    ed.showingTimeline = false
                } else {
                    if !ed.showingTimeline { ed.toggleTimeline() }
                    ed.timeline.mode = .graph
                }
            }
        add("panel.edit", editor.shots.showingEdit ? "Hide Edit Panel" : "Show Edit Panel", "Panels",
            keywords: ["nle", "cut", "montage", "video"], enabled: idle) { $0.shots.showingEdit.toggle() }
        add("panel.shots", editor.shots.showingShots ? "Hide Shots Panel" : "Show Shots Panel", "Panels",
            keywords: ["camera", "cuts"], enabled: idle) { $0.shots.showingShots.toggle() }
        add("panel.director", editor.showingDirector ? "Hide Sequences Panel" : "Show Sequences Panel", "Panels",
            keywords: ["director", "cutscene"], shortcut: "⇧⌘K", enabled: idle) { $0.toggleDirector() }
        add("panel.textureGraph", "Open Texture Graph Editor", "Panels",
            keywords: ["nodes", "procedural", "material"], shortcut: "⌥⌘G", enabled: idle) { $0.openTextureGraph() }
        add("panel.compositor", editor.showingCompositor ? "Hide Compositor" : "Show Compositor", "Panels",
            keywords: ["look", "grade", "post", "color"], enabled: idle) { ed in
                ed.showingCompositor.toggle()
                if ed.showingCompositor {
                    ed.showingInspector = true
                    ed.showingDirector = false
                    ed.showingDrivers = false
                    ed.shots.showingShots = false
                }
            }
        add("panel.drivers", editor.showingDrivers ? "Hide Drivers Panel" : "Show Drivers Panel", "Panels",
            keywords: ["expressions", "rig", "animation"], enabled: idle) { ed in
                ed.toggleDrivers()
                if ed.showingDrivers { ed.showingInspector = true }
            }
        add("panel.renderQueue", editor.showingRenders ? "Hide Render Queue" : "Show Render Queue", "Panels",
            keywords: ["export", "movie", "batch"], shortcut: "⌥⌘R", enabled: true) { $0.showingRenders.toggle() }
        add("panel.cache", "Toggle Simulation Cache Panel", "Panels",
            keywords: ["bake", "mcache", "physics", "director"], enabled: idle) { ed in
                if !ed.showingTimeline { ed.toggleTimeline() }
                if !ed.showingDirector { ed.toggleDirector() } else { ed.showingDirector = false }
            }
        add("panel.history", "Toggle Undo History", "Panels",
            keywords: ["snapshots", "stack"], shortcut: "⌥⌘Z", enabled: idle && !editor.history.isEmpty) { $0.showingHistory.toggle() }

        // Workspace Presets
        for preset in WorkspacePreset.allCases {
            add("workspace.\(preset.rawValue)", "Workspace: \(preset.title)", "Workspace",
                keywords: ["preset", "layout", preset.rawValue, preset.summary.lowercased()],
                enabled: idle) { $0.applyWorkspacePreset(preset) }
        }

        // View & Camera Guides
        add("view.quadView", editor.quadView ? "Disable Quad-View" : "Enable Quad-View", "View",
            keywords: ["four", "split", "ortho", "top", "front", "right", "quad"], shortcut: "⌃⌥Q",
            enabled: idle) { $0.toggleQuadView() }
        add("view.frameSelection", "Frame Selection", "View",
            keywords: ["focus", "zoom", "fit"], shortcut: "F",
            enabled: idle && editor.selection != .world) { $0.focus() }
        add("view.lookThrough", "Look Through Camera", "View",
            keywords: ["active camera", "viewfinder"], shortcut: "⌥⌘C",
            enabled: idle) { $0.toggleLookThrough() }
        add("view.lockCamera", editor.shots.lockToView ? "Unlock Camera from View" : "Lock Camera to View", "View",
            keywords: ["fly", "camera"], enabled: idle) { $0.shots.lockToView.toggle() }
        add("guides.toggleAll", "Toggle Camera Guides", "Camera Guides",
            keywords: ["safe", "thirds", "composition", "overlay"], enabled: idle) { ed in
                let enable = !ed.shots.guides.composition.hasAnyGuide
                ed.shots.guides.composition.actionSafe = enable
                ed.shots.guides.composition.titleSafe = enable
                ed.shots.guides.composition.thirds = enable
            }
        add("guides.actionSafe", "Toggle Action Safe Guide", "Camera Guides",
            keywords: ["safe", "frame", "93"], enabled: idle) { $0.shots.guides.composition.actionSafe.toggle() }
        add("guides.titleSafe", "Toggle Title Safe Guide", "Camera Guides",
            keywords: ["safe", "frame", "90"], enabled: idle) { $0.shots.guides.composition.titleSafe.toggle() }
        add("guides.thirds", "Toggle Rule of Thirds", "Camera Guides",
            keywords: ["composition", "grid"], enabled: idle) { $0.shots.guides.composition.thirds.toggle() }
        add("guides.goldenRatio", "Toggle Golden Ratio Guide", "Camera Guides",
            keywords: ["phi", "fibonacci", "composition"], enabled: idle) { $0.shots.guides.composition.goldenRatio.toggle() }
        add("guides.centerCross", "Toggle Center Crosshair", "Camera Guides",
            keywords: ["center", "cross", "reticle"], enabled: idle) { $0.shots.guides.composition.centerCross.toggle() }
        add("guides.diagonal", "Toggle Diagonal Guides", "Camera Guides",
            keywords: ["armature", "reciprocal", "composition"], enabled: idle) { $0.shots.guides.composition.diagonal.toggle() }
        add("guides.mask", editor.shots.guides.mask ? "Hide Passepartout Mask" : "Show Passepartout Mask", "Camera Guides",
            keywords: ["letterbox", "mask", "frame"], enabled: idle) { $0.shots.guides.mask.toggle() }

        // Playback
        add("playback.toggle", editor.playing ? "Stop Simulation" : "Play Simulation", "Playback",
            keywords: ["play", "stop", "run", "simulate"], shortcut: "⌘↩",
            enabled: editor.loadingScene == nil) { $0.togglePlay() }

        return list
    }
}

/// Crisp compact dark modal overlay for searching and invoking Studio commands.
struct CommandPaletteOverlay: View {
    @ObservedObject var editor: Editor
    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var cachedItems: [CommandPaletteItem] = []

    init(editor: Editor, initialQuery: String = "") {
        self.editor = editor
        _query = State(initialValue: initialQuery)
    }

    private var filtered: [CommandPaletteItem] {
        let source = cachedItems.isEmpty ? CommandPaletteCatalog.items(for: editor) : cachedItems
        return CommandPaletteMatcher.rank(query: query, items: source, recentIDs: editor.recentCommandIDs)
    }

    var body: some View {
        let results = filtered
        let clampedIndex = results.isEmpty ? 0 : min(max(0, selectedIndex), results.count - 1)
        let recentSet = Set(editor.recentCommandIDs)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        GeometryReader { geo in
            ZStack(alignment: .top) {
                Color.black.opacity(0.42)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { editor.closeCommandPalette() }

                VStack(spacing: 0) {
                    HStack(spacing: 9) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Ink.mint)
                        CommandPaletteField(
                            text: $query,
                            placeholder: "Type a command or search panels…",
                            onMoveUp: {
                                guard !results.isEmpty else { return }
                                selectedIndex = clampedIndex > 0 ? clampedIndex - 1 : results.count - 1
                            },
                            onMoveDown: {
                                guard !results.isEmpty else { return }
                                selectedIndex = clampedIndex + 1 < results.count ? clampedIndex + 1 : 0
                            },
                            onSubmit: {
                                guard results.indices.contains(clampedIndex) else { return }
                                editor.executeCommand(results[clampedIndex])
                            },
                            onCancel: {
                                editor.closeCommandPalette()
                            }
                        )
                        if !query.isEmpty {
                            Button { query = ""; selectedIndex = 0 } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Ink.muted)
                            }.buttonStyle(.plain)
                        }
                        Text("⌘K")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Ink.muted)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Ink.inset, in: RoundedRectangle(cornerRadius: 4))
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .background(Ink.raised)

                    Divider()

                    if results.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "questionmark.circle").foregroundStyle(Ink.muted)
                            Text("No matching commands for “\(trimmed)”.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Ink.muted)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 64)
                        .background(Ink.surface)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: 1) {
                                    ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                                        let selected = index == clampedIndex
                                        let isRecent = trimmed.isEmpty && recentSet.contains(item.id)
                                        row(item, selected: selected, isRecent: isRecent)
                                            .id(item.id)
                                            .onHover { inside in if inside { selectedIndex = index } }
                                            .onTapGesture { editor.executeCommand(item) }
                                    }
                                }
                                .padding(6)
                            }
                            .frame(maxHeight: 321)
                            .background(Ink.surface)
                            .onChange(of: clampedIndex) { _, next in
                                if results.indices.contains(next) {
                                    proxy.scrollTo(results[next].id, anchor: .center)
                                }
                            }
                        }
                    }

                    Divider()

                    HStack(spacing: 12) {
                        keyHint("↑↓", "Navigate")
                        keyHint("↩", "Run")
                        keyHint("Esc", "Close")
                        Spacer()
                        Text("\(results.count) command\(results.count == 1 ? "" : "s")")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(Ink.muted)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 26)
                    .background(Ink.inset)
                }
                .frame(width: min(540, max(360, geo.size.width - 64)))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.55), radius: 26, y: 14)
                .padding(.top, max(44, geo.size.height * 0.14))
            }
        }
        .onAppear {
            cachedItems = CommandPaletteCatalog.items(for: editor)
            selectedIndex = 0
        }
        .onChange(of: query) { _, _ in selectedIndex = 0 }
    }

    private func row(_ item: CommandPaletteItem, selected: Bool, isRecent: Bool) -> some View {
        HStack(spacing: 8) {
            Text(item.category)
                .font(.system(size: 9, weight: .bold))
                .textCase(.uppercase)
                .foregroundStyle(selected ? Ink.mint : Ink.muted)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .frame(width: 94, alignment: .leading)
                .background((selected ? Ink.mint : Color.white).opacity(selected ? 0.14 : 0.05),
                            in: RoundedRectangle(cornerRadius: 3))
            Text(item.title)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(item.isEnabled ? (selected ? Ink.text : Ink.text.opacity(0.92)) : Ink.muted.opacity(0.55))
                .lineLimit(1).truncationMode(.tail)
            if isRecent {
                Text("Recent")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Ink.gold)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(Ink.gold.opacity(0.14), in: Capsule())
            }
            Spacer(minLength: 8)
            if let shortcut = item.shortcutLabel {
                Text(shortcut)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(selected ? Ink.mint : Ink.muted)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Ink.inset, in: RoundedRectangle(cornerRadius: 3))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Ink.border, lineWidth: 0.5))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(selected ? Ink.mint.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
    }

    private func keyHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(Ink.text.opacity(0.88))
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(Ink.raised, in: RoundedRectangle(cornerRadius: 3))
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(Ink.muted)
        }
    }
}

private struct CommandPaletteField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingHead
        field.font = .systemFont(ofSize: 13.5, weight: .regular)
        field.textColor = NSColor(srgbRed: 0.93, green: 0.95, blue: 0.97, alpha: 1)
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13.5, weight: .regular),
                .foregroundColor: NSColor(srgbRed: 0.56, green: 0.60, blue: 0.66, alpha: 0.85),
            ]
        )
        field.stringValue = text
        field.delegate = context.coordinator
        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CommandPaletteField
        init(_ parent: CommandPaletteField) { self.parent = parent }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if parent.text != field.stringValue { parent.text = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)):
                parent.onMoveUp(); return true
            case #selector(NSResponder.moveDown(_:)):
                parent.onMoveDown(); return true
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit(); return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel(); return true
            default:
                return false
            }
        }
    }
}
#endif
