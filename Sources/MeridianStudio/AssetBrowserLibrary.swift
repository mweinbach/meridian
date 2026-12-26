#if os(macOS)
import AppKit
import Meridian
import SwiftUI

extension Editor {
    /// Keep the selection and the link in the same undo step.
    func placeLibraryEntity(source: String, entity: String) {
        let id = name(entity)
        edit("Link \(entity)") { game in
            try game.linkAsset(source: source, entity: entity, as: id, assetRoot: root, scene: document)
            choose(.entity(id))
        }
    }

    func refreshLibraryEntity(_ id: String) {
        edit("Refresh \(id)") { try $0.refreshAsset(id, assetRoot: root, scene: document) }
    }

    func relinkLibraryEntity(_ id: String, source: String, entity: String) {
        edit("Relink \(id)") { try $0.relinkAsset(id, source: source, entity: entity, assetRoot: root, scene: document) }
    }

    func makeLibraryEntityUnique(_ id: String) {
        edit("Make \(id) Unique") { try $0.makeAssetUnique(id) }
    }
}

/// Source reads are explicit. Redrawing the browser, scrubbing the timeline
/// and reopening a scene must never trigger a library reload.
struct AssetBrowserLibrary: View {
    @ObservedObject var editor: Editor
    @State private var presented = false
    @State private var source = ""
    @State private var originals = [String]()
    @State private var original = ""
    @State private var instance = ""
    @State private var report: AssetLinkReport?
    init(editor: Editor) { self.editor = editor }
    @State private var issue: String?

    var body: some View {
        Button {
            if case .entity(let id) = editor.selection, editor.game.assetLinks[id] != nil {
                instance = id
            } else {
                instance = editor.game.assetLinks.keys.sorted().first ?? ""
            }
            report = nil
            issue = nil
            presented = true
        } label: {
            Label("Libraries", systemImage: "link").font(.system(size: 11))
        }
        .controlSize(.small)
        .disabled(editor.playing)
        .popover(isPresented: $presented) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Link from a Meridian library").font(.headline)
                HStack {
                    TextField("Project-relative scene or project folder", text: $source)
                        .onSubmit { readLibrary() }
                        .onChange(of: source) { _, _ in originals.removeAll() }
                    Button("Read Library") { readLibrary() }.disabled(source.isEmpty)
                }
                Text("Asset root  " + editor.root.path).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head)
                if !originals.isEmpty {
                    HStack {
                        Picker("Source object", selection: $original) {
                            ForEach(originals, id: \.self) { Text($0).tag($0) }
                        }
                        Button("Link") {
                            editor.placeLibraryEntity(source: source, entity: original)
                            if case .entity(let id) = editor.selection { instance = id }
                            report = nil
                        }
                    }
                }
                if let issue { Text(issue).foregroundStyle(.orange).textSelection(.enabled) }
                if !editor.game.assetLinks.isEmpty {
                    Divider()
                    Picker("Scene instance", selection: $instance) {
                        ForEach(editor.game.assetLinks.keys.sorted(), id: \.self) { Text($0).tag($0) }
                    }
                    .onChange(of: instance) { _, _ in report = nil }
                    if let link = editor.game.assetLinks[instance] {
                        Text(link.source + "  /  " + link.original).textSelection(.enabled)
                        HStack {
                            Button("Check Source") { checkSource() }
                            Button("Refresh") { editor.refreshLibraryEntity(instance); checkSource() }
                            Button("Relink") {
                                editor.relinkLibraryEntity(instance, source: source, entity: original)
                                checkSource()
                            }
                            .disabled(originals.isEmpty)
                            .help("Choose a replacement source object above, then relink this instance.")
                            Button("Make Unique") {
                                editor.makeLibraryEntityUnique(instance)
                                instance = editor.game.assetLinks.keys.sorted().first ?? ""
                                report = nil
                            }
                            .help("Keep the local copy and its overrides, and stop following the library.")
                        }
                        if let report, report.name == instance {
                            Text(report.state.rawValue.capitalized + " · " + String(report.revision.prefix(12)))
                                .font(.system(.body, design: .monospaced))
                            if let detail = report.detail { Text(detail).foregroundStyle(.orange) }
                            if !report.overrides.isEmpty {
                                Text("Local overrides  " + report.overrides.joined(separator: ", "))
                            }
                            if !report.dependencies.isEmpty {
                                Text("Files  " + report.dependencies.joined(separator: ", ")).lineLimit(3)
                            }
                        }
                    }
                }
            }
            .font(.callout).controlSize(.small).padding(16).frame(width: 450, alignment: .leading)
        }
    }

    private func readLibrary() {
        do {
            originals = try Game.libraryEntities(source: source, assetRoot: editor.root)
            original = originals.first ?? ""
            issue = originals.isEmpty ? "The library contains no objects." : nil
        } catch {
            originals = []
            issue = String(describing: error)
        }
    }

    private func checkSource() {
        do {
            report = try editor.game.assetLinkStatus(instance, assetRoot: editor.root, scene: editor.document)
            issue = nil
        } catch {
            report = nil
            issue = String(describing: error)
        }
    }
}
#endif
