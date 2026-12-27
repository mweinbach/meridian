#if os(macOS)
import SwiftUI
import Meridian

/// Inspector section for a camera entity: lens, focus, clipping, the view
/// controls and guides. Values are keyed through the timeline when it animates them.
struct CameraPanel: View {
    @ObservedObject var editor: Editor
    let item: Entity

    var body: some View {
        let rig = item.camera ?? CameraRig(), id = item.id
        GroupPanel("Camera", "video") {
            HStack(spacing: 4) {
                GlyphButton("eye", "Look through \(id)  ⌥⌘C", active: editor.shots.camera == id) {
                    editor.lookThrough(editor.shots.camera == id ? nil : id)
                }
                GlyphButton("lock", "Lock camera to view: navigation flies \(id)", active: editor.shots.lockToView) {
                    editor.shots.lockToView.toggle()
                }
                GlyphButton("pip", "Picture-in-picture of the selected camera", active: editor.shots.pictureInPicture) {
                    editor.shots.pictureInPicture.toggle()
                }
                GlyphButton("viewfinder", "Frame the other selected objects with \(id)") {
                    editor.frame(editor.selectedIDs.sorted(), with: id)
                }
                Spacer()
                if rig.orthographicHeight == nil { lensMode(rig, id: id) }
            }
            Toggle("Orthographic", isOn: Binding(get: { rig.orthographicHeight != nil }, set: { enabled in
                editor.updateRig(id, label: "Change projection") { camera in
                    if let span = camera.orthographicHeight, !enabled {
                        camera.fovY = min(3.13, max(0.01, 2 * atanf(span / 10)))
                    }
                    camera.orthographicHeight = enabled ? 10 * tanf(camera.verticalFieldOfView * 0.5) : nil
                    if enabled {
                        camera.focalLength = nil
                        camera.fovY = nil
                        camera.fStop = nil
                        camera.focusDistance = nil
                        camera.focusTarget = nil
                        camera.focusOffset = nil
                    }
                }
            }))
            if let height = rig.orthographicHeight {
                number("Vertical span · m", Double(height)) { value in
                    editor.updateRig(id) { $0.orthographicHeight = Float(value) }
                }.keyable(editor, .entity(id), "camera.orthographicHeight")
            } else {
                perspectiveLens(rig, id: id)
            }
            clipping(rig, id: id)
        }
        GuidesPanel(editor: editor)
        CameraMovePanel(editor: editor, camera: id)
        ShotReportPanel(editor: editor, camera: id)
    }

    @ViewBuilder private func perspectiveLens(_ rig: CameraRig, id: String) -> some View {
        if rig.focalLength != nil {
            number("Focal length · mm", Double(rig.focalLength ?? 35)) { v in editor.updateRig(id) { $0.focalLength = Float(v) } }
                .keyable(editor, .entity(id), "camera.focalLength")
        } else {
            number("Field of view · °", Double(rig.verticalFieldOfView) * 180 / .pi) { v in
                editor.updateRig(id) { $0.fovY = Float(v * .pi / 180) }
            }.keyable(editor, .entity(id), "camera.fovY")
        }
        choice("Gate", value: CameraGuides.gates.first { abs($0.heightMM - rig.gate) < 0.01 }?.name ?? String(format: "%.2f mm", rig.gate),
               options: CameraGuides.gates.map(\.name), optional: false) { name in
            guard let gate = CameraGuides.gates.first(where: { $0.name == name }) else { return }
            editor.updateRig(id, label: "Set gate") { $0.sensorHeightMM = gate.heightMM == CameraRig.defaultSensorHeightMM ? nil : gate.heightMM }
        }
        number("Gate height · mm", Double(rig.gate)) { value in
            editor.updateRig(id) { $0.sensorHeightMM = Float(value) }
        }.keyable(editor, .entity(id), "camera.sensorHeightMM")
        number("f-stop (0 = pinhole)", Double(rig.fStop ?? 0)) { v in editor.updateRig(id) { $0.fStop = v <= 0 ? nil : Float(v) } }
            .keyable(editor, .entity(id), "camera.fStop")
        HStack(spacing: 4) {
            choice("Focus on", value: rig.focusTarget, options: editor.game.entities.keys.filter { $0 != id }.sorted(), fallback: "Distance") { target in
                editor.updateRig(id, label: target.map { "Focus \(id) on \($0)" } ?? "Focus \(id) by distance") {
                    $0.focusTarget = target
                    if target != nil { $0.focusDistance = nil }
                    else { $0.focusOffset = nil; $0.focusDistance = $0.focusDistance ?? 5 }
                }
            }
            GlyphButton("scope", "Pick the focus target in the viewport", active: editor.shots.pickingFocus == id) {
                editor.shots.pickingFocus = editor.shots.pickingFocus == id ? nil : id
                editor.focusViewport()
            }
        }
        if rig.focusTarget != nil {
            vector("Focus offset · m", rig.focusOffset ?? .zero) { axis, value in
                editor.updateRig(id) { rig in
                    var offset = rig.focusOffset ?? .zero
                    offset[axis] = value
                    rig.focusOffset = offset == .zero ? nil : offset
                }
            }
        } else {
            number("Focus · m", Double(rig.focusDistance ?? 0)) { v in editor.updateRig(id) { $0.focusDistance = v <= 0 ? nil : Float(v) } }
                .keyable(editor, .entity(id), "camera.focusDistance")
        }
    }

