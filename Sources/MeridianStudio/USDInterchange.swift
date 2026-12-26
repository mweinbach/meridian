#if os(macOS)
import AppKit
import Meridian
import SwiftUI
import UniformTypeIdentifiers

/// Choices shown under the USD save panel, mirroring `USDExportOptions`.
@MainActor final class USDExportChoices: ObservableObject {
    enum Timing: String, CaseIterable { case still = "Current state", sequence = "Sequence", simulate = "Simulate" }
    @Published var packaged = false
    @Published var timing = Timing.still
    @Published var sequence = ""
    @Published var ticks = 600
    @Published var stride = 2
    @Published var deforming = false
    @Published var camera = true
    @Published var lights = true

    func options(root: String?) -> USDExportOptions {
        USDExportOptions(root: root, ticks: timing == .simulate ? ticks : nil, sequence: timing == .sequence ? sequence : nil,
                         stride: timing == .still ? 1 : stride, deforming: deforming, camera: camera, lights: lights)
    }
}

/// Choices shown under the USD open panel, mirroring `USDImportOptions`.
@MainActor final class USDImportChoices: ObservableObject {
    @Published var name = ""
    @Published var underSelection = false
    @Published var camera = false
    @Published var lights = true
    @Published var dome = false
    @Published var skeletons = true
}

private struct USDExportForm: View {
    @ObservedObject var choices: USDExportChoices
    let sequences: [String]
    let root: String?

    var body: some View {
        Form {
            if let root { LabeledContent("Subtree", value: root) }
            Picker("Format", selection: $choices.packaged) {
                Text("USDA · text layer and texture folder").tag(false)
                Text("USDZ · single package").tag(true)
            }
            Picker("Time", selection: $choices.timing) {
                ForEach(USDExportChoices.Timing.allCases, id: \.self) { timing in
                    Text(timing.rawValue).tag(timing).disabled(timing == .sequence && sequences.isEmpty)
                }
            }
            if choices.timing == .sequence {
                Picker("Sequence", selection: $choices.sequence) { ForEach(sequences, id: \.self) { Text($0).tag($0) } }
            }
            if choices.timing == .simulate {
                Stepper("Ticks · \(choices.ticks)", value: $choices.ticks, in: 1...USDExportOptions.maximumTicks, step: 60)
            }
            if choices.timing != .still {
                Stepper("Sample every \(choices.stride) tick\(choices.stride == 1 ? "" : "s")", value: $choices.stride, in: 1...600)
                Toggle("Time-sample deforming meshes", isOn: $choices.deforming)
            }
            Toggle("Camera", isOn: $choices.camera)
            Toggle("Sun, lights and sky", isOn: $choices.lights)
        }.formStyle(.grouped).frame(width: 420).fixedSize(horizontal: false, vertical: true)
    }
}

private struct USDImportForm: View {
    @ObservedObject var choices: USDImportChoices
    let parent: String?

    var body: some View {
        Form {
            TextField("Asset name", text: $choices.name)
            Toggle("Attach under \(parent ?? "the selection")", isOn: $choices.underSelection).disabled(parent == nil)
            Toggle("Replace the view camera with the first USD camera", isOn: $choices.camera)
            Toggle("Lights and sun", isOn: $choices.lights)
            Toggle("DomeLight environment (EXR/HDR)", isOn: $choices.dome).disabled(!choices.lights)
            Toggle("Skeletons and skinned animations (UsdSkel)", isOn: $choices.skeletons)
        }.formStyle(.grouped).frame(width: 420).fixedSize(horizontal: false, vertical: true)
    }
}

/// The status bar item while a USD file is read or written.
struct InterchangeStatus: View {
    @ObservedObject var studio: MaterialStudio

    var body: some View {
        if let transfer = studio.transfer {
            ProgressView().controlSize(.small)
            Text(transfer).lineLimit(1).truncationMode(.middle)
            Button("Cancel") { studio.transferTask?.cancel() }.controlSize(.mini)
            Divider().frame(height: 13)
        }
    }
}

/// File menu items for USD. AppKit holds menu targets weakly, so the editor's studio state keeps this.
@MainActor final class InterchangeMenu: NSObject, NSMenuItemValidation {
    weak var editor: Editor?

