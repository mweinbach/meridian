import Foundation
@_spi(Studio) import Meridian

extension StudioCanvas {
    mutating func groupPanel(_ editor: Workspace, _ x: Float) {
        let doc = editor.doc
        label("\(doc.members.count) selected", x, 105, 295, Self.accent, size: 12)
        label("Shift click to toggle   Ctrl A all", x, 130, 298, Self.muted, size: 8)
        button("Frame group  F", x, 156, 297, .frame)
        label("World translation   /   meters", x, 215, 297, Self.gold, size: 9)
        for (i, title) in ["Move X", "Move Y", "Move Z"].enumerated() {
            button(title, x + Float(i * 101), 241, 95, .tool(.group(.move(i))))
        }
        label("Pivot   /   mean of selected roots", x, 298, 297, Self.gold, size: 8)
        button("Yaw degrees", x, 324, 145, .tool(.group(.yaw)))
        button("Scale factor", x + 152, 324, 145, .tool(.group(.scale)))
        label("Children inherit the transform.", x, 380, 297, Self.muted, size: 9)
        label(doc.shot == nil ? "Edits base transforms" : "Writes keys at tick \(doc.tick)", x, 408, 297, Self.accent)
        button("Key transforms   I", x, 438, 297, .tool(.group(.key)), enabled: doc.shot != nil)
        label("Click one object for its tools.", x, 488, 297, Self.muted, size: 9)
    }

    mutating func meshPanel(_ editor: Workspace, _ x: Float) {
        let tools = editor.tools
        label("Polygon stack   /   local units", x, 107, 297, Self.accent, size: 9)
        guard let surface = tools.surface else {
            label("Cannot edit this mesh", x, 148, 297, Self.gold)
            label(tools.hint, x, 173, 297, Self.muted, size: 8)
            return
        }
        let mesh = surface.polygons
        label("\(mesh.vertexCount) vertices   \(mesh.faceCount) faces", x, 135, 297, Self.muted)
        button("Prev", x, 167, 64, .tool(.face(-1)))
        button("Face \(tools.face)", x + 70, 167, 157, .tool(.faceIndex), on: true)
        button("Next", x + 233, 167, 64, .tool(.face(1)))
        button("Extrude", x, 211, 145, .tool(.mesh(.extrude)))
        button("Inset", x + 152, 211, 145, .tool(.mesh(.inset)))
        button("Subdivide mesh", x, 248, 297, .tool(.mesh(.subdivide)))
        let edits = surface.recipe.edits ?? []
        label("Stack   /   \(edits.count) edits", x, 303, 297, Self.accent)
        for (i, edit) in edits.suffix(5).enumerated() {
            let amount = edit.amount.map { String(format: "  %.4g", $0) } ?? ""
            label(edit.kind + amount, x + 12, 330 + Float(i * 23), 285, Self.muted)
        }
        button("Remove last edit", x, 456, 297, .tool(.mesh(.remove)), enabled: !edits.isEmpty)
        label("Click mesh to pick outlined face", x, 506, 297, Self.gold, size: 8)
        label("First edit isolates shared mesh", x, 530, 297, Self.muted, size: 9)
        label("Ctrl Z undo   Ctrl Y redo", x, 553, 297, Self.muted, size: 9)
        guard !editor.doc.previewing, (0..<mesh.faceCount).contains(tools.face),
              let id = editor.doc.selection, let pose = editor.doc.displayed.presentedEntity(id) else { return }
        let indices = mesh.faceVertices(tools.face)
        func point(_ index: Int) -> V2? {
            let p = pose.position + pose.rotation.rotate(D3(mesh.positions[index] * pose.scale))
            guard let projection = editor.doc.eye.project(p, aspect: view.aspect) else { return nil }
            let pixel = view.origin + projection.uv * view.size
            return view.contains(pixel) ? pixel : nil
        }
        for i in indices.indices {
            if let a = point(indices[i]), let b = point(indices[(i + 1) % indices.count]) {
                hud.line(a, b, 2, Self.gold)
            }
        }
    }

