#if os(macOS)
import Meridian
import SwiftUI

/// The shape's edits in order. Choosing one opens its values; the row buttons reorder it,
/// remove it, or show the mesh as it stood right after it.
struct MeshStackList: View {
    let editor: Editor
    let session: MeshEdit
    @State private var confirming = false

    var body: some View {
        let edits = session.edits
        GroupPanel("Edit stack", "square.stack.3d.up") {
            VStack(spacing: 2) {
                base
                ForEach(Array(edits.enumerated()), id: \.offset) { index, edit in
                    row(index, edit, of: edits.count)
                    if let problem = session.problem(index) {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Ink.axes[0])
                            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 7).padding(.bottom, 2)
                    }
                    if session.inspected == index { detail(index, edit, of: edits.count) }
                }
            }
            HStack(spacing: 6) {
                Button("Apply…") { confirming = true }.controlSize(.small).disabled(edits.isEmpty)
                    .help("Make the result of the edits the shape's base polygons and empty the stack")
                Button("Clear") { editor.clearMeshStack() }.controlSize(.small).disabled(edits.isEmpty)
                    .help("Remove every edit and return to the base shape")
                Spacer()
                Text("\(edits.count) / \(PolyEdit.maximumStack)").font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(edits.count > PolyEdit.maximumStack * 3 / 4 ? Ink.gold : Ink.muted)
            }.padding(.top, 3)
        }.disabled(session.operation != nil)
            .confirmationDialog("Apply \(edits.count) edit\(edits.count == 1 ? "" : "s") to the base polygons?", isPresented: $confirming) {
                Button("Apply") { editor.collapseMeshStack() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The shape restarts from its result with an empty stack and looks exactly the same: n-gons, creases, sharp edges, parts and UVs are all kept. Undo restores the stack.")
            }
    }

    private var base: some View {
        let recipe = session.recipe, current = session.rollback == 0
        return Button { editor.rollBackMesh(to: session.edits.isEmpty || current ? nil : 0) } label: {
            HStack(spacing: 7) {
                Image(systemName: recipe.source == nil ? "cube" : "shippingbox").foregroundStyle(Ink.muted).frame(width: 15)
                Text(recipe.source.map { "Mesh · \($0)" } ?? (recipe.base != nil ? "Applied polygons" : "\(recipe.kind.capitalized) · base shape")).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if current { Image(systemName: "clock.arrow.circlepath").font(.system(size: 10)).foregroundStyle(Ink.gold) }
            }.font(.system(size: 11)).padding(.horizontal, 7).frame(height: 24)
                .background(current ? Ink.gold.opacity(0.12) : Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(current ? "Showing the base shape. Click to show every edit." : "Show the shape before any edit")
    }

    private func row(_ index: Int, _ edit: PolyEdit, of count: Int) -> some View {
        let chosen = session.inspected == index, mark = session.rollback == index + 1
        let applied = index < session.shown && session.problems[index] == nil && !edit.disabled
        return HStack(spacing: 2) {
            Button {
                session.inspected = chosen ? nil : index
                editor.meshChanged()
            } label: {
                HStack(spacing: 7) {
                    Text("\(index + 1)").font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(Ink.muted).frame(width: 15)
                    Image(systemName: edit.symbol).font(.system(size: 11)).foregroundStyle(applied ? Ink.mint : Ink.muted).frame(width: 15)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(edit.title).font(.system(size: 11, weight: chosen ? .semibold : .regular))
                        let detail = edit.detail
                        if !detail.isEmpty { Text(detail).font(.system(size: 10)).foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.tail) }
                    }
                    Spacer(minLength: 0)
                    if session.problems[index] != nil {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Ink.axes[0])
                            .help("Skipped: this edit fails, so the mesh shows the stack without it")
                    }
                    if edit.select?.isIndexed == true {
                        Image(systemName: "number").font(.system(size: 9)).foregroundStyle(Ink.gold).help("Chosen by element number")
                    }
                    if mark { Image(systemName: "clock.arrow.circlepath").font(.system(size: 10)).foregroundStyle(Ink.gold) }
                }.padding(.horizontal, 7).frame(height: 34).opacity(applied ? 1 : 0.5)
                    .background(chosen ? Ink.mint.opacity(0.13) : mark ? Ink.gold.opacity(0.12) : Color.white.opacity(0.03),
                                in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).help(edit.detail.isEmpty ? edit.title : "\(edit.title) · \(edit.detail)")
                .accessibilityLabel("Edit \(index + 1), \(edit.title)\(edit.disabled ? ", off" : "")")
            GlyphButton(edit.disabled ? "eye.slash" : "eye", edit.disabled ? "Turn this edit back on" : "Turn this edit off without removing it",
                        active: !edit.disabled) { editor.setMeshEditEnabled(index, edit.disabled) }
        }
    }

    private func detail(_ index: Int, _ edit: PolyEdit, of count: Int) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 2) {
                GlyphButton("arrow.up", "Move earlier") { editor.moveMeshEdit(from: index, to: index - 1) }.disabled(index == 0)
                GlyphButton("arrow.down", "Move later") { editor.moveMeshEdit(from: index, to: index + 1) }.disabled(index + 1 >= count)
                GlyphButton("clock.arrow.circlepath", session.rollback == index + 1 ? "Show every edit" : "Roll back to here: show the mesh right after this edit",
                            active: session.rollback == index + 1) {
                    editor.rollBackMesh(to: session.rollback == index + 1 ? nil : index + 1)
                }
                Spacer()
                GlyphButton("square.and.arrow.down.on.square", "Apply up to here: bake this edit and the ones before it into the base polygons") {
                    editor.collapseMeshStack(upTo: index + 1)
                }
                GlyphButton("trash", "Remove this edit") { editor.deleteMeshEdit(index) }
            }
            MeshEditFields(editor: editor, index: index, edit: edit) { change in editor.changeMeshEdit(index, change) }
            MeshEditTarget(edit: edit)
        }.padding(8).background(Ink.inset.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Ink.border)).padding(.bottom, 3)
    }
}
#endif
