#if os(macOS)
import Meridian
import SwiftUI

extension Editor {
    /// The session for views: the same check as `meshSession`, without changing anything.
    var meshShown: MeshEdit? {
        meshEdit.flatMap { !playing && tool != .sculpt && selection == .entity($0.entity) && game.shapes[$0.key] != nil ? $0 : nil }
    }
}

/// The right column in edit mode: the last operation, the tools, the edit stack and counts.
struct MeshEditPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "cube.transparent").foregroundStyle(Ink.mint)
                Text("Edit mesh").font(.system(size: 12, weight: .semibold))
                Text(editor.meshShown?.key ?? "").foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Button(action: editor.leaveMeshEdit) {
                    Text("Done").font(.system(size: 11, weight: .semibold)).padding(.horizontal, 10).frame(height: 25)
                        .foregroundStyle(Ink.mint).background(Ink.mint.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                }.buttonStyle(.plain).help("Leave edit mode  Tab")
            }.padding(.horizontal, 12).frame(height: 42)
            if let session = editor.meshShown {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        shapeKeyBanner
                        notes(session)
                        MeshLastOperation(editor: editor, session: session)
                        MeshStackList(editor: editor, session: session)
                        MeshRetopologyPanel(editor: editor, session: session)
                        MeshToolList(editor: editor, session: session)
                        shading(session)
                        MeshTopologyPanel(topology: session.topology)
                    }.padding(.bottom, 14)
                }
            } else { Spacer() }
        }
    }

    @ViewBuilder private var shapeKeyBanner: some View {
        if let draft = editor.shapeKeyDraft, editor.meshShown?.entity == draft.draftEntity {
            GroupPanel("Shape key cage", "slider.horizontal.3") {
                Text("Move vertices (keep topology) for '\(draft.name)' on \(draft.binding).")
                    .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Button("Save shape key") { _ = editor.commitShapeKeyFromMeshEditCage() }
                    Button("Cancel") { editor.cancelShapeKeyFromMeshEditCage() }
                }.controlSize(.small)
            }
        } else {
            let matching = editor.shapeKeyBindingsForMeshEdit()
            if !matching.isEmpty {
                GroupPanel("Shape key", "slider.horizontal.3", expanded: false) {
                    Menu("New key from cage") {
                        ForEach(matching, id: \.self) { binding in
                            Button(binding) { _ = editor.addShapeKeyFromMeshEditCage(to: binding) }
                        }
                    }.controlSize(.small).fixedSize()
                        .help("Save this mesh-edit cage as a shape key on a binding with matching topology")
                }
            }
        }
    }

    @ViewBuilder private func notes(_ session: MeshEdit) -> some View {
        let instances = editor.meshInstances(of: session.key), kind = session.recipe.kind
        VStack(alignment: .leading, spacing: 5) {
            Text(instances > 1 ? "\(kind.capitalized) · Edits apply to all \(instances) objects that use this shape."
                 : "\(kind.capitalized) · \(session.edits.isEmpty ? "No edits yet." : "\(session.edits.count) edit\(session.edits.count == 1 ? "" : "s") on the base shape.")")
                .font(.system(size: 10)).foregroundStyle(instances > 1 ? Ink.gold : Ink.muted).fixedSize(horizontal: false, vertical: true)
            if let rollback = session.rollback {
                HStack(spacing: 6) {
                    Label("Showing \(rollback) of \(session.edits.count) edits. New edits go in here.", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 10)).foregroundStyle(Ink.gold).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Show all") { editor.rollBackMesh(to: nil) }.controlSize(.mini)
                }
            }
        }.padding(.horizontal, 15).padding(.bottom, 10)
    }

    private func shading(_ session: MeshEdit) -> some View {
        GroupPanel("Shading", "circle.lefthalf.filled", expanded: false) {
            let angle = session.recipe.smoothing
            Toggle("Smooth across soft edges", isOn: Binding(get: { angle != nil }, set: { editor.setMeshSmoothing($0 ? .pi / 6 : nil) }))
                .controlSize(.small)
            if let angle {
                number("Smoothing angle · °", Double(angle) * 180 / .pi) { editor.setMeshSmoothing(Float(min(180, max(0, $0)) * .pi / 180)) }
            }
            Text("Edges bent past the angle, and edges marked sharp, stay hard.").font(.system(size: 10)).foregroundStyle(Ink.muted)
                .fixedSize(horizontal: false, vertical: true)
        }.disabled(session.operation != nil)
    }
}

