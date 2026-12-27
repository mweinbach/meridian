#if os(macOS)
import Meridian
import SwiftUI

/// Right-column inspector for interactive rest-pose skeleton editing.
/// Exposes every action (Add/Extrude, Subdivide, Parent, Unparent, Rename,
/// Roll, Symmetrize, Delete) plus X-Mirror and overlay toggles.
struct BoneEditPanel: View {
    @ObservedObject var editor: Editor
    @State private var renameDraft = ""
    @State private var rollDraftDegrees: Double = 15

    var body: some View {
        let mode = editor.boneEditing
        let skeleton = editor.boneEditSkeleton()
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(Ink.gold)
                Text("Edit skeleton").font(.system(size: 12, weight: .semibold))
                Text(mode?.skeleton ?? "").font(.system(size: 11)).foregroundStyle(Ink.muted)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Button(action: editor.leaveBoneEdit) {
                    Text("Done").font(.system(size: 11, weight: .semibold)).padding(.horizontal, 10).frame(height: 25)
                        .foregroundStyle(Ink.mint).background(Ink.mint.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                }.buttonStyle(.plain).help("Leave skeleton edit mode  Esc")
            }.padding(.horizontal, 12).frame(height: 42)
            if let mode, let skeleton {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        GroupPanel("Tools", "hammer") { tools(mode, skeleton: skeleton) }
                        Button("Pose and map character controls") {
                            editor.leaveBoneEdit()
                            editor.enterPoseMode()
                        }.help("Finish rest edits and open the character picker in Pose mode")
                        if let active = mode.active, let index = skeleton.index(of: active) {
                            GroupPanel("Active joint", "smallcircle.filled.circle") {
                                jointFields(mode, skeleton: skeleton, index: index)
                            }
                        } else {
                            GroupPanel("Active joint", "smallcircle.filled.circle") {
                                Text("Select a joint in the viewport or the bone list, or click Add / Extrude to create a root.")
                                    .font(.system(size: 11)).foregroundStyle(Ink.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        GroupPanel("Options", "slider.horizontal.3") { options(mode) }
                    }.padding(.bottom, 14)
                }
            }
        }
        .onChange(of: editor.boneEditing?.active) { _, name in
            renameDraft = name ?? ""
        }
        .onAppear {
            renameDraft = editor.boneEditing?.active ?? ""
        }
    }

    private func change(_ update: (inout BoneEditMode) -> Void) {
        guard var mode = editor.boneEdit else { return }
        update(&mode)
        editor.boneEdit = mode
    }