    mutating func posePanel(_ editor: Workspace, _ x: Float) {
        let tools = editor.tools
        guard let joint = tools.currentJoint else {
            label("Select a skinned actor", x, 110, 297, Self.accent)
            label("Import a rigged GLB or glTF.", x, 142, 297, Self.muted, size: 9)
            label(tools.hint, x, 169, 297, Self.gold, size: 8)
            return
        }
        label("Joint \(tools.joint + 1) / \(tools.joints.count)", x, 109, 297, Self.accent)
        button("Prev", x, 136, 53, .tool(.joint(-1)), size: 9)
        button(joint.name, x + 59, 136, 179, .tool(.findJoint), on: true, size: 9)
        button("Next", x + 244, 136, 53, .tool(.joint(1)), size: 9)
        label("Parent / " + (joint.parent ?? "Root"), x, 183, 297, Self.muted, size: 9)
        let clock = editor.doc.sequence.map { "\($0) / T \(editor.doc.tick)" } ?? "Base / T \(editor.doc.game.tick)"
        label(clock, x, 216, 297, Self.gold)
        for (i, channel) in [PoseChannel.rotation, .translation, .scale].enumerated() {
            let y = 247 + Float(i * 77)
            let title = channel == .rotation ? "Yaw pitch roll   /   radians" : channel.rawValue + "   /   XYZ"
            label(title, x, y, 297, Self.muted, size: 9)
            let values = joint.values(for: channel).map { String(format: "%.4g", $0) }.joined(separator: " ")
            button(values, x, y + 22, 203, .tool(.pose(channel)), size: 9)
            button("Unkey", x + 209, y + 22, 88, .tool(.clearPose(channel)))
        }
        label("Edit offsets from rest to key.", x, 493, 297, Self.muted, size: 9)
        label("Click joint name to search.", x, 518, 297, Self.muted, size: 9)
        let p = joint.world.translation
        if !editor.doc.previewing, let uv = editor.doc.eye.project(D3(p[0], p[1], p[2]), aspect: view.aspect)?.uv {
            let center = view.origin + uv * view.size
            if view.contains(center) { box(center.x - 4, center.y - 4, 8, 8, Self.gold, radius: 4) }
        }
    }

    mutating func filmPanel(_ editor: Workspace, _ x: Float) {
        let doc = editor.doc, tools = editor.tools, ready = doc.shot != nil
        label("Film   /   60 ticks per second", x, 106, 297, Self.accent, size: 9)
        label(doc.sequence ?? "Choose a take or + below", x, 137, 297, Self.gold)
        button("Camera key", x, 166, 145, .tool(.cameraKey), enabled: ready && !tools.review)
        button(doc.previewing ? "Pause" : "Preview", x + 152, 166, 145, .preview, on: doc.previewing, enabled: ready)
        button(tools.review ? "Back to free view" : "Through camera", x, 201, 195, .tool(.reviewCamera),
               on: tools.review, enabled: ready, size: 9)
        label("\(doc.shot?.cameras.count ?? 0) keys", x + 206, 210, 91, Self.muted, size: 9)
        label("Sequence export   /   Software", x, 248, 297, Self.accent, size: 9)
        button("Start + ticks   " + tools.range, x, 276, 297, .tool(.clipRange), enabled: ready)
        button("Size   " + tools.resolution, x, 313, 297, .tool(.resolution))
        button("\(tools.fps) FPS", x, 350, 145, .tool(.rate))
        button(tools.exr ? "EXR" : "PNG", x + 152, 350, 145, .tool(.format))
        if editor.export != nil {
            button("Cancel export", x, 391, 297, .tool(.stopFrames), on: true, height: 33)
        } else {
            button("Export frames", x, 391, 297, .tool(.saveFrames), on: ready, enabled: ready, height: 33)
        }
        label("Up to 600 ticks per job", x, 446, 297, Self.muted, size: 9)
        label("GL preview   /   CPU frames", x, 475, 297, Self.muted, size: 9)
        label("No Metal or hardware encoding", x, 500, 297, Self.gold, size: 9)
        label("No movie codecs or audio mux", x, 524, 297, Self.gold, size: 9)
        label("Choose a new folder to save.", x, 552, 297, Self.muted, size: 9)
    }
}