/// The edit just made, with its values open to change as the same undo step; or the tool in use.
private struct MeshLastOperation: View {
    let editor: Editor
    let session: MeshEdit

    var body: some View {
        if let op = session.operation {
            GroupPanel(op.tool.rawValue, PolyEdit.symbols[op.tool.kind] ?? "square.dashed") {
                Text(op.summary).font(.system(size: 11, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
                if let note = op.note { Text(note).font(.system(size: 10)).foregroundStyle(Ink.gold).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Button("Confirm") { editor.confirmMeshOperation() }.controlSize(.small).disabled(op.edit == nil)
                    Button("Cancel") { editor.cancelMeshOperation() }.controlSize(.small)
                }
            }
        } else if let last = editor.meshAdjustable {
            GroupPanel("Last operation", "slider.horizontal.3") {
                HStack(spacing: 6) {
                    Image(systemName: last.edit.symbol).foregroundStyle(Ink.mint).frame(width: 15)
                    Text(last.edit.title).fontWeight(.semibold)
                    Spacer()
                    Text("one undo step").font(.system(size: 10)).foregroundStyle(Ink.muted)
                }
                if last.edit.fields.isEmpty {
                    Text("Nothing to adjust.").font(.system(size: 10)).foregroundStyle(Ink.muted)
                } else { MeshEditFields(editor: editor, index: last.index, edit: last.edit) { change in editor.changeMeshEdit(last.index, change) } }
                MeshEditTarget(edit: last.edit)
            }
        }
    }
}

private struct MeshToolList: View {
    let editor: Editor
    let session: MeshEdit

    var body: some View {
        GroupPanel("Tools", "hammer") {
            ForEach(MeshTool.Group.allCases, id: \.self) { group in
                let tools = MeshTool.all.filter { $0.group == group }
                if !tools.isEmpty {
                    Text(group.rawValue).panelHeading().padding(.top, group == MeshTool.Group.allCases.first ? 0 : 3)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible())], spacing: 5) {
                        ForEach(tools) { tool in MeshToolButton(tool: tool) { tool.run(editor) } }
                    }
                }
            }
        }.disabled(session.operation != nil)
    }
}

private struct MeshToolButton: View {
    let tool: MeshTool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: tool.symbol).font(.system(size: 11)).foregroundStyle(Ink.mint).frame(width: 15)
                Text(tool.title).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if !tool.keys.isEmpty { Text(tool.keys).font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.muted) }
            }.padding(.horizontal, 6).frame(height: 24)
                .background(Color.white.opacity(hover ? 0.09 : 0.03), in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Ink.border)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
            .help(tool.keys.isEmpty ? tool.title : "\(tool.title)  \(tool.keys)").accessibilityLabel(tool.title)
    }
}

private struct MeshTopologyPanel: View {
    let topology: MeshTopology

    var body: some View {
        GroupPanel("Topology", "point.3.connected.trianglepath.dotted") {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow { count("Vertices", topology.vertices); count("Edges", topology.edges) }
                GridRow { count("Faces", topology.faces); count("Triangles", topology.triangles) }
                GridRow { count("Shells", topology.shells); count("Sharp edges", topology.sharp) }
            }
            if topology.closed {
                Text(String(format: "Closed · %.4g m³", abs(topology.volume))).font(.system(size: 11)).foregroundStyle(Ink.muted)
            }
            if topology.notes.isEmpty {
                Label("No problems found", systemImage: "checkmark.circle").font(.system(size: 11)).foregroundStyle(Ink.mint)
            }
            ForEach(topology.notes, id: \.self) { note in
                Label(note, systemImage: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(Ink.gold)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func count(_ name: String, _ value: Int) -> some View {
        HStack(spacing: 5) {
            Text(name).foregroundStyle(Ink.muted)
            Spacer(minLength: 0)
            Text(value.formatted()).font(.system(size: 11, design: .monospaced))
        }.font(.system(size: 11)).frame(maxWidth: .infinity)
    }
}
#endif