    @ViewBuilder private func tools(_ mode: BoneEditMode, skeleton: Skeleton) -> some View {
        let hasSelection = !mode.joints.isEmpty
        let hasActive = mode.active != nil
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 6) {
            Button(hasActive ? "Extrude" : "Add root") { _ = editor.extrudeEditJoint() }
                .frame(maxWidth: .infinity).help("Add a child joint from the active joint  E")
            Button("Subdivide") { _ = editor.subdivideEditJoint() }
                .frame(maxWidth: .infinity).disabled(!hasActive)
                .help("Split the active bone into two segments at its midpoint")
            Button("Parent") { editor.reparentEditJoints() }
                .frame(maxWidth: .infinity).disabled(mode.joints.count < 2)
                .help("Reparent selected joints under the active joint  P")
            Button("Unparent") { editor.unparentEditJoints() }
                .frame(maxWidth: .infinity).disabled(!hasSelection)
                .help("Clear the parent of selected joints  ⌥P")
            Button("Symmetrize") { editor.symmetrizeEditSkeleton(axis: 0, side: 1) }
                .frame(maxWidth: .infinity)
                .help("Mirror +X sided chains (.L/_L/Left) across X")
            Button("Delete") { editor.deleteEditJoints() }
                .frame(maxWidth: .infinity).disabled(!hasSelection || skeleton.joints.count <= 1)
                .help("Remove selected joints; children and weights move to parent  X")
        }.controlSize(.small)
    }

    @ViewBuilder private func jointFields(_ mode: BoneEditMode, skeleton: Skeleton, index: Int) -> some View {
        let joint = skeleton.joints[index]
        let head = skeleton.restPositions[index]
        HStack(spacing: 6) {
            Text("Name").foregroundStyle(Ink.muted).frame(width: 52, alignment: .leading)
            TextField("Joint name", text: $renameDraft)
                .textFieldStyle(.plain).padding(.horizontal, 7).frame(height: 24).well()
                .onSubmit { commitRename(joint.name) }
            Button("Rename") { commitRename(joint.name) }
                .controlSize(.small)
                .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || renameDraft.trimmingCharacters(in: .whitespacesAndNewlines) == joint.name)
        }
        let parentOptions = skeleton.joints.map(\.name).filter { $0 != joint.name }
        choice("Parent", value: joint.parent, options: parentOptions, optional: true) { picked in
            editor.reparentEditJoint(joint.name, to: picked)
        }
        vector("Head · m", D3(head)) { axis, value in
            var next = head
            next[axis] = Float(value)
            editor.moveEditJoint(joint.name, to: next)
        }
        HStack(spacing: 6) {
            Text("Roll · °").foregroundStyle(Ink.muted).frame(width: 52, alignment: .leading)
            NumberField(value: rollDraftDegrees, fieldLabel: "Roll step degrees") { rollDraftDegrees = $0 }
                .frame(width: 56)
            Button("−") { editor.rollEditJoint(joint.name, by: -rollDraftDegrees * .pi / 180) }
                .controlSize(.small).help("Roll backward about local +Y  ⌃R")
            Button("+") { editor.rollEditJoint(joint.name, by: rollDraftDegrees * .pi / 180) }
                .controlSize(.small).help("Roll forward about local +Y  ⌃R")
            Spacer(minLength: 0)
        }
        if let tail = joint.tail {
            vector("Tail · m", D3(tail)) { axis, value in
                var next = tail
                next[axis] = Float(value)
                editor.setEditJointTail(joint.name, to: next)
            }
            Button("Clear tail") { editor.setEditJointTail(joint.name, to: nil) }.controlSize(.small)
        } else {
            Button("Add tail") { editor.setEditJointTail(joint.name, to: V3(0, 0.25, 0)) }
                .controlSize(.small).help("Give this joint an explicit display and weighting tip")
        }
    }

    @ViewBuilder private func options(_ mode: BoneEditMode) -> some View {
        Toggle("X-Mirror", isOn: Binding(get: { mode.mirror }, set: { on in change { $0.mirror = on } }))
            .toggleStyle(.checkbox).controlSize(.small)
            .help("Move the mirrored .L/.R twin simultaneously")
        Toggle("Children follow", isOn: Binding(get: { mode.childrenFollow }, set: { on in change { $0.childrenFollow = on } }))
            .toggleStyle(.checkbox).controlSize(.small)
            .help("Carry child joints along when moving or rolling a joint")
        Toggle("Show axes", isOn: Binding(get: { mode.showAxes }, set: { on in change { $0.showAxes = on } }))
            .toggleStyle(.checkbox).controlSize(.small)
            .help("Draw the active bone's local X/Y/Z axis triad to show roll")
        Toggle("Show names", isOn: Binding(get: { mode.showNames }, set: { on in change { $0.showNames = on } }))
            .toggleStyle(.checkbox).controlSize(.small)
            .help("Show joint name labels over the viewport")
        Toggle("In front", isOn: Binding(get: { mode.inFront }, set: { on in change { $0.inFront = on } }))
            .toggleStyle(.checkbox).controlSize(.small)
            .help("Keep bones bright over the mesh")
    }

    private func commitRename(_ current: String) {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != current else { return }
        editor.renameEditJoint(current, to: trimmed)
    }
}
#endif
