#if os(macOS)
import Meridian
import SwiftUI

private func timecode(_ tick: Int) -> String {
    String(format: "%02d:%02d:%02d", tick / 3600, (tick / 60) % 60, tick % 60)
}

struct DirectorPanel: View {
    @ObservedObject var editor: Editor
    let renderer: AppleRenderer
    @State private var draft = ""
    @State private var adding = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Sequences", systemImage: "film.stack").font(.system(size: 13, weight: .semibold))
                Spacer()
                GlyphButton("plus", "New sequence") { adding = true }.disabled(editor.playing)
                GlyphButton("xmark", "Close sequences", action: editor.toggleDirector).disabled(editor.playing)
            }.padding(.horizontal, 13).frame(height: 42)
            if let shot = editor.sequence {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            choice("Active", value: editor.sequenceName, options: editor.game.cutscenes.keys.sorted(), optional: false) { name in
                                if let name { editor.sequenceName = name; editor.sequenceTick = 0 }
                            }
                            GlyphButton("trash", "Remove sequence", action: editor.removeSequence)
                        }.padding(.horizontal, 14).padding(.bottom, 10)
                        GroupPanel("Playback", "play.rectangle") {
                            number("Duration · s", Double(shot.duration) / 60) { value in
                                guard (1.0 / 60...3600).contains(value) else { editor.message = "Use one frame to one hour."; return }
                                editor.updateSequence { $0.duration = Int((value * 60).rounded()) }
                            }
                            number("Record at · tick", Double(editor.sequenceTick)) { value in
                                editor.sequenceTick = Int(max(0, min(Double(shot.duration), value.rounded())))
                            }
                            Toggle("Play when the scene opens", isOn: Binding(get: { editor.opening?.name == editor.sequenceName },
                                set: { editor.setOpening($0) }))
                            Toggle("Allow skip", isOn: Binding(get: { shot.skippable ?? true },
                                set: { enabled in editor.updateSequence { $0.skippable = enabled } }))
                            if #available(macOS 26, *) {
                                Menu("Export movie…") {
                                    Button("720p · 30 fps") { editor.exportMovie(renderer, height: 720, fps: 30) }
                                    Button("1080p · 24 fps") { editor.exportMovie(renderer, height: 1080, fps: 24) }
                                    Button("1080p · 25 fps") { editor.exportMovie(renderer, height: 1080, fps: 25) }
                                    Button("1080p · 30 fps") { editor.exportMovie(renderer, height: 1080, fps: 30) }
                                    Button("1080p · 60 fps") { editor.exportMovie(renderer, height: 1080, fps: 60) }
                                    Button("4K · 30 fps") { editor.exportMovie(renderer, height: 2160, fps: 30) }
                                }.disabled(editor.exportProgress != nil)
                            }
                        }
                        CameraTrackPanel(editor: editor, shot: shot)
                        if editor.cameraEntity == nil {
                            CameraMovePanel(editor: editor, camera: editor.moveCamera ?? "")
                        }
                        CameraCalibrationPanel(editor: editor)
                        CuePanel(editor: editor, shot: shot).id(editor.sequenceName)
                        ActorTrackPanel(editor: editor, shot: shot)
                        ClipTrackPanel(editor: editor, shot: shot).id(editor.entity?.id)
                        PropHandoffPanel(editor: editor, shot: shot).id(editor.sequenceName)
                        if let actor = editor.entity, let rig = editor.game.model(actor.mesh), rig.jointNames.count >= 3 {
                            ReachTrackPanel(editor: editor, actor: actor.id, joints: rig.jointNames)
                                .id([editor.sequenceName, actor.id])
                        }
                    }.padding(.bottom, 12).disabled(editor.playing)
                }
            } else {
                Spacer()
                Image(systemName: "film.stack").font(.system(size: 28)).foregroundStyle(Ink.mint)
                Text("Record your first shot").font(.headline).padding(.top, 12)
                Text("Frame the viewport, then create a sequence to save the first camera key.")
                    .multilineTextAlignment(.center).foregroundStyle(Ink.muted).padding(.horizontal, 25).padding(.vertical, 9)
                Button("New Sequence…") { adding = true }
                Spacer()
            }
        }.controlSize(.small)
            .alert("New sequence", isPresented: $adding) {
                TextField("Sequence name", text: $draft)
                Button("Cancel", role: .cancel) { draft = "" }
                Button("Create") { editor.newSequence(draft); draft = "" }.disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
    }
}

