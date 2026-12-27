#if os(macOS)
import Foundation
import Meridian
import SwiftUI

/// One multiresolution edit stored in `SculptStep`. Each calls the same engine
/// method as the corresponding agent command.
enum MultiresAction: Equatable {
    case level(Int)
    case subdivide(Int)
    case unsubdivide(Int)
    case deleteHigher
    case deleteLower
    case applyBase
    case reproject(source: String, options: MultiresReprojectOptions)
}

/// Panel draft state for multiresolution controls in sculpt mode.
struct SculptMultiresDraft: Equatable {
    /// Non-nil only while the user explicitly arms the next topology edit.
    var topologyCheckpoint: String?
    var reprojectSource: String?
    var includeBase = false
    var bakeHigh: Int?
    var bakeLow: Int = 0
    var bakeSize: Int = 1024
}

extension Editor {
    /// The multiresolution sculpt of the active sculpt mode, if it is one.
    var selectedMultires: MultiresSculpt? {
        guard let name = sculptMode?.name ?? selectedSculpt else { return nil }
        return game.multires(name)
    }

    /// Other sculpts, non-hair shapes, meshes and models available as a reprojection source.
    var multiresReprojectSources: [String] {
        let current = sculptMode?.name
        var names = Set<String>()
        for key in game.sculpts.keys where key != current { names.insert(key) }
        for (key, recipe) in game.shapes where key != current && recipe.kind != "hair" { names.insert(key) }
        for (key, asset) in game.meridianAssets where key != current && (asset.kind == "mesh" || asset.kind == "model") {
            names.insert(key)
        }
        return names.sorted()
    }

    /// Apply a multiresolution edit to `name` as one `SculptStep` undo step.
    /// Returns false when the edit leaves the multires sculpt unchanged.
    @discardableResult
    func applyMultiresAction(_ name: String, label: String, _ action: MultiresAction) throws -> Bool {
        guard !playing else { throw StudioError.message("Stop the game to edit sculpt \(name)") }
        guard let before = game.multires(name) else {
            throw StudioError.message("Sculpt \(name) is not multiresolution")
        }
        guard sculptBench?.session == nil || sculptBench?.name != name else {
            throw StudioError.message("Sculpt \(name) is under a stroke")
        }
        finishGesture()
        endSculptPreview(apply: false)
        let state = editorState
        var after = before
        switch action {
        case .level(let target):
            try after.setLevel(target)
        case .subdivide(let count):
            try after.subdivide(levels: count)
        case .unsubdivide(let count):
            try after.unsubdivide(levels: count)
        case .deleteHigher:
            try after.deleteHigher()
        case .deleteLower:
            try after.deleteLower()
        case .applyBase:
            try after.applyBase()
        case .reproject(let source, let options):
            _ = try reproject(&after, from: source, options: options)
        }
        guard after != before else { return false }
        try game.setMultires(after, named: name)
        record(label, .sculpt(SculptStep(name: name, edit: .multires(before: before, after: after), action: .multires(action))),
               before: state)
        syncSculptBench()
        invalidate()
        return true
    }

    private func reproject(_ multires: inout MultiresSculpt, from source: String,
                           options: MultiresReprojectOptions) throws -> MultiresReprojectReport {
        if let sculpt = game.sculpt(source) { return try multires.reproject(from: sculpt, options: options) }
        if game.shapes[source] != nil { return try multires.reproject(from: try game.shapePolygons(source), options: options) }
        if let model = game.model(source) {
            return try multires.reproject(from: try Mesh.merged(model.parts.map(\.mesh)), options: options)
        }
        if let mesh = game.mesh(source) { return try multires.reproject(from: mesh, options: options) }
        throw StudioError.message("No sculpt, shape, mesh or model named \(source)")
    }

    private func runMultires(_ label: String, _ action: MultiresAction) {
        guard let mode = sculptMode else { return }
        do { _ = try applyMultiresAction(mode.name, label: label, action) } catch { report(error) }
    }

    func setMultiresLevel(_ level: Int) { runMultires("Level \(level)", .level(level)) }

