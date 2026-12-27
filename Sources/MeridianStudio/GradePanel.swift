#if os(macOS)
import Foundation
import Meridian
import SwiftUI

/// Route controls are a draft until Apply. Keep the source stroke so a
/// document undo while drafting cannot overwrite an unrelated history slot.
struct GradeDraft {
    var mode = TerrainEdit.Mode.road
    var points = [D3]()
    var selected = 0
    var radius = 6.0
    var shoulder = 0.4
    var index: Int?
    var original: TerrainEdit?
    var street = TerrainStreet(name: "Quay", route: 0)

    var edit: TerrainEdit? {
        guard let first = points.first, points.count >= 2 else { return nil }
        return TerrainEdit(center: SIMD2(first.x, first.z), radius: radius, mode: mode, value: first.y,
                           falloff: shoulder, knots: Array(points.dropFirst()))
    }

    var preview: [D3] { edit?.gradeGuide ?? [] }

    mutating func add(_ p: D3, moving: Bool) {
        if moving && points.indices.contains(selected) { points[selected] = p }
        else if points.count < 65 { selected = points.count; points.append(p) }
    }

    mutating func select(_ i: Int, in edits: [TerrainEdit]) {
        guard edits.indices.contains(i), edits[i].mode.isRoute else { self = GradeDraft(); return }
        let e = edits[i]
        index = i
        original = e
        mode = e.mode
        selected = 0
        points = e.controls
        radius = e.radius
        shoulder = e.falloff
        street.route = i
    }

    func matches(_ edits: [TerrainEdit]) -> Bool {
        guard let index else { return true }
        return edits.indices.contains(index) && edits[index] == original
    }
}

extension Editor {
    func commitGrade() {
        guard let edit = gradeDraft.edit, edit.isValid, gradeDraft.matches(game.terrainEdits) else { return }
        var history = game.terrainEdits
        let i = gradeDraft.index ?? history.count
        if i == history.count { history.append(edit) }
        else { history[i] = edit }
        self.edit("Grade " + edit.mode.rawValue) { try $0.replaceTerrainEdits(history) }
        if game.terrainEdits == history { gradeDraft.select(i, in: history) }
    }

    func removeGrade() {
        guard let i = gradeDraft.index, gradeDraft.matches(game.terrainEdits) else { return }
        var history = game.terrainEdits
        history.remove(at: i)
        edit("Remove grade") { try $0.replaceTerrainEdits(history) }
        if game.terrainEdits == history { gradeDraft = GradeDraft() }
    }

    func buildStreet() {
        guard gradeDraft.matches(game.terrainEdits), gradeDraft.index != nil, gradeDraft.edit == gradeDraft.original else { return }
        let layout = gradeDraft.street
        edit("Place " + layout.name) { game in
            let ids = try game.placeStreet(layout)
            self.message = "Placed \(ids.count) lots along \(layout.name)"
        }
    }
}

struct GradePanel: View {
    @ObservedObject var editor: Editor
    private var draft: GradeDraft { editor.gradeDraft }
    private var edits: [TerrainEdit] { editor.game.terrainEdits }

    var body: some View {
        Group {
            HStack {
                Menu(draft.index.map { "Edit #\($0)" } ?? "New path") {
                    Button("New path") { editor.gradeDraft = GradeDraft() }
                    ForEach(edits.indices.filter { edits[$0].mode.isRoute }, id: \.self) { i in
                        Button("\(edits[i].mode.rawValue.capitalized) #\(i)") { editor.gradeDraft.select(i, in: edits) }
                    }
                }
                Picker("Grade", selection: $editor.gradeDraft.mode) {
                    Text("Road").tag(TerrainEdit.Mode.road)
                    Text("River").tag(TerrainEdit.Mode.river)
                }.pickerStyle(.segmented).labelsHidden()
            }
            Text("Click ground to add a control. Shift-click to move the selected point. Enter target deck or bed elevations in metres.")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(Ink.muted)
            number("Half-width · m", draft.radius) { editor.gradeDraft.radius = min(32, max(2, $0)) }
            number("Bank fraction", draft.shoulder) { editor.gradeDraft.shoulder = min(0.8, max(0.15, $0)) }
            controls
            if !draft.matches(edits) {
                Text("History changed. Reopen the path before editing.").foregroundStyle(.orange)
            } else if let edit = draft.edit, !edit.isValid {
                Text("Space controls 1–256 m apart, up to 2,048 m total and ±1,024 m Y.").foregroundStyle(.orange)
            }
            HStack {
                Button("Apply grade") { editor.commitGrade() }
                    .disabled(draft.edit?.isValid != true || !draft.matches(edits) || draft.edit == draft.original)
                Button("Delete path", role: .destructive) { editor.removeGrade() }
                    .disabled(draft.index == nil || !draft.matches(edits))
            }
            if draft.index != nil && draft.matches(edits) && draft.edit == draft.original {
                Divider()
                street
            }
        }.controlSize(.small).font(.system(size: 11))
    }

    @ViewBuilder private var controls: some View {
        if draft.points.indices.contains(draft.selected) {
            let i = draft.selected, p = draft.points[i]
            HStack {
                Picker("Point", selection: $editor.gradeDraft.selected) {
                    ForEach(draft.points.indices, id: \.self) { Text("\($0 + 1) of \(draft.points.count)").tag($0) }
                }
                Button("Insert") {
                    let mid = (p + draft.points[i + 1]) * 0.5
                    editor.gradeDraft.points.insert(mid, at: i + 1)
                    editor.gradeDraft.selected = i + 1
                }.disabled(i + 1 >= draft.points.count || draft.points.count >= 65)
                Button("Drop") {
                    editor.gradeDraft.points.remove(at: i)
                    editor.gradeDraft.selected = max(0, i - 1)
                }
            }
            number("X", p.x) { editor.gradeDraft.points[i].x = min(1e13, max(-1e13, $0)) }
            number("Grade Y", p.y) { editor.gradeDraft.points[i].y = min(1024, max(-1024, $0)) }
            number("Z", p.z) { editor.gradeDraft.points[i].z = min(1e13, max(-1e13, $0)) }
            Button("Level at selected height") {
                for j in draft.points.indices { editor.gradeDraft.points[j].y = p.y }
            }.disabled(draft.points.count < 2)
        }
    }

    @ViewBuilder private var street: some View {
        Text("Street frontage").fontWeight(.medium)
        TextField("New lot prefix", text: $editor.gradeDraft.street.name)
        Picker("Modules", selection: $editor.gradeDraft.street.source) {
            Text("Shops").tag(String?.none)
            ForEach(editor.game.meshNames, id: \.self) { name in Text(name).tag(Optional(name)) }
        }
        Picker("Bank", selection: $editor.gradeDraft.street.side) {
            ForEach(TerrainStreet.Side.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }.pickerStyle(.segmented)
        number("Spacing · m", draft.street.spacing) { editor.gradeDraft.street.spacing = min(128, max(6, $0)) }
        number("Setback · m", draft.street.setback) { editor.gradeDraft.street.setback = min(64, max(0, $0)) }
        number("Seed", Double(draft.street.seed)) {
            editor.gradeDraft.street.seed = Int(min(Double(Int32.max), max(0, $0.rounded())))
        }
        Button("Bake editable lots") { editor.buildStreet() }
        Text("Uses dry, open lots. Foundations and buildings become ordinary objects. Later path edits leave them in place.")
            .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
    }
}
#endif
