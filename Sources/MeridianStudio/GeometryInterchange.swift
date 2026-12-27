#if os(macOS)
import AppKit
import Meridian
import SwiftUI
import UniformTypeIdentifiers

extension InterchangeMenu {
    func installGeometryInterchange(in menu: NSMenu) {
        for (title, action) in [("Import FBX…", #selector(openFBX)), ("Import Alembic…", #selector(openCache)),
                                ("Export FBX Snapshot…", #selector(saveFBX)), ("Export Animated FBX…", #selector(saveRig)),
                                ("Export Alembic…", #selector(saveCache))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
    }

    @objc private func openFBX() { editor?.geometryImportPanel("fbx") }
    @objc private func openCache() { editor?.geometryImportPanel("abc") }
    @objc private func saveFBX() { editor?.geometryExportPanel("fbx") }
    @objc private func saveRig() { editor?.geometryExportPanel("fbx", rigged: true) }
    @objc private func saveCache() { editor?.geometryExportPanel("abc") }
}

@MainActor private final class GeometryChoices: ObservableObject {
    @Published var name = ""
    @Published var take = ""
    @Published var selected = false
    @Published var animated = false
    var rigged = false
    @Published var sequence = ""
    @Published var ticks = 120
    @Published var stride = 2
}

private struct GeometryForm: View {
    @ObservedObject var choices: GeometryChoices
    let selected: String?
    let format: String
    var sequences: [String]?

    var body: some View {
        Form {
            if let sequences {
                if let selected { Toggle("Only \(selected) and its children", isOn: $choices.selected) }
                if format == "abc" || choices.rigged {
                    Toggle(choices.rigged ? "Bake scene performance" : "Bake animation", isOn: $choices.animated)
                    if choices.rigged {
                        TextField("Model take (blank for all)", text: $choices.take).disabled(choices.animated)
                    }
                    Group {
                        Picker("Simulate", selection: $choices.sequence) {
                            Text("From current state").tag("")
                            ForEach(sequences, id: \.self) { Text($0).tag($0) }
                        }
                        Stepper("Ticks after start · \(choices.ticks)", value: $choices.ticks, in: 1...216_000)
                            .disabled(!choices.sequence.isEmpty)
                        Stepper("Sample every \(choices.stride) ticks", value: $choices.stride, in: 1...600)
                    }.disabled(!choices.animated)
                    Text(choices.rigged ? "Hierarchy, linear skin, morph targets and base color. Bake a scene range to include staging and constraints." :
                         "World-space polygons with animated UVs. Topology changes hold until the next mesh. Materials are omitted.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Current pose with material factors. Joints, motion and maps are omitted.").foregroundStyle(.secondary)
                }
            } else {
                TextField("Name (defaults to filename)", text: $choices.name)
                if format == "fbx" { TextField("Take (defaults to first)", text: $choices.take) }
                if let selected { Toggle("Parent under \(selected)", isOn: $choices.selected) }
                Text(format == "abc" ? "Ogawa PolyMesh · Y-up metres · holds the last frame" :
                     "Binary or ASCII FBX · plays the selected take").foregroundStyle(.secondary)
            }
        }.formStyle(.grouped).frame(width: 410).fixedSize(horizontal: false, vertical: true)
    }
}

extension Editor {
    func geometryImportPanel(_ format: String) {
        guard !playing, materialStudio.transfer == nil else { return }
        focusViewport()
        finishGesture()
        let panel = NSOpenPanel(), choices = GeometryChoices()
        let parent = selectedIDs.count == 1 ? selectedIDs.first : nil
        panel.title = format == "fbx" ? "Import FBX" : "Import Alembic"
        panel.allowedContentTypes = [UTType(filenameExtension: format) ?? .data]
        let form = NSHostingView(rootView: GeometryForm(choices: choices, selected: parent, format: format))
        form.setFrameSize(form.fittingSize)
        panel.accessoryView = form
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let typed = choices.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = typed.isEmpty ? usdImportName(for: url) : typed
        importGeometry(url, name: name, parent: choices.selected ? parent : nil, clip: choices.take.isEmpty ? nil : choices.take)
    }

    func importGeometry(_ url: URL, name: String, parent: String?, clip: String? = nil) {
        guard !playing, materialStudio.transfer == nil else { return }
        let original = game, revision = token, assetRoot = root, folder = interchangeFolders.models
        let studio = materialStudio
        studio.transfer = "Importing \(url.lastPathComponent)"
        studio.transferTask = Task { [weak self] in
            defer { studio.transfer = nil; studio.transferTask = nil }
            do {
                let result = try await readGeometry(original.fork(), source: url, root: assetRoot, name: name,
                                                    folder: folder, parent: parent, clip: clip)
                guard let self, !Task.isCancelled, game === original, token == revision, pending == nil, !playing else {
                    if let file = try? SceneAsset.resolve(result.report.path, root: assetRoot) {
                        try? FileManager.default.removeItem(at: file)
                    }
                    if !Task.isCancelled { self?.message = "The scene changed during import. Import again to use the current scene." }
                    return
                }
                adopt(result.game, label: "Import \(name)")
                let item = Selection.entity(result.report.entity)
                setSelection([item], active: item)
                let r = result.report
                message = (["Imported \(name) · \(r.triangles) triangles · \(r.joints.count) joints · \(r.clips.count) clips."] + r.warnings)
                    .joined(separator: "\n")
            } catch { if !Task.isCancelled { self?.report(error) } }
        }
    }

    func geometryExportPanel(_ format: String, rigged: Bool = false) {
        guard !playing, materialStudio.transfer == nil else { return }
        focusViewport()
        finishGesture()
        let panel = NSSavePanel(), choices = GeometryChoices()
        let selected = selectedIDs.count == 1 ? selectedIDs.first : nil
        choices.selected = selected != nil
        choices.rigged = rigged
        if rigged { choices.stride = 1 }
        panel.title = rigged ? "Export Animated FBX" : (format == "fbx" ? "Export FBX Snapshot" : "Export Alembic")
        panel.allowedContentTypes = [UTType(filenameExtension: format) ?? .data]
        panel.allowsOtherFileTypes = false
        panel.nameFieldStringValue = (selected ?? sceneName) + "." + format
        let form = NSHostingView(rootView: GeometryForm(choices: choices, selected: selected, format: format,
                                                       sequences: game.cutscenes.keys.sorted()))
        form.setFrameSize(form.fittingSize)
        panel.accessoryView = form
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let game = self.game, studio = materialStudio
        let sequence = choices.animated && !choices.sequence.isEmpty ? choices.sequence : nil
        let ticks: Int? = sequence == nil && choices.animated ? choices.ticks : nil
        let take = rigged && !choices.animated && !choices.take.isEmpty ? choices.take : nil
        studio.transfer = "Exporting \(url.lastPathComponent)"
        studio.transferTask = Task { [weak self] in
            defer { studio.transfer = nil; studio.transferTask = nil }
            do {
                let (count, notes) = try await writeGeometry(game.fork(), url: url, format: format, root: choices.selected ? selected : nil,
                                                             ticks: ticks, stride: choices.stride, sequence: sequence, rigged: rigged, take: take)
                self?.message = (["Exported \(url.lastPathComponent) · \(count) sample\(count == 1 ? "" : "s")."] + notes)
                    .joined(separator: "\n")
            } catch { if !Task.isCancelled { self?.report(error) } }
        }
    }
}

@concurrent private func readGeometry(_ copy: sending Game, source: URL, root: URL, name: String, folder: String, parent: String?, clip: String?) async throws
    -> sending (game: Game, report: InterchangeReport) {
    try Task.checkCancellation()
    let report: InterchangeReport
    if source.pathExtension.lowercased() == "fbx" {
        report = try copy.importFBX(from: source, assetRoot: root, name: name, modelFolder: folder, parent: parent, clip: clip)
    } else {
        report = try copy.importAlembic(from: source, assetRoot: root, name: name, modelFolder: folder, parent: parent)
    }
    return (copy, report)
}

@concurrent private func writeGeometry(_ copy: sending Game, url: URL, format: String, root: String?,
                                       ticks: Int?, stride: Int, sequence: String?, rigged: Bool, take: String?) async throws -> (Int, [String]) {
    let data: Data, count: Int
    let notes: [String]
    if format == "abc" {
        let cache = try copy.exportAlembic(root: root, ticks: ticks, stride: stride, sequence: sequence)
        data = cache.data
        count = cache.samples
        notes = cache.warnings
    } else if rigged {
        let export = try copy.exportAnimatedFBX(root: root, ticks: ticks, stride: stride, sequence: sequence, clip: take)
        data = export.data
        count = export.samples
        notes = (export.takes.isEmpty ? [] : ["Takes · " + export.takes.joined(separator: ", ")]) + export.warnings
    } else {
        data = try copy.exportFBX(root: root)
        count = 1
        notes = ["Snapshot bakes the current pose. Joints, clips and texture maps are omitted."]
    }
    try Task.checkCancellation()
    try data.write(to: url, options: .atomic)
    return (count, notes)
}
#endif