private struct CameraTrackPanel: View {
    @ObservedObject var editor: Editor
    let shot: Cutscene

    var body: some View {
        GroupPanel("Camera keys", "video") {
            let tick = editor.sequenceTick
            let current = shot.cameras.firstIndex { $0.tick == tick }
            Button(action: editor.captureCamera) {
                Label(current == nil ? "Record camera here" : "Replace with viewport", systemImage: "diamond.fill")
                    .frame(maxWidth: .infinity)
            }
            ForEach(shot.cameras.indices, id: \.self) { i in
                let key = shot.cameras[i]
                if key.anchor != nil {
                    vector("Mount offset · m", key.position) { axis, value in
                        editor.updateSequence { $0.cameras[i].position[axis] = value }
                    }
                }
                HStack(spacing: 4) {
                    Button { editor.focusViewport(); editor.sequenceTick = key.tick } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "diamond.fill").font(.system(size: 8))
                            Text(timecode(key.tick)).monospacedDigit()
                        }.foregroundStyle(current == i ? Ink.mint : Ink.text)
                    }.buttonStyle(.plain).help("Select key at tick \(key.tick)")
                    Spacer()
                    Menu((key.interpolation ?? .linear).rawValue.capitalized) {
                        ForEach(Interpolation.allCases, id: \.rawValue) { curve in
                            Button(curve.rawValue.capitalized) { editor.updateSequence { $0.cameras[i].interpolation = curve } }
                        }
                    }.frame(width: 78)
                    GlyphButton("minus.circle", "Remove key") {
                        editor.updateSequence { $0.cameras.remove(at: i) }
                    }.disabled(i == 0)
                }.padding(.horizontal, 6).well()
            }
            if let i = current {
                let key = shot.cameras[i]
                number("Roll · °", Double(key.roll ?? 0) * 180 / .pi) { value in
                    editor.updateSequence { $0.cameras[i].roll = value == 0 ? nil : Float(value * .pi / 180) }
                }
                choice("Aim at", value: key.target, options: editor.game.entities.keys.sorted()) { target in
                    editor.updateSequence {
                        $0.cameras[i].target = target
                        if target == nil { $0.cameras[i].aimOffset = nil }
                    }
                }
                if key.target != nil {
                    vector("Aim offset · m", key.aimOffset ?? .zero) { axis, value in
                        editor.updateSequence { timeline in
                            var offset = timeline.cameras[i].aimOffset ?? .zero
                            offset[axis] = value
                            timeline.cameras[i].aimOffset = offset == .zero ? nil : offset
                        }
                    }
                }
                Toggle("Orthographic", isOn: Binding(get: { key.orthographicHeight != nil }, set: { on in
                    editor.updateSequence { timeline in
                        timeline.cameras[i].orthographicHeight = on ? 10 : nil
                        if on { timeline.cameras[i].lens = nil }
                    }
                }))
                if let span = key.orthographicHeight {
                    number("Vertical span · m", Double(span)) { value in
                        editor.updateSequence { $0.cameras[i].orthographicHeight = Float(value) }
                    }
                } else {
                    number("Field of view · °", Double(key.fovY ?? editor.game.camera.fovY) * 180 / .pi) { value in
                        editor.updateSequence { $0.cameras[i].fovY = Float(value * .pi / 180) }
                    }
                    LensPanel(lens: key.lens, targeted: key.target != nil) { lens in
                        editor.updateSequence { $0.cameras[i].lens = lens }
                    }
                }
            }
        }
    }
}

private struct CuePanel: View {
    @ObservedObject var editor: Editor
    let shot: Cutscene
    @State private var text = ""
    @State private var duration = 120
    @State private var clip: String?
    @State private var source: String?

    var body: some View {
        GroupPanel("Captions & audio", "waveform") {
            ForEach(Array((shot.cues ?? []).enumerated()), id: \.offset) { i, cue in
                HStack {
                    Button {
                        editor.focusViewport()
                        editor.sequenceTick = cue.tick
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(timecode(cue.tick)).monospacedDigit().foregroundStyle(Ink.gold)
                            Text(cue.caption ?? cue.sound ?? "").lineLimit(2).multilineTextAlignment(.leading)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain)
                    GlyphButton("minus.circle", "Remove cue") { editor.updateSequence { $0.cues?.remove(at: i) } }
                }
            }
            TextField("Caption", text: $text, axis: .vertical).lineLimit(1...4).textFieldStyle(.roundedBorder)
            HStack {
                choice("Audio", value: clip, options: editor.soundKeys) { clip = $0 }
                GlyphButton("plus", "Import WAV") { editor.importPanel(kind: "audio", assign: false) }
            }
            if clip != nil {
                choice("Source", value: source, options: editor.game.entities.keys.sorted()) { source = $0 }
            }
            number("Length · s", Double(duration) / 60) { value in duration = Int(max(1, min(216000, value * 60)).rounded()) }
            Button("Add cue at \(timecode(editor.sequenceTick))") {
                editor.focusViewport()
                editor.addCue(caption: text, sound: clip, duration: duration, source: source)
                if editor.message == nil { text = ""; clip = nil; source = nil }
            }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && clip == nil)
        }
    }
}

