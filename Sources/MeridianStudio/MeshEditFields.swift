#if os(macOS)
import Meridian
import SwiftUI

/// Fields for one edit. `change` re-runs the edit with the new value; `index` is its place in
/// the stack, for the controls that read the scene or the selection.
struct MeshEditFields: View {
    let editor: Editor
    let index: Int
    let edit: PolyEdit
    let change: ((inout PolyEdit) -> Void) -> Void

    var body: some View {
        ForEach(edit.fields) { field in
            switch field.control {
            case .number(let get, let set): number(field.id, get(edit)) { v in change { set(&$0, v) } }
            case .integer(let range, let get, let set):
                HStack(spacing: 4) {
                    Text(field.id).foregroundStyle(Ink.muted)
                    Spacer()
                    GlyphButton("minus", "One fewer") { change { set(&$0, get(edit) - 1) } }.disabled(get(edit) <= range.lowerBound)
                    NumberField(value: Double(get(edit)), fieldLabel: field.id) { v in
                        guard let whole = Int(exactly: v.rounded()) else { NSSound.beep(); return }
                        change { set(&$0, whole) }
                    }.frame(width: 49)
                    GlyphButton("plus", "One more") { change { set(&$0, get(edit) + 1) } }.disabled(get(edit) >= range.upperBound)
                }
            case .vector(let get, let set):
                vector(field.id, get(edit)) { axis, v in
                    change { var next = get($0); next[axis] = v; set(&$0, next) }
                }
            case .choice(let options, let get, let set):
                choice(field.id, value: get(edit), options: options, optional: false) { picked in
                    if let picked { change { set(&$0, picked) } }
                }
            case .toggle(let get, let set):
                Toggle(field.id, isOn: Binding(get: { get(edit) }, set: { on in change { set(&$0, on) } })).controlSize(.small)
            case .asset(let list, let none, let get, let set):
                let options: [String] = switch list {
                case .operand: editor.meshShown.map { editor.meshOperands(for: $0.key) } ?? []
                case .texture: editor.game.textureNames
                case .curve: editor.meshShown.map { editor.meshCurves(for: $0.key) } ?? []
                }
                let value = get(edit)
                choice(field.id, value: value.map { options.contains($0) ? $0 : "\($0) (missing)" }, options: options,
                       optional: none != nil, fallback: none ?? "Choose…") { picked in change { set(&$0, picked) } }
            case .modelPart(let asset, let get, let set):
                if let name = asset(edit), let model = editor.game.model(name) {
                    let parts = model.parts.enumerated().map { "\($0.offset) \($0.element.materialName ?? "(unnamed)")" }
                    let value = get(edit).flatMap { part in (try? part.resolve(in: model, named: name)).map { parts[$0] } ?? part.description }
                    choice(field.id, value: value, options: parts, fallback: "All parts") { picked in
                        change { set(&$0, picked.flatMap { parts.firstIndex(of: $0) }.map(ModelPartReference.index)) }
                    }
                }
            case .points(let range, let get, let set):
                MeshPointList(label: field.id, points: get(edit), range: range) { points in change { set(&$0, points) } }
            case .seed(let get, let set):
                HStack(spacing: 4) {
                    Text(field.id).foregroundStyle(Ink.muted)
                    Spacer()
                    NumberField(value: Double(get(edit)), fieldLabel: field.id) { v in
                        guard let whole = Int(exactly: v.rounded()), (0...Int(Int32.max)).contains(whole) else { NSSound.beep(); return }
                        change { set(&$0, whole) }
                    }.frame(width: 80)
                    GlyphButton("dice", "Another seed") { change { set(&$0, Int.random(in: 1...Int(Int32.max))) } }
                }
            case .text(let get, let set):
                MeshNameField(label: field.id, value: get(edit)) { text in change { set(&$0, text) } }
            case .seams(let count):
                let n = count(edit)
                HStack(spacing: 6) {
                    Text("\(n) seam edge\(n == 1 ? "" : "s")").foregroundStyle(Ink.muted)
                    Spacer()
                    Button("From selection") { editor.setUnwrapSeams(index) }.controlSize(.mini)
                        .help("Use the selected edges as seams. Pick them on the mesh just before or after this unwrap.")
                    Button("Clear") { change { $0.modifier.seams = nil } }.controlSize(.mini).disabled(n == 0)
                }
            }
        }
    }
}

/// A name typed in place, committed on Return or when the field loses focus.
struct MeshNameField: View {
    let label: String
    let value: String
    let commit: (String) -> Void
    @State private var draft = ""

    var body: some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(Ink.muted)
            TextField(label, text: $draft).textFieldStyle(.roundedBorder).controlSize(.small)
                .onSubmit { if draft != value { commit(draft) } }
        }
        .onAppear { draft = value }
        .onChange(of: value) { _, next in draft = next }
    }
}

/// What an edit acts on, with a warning when its selector names element numbers.
struct MeshEditTarget: View {
    let edit: PolyEdit

    var body: some View {
        if !PolyEdit.whole.contains(edit.kind) {
            let target = edit.select.map(\.summary) ?? "whole mesh"
            VStack(alignment: .leading, spacing: 3) {
                Text("Acts on \(target)").font(.system(size: 10)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                if edit.select?.isIndexed == true {
                    Label("Chosen by element number. An earlier edit that changes the topology moves it.", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 10)).foregroundStyle(Ink.gold).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
#endif
