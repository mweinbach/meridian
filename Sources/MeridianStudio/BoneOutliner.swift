#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// The bone hierarchy of the posed or edited rig, in place of the scene outliner.
/// In bone edit mode supports inline renaming (rewriting pose stacks) and
/// quick add/subdivide/unparent/delete context actions.
struct BoneOutliner: View {
    @ObservedObject var editor: Editor
    @State private var query = ""
    @State private var folded = Set<String>()
    @State private var renaming: String?
    @State private var renameDraft = ""

    var body: some View {
        let editing = editor.boneEditing
        let editRig = editing != nil ? editor.boneEditRig() : nil
        let rig = editing == nil ? editor.presentedRig() : nil
        let mode = editor.posed
        let count = editRig?.nodes.count ?? rig?.bones.count ?? 0
        VStack(spacing: 0) {
            HStack {
                Text(editing != nil ? "Skeleton" : "Bones").panelHeading()
                Text("\(count)").font(.system(size: 10, weight: .medium)).foregroundStyle(Ink.muted)
                Spacer()
                if editing != nil {
                    GlyphButton("xmark.circle", "Leave skeleton edit mode  Esc", action: editor.leaveBoneEdit)
                } else {
                    GlyphButton("xmark.circle", "Leave pose mode  P", action: editor.exitPoseMode)
                }
            }.padding(.leading, 15).padding(.trailing, 8).frame(height: 42)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Ink.muted)
                TextField("Filter bones", text: $query).textFieldStyle(.plain)
                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain) }
            }.padding(.horizontal, 9).frame(height: 28).well().padding(.horizontal, 11).padding(.bottom, 7)
            if editing != nil {
                HStack(spacing: 2) {
                    GlyphButton("plus", "Add / extrude child joint  E") { _ = editor.extrudeEditJoint() }
                    GlyphButton("scissors", "Subdivide active bone") { _ = editor.subdivideEditJoint() }
                        .disabled(editing?.active == nil)
                    GlyphButton("link", "Parent selected to active  P", action: editor.reparentEditJoints)
                        .disabled((editing?.joints.count ?? 0) < 2)
                    GlyphButton("trash", "Delete selected joints  X", action: editor.deleteEditJoints)
                        .disabled(editing?.joints.isEmpty != false || count <= 1)
                    Spacer()
                    GlyphButton("checkmark.circle", "Select all  ⌘A", action: editor.selectAllEditJoints)
                        .disabled(count == 0)
                }.padding(.horizontal, 9).padding(.bottom, 5)
            } else {
                HStack(spacing: 2) {
                    GlyphButton("arrow.up.to.line", "Select parent  [") { editor.selectBoneParent(extend: NSEvent.modifierFlags.contains(.shift)) }
                    GlyphButton("arrow.down.to.line", "Select children  ]") { editor.selectBoneChildren(extend: NSEvent.modifierFlags.contains(.shift)) }
                    GlyphButton("arrow.triangle.branch", "Select all descendants  ⇧]") { editor.selectBoneChildren(extend: true, recursive: true) }
                    GlyphButton("arrow.left.and.right.righttriangle.left.righttriangle.right", "Select mirror  M") {
                        editor.selectBoneMirror(extend: NSEvent.modifierFlags.contains(.shift))
                    }
                    GlyphButton("link", "Select IK chain  L", action: editor.selectBoneChain)
                    Spacer()
                    GlyphButton("checkmark.circle", "Select all  ⌘A", action: editor.selectAllBones)
                }.disabled(mode?.bones.isEmpty != false && mode?.active == nil).padding(.horizontal, 9).padding(.bottom, 5)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        if let editing, let editRig {
                            ForEach(editRows(editRig), id: \.name) { row in
                                editBoneRow(row, mode: editing).id(row.name)
                            }
                        } else if let rig {
                            ForEach(rows(rig).filter { rig.groups?.group(containing: $0.name)?.visible != false }, id: \.name) { row in
                                boneRow(row, rig: rig, mode: mode).id(row.name)
                                    .disabled(rig.groups?.group(containing: row.name)?.selectable == false)
                            }
                        }
                    }.padding(.horizontal, 7).padding(.vertical, 8)
                }
                .onChange(of: mode?.active) { _, name in if let name { proxy.scrollTo(name) } }
                .onChange(of: editing?.active) { _, name in if let name { proxy.scrollTo(name) } }
            }
        }
    }

    private struct Row { let name: String; let depth: Int; let branch: Bool }

    private func rows(_ rig: BoneRig) -> [Row] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !needle.isEmpty {
            return rig.names.filter { $0.lowercased().contains(needle) }.map { Row(name: $0, depth: 0, branch: false) }
        }
        var out = [Row]()
        func walk(_ name: String, _ depth: Int) {
            guard let bone = rig[name] else { return }
            out.append(Row(name: name, depth: depth, branch: !bone.children.isEmpty))
            if !folded.contains(name) { bone.children.forEach { walk($0, depth + 1) } }
        }
        rig.bones.filter { $0.parent == nil }.forEach { walk($0.name, 0) }
        return out
    }

    private func editRows(_ rig: BoneEditRig) -> [Row] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !needle.isEmpty {
            return rig.names.filter { $0.lowercased().contains(needle) }.map { Row(name: $0, depth: 0, branch: false) }
        }
        var out = [Row]()
        func walk(_ name: String, _ depth: Int) {
            guard let node = rig[name] else { return }
            out.append(Row(name: name, depth: depth, branch: !node.children.isEmpty))
            if !folded.contains(name) { node.children.forEach { walk($0, depth + 1) } }
        }
        rig.nodes.filter { $0.parent == nil }.forEach { walk($0.name, 0) }
        return out
    }

    private func editBoneRow(_ row: Row, mode: BoneEditMode) -> some View {
        let picked = mode.joints.contains(row.name), active = mode.active == row.name
        return HStack(spacing: 5) {
            Button {
                if folded.remove(row.name) == nil { folded.insert(row.name) }
            } label: {
                Image(systemName: folded.contains(row.name) ? "chevron.right" : "chevron.down")
                    .font(.system(size: 8, weight: .bold)).foregroundStyle(Ink.muted).frame(width: 10)
                    .opacity(row.branch ? 1 : 0)
            }.buttonStyle(.plain).disabled(!row.branch)
            Image(systemName: "line.diagonal").font(.system(size: 10)).foregroundStyle(active ? Ink.gold : picked ? Ink.mint : Ink.muted)
            if renaming == row.name {
                TextField("Joint name", text: $renameDraft)
                    .textFieldStyle(.plain)
                    .onSubmit {
                        editor.renameEditJoint(row.name, to: renameDraft)
                        renaming = nil
                    }
                    .onExitCommand { renaming = nil }
            } else {
                Text(PoseLane.short(row.name)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(picked ? Ink.text : Ink.muted)
            }
            Spacer(minLength: 2)
        }.padding(.leading, 6 + CGFloat(row.depth) * 11).padding(.trailing, 7).frame(height: 24)
            .background(picked ? Ink.mint.opacity(active ? 0.2 : 0.11) : .clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                renaming = row.name
                renameDraft = row.name
            }
            .onTapGesture {
                if renaming != nil { renaming = nil }
                let flags = NSEvent.modifierFlags
                editor.clickEditJoint(row.name, mode: flags.contains(.shift) ? .extend : flags.contains(.command) ? .toggle : .replace)
            }
            .contextMenu {
                Button("Rename…") {
                    renaming = row.name
                    renameDraft = row.name
                }
                Button("Extrude child") {
                    editor.clickEditJoint(row.name, mode: .replace)
                    _ = editor.extrudeEditJoint()
                }
                Button("Subdivide") { _ = editor.subdivideEditJoint(row.name) }
                Button("Unparent") { editor.reparentEditJoint(row.name, to: nil) }
                Divider()
                Button("Delete") {
                    editor.clickEditJoint(row.name, mode: .replace)
                    editor.deleteEditJoints()
                }
            }
            .help(row.name)
            .accessibilityElement(children: .combine).accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
    }

    private func boneRow(_ row: Row, rig: BoneRig, mode: PoseMode?) -> some View {
        let picked = mode?.bones.contains(row.name) == true, active = mode?.active == row.name
        let posed = rig[row.name].map { !$0.info.offset.atRest } ?? false
        return HStack(spacing: 5) {
            Button {
                if folded.remove(row.name) == nil { folded.insert(row.name) }
            } label: {
                Image(systemName: folded.contains(row.name) ? "chevron.right" : "chevron.down")
                    .font(.system(size: 8, weight: .bold)).foregroundStyle(Ink.muted).frame(width: 10)
                    .opacity(row.branch ? 1 : 0)
            }.buttonStyle(.plain).disabled(!row.branch)
            Image(systemName: "line.diagonal").font(.system(size: 10)).foregroundStyle(active ? Ink.gold : picked ? Ink.mint : Ink.muted)
            Text(PoseLane.short(row.name)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(picked ? Ink.text : Ink.muted)
            Spacer(minLength: 2)
            if posed { Circle().fill(Ink.gold.opacity(0.8)).frame(width: 5, height: 5).help("Posed away from rest") }
        }.padding(.leading, 6 + CGFloat(row.depth) * 11).padding(.trailing, 7).frame(height: 24)
            .background(picked ? Ink.mint.opacity(active ? 0.2 : 0.11) : .clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .onTapGesture {
                let flags = NSEvent.modifierFlags
                editor.clickBone(row.name, mode: flags.contains(.shift) ? .extend : flags.contains(.command) ? .toggle : .replace)
            }
            .help(row.name)
            .accessibilityElement(children: .combine).accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
    }
}

extension JointOffset {
    var atRest: Bool {
        !rotation.contains { abs($0) > 1e-6 } && !translation.contains { abs($0) > 1e-7 } && !scale.contains { abs($0 - 1) > 1e-7 }
    }
}
#endif
