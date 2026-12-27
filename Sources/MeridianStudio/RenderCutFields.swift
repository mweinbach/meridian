#if os(macOS)
import SwiftUI
import Meridian

/// Render form rows for shots and edits: what to cover, handles, and the
/// animatic and contact-sheet variants.
struct RenderCutFields: View {
    @ObservedObject var editor: Editor
    @Binding var draft: RenderDraft

    var body: some View {
        let shots = draft.sequence.flatMap { editor.game.cutscenes[$0]?.shots } ?? []
        HStack {
            Text("Cover").foregroundStyle(Ink.muted)
            Spacer()
            Menu(title) {
                Button("Tick range") { set(.range) }
                if !shots.isEmpty {
                    Divider()
                    Button("Every shot") { set(.everyShot) }
                    ForEach(shots, id: \.name) { shot in Button("Shot \(shot.name)") { set(.shot(shot.name)) } }
                }
                if !editor.game.edits.isEmpty {
                    Divider()
                    ForEach(editor.game.edits.keys.sorted(), id: \.self) { name in
                        Button("Edit \(name)") { set(.edit(name)) }
                        Button("Every shot of \(name)") { set(.editShots(name)) }
                    }
                }
            }.menuStyle(.borderlessButton).fixedSize()
        }
        if draft.cut.takesHandles {
            HStack {
                Text("Handles · frames").foregroundStyle(Ink.muted)
                Spacer()
                NumberField(value: Double(draft.cut.handles), fieldLabel: "Handles") { draft.cut.handles = max(0, Int($0)) }.frame(width: 110)
            }
        }
        if draft.cut.whole && (draft.sequence != nil || draft.cut.edit != nil) {
            Toggle("Animatic: hold one pose per shot", isOn: Binding(get: { draft.cut.animatic }, set: {
                draft.cut.animatic = $0
                if $0 { draft.cut.contactSheet = false; draft.shutter = 0 }
            }))
            Toggle("Contact sheet: one PNG of every shot", isOn: Binding(get: { draft.cut.contactSheet }, set: {
                draft.cut.contactSheet = $0
                if $0 { draft.cut.animatic = false; draft.output = .png }
            }))
        }
    }

    private var title: String {
        switch draft.cut.source {
        case .range: "Tick range"
        case .shot(let name): "Shot \(name)"
        case .everyShot: "Every shot"
        case .edit(let name): "Edit \(name)"
        case .editShots(let name): "Every shot of \(name)"
        }
    }

    private func set(_ source: RenderCut.Source) {
        draft.cut.source = source
        if let name = draft.cut.edit, let edit = editor.game.edits[name] { draft.pictureRate = edit.pictureRate }
        if case .edit(let name) = source { draft.name = name; draft.cut.handles = 0 }
        if case .editShots(let name) = source { draft.name = name }
        if case .shot(let name) = source { draft.name = name }
        if !draft.cut.whole { draft.cut.animatic = false; draft.cut.contactSheet = false }
        if source != .range { draft.frames = nil; draft.startFrame = 0 }
    }
}
#endif
