#if os(macOS)
import Meridian
import SwiftUI

/// The scene's named materials: browse with swatches, create, rename, duplicate,
/// delete, select users and drag a material onto an object to assign it.
struct MaterialLibraryPanel: View {
    @ObservedObject var editor: Editor
    @ObservedObject var studio: MaterialStudio
    @State private var query = ""
    @State private var sort = MaterialSort.name
    @State private var deleting: String?

    var body: some View {
        let names = editor.materialNames(matching: query, sort: sort)
        let counts = editor.materialUseCounts
        let focused = studio.focused.flatMap { editor.game.visualMaterials[$0] == nil ? nil : $0 }
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Library").panelHeading()
                Text("\(editor.game.visualMaterials.count)").font(.system(size: 10, weight: .medium)).foregroundStyle(Ink.muted)
                Spacer()
                GlyphButton("point.3.connected.trianglepath.dotted", "Open Texture Graph Editor  ⌥⌘G") {
                    editor.openTextureGraph()
                }
                Menu {
                    Button("Empty Material") { focus(editor.createMaterial()) }
                    Button("From Selected Object") { focus(editor.saveSelectionAsMaterial()) }.disabled(editor.entity == nil)
                    Section("Presets") {
                        ForEach(VisualMaterial.presets.keys.sorted(), id: \.self) { key in
                            Button(key.prefix(1).uppercased() + key.dropFirst()) { focus(editor.createMaterial(from: key)) }
                        }
                    }
                } label: {
                    Image(systemName: "plus").font(.system(size: 13, weight: .medium)).foregroundStyle(Ink.mint)
                }.menuStyle(.borderlessButton).fixedSize().help("New material")
            }.padding(.horizontal, 15).frame(height: 36)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Ink.muted)
                TextField("Filter materials", text: $query).textFieldStyle(.plain)
                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain) }
                Picker("Sort", selection: $sort) {
                    ForEach(MaterialSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.menu).fixedSize().help("Sort by name or by number of users")
            }.padding(.horizontal, 9).frame(height: 28).well().padding(.horizontal, 11).padding(.bottom, 8)
            if names.isEmpty {
                Text(editor.game.visualMaterials.isEmpty
                     ? "No shared materials yet. Create one from a preset or from the selected object, then drag it onto objects."
                     : "No material matches “\(query)”.")
                    .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 15).padding(.vertical, 10)
            }
            LazyVStack(spacing: 1) {
                ForEach(names, id: \.self) { name in row(name, users: counts[name] ?? 0, active: name == focused) }
            }.padding(.horizontal, 7)
            if let focused { detail(focused, users: counts[focused] ?? 0) }
        }
        .onAppear { editor.enableMaterialDrops() }
    }

    private func focus(_ name: String?) { if let name { studio.focused = name } }

    private func row(_ name: String, users: Int, active: Bool) -> some View {
        HStack(spacing: 8) {
            editor.swatch(name, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1).truncationMode(.middle).fontWeight(active ? .semibold : .regular)
                Text(users == 0 ? "Unused" : "\(users) object\(users == 1 ? "" : "s")")
                    .font(.system(size: 10)).foregroundStyle(Ink.muted)
            }
            Spacer(minLength: 0)
            if editor.game.materialIsAnimated(name) {
                Image(systemName: "waveform.path").font(.system(size: 10)).foregroundStyle(Ink.gold).help("Animated in a sequence or loop")
            }
            Button { editor.selectMaterialUsers(name) } label: {
                Image(systemName: "scope").font(.system(size: 11)).foregroundStyle(Ink.muted).frame(width: 20, height: 24)
            }.buttonStyle(.plain).disabled(users == 0).help("Select the objects that use \(name)")
        }
        .padding(.horizontal, 7).frame(height: 38).contentShape(Rectangle())
        .foregroundStyle(active ? Ink.mint : Ink.text)
        .background(active ? Ink.mint.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .onTapGesture { studio.focused = name }
        .draggable(Editor.materialDragPrefix + name) {
            HStack { editor.swatch(name, size: 22); Text(name) }.padding(6).background(Ink.raised, in: RoundedRectangle(cornerRadius: 5))
        }
        .contextMenu {
            Button("Assign to Selection") { editor.assignMaterial(name, to: editor.selectedIDs) }.disabled(editor.selectedIDs.isEmpty)
            Button("Select Users") { editor.selectMaterialUsers(name) }.disabled(users == 0)
            Button("Edit Texture Graph") { editor.openTextureGraph(named: name) }
            Divider()
            Button("Duplicate") { focus(editor.duplicateMaterial(name)) }
            Button("Delete…") { if users == 0 { editor.deleteMaterial(name) } else { deleting = name } }
        }
        .popover(isPresented: Binding(get: { deleting == name }, set: { if !$0 { deleting = nil } }), arrowEdge: .leading) {
            DeleteMaterialForm(editor: editor, name: name, users: users) { deleting = nil }
        }
        .help("Drag onto an object in the viewport or the hierarchy to assign")
        .accessibilityElement(children: .combine).accessibilityAddTraits(active ? .isSelected : [])
    }

    @ViewBuilder private func detail(_ name: String, users: Int) -> some View {
        Divider().padding(.top, 8)
        HStack(spacing: 10) {
            editor.swatch(name, size: 58)
            VStack(alignment: .leading, spacing: 5) {
                Entry(value: name, numeric: false, fieldLabel: "Material name") { text in
                    let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    editor.renameMaterial(name, to: key)
                    if editor.game.visualMaterials[key] != nil { focus(key) }
                }
                    .padding(.horizontal, 8).frame(height: 26).well()
                HStack(spacing: 2) {
                    Text(users == 0 ? "Unused" : "\(users) user\(users == 1 ? "" : "s")").font(.system(size: 11)).foregroundStyle(Ink.muted)
                    Spacer()
                    GlyphButton("point.3.connected.trianglepath.dotted", "Edit Texture Graph") { editor.openTextureGraph(named: name) }
                    GlyphButton("plus.square.on.square", "Duplicate") { focus(editor.duplicateMaterial(name)) }
                    GlyphButton("trash", "Delete material") { if users == 0 { editor.deleteMaterial(name) } else { deleting = name } }
                }
            }
        }.padding(.horizontal, 14).padding(.vertical, 10)
        MaterialEditorPanel(editor: editor, name: name)
    }
}