    func stepMultiresLevel(_ delta: Int) {
        guard let mode = sculptMode, let mr = game.multires(mode.name) else { return }
        let target = max(0, min(mr.maxLevel, mr.activeLevel + delta))
        if target != mr.activeLevel { setMultiresLevel(target) }
    }

    func subdivideMultires(count: Int = 1) { runMultires("Subdivide", .subdivide(count)) }
    func unsubdivideMultires(count: Int = 1) { runMultires("Unsubdivide", .unsubdivide(count)) }
    func deleteMultiresHigher() { runMultires("Delete higher levels", .deleteHigher) }
    func deleteMultiresLower() { runMultires("Delete lower levels", .deleteLower) }
    func applyMultiresBase() { runMultires("Apply base", .applyBase) }

    func reprojectMultires(from source: String? = nil, options: MultiresReprojectOptions? = nil) {
        guard let mode = sculptMode, let chosen = source ?? mode.multires.reprojectSource else { return }
        var opts = options ?? MultiresReprojectOptions()
        if options == nil { opts.includeBase = mode.multires.includeBase }
        runMultires("Reproject from \(chosen)", .reproject(source: chosen, options: opts))
    }

    /// Upgrade a plain sculpt to a multiresolution sculpt with level 0 equal to its current surface,
    /// or return if it is already multiresolution. Recorded as one undoable scene edit.
    func convertSculptToMultires(levels: Int = 0) {
        guard let mode = sculptMode, game.multires(mode.name) == nil, let sculpt = game.sculpt(mode.name) else { return }
        let name = mode.name
        do {
            let built = try MultiresSculpt(cage: try sculpt.polyMesh(), levels: levels)
            edit("Convert to multires") { game in
                try game.setMultires(built, named: name)
            }
            syncSculptBench()
        } catch { report(error) }
    }

    /// Bake normal, height and material maps from `high` onto `low` using `DetailBake`, as one undo step.
    func bakeMultiresMaps(from high: Int? = nil, to low: Int? = nil, size: Int? = nil) {
        guard let mode = sculptMode, let mr = game.multires(mode.name) else { return }
        let fromLevel = high ?? mode.multires.bakeHigh ?? mr.maxLevel
        let toLevel = low ?? mode.multires.bakeLow
        let pixels = size ?? mode.multires.bakeSize
        let key = name("\(mode.entity) bake", asset: true)
        let folder = "Textures/\(Self.safeFileName(key))"
        let root = root
        do {
            let maps = DetailBakeMap.materialSet + [.height]
            let options = DetailBakeOptions(maps: maps, width: pixels, height: pixels)
            let files = DetailBakeFiles()
            try game.checkDetailBake(name: key, maps: maps, folder: folder, files: files, assetRoot: root)
            let result = try mr.bakeMaps(from: fromLevel, to: toLevel, options: options)
            edit("Bake multires maps") { game in
                _ = try game.registerDetailBake(result, name: key, folder: folder, files: files, assetRoot: root) { outputs in
                    for path in outputs.keys.sorted() {
                        let url = try SceneAsset.resolve(path, root: root)
                        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try outputs[path]!.write(to: url, options: .atomic)
                    }
                }
            }
        } catch { report(error) }
    }

