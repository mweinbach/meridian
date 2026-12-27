#if os(macOS)
import AppKit
import Meridian
import SwiftUI

extension Editor {
    /// Keep the selection and the link in the same undo step.
    func placeLibraryEntity(source: String, entity: String, scope: LibraryScope = .hierarchy,
                            bindings: [String: String] = [:]) {
        let id = name(entity)
        edit("Link \(entity)") { game in
            try game.linkAsset(source: source, entity: entity, as: id, assetRoot: root, scene: document,
                               scope: scope, bindings: bindings)
            choose(.entity(id))
        }
    }

    func refreshLibraryEntity(_ id: String, discardRemoved: Set<String> = []) {
        edit("Refresh \(id)") {
            try $0.refreshAsset(id, assetRoot: root, scene: document, discardRemoved: discardRemoved)
        }
    }

    func relinkLibraryEntity(_ id: String, source: String, entity: String, bindings: [String: String]? = nil) {
        edit("Relink \(id)") {
            try $0.relinkAsset(id, source: source, entity: entity, assetRoot: root, scene: document, bindings: bindings)
        }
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
    @State private var editingBindings = false
    @State private var source = ""
    @State private var originals = [String]()
    @State private var original = ""
    @State private var scope = LibraryScope.hierarchy
    @State private var bindings = [String: String]()
    @State private var external = ""
    @State private var destination = ""
    @State private var instance = ""
    @State private var report: AssetLinkReport?
    init(editor: Editor) { self.editor = editor }
    @State private var issue: String?

    var body: some View {
        Button {
            if case .entity(let id) = editor.selection, let owner = editor.game.assetInstance(containing: id) {
                instance = owner
            } else {
                instance = editor.game.assetLinks.keys.sorted().first ?? ""
            }
            report = nil
            bindings = [:]
            editingBindings = false
            scope = editor.game.assetLinks[instance]?.scope ?? .hierarchy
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
                Picker("Include", selection: $scope) {
                    Text("Hierarchy").tag(LibraryScope.hierarchy)
                    Text("Collection").tag(LibraryScope.collection)
                    Text("Entity only").tag(LibraryScope.entity)
                }
                .pickerStyle(.segmented)
                .onChange(of: scope) { _, _ in originals = []; bindings = [:]; editingBindings = false }
                HStack {
                    TextField("Project-relative scene or project folder", text: $source)
                        .onSubmit { readLibrary() }
                        .onChange(of: source) { _, _ in originals.removeAll(); bindings = [:]; editingBindings = false }
                    Button("Read Library") { readLibrary() }.disabled(source.isEmpty)
                }
                Text("Asset root  " + editor.root.path).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head)
                if !originals.isEmpty {
                    HStack {
                        Picker(scope == .collection ? "Collection" : "Source object", selection: $original) {
                            ForEach(originals, id: \.self) { Text($0).tag($0) }
                        }
                        Button("Link") {
                            editor.placeLibraryEntity(source: source, entity: original, scope: scope, bindings: bindings)
                            if case .entity(let id) = editor.selection, editor.game.assetLinks[id] != nil { instance = id }
                            report = nil
                        }
                    }
                    DisclosureGroup("External bindings (\(bindings.count))") {
                        HStack {
                            TextField("External source ID", text: $external)
                            Picker("Bind to", selection: $destination) {
                                Text("Choose entity").tag("")
                                ForEach(editor.game.entities.keys.sorted(), id: \.self) { Text($0).tag($0) }
                            }
                            Button("Bind") {
                                bindings[external] = destination
                                editingBindings = true
                                external = ""
                            }.disabled(external.isEmpty || destination.isEmpty)
                        }
                        ForEach(bindings.keys.sorted(), id: \.self) { key in
                            HStack {
                                Text(key + " → " + (bindings[key] ?? ""))
                                Button("Remove") { bindings[key] = nil }
                            }
                        }
                    }
                }
                if let issue { Text(issue).foregroundStyle(.orange).textSelection(.enabled) }
                if !editor.game.assetLinks.isEmpty {
                    Divider()
                    Picker("Scene instance", selection: $instance) {
                        ForEach(editor.game.assetLinks.keys.sorted(), id: \.self) { Text($0).tag($0) }
                    }
                    .onChange(of: instance) { _, _ in
                        report = nil
                        bindings = [:]
                        editingBindings = false
                    }
                    if let link = editor.game.assetLinks[instance] {
                        Text(link.source + "  /  " + link.original).textSelection(.enabled)
                        Text("\(link.scope.rawValue.capitalized) · \(link.members.count) objects").foregroundStyle(.secondary)
                        if !link.bindings.isEmpty {
                            Text(link.bindings.keys.sorted().map { $0 + " → " + (link.bindings[$0] ?? "") }.joined(separator: ", "))
                            Button("Edit Bindings Above") { bindings = link.bindings; editingBindings = true }
                                .disabled(originals.isEmpty)
                        }
                        HStack {
                            Button("Check Source") { checkSource() }
                            Button("Refresh") { editor.refreshLibraryEntity(instance); checkSource() }
                            Button("Relink") {
                                editor.relinkLibraryEntity(instance, source: source, entity: original,
                                                           bindings: editingBindings ? bindings : nil)
                                checkSource()
                            }
                            .disabled(originals.isEmpty || scope != link.scope)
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
                            if !report.removedOverrides.isEmpty {
                                Button("Discard removed members and refresh", role: .destructive) {
                                    editor.refreshLibraryEntity(instance, discardRemoved: Set(report.removedOverrides))
                                    checkSource()
                                }
                                Text(report.removedOverrides.joined(separator: ", ")).textSelection(.enabled)
                            }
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
            if scope == .collection {
                originals = try Game.libraryCollections(source: source, assetRoot: editor.root)
            } else {
                originals = try Game.libraryEntities(source: source, assetRoot: editor.root)
            }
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