/// The choice of what happens to a deleted material's users.
private struct DeleteMaterialForm: View {
    @ObservedObject var editor: Editor
    let name: String
    let users: Int
    let done: () -> Void
    @State private var fate = 0
    @State private var replacement = "matte"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Delete “\(name)”").font(.system(size: 13, weight: .semibold))
            Text("\(users) object\(users == 1 ? " uses" : "s use") it. Their tracks for this material are removed too.")
                .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            Picker("Users", selection: $fate) {
                Text("Keep their current look").tag(0).disabled(editor.game.visualMaterials[name]?.shaderGraph != nil)
                Text("Use another material").tag(1)
                Text("Show their own surface").tag(2)
            }.pickerStyle(.radioGroup).labelsHidden()
            if fate == 1 {
                choice("Material", value: replacement, options: editor.materialChoices.filter { $0 != name }, optional: false) {
                    if let key = $0 { replacement = key }
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button("Delete") {
                    editor.deleteMaterial(name, users: fate == 0 ? .bake : fate == 1 ? .reassign(replacement) : .unbind)
                    done()
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(14).frame(width: 290)
            .onAppear { if editor.game.visualMaterials[name]?.shaderGraph != nil { fate = 1 } }
    }
}
#endif

#if os(macOS)
/// The Inspector header's third tab.
struct MaterialsTab: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let selected = editor.showingMaterials && !editor.showingMission
        Button {
            editor.showingMission = false
            editor.showingMaterials = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "circle.hexagongrid")
                if selected { Text("Materials").fixedSize() }
                if !editor.game.visualMaterials.isEmpty {
                    Text("\(editor.game.visualMaterials.count)").font(.system(size: 10, weight: .bold)).foregroundStyle(Ink.gold)
                }
            }.font(.system(size: 11, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 8).frame(height: 26).foregroundStyle(selected ? Ink.mint : Ink.muted)
                .background(selected ? Ink.mint.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }.buttonStyle(.plain).help("Materials: browse and edit the scene's shared materials")
            .accessibilityLabel("Materials")
    }
}
#endif
