#if os(macOS)
import Meridian
import SwiftUI

/// Edit-mode controls in the stage bar: the mode switch, element kind, x-ray and the select menu.
struct MeshEditBar: View {
    @ObservedObject var editor: Editor

    private static let kinds: [(PolyElement, String, String)] = [
        (.vertex, "smallcircle.filled.circle", "Vertices  1"), (.edge, "line.diagonal", "Edges  2"), (.face, "square.fill", "Faces  3"),
    ]

    var body: some View {
        GlyphButton("cube.transparent", editor.meshEdit == nil ? "Edit the selected object's mesh  Tab" : "Leave edit mode  Tab",
                    active: editor.meshShown != nil, action: editor.toggleMeshEdit)
            .disabled(editor.meshEdit == nil && !editor.canEnterMeshEdit)
        if let session = editor.meshShown {
            HStack(spacing: 2) {
                ForEach(Self.kinds, id: \.0) { kind, symbol, hint in
                    GlyphButton(symbol, hint, active: session.element == kind) { editor.setMeshElement(kind) }
                }
            }.padding(2).well()
            GlyphButton("circle.dotted.circle", "X-ray: pick and show elements behind the surface  Z", active: session.xray) {
                session.xray.toggle()
                editor.meshChanged()
            }
            UVEditorToggle(editor: editor)
            Menu {
                Button("All  ⌘A", action: editor.meshSelectAll)
                Button("None  ⇧⌘A", action: editor.meshSelectNone)
                Button("Invert  ⌃I", action: editor.meshInvertSelection)
                Divider()
                Button("Grow  =", action: editor.meshGrow)
                Button("Shrink  −", action: editor.meshShrink)
                Button("Linked  L", action: editor.meshSelectLinked)
                Button("Edge loops  double-click") { editor.meshSelectLoops() }
                Button("Edge rings  ⌃⌥-click") { editor.meshSelectLoops(ring: true) }
                Divider()
                Button("Sharp edges") { editor.meshSelectSimilar("sharp") }
                Button("Open edges") { editor.meshSelectSimilar("boundary") }
                Button("Coplanar faces") { editor.meshSelectSimilar("coplanar") }
                Button("Faces with the same normal") { editor.meshSelectSimilar("normal") }
                Button("Faces of the same part") { editor.meshSelectSimilar("part") }
            } label: { Text("Select") }.menuStyle(.borderlessButton).fixedSize().help("Selection commands")
            let count = session.selection.count
            Text(count == 0 ? "Nothing selected" : "\(count.formatted()) \(Self.plural(session.element, count))")
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(count == 0 ? Ink.muted : Ink.gold).lineLimit(1)
                .fixedSize().padding(.leading, 3)
        }
    }

    static func plural(_ element: PolyElement, _ count: Int) -> String {
        count == 1 ? element.rawValue : element == .vertex ? "vertices" : element.rawValue + "s"
    }
}

/// Key hints under the viewport while edit mode is on.
struct MeshEditHints: View {
    let session: MeshEdit

    var body: some View {
        if let op = session.operation {
            if op.transform != nil { hint("X Y Z", "Axis"); hint("⇧ X Y Z", "Plane") }
            if op.tool == .bevel { hint("Wheel", "Segments"); hint("⇧ Wheel", "Profile") }
            if op.tool == .loopCut { hint("Wheel", "Cuts"); hint("Click", op.sliding ? "Confirm" : "Place") }
            if op.tool == .knife || op.tool == .bisect { hint("Drag", "Cut line") } else { hint("0–9", "Value"); hint("↩", "Confirm") }
            hint("Esc", "Cancel")
        } else {
            hint("1 2 3", "Elements"); hint("G R S", "Transform"); hint("E", "Extrude"); hint("I", "Inset")
            hint("⌘B", "Bevel"); hint("⌘R", "Loop cut"); hint("K", "Knife"); hint("X", "Delete"); hint("Drag", "Box")
            hint("⌃ Drag", "Lasso"); hint("⌥ Click", "Loop"); hint("Z", "X-ray"); hint("Tab", "Done")
        }
    }

    private func hint(_ key: String, _ task: String) -> some View {
        HStack(spacing: 4) {
            Text(key).font(.system(size: 10, weight: .semibold)).padding(.horizontal, 4).frame(height: 16)
                .background(Ink.raised, in: RoundedRectangle(cornerRadius: 3))
            Text(task).foregroundStyle(Ink.muted).font(.system(size: 10))
        }
    }
}

/// The way into edit mode from the inspector's Geometry group, with why it is closed when it is.
struct MeshEditEntry: View {
    let editor: Editor
    let item: Entity

    var body: some View {
        let obstacle = editor.meshEditObstacle(item), edits = editor.game.shapes[item.mesh]?.edits?.count ?? 0
        HStack {
            Text(edits == 0 ? "No polygon edits" : "\(edits) polygon edit\(edits == 1 ? "" : "s")").foregroundStyle(Ink.muted)
            Spacer()
            Button("Edit mesh") { editor.enterMeshEdit() }.controlSize(.small).disabled(obstacle != nil).help("Edit vertices, edges and faces  Tab")
        }
        if let obstacle { Text(obstacle).font(.system(size: 10)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true) }
    }
}
#endif