    @ViewBuilder private func clipping(_ rig: CameraRig, id: String) -> some View {
        number("Near · m", Double(rig.near ?? editor.game.camera.near)) { v in editor.updateRig(id) { $0.near = Float(v) } }
            .keyable(editor, .entity(id), "camera.near")
        number("Far · m", Double(rig.far ?? editor.game.camera.far)) { v in editor.updateRig(id) { $0.far = Float(v) } }
            .keyable(editor, .entity(id), "camera.far")
    }

    private func lensMode(_ rig: CameraRig, id: String) -> some View {
        Picker("", selection: Binding(get: { rig.focalLength != nil }, set: { editor.setLensMode(id, focal: $0) })) {
            Text("mm").tag(true)
            Text("FOV").tag(false)
        }.pickerStyle(.segmented).labelsHidden().frame(width: 92).help("Lens by focal length or by field of view")
    }
}

/// Frame guides for looking through a camera, shared by every camera.
struct GuidesPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        GroupPanel("Frame guides", "rectangle.dashed", expanded: false) {
            choice("Aspect", value: CameraGuides.aspects.first { abs($0.value - editor.shots.guides.aspect) < 0.001 }?.name,
                   options: CameraGuides.aspects.map(\.name), optional: false) { name in
                if let aspect = CameraGuides.aspects.first(where: { $0.name == name }) { editor.shots.guides.aspect = aspect.value }
            }
            Toggle("Mask outside the frame", isOn: $editor.shots.guides.mask)
            HStack(spacing: 6) {
                Text("Passepartout")
                    .font(.system(size: 11))
                    .foregroundStyle(editor.shots.guides.mask ? Ink.muted : Ink.muted.opacity(0.45))
                Slider(value: $editor.shots.guides.composition.passepartoutOpacity, in: 0...1, step: 0.02)
                    .controlSize(.mini)
                    .disabled(!editor.shots.guides.mask)
                Text("\(Int((editor.shots.guides.composition.clampedPassepartoutOpacity * 100).rounded()))%")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(editor.shots.guides.mask ? Ink.text : Ink.muted.opacity(0.45))
                    .frame(width: 34, alignment: .trailing)
            }
            Toggle("Action safe (93%)", isOn: $editor.shots.guides.composition.actionSafe)
            Toggle("Title safe (90%)", isOn: $editor.shots.guides.composition.titleSafe)
            Toggle("Rule of thirds", isOn: $editor.shots.guides.composition.thirds)
            Toggle("Golden ratio", isOn: $editor.shots.guides.composition.goldenRatio)
            Toggle("Center cross", isOn: $editor.shots.guides.composition.centerCross)
            Toggle("Diagonals", isOn: $editor.shots.guides.composition.diagonal)
            Toggle("9:16 crop", isOn: $editor.shots.guides.composition.portraitCrop)
            Toggle("Lens readout", isOn: $editor.shots.guides.focus)
        }
    }
}
#endif
