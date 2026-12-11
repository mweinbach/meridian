#if os(macOS)
import Meridian
import SwiftUI

struct RetargetPanel: View {
    let editor: Editor
    let item: Entity
    let target: Meridian.Model
    @State private var editing = false

    var body: some View {
        let sources = editor.game.meshNames.filter { name in
            guard let model = editor.game.model(name) else { return false }
            return !model.animations.isEmpty && !model.jointNames.isEmpty
        }
        GroupPanel("Retarget animation", "figure.walk") {
            if let binding = item.retarget {
                Text("\(binding.source)  /  \(binding.clip)").fontWeight(.medium).lineLimit(2)
                Text("\(Int((binding.weight * 100).rounded()))% blend  ·  \(binding.bones.count) overrides")
                    .foregroundStyle(Ink.muted)
            } else {
                Text("Transfer a clip from another skeleton to these \(target.jointNames.count) joints.")
                    .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(item.retarget == nil ? "Bind clip…" : "Edit binding…") { editing = true }
                    .disabled(sources.isEmpty)
                if item.retarget != nil { Button("Unbind") { editor.modify { $0.retarget = nil } } }
                Spacer()
                GlyphButton("square.and.arrow.down", "Import animated glTF into library") {
                    editor.importPanel(motionOnly: true)
                }
            }.controlSize(.small)
            if sources.isEmpty {
                Text("Import a skinned glTF with animation to begin.").font(.system(size: 11)).foregroundStyle(Ink.muted)
            }
        }.sheet(isPresented: $editing) {
            if let key = sources.first(where: { $0 != item.mesh }) ?? sources.first,
               let clip = editor.game.model(key)?.animations.first {
                let initial = item.retarget ?? Retarget(source: key, clip: clip)
                BindingSheet(editor: editor, target: target, sources: sources, draft: initial)
            }
        }
    }
}

/// Keep partial joint maps outside the scene. A valid mapping can require several
/// edits (e.g. swapping left and right), and applying it is one undoable change.
private struct BindingSheet: View {
    let editor: Editor
    let target: Meridian.Model
    let sources: [String]
    @State private var draft: Retarget
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    init(editor: Editor, target: Meridian.Model, sources: [String], draft: Retarget) {
        self.editor = editor
        self.target = target
        self.sources = sources
        _draft = State(initialValue: draft)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Retarget animation", systemImage: "figure.walk").font(.headline)
            if let model = editor.game.model(draft.source) {
                choice("Source", value: draft.source, options: sources, optional: false) { key in
                    guard let key, key != draft.source, let clip = editor.game.model(key)?.animations.first else { return }
                    draft.source = key
                    draft.clip = clip
                    draft.bones = [:]
                }
                choice("Clip", value: draft.clip, options: model.animations, optional: false) { value in
                    if let value { draft.clip = value }
                }
                HStack {
                    Text("Blend").foregroundStyle(Ink.muted)
                    Slider(value: $draft.weight, in: 0...1, step: 0.01).controlSize(.small)
                    Text("\(Int((draft.weight * 100).rounded()))%").monospacedDigit().frame(width: 42)
                    Toggle("Root motion", isOn: $draft.rootMotion).toggleStyle(.switch).controlSize(.small)
                }
                joints(model.jointNames, targets: target.jointNames)
                if let problem {
                    Text(problem).foregroundStyle(Ink.gold).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Apply binding") { apply(model) }.keyboardShortcut(.defaultAction)
                }
            }
        }.padding(20).frame(width: 460).font(.system(size: 12)).background(Ink.surface)
            .onChange(of: draft) { _, _ in problem = nil }
    }

    private func joints(_ names: [String], targets: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Joint overrides").panelHeading()
                Spacer()
                Button("Reset to auto") { draft.bones = [:] }.controlSize(.small).disabled(draft.bones.isEmpty)
            }
            Text("Automatic matches use joint names and aliases. Override individual pairs below.")
                .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(names, id: \.self) { name in
                        HStack {
                            Text(name).lineLimit(1).truncationMode(.middle).help(name)
                            Spacer()
                            Image(systemName: "arrow.right").foregroundStyle(Ink.muted)
                            Menu {
                                Button("Automatic") { draft.bones[name] = nil }
                                Divider()
                                ForEach(targets, id: \.self) { joint in Button(joint) { draft.bones[name] = joint } }
                            } label: {
                                Text(draft.bones[name] ?? "Automatic").lineLimit(1).truncationMode(.middle)
                                    .foregroundStyle(draft.bones[name] == nil ? Ink.muted : Ink.mint)
                            }.menuStyle(.borderlessButton).frame(width: 174)
                        }.padding(.horizontal, 9).frame(height: 26).well()
                    }
                }.padding(.trailing, 12)
            }.frame(height: min(206, CGFloat(names.count) * 32))
        }
    }

    private func apply(_ source: Meridian.Model) {
        do {
            try target.validateRetarget(draft, from: source)
            editor.modify { $0.retarget = draft; $0.animation = nil }
            dismiss()
        } catch {
            problem = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }
}
#endif