    func install(in menu: NSMenu, editor: Editor) {
        self.editor = editor
        installGeometryInterchange(in: menu)
        for (title, action) in [("Import USD…", #selector(importUSD)), ("Export Scene as USD…", #selector(exportScene)),
                                ("Export Selection as USD…", #selector(exportSelection))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
    }

    @objc private func importUSD() { editor?.importUSDPanel() }
    @objc private func exportScene() { editor?.exportUSDPanel(selection: false) }
    @objc private func exportSelection() { editor?.exportUSDPanel(selection: true) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let editor, !editor.playing, editor.materialStudio.transfer == nil else { return false }
        return item.action != #selector(exportSelection) || editor.selectedIDs.count == 1
    }
}

extension Editor {
    var interchangeFolders: (models: String, textures: String) {
        if let project = try? GameProject(opening: root),
           let models = try? project.manifest.expand("@models"), let textures = try? project.manifest.expand("@textures") {
            return (models, textures)
        }
        let base = (document.flatMap { url -> String? in
            let folder = url.deletingLastPathComponent()
            guard folder.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else { return nil }
            return folder.lastPathComponent + "/"
        } ?? "") + "Assets"
        return (base + "/Models", base + "/Textures")
    }

    /// An import prefix no registered file uses yet.
    func usdImportName(for url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "/", with: "-")
        var name = stem.isEmpty ? "USD" : stem, number = 1
        while game.meridianAssets.keys.contains(where: { $0.hasPrefix(name + "/") }) { number += 1; name = "\(stem) \(number)" }
        return name
    }

    func importUSDPanel() {
        guard !playing, materialStudio.transfer == nil else { return }
        focusViewport()
        finishGesture()
        let panel = NSOpenPanel()
        panel.title = "Import USD"
        panel.allowedContentTypes = ["usda", "usdz", "usdc", "usd"].compactMap { UTType(filenameExtension: $0) }
        let choices = USDImportChoices()
        let parent = selectedIDs.count == 1 ? selectedIDs[0] : nil
        let accessory = NSHostingView(rootView: USDImportForm(choices: choices, parent: parent))
        accessory.setFrameSize(accessory.fittingSize)
        panel.accessoryView = accessory
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let name = choices.name.trimmingCharacters(in: .whitespaces)
        var options = USDImportOptions(name: name.isEmpty ? usdImportName(for: url) : name,
                                       modelFolder: interchangeFolders.models, textureFolder: interchangeFolders.textures,
                                       parent: choices.underSelection ? parent : nil, camera: choices.camera,
                                       lights: choices.lights)
        options.dome = choices.dome
        options.skeletons = choices.skeletons
        importUSD(url, options: options)
    }

    /// Read on a copy of the scene off the main actor, then install the result as one undo step.
    /// If the scene changed meanwhile, the files the import wrote are removed and nothing changes.
    func importUSD(_ url: URL, options: USDImportOptions) {
        guard !playing, materialStudio.transfer == nil else { return }
        let original = game, revision = token, assetRoot = root
        materialStudio.transfer = "Importing \(url.lastPathComponent)"
        materialStudio.transferTask = Task { [weak self] in
            let result: (game: Game, report: USDImportReport)
            do { result = try await readUSD(original.fork(), url: url, root: assetRoot, options: options) }
            catch {
                self?.materialStudio.transfer = nil
                self?.materialStudio.transferTask = nil
                if !Task.isCancelled { self?.report(error) }
                return
            }
            guard let self else { return }
            materialStudio.transfer = nil
            materialStudio.transferTask = nil
            guard !Task.isCancelled, game === original, token == revision, pending == nil, !playing else {
                discardImport(result.game, root: assetRoot, options: options)
                if !Task.isCancelled { message = "The scene changed while importing. Import again to use the current scene." }
                return
            }
            adopt(result.game, label: "Import \(options.name)")
            let roots = result.report.entities.filter { result.game.entities[$0]?.parent == options.parent }
            if let first = roots.first { setSelection(Set(roots.map(Selection.entity)), active: .entity(first)) }
            message = Self.summary(of: result.report, name: options.name)
        }
    }

    /// Remove the files an abandoned import wrote under its own name.
    private func discardImport(_ imported: Game, root: URL, options: USDImportOptions) {
        let fm = FileManager.default
        for (key, asset) in imported.meridianAssets where game.meridianAssets[key] == nil {
            if let url = try? SceneAsset.resolve(asset.path, root: root) { try? fm.removeItem(at: url) }
        }
        for folder in [options.modelFolder, options.textureFolder] {
            if let url = try? SceneAsset.resolve(folder + "/" + options.name, root: root),
               (try? fm.contentsOfDirectory(atPath: url.path))?.isEmpty == true { try? fm.removeItem(at: url) }
        }
    }

    static func summary(of report: USDImportReport, name: String) -> String {
        func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
        var lines = ["Imported \(name): \(count(report.entities.count, "object")), \(count(report.materials.count, "material")), "
                     + "\(count(report.assets.count, "file")) and \(count(report.lights, "light"))."]
        let extras = [report.camera ? "the view camera" : nil, report.sun ? "the sun" : nil].compactMap { $0 }
        if !extras.isEmpty { lines.append("Also set \(extras.joined(separator: " and ")).") }
        if !report.warnings.isEmpty {
            lines.append("Skipped or approximated:")
            lines += report.warnings.prefix(12).map { "• \($0)" }
            if report.warnings.count > 12 { lines.append("… and \(report.warnings.count - 12) more") }
        }
        return lines.joined(separator: "\n")
    }

    func exportUSDPanel(selection: Bool) {
        guard !playing, materialStudio.transfer == nil else { return }
        focusViewport()
        finishGesture()
        let root = selection ? selectedIDs.first : nil
        if selection && (root == nil || selectedIDs.count != 1) { message = "Select one object to export its subtree."; return }
        let choices = USDExportChoices()
        let sequences = game.cutscenes.keys.sorted()
        choices.sequence = sequences.contains(sequenceName) ? sequenceName : sequences.first ?? ""
        let panel = NSSavePanel()
        panel.title = selection ? "Export Selection as USD" : "Export Scene as USD"
        panel.allowedContentTypes = ["usda", "usdz"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsOtherFileTypes = false
        panel.nameFieldStringValue = (root ?? sceneName) + ".usda"
        let accessory = NSHostingView(rootView: USDExportForm(choices: choices, sequences: sequences, root: root))
        accessory.setFrameSize(accessory.fittingSize)
        panel.accessoryView = accessory
        guard panel.runModal() == .OK, let picked = panel.url else { return }
        let url = picked.deletingPathExtension().appendingPathExtension(choices.packaged ? "usdz" : "usda")
        exportUSD(to: url, options: choices.options(root: root))
    }

    /// Simulate and write on a copy off the main actor. The live scene is never touched.
    func exportUSD(to url: URL, options: USDExportOptions) {
        guard materialStudio.transfer == nil else { return }
        let source = game
        let folder = url.pathExtension.lowercased() == "usdz" ? "textures" : url.deletingPathExtension().lastPathComponent + "_textures"
        materialStudio.transfer = "Exporting \(url.lastPathComponent)"
        materialStudio.transferTask = Task { [weak self] in
            do {
                let samples = try await writeUSD(source.fork(), to: url, options: options, textureFolder: folder)
                self?.materialStudio.transfer = nil
                self?.materialStudio.transferTask = nil
                if Task.isCancelled { try? FileManager.default.removeItem(at: url); return }
                self?.message = "Exported \(url.lastPathComponent) · \(samples) sample\(samples == 1 ? "" : "s")."
            } catch {
                self?.materialStudio.transfer = nil
                self?.materialStudio.transferTask = nil
                if !Task.isCancelled { self?.report(error) }
            }
        }
    }
}

@concurrent private func readUSD(_ copy: sending Game, url: URL, root: URL, options: USDImportOptions) async throws
    -> sending (game: Game, report: USDImportReport) {
    try Task.checkCancellation()
    do {
        let report = try copy.importUSD(from: url, assetRoot: root, options: options)
        return (copy, report)
    } catch let error as USDError {
        throw StudioError.message(error.description)
    } catch let error as SceneError {
        throw StudioError.message("The scene rejected the import: \(error).")
    } catch let error as TrackError {
        throw StudioError.message("Imported animation rejected: \(error.message)")
    } catch let error as ModelingError {
        throw StudioError.message("Imported model rejected: \(error)")
    }
}

@concurrent private func writeUSD(_ copy: sending Game, to url: URL, options: USDExportOptions, textureFolder: String) async throws -> Int {
    try Task.checkCancellation()
    do {
        let package = try copy.exportUSD(options, textureFolder: textureFolder)
        try Task.checkCancellation()
        try package.write(to: url)
        return package.samples
    } catch let error as ModelingError {
        throw StudioError.message(error.description)
    }
}
#endif