    /// Export `level` (default active) as a new object beside the sculpted one, as a shape when
    /// within `PolyMesh.maximumTriangles` or as an `.obj` mesh asset otherwise. One undo step.
    func exportMultiresLevel(_ level: Int? = nil) {
        guard let mode = sculptMode, let mr = game.multires(mode.name), let item = game.entities[mode.entity] else { return }
        let chosen = level ?? mr.activeLevel
        let key = name("\(mode.entity) L\(chosen)", asset: true)
        let root = root
        do {
            let sculpt = try mr.sculpt(at: chosen)
            let width = Double((sculpt.bounds.high.x - sculpt.bounds.low.x) * item.scale.x)
            let tris = try mr.triangleCount(at: chosen)
            if tris <= PolyMesh.maximumTriangles {
                let poly = try mr.polyMesh(at: chosen)
                edit("Export level \(chosen)") { game in
                    var recipe = ShapeRecipe(kind: "polygons")
                    recipe.base = poly
                    try game.modelShape(recipe, as: key)
                    try game.upsert(self.placedBeside(item, id: self.name(key), mesh: key, offset: D3(width * 1.2, 0, 0)))
                }
            } else {
                let mesh = try mr.mesh(at: chosen)
                let path = "Models/\(Self.safeFileName(key)).obj"
                let data = Data(mesh.exportOBJ().utf8)
                edit("Export level \(chosen)") { game in
                    let asset = SceneAsset(kind: "mesh", path: path)
                    try game.register(asset, as: key, assetRoot: root, mesh: mesh) {
                        let url = try SceneAsset.resolve(path, root: root)
                        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try data.write(to: url, options: .atomic)
                    }
                    try game.upsert(self.placedBeside(item, id: self.name(key), mesh: key, offset: D3(width * 1.2, 0, 0)))
                }
            }
        } catch { report(error) }
    }

    private static func safeFileName(_ key: String) -> String {
        let cleaned = key.map { "/:\\".contains($0) ? "-" : $0 }.reduce(into: "") { $0.append($1) }
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return cleaned.isEmpty ? "asset" : cleaned
    }
}

/// Multiresolution section of the sculpt inspector panel.
struct SculptMultiresPanel: View {
    @ObservedObject var editor: Editor
    let mode: SculptMode

