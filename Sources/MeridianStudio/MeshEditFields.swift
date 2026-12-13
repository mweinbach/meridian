#if os(macOS)
import Meridian
import SwiftUI

/// Numeric fields for one edit. `change` re-runs the edit with the new value.
struct MeshEditFields: View {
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
            }
        }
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