private struct ActorTrackPanel: View {
    @ObservedObject var editor: Editor
    let shot: Cutscene

    var body: some View {
        GroupPanel("Actor tracks", "figure.walk") {
            Button {
                editor.captureActor()
            } label: {
                Label(editor.entity.map { "Record \($0.id)" } ?? "Select an actor", systemImage: "diamond.fill")
                    .lineLimit(1).frame(maxWidth: .infinity)
            }.disabled(editor.entity == nil)
            ForEach((shot.actors ?? [:]).keys.sorted(), id: \.self) { id in
                HStack {
                    Button(id) { editor.choose(.entity(id)) }.buttonStyle(.plain)
                    Spacer()
                    Text("\(shot.actors?[id]?.count ?? 0) keys").foregroundStyle(Ink.muted)
                    GlyphButton("minus.circle", "Remove track") { editor.updateSequence { $0.actors?[id] = nil } }
                }
            }
            if let reaches = shot.reaches, !reaches.isEmpty {
                Menu("Select reach actor") {
                    ForEach(reaches.keys.sorted(), id: \.self) { id in
                        Button(id) { editor.choose(.entity(id)) }
                    }
                }
            }
        }
    }
}

private struct ClipTrackPanel: View {
    @ObservedObject var editor: Editor
    let shot: Cutscene
    @State private var clip: String?
    @State private var fade = 12
    @State private var speed: Float = 1
    @State private var loop = true

    var body: some View {
        GroupPanel("Animation clips", "figure.run") {
            if let item = editor.entity, let model = editor.game.model(item.retarget?.source ?? item.mesh),
               !model.animations.isEmpty {
                Text(item.id).fontWeight(.medium)
                choice("Clip", value: clip, options: model.animations) { clip = $0 }
                if let clip, let duration = model.animationDurations[clip] {
                    Text(String(format: "%.2f seconds at 1×", duration)).foregroundStyle(Ink.muted)
                }
                number("Speed", Double(speed)) { speed = Float(max(-16, min(16, $0))) }
                number("Fade · ticks", Double(fade)) { fade = Int(max(0, min(216000, $0.rounded()))) }
                Toggle("Loop", isOn: $loop)
                Button(clip == nil ? "Key rest pose" : "Key animation") {
                    editor.focusViewport()
                    let t = editor.sequenceTick
                    let cue = AnimationKey(tick: t, clip: clip, fadeTicks: min(fade, shot.duration - t),
                                           speed: speed, loop: loop)
                    editor.updateSequence {
                        var tracks = $0.clips ?? [:]
                        var keys = tracks[item.id] ?? []
                        keys.removeAll { $0.tick == t }
                        keys.append(cue)
                        tracks[item.id] = keys.sorted { $0.tick < $1.tick }
                        $0.clips = tracks
                    }
                }.disabled(editor.sequenceTick >= shot.duration)
            } else {
                Text("Select an animated model to key a clip.").foregroundStyle(Ink.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach((shot.clips ?? [:]).keys.sorted(), id: \.self) { id in
                ForEach(shot.clips?[id] ?? [], id: \.tick) { key in
                    HStack {
                        Button {
                            editor.choose(.entity(id))
                            editor.sequenceTick = key.tick
                        } label: {
                            Text("\(timecode(key.tick))  \(id) · \(key.clip ?? "Rest")").lineLimit(1).monospacedDigit()
                        }.buttonStyle(.plain)
                        Spacer()
                        GlyphButton("minus.circle", "Remove animation key") {
                            editor.updateSequence { updated in
                                updated.clips?[id]?.removeAll { $0.tick == key.tick }
                                if updated.clips?[id]?.isEmpty == true { updated.clips?[id] = nil }
                            }
                        }
                    }
                }
            }
        }
    }
}
#endif