    var body: some View {
        if let mr = editor.game.multires(mode.name) {
            let nextSize = mr.maxLevel < MultiresSculpt.maximumLevel
                ? (try? MultiresSculpt.predictedSize(of: mr.cage, levels: mr.maxLevel + 1)) : nil
            HStack(spacing: 6) {
                Text("Level").foregroundStyle(Ink.muted).frame(width: 44, alignment: .leading)
                Stepper("\(mr.activeLevel) of \(mr.maxLevel)",
                        value: Binding(get: { mr.activeLevel }, set: { editor.setMultiresLevel($0) }),
                        in: 0...mr.maxLevel)
                    .controlSize(.small)
                    .help("Step level with D / ⇧D or Page Up / Page Down")
                Spacer()
            }
            if let name = mode.multires.topologyCheckpoint {
                TextField("New checkpoint name", text: Binding(get: { name }, set: { value in
                    editor.changeSculptMode(store: false) { $0.multires.topologyCheckpoint = value }
                })).textFieldStyle(.roundedBorder).controlSize(.small)
                Text("The next topology edit will keep all levels in this checkpoint and edit level \(mr.activeLevel) as a plain sculpt. Restore it under Checkpoints.")
                    .font(.caption).foregroundStyle(Ink.gold).fixedSize(horizontal: false, vertical: true)
                Button("Cancel conversion") {
                    editor.changeSculptMode(store: false) { $0.multires.topologyCheckpoint = nil }
                }.controlSize(.small)
            } else {
                Button("Allow topology edit…") {
                    editor.changeSculptMode(store: false) { $0.multires.topologyCheckpoint = "Before topology edit" }
                }.controlSize(.small)
                Text("Enable for remesh, trim, dynamic topology or Form. Saves all levels before conversion.")
                    .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
            if mr.maxLevel > 0 {
                Slider(value: Binding(get: { Double(mr.activeLevel) }, set: { editor.setMultiresLevel(Int($0.rounded())) }),
                       in: 0...Double(mr.maxLevel), step: 1)
                    .controlSize(.small)
                    .accessibilityLabel("Multiresolution level")
            }
            HStack(spacing: 4) {
                Button("Subdivide") { editor.subdivideMultires() }
                    .disabled(mr.maxLevel >= MultiresSculpt.maximumLevel || nextSize == nil)
                    .help("Add a subdivision level  ⌃D")
                Button("Unsubdivide") { editor.unsubdivideMultires() }
                    .disabled(mr.maxLevel >= MultiresSculpt.maximumLevel)
                    .help("Recover a coarser cage beneath level 0")
            }.controlSize(.small)
            if let nextSize {
                Text("Next: \(nextSize.vertices.formatted()) vertices · \(nextSize.faces.formatted()) faces")
                    .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Ink.muted)
            } else if mr.maxLevel < MultiresSculpt.maximumLevel {
                Text("Next level exceeds the \(MultiresSculpt.maximumVertices.formatted()) vertex limit.")
                    .font(.system(size: 10.5)).foregroundStyle(Ink.gold)
            }
            HStack(spacing: 4) {
                Button("Delete higher") { editor.deleteMultiresHigher() }
                    .disabled(mr.activeLevel >= mr.maxLevel)
                    .help("Drop levels above the active level")
                Button("Delete lower") { editor.deleteMultiresLower() }
                    .disabled(mr.activeLevel == 0)
                    .help("Bake the active level into a new base cage")
            }.controlSize(.small)
            HStack(spacing: 4) {
                Button("Apply base") { editor.applyMultiresBase() }
                    .disabled(mr.maxLevel == 0)
                    .help("Move the base cage toward the sculpted surface")
                Button("Export level") { editor.exportMultiresLevel() }
                    .help("Copy the active level beside this object")
            }.controlSize(.small)
            Divider().padding(.vertical, 3)
            let sources = editor.multiresReprojectSources
            choice("Reproject", value: mode.multires.reprojectSource, options: sources) { picked in
                editor.changeSculptMode(store: false) { $0.multires.reprojectSource = picked }
            }
            if mode.multires.reprojectSource != nil {
                HStack(spacing: 6) {
                    Toggle("Move base", isOn: Binding(get: { mode.multires.includeBase },
                                                      set: { on in editor.changeSculptMode(store: false) { $0.multires.includeBase = on } }))
                        .toggleStyle(.checkbox).controlSize(.small)
                    Spacer()
                    Button("Project") { editor.reprojectMultires() }.controlSize(.small)
                }
            }
            if mr.maxLevel > 0 {
                Divider().padding(.vertical, 3)
                let high = min(mr.maxLevel, max(1, mode.multires.bakeHigh ?? mr.maxLevel))
                let low = min(high - 1, max(0, mode.multires.bakeLow))
                HStack(spacing: 4) {
                    Text("Bake").foregroundStyle(Ink.muted)
                    Menu("L\(high)") {
                        ForEach(1...mr.maxLevel, id: \.self) { l in
                            Button("Level \(l)") {
                                editor.changeSculptMode(store: false) {
                                    $0.multires.bakeHigh = l
                                    if $0.multires.bakeLow >= l { $0.multires.bakeLow = l - 1 }
                                }
                            }
                        }
                    }.menuStyle(.borderlessButton).fixedSize()
                    Text("→").foregroundStyle(Ink.muted)
                    Menu("L\(low)") {
                        ForEach(0..<high, id: \.self) { l in
                            Button("Level \(l)") { editor.changeSculptMode(store: false) { $0.multires.bakeLow = l } }
                        }
                    }.menuStyle(.borderlessButton).fixedSize()
                    Spacer()
                    Menu("\(mode.multires.bakeSize)") {
                        ForEach([512, 1024, 2048, 4096], id: \.self) { s in
                            Button("\(s) px") { editor.changeSculptMode(store: false) { $0.multires.bakeSize = s } }
                        }
                    }.menuStyle(.borderlessButton).fixedSize()
                    Button("Bake") { editor.bakeMultiresMaps(from: high, to: low, size: mode.multires.bakeSize) }
                        .controlSize(.small)
                }.font(.system(size: 11))
            }
            Text("D / ⇧D or Page Up / Down step levels. ⌃D subdivides.")
                .font(.system(size: 10.5)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Plain sculpt. Convert it to keep coarse and fine subdivision levels separately.")
                .font(.system(size: 10.5)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            Button("Convert to multires") { editor.convertSculptToMultires() }.controlSize(.small)
            SculptRecoveryPanel(editor: editor, mode: mode)
        }
    }
}
#endif
