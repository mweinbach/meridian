#if os(macOS)
import AppKit
import Meridian
import SwiftUI
import UniformTypeIdentifiers

extension Editor {
    func changeFaceMap(_ bindings: [FaceBinding], actor: String) {
        edit("Edit face map of \(actor)") { try $0.setFaceMap(bindings.isEmpty ? nil : bindings, on: actor) }
    }

    /// One complete undo step regardless of the number of curves in the take.
    @discardableResult func bakeFace(_ take: FaceTake, actor: String, clip: String) -> FaceBake? {
        do {
            let result = try game.faceBake(take, for: actor, clip: clip)
            edit("Bake face of \(actor)") { try $0.setPoseClip(result.clip, named: clip) }
            guard game.poseClips[clip] == result.clip else { return nil }
            setClipTick(result.from)
            return result
        } catch { report(error); return nil }
    }

    /// Audition just a registered stem through the edit preview's sampler.
    /// No mixer, edit, clip or asset reference is added to the scene.
    func faceDialogue(_ track: EditAudioClip, at tick: Int, length: Int) -> [Float] {
        var stereo = [Float](repeating: 0, count: EditAudioMixer.framesPerTick * 2)
        EditAudioMixer.mix([track], at: tick, editDuration: length, into: &stereo, sound: game.sound)
        return stereo
    }
}

struct FaceClipPanel: View {
    @ObservedObject var editor: Editor
    let actor, name: String
    @State private var control = "jawOpen"
    @State private var amount = 1.0
    @State private var take = FaceTake()
    @State private var source = ""
    @State private var dialogue = ""
    @State private var note = ""
    @State private var dialogueStart = 0

    private var map: [FaceBinding] { editor.game.entities[actor]?.faceMap ?? [] }
    private var mesh: String { editor.game.entities[actor]?.mesh ?? "" }
    private var inputs: [String] { Array(Set(map.map(\.control))).sorted() }

    var body: some View {
        DisclosureGroup("Face · \(map.count) bindings") {
            VStack(alignment: .leading, spacing: 7) {
                mapping
                if !map.isEmpty {
                    Divider()
                    manual
                    Divider()
                    speech
                    if !note.isEmpty { Text(note).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true) }
                }
            }.font(.system(size: 11)).controlSize(.small).padding(.vertical, 5)
        }.font(.system(size: 12, weight: .medium))
    }

    private var mapping: some View {
        let model = editor.game.model(mesh)
        let joints = (try? editor.game.jointNames(model: mesh)) ?? []
        let morphs = model?.faceMorphs ?? []
        let keys = model?.shapeKeyNames ?? []
        let pinned = editor.game.entities[actor]?.shapeKeys ?? [:]
        let donors = editor.game.entities.values.filter { $0.id != actor && $0.faceMap != nil }.sorted { $0.id < $1.id }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField("Control or phone", text: $control)
                Menu("Bind") {
                    if !keys.isEmpty {
                        Menu("Shape key") {
                            ForEach(keys, id: \.self) { key in
                                Button(key) { add(FaceBinding(control: control, shape: key)) }
                            }
                        }
                    }
                    if !morphs.isEmpty {
                        Menu("Mesh target") {
                            ForEach(morphs.indices, id: \.self) { i in
                                let m = morphs[i]
                                Button("\(m.node) #\(m.target) · \(m.shape ?? "unnamed")") {
                                    add(FaceBinding(control: control, node: m.node, target: m.target))
                                }
                            }
                        }
                    }
                    ForEach(FaceBinding.Axis.allCases, id: \.self) { axis in
                        Menu("Joint · \(axis.rawValue)") {
                            ForEach(joints, id: \.self) { joint in
                                Button(joint) { add(FaceBinding(control: control, joint: joint, axis: axis)) }
                            }
                        }
                    }
                }.fixedSize()
            }
            Text("Bind a cue or capture name to each output it drives. Gain is weight or radians.")
                .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(pinned.keys.sorted(), id: \.self) { shape in
                if map.contains(where: { binding in
                    binding.shape == shape || morphs.contains { m in
                        m.node == binding.node && m.target == binding.target && m.shape == shape
                    }
                }) {
                    Button("Reset override · \(shape)") {
                        editor.edit("Release \(shape) for clip playback") {
                            try $0.setShapeKeyValue(shape, nil, on: mesh, entity: actor)
                        }
                    }.help("An entity value masks the clip. A property track using this value must be removed first.")
                }
            }
            ForEach(map.indices, id: \.self) { i in
                let driver = map[i]
                HStack(spacing: 4) {
                    Button(driver.control) { control = driver.control }.buttonStyle(.plain).lineLimit(1)
                    Text("→ " + label(driver)).lineLimit(1).help(label(driver))
                    Spacer()
                    NumberField(value: driver.gain ?? (driver.joint == nil ? 1 : 0.35), fieldLabel: "\(driver.control) gain") { gain in
                        var copy = map
                        copy[i].gain = gain
                        editor.changeFaceMap(copy, actor: actor)
                    }.frame(width: 56)
                    Button(role: .destructive) {
                        var copy = map
                        copy.remove(at: i)
                        editor.changeFaceMap(copy, actor: actor)
                    } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                }
            }
            if !donors.isEmpty {
                Menu("Copy map from…") {
                    ForEach(donors, id: \.id) { other in
                        Button(other.id) { editor.changeFaceMap(other.faceMap ?? [], actor: actor) }
                    }
                }.fixedSize()
            }
        }
    }

    private func label(_ driver: FaceBinding) -> String {
        if let name = driver.joint { return "\(name) · \((driver.axis ?? .pitch).rawValue)" }
        if let shape = driver.shape { return shape }
        return "\(driver.node ?? "") #\(driver.target ?? 0)"
    }

    private func add(_ driver: FaceBinding) { editor.changeFaceMap(map + [driver], actor: actor) }

    private var manual: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("At playhead · \(editor.posed?.clipTick ?? 0)t").foregroundStyle(Ink.muted)
            HStack(spacing: 5) {
                Menu(inputs.contains(control) ? control : "Expression…") {
                    ForEach(inputs, id: \.self) { channel in Button(channel) { control = channel } }
                }
                NumberField(value: amount, fieldLabel: "Expression weight") { amount = min(1, max(-1, $0)) }
                    .frame(width: 50)
                Button("Key") { key(blink: false) }.disabled(!inputs.contains(control))
                Button("Blink") { key(blink: true) }.disabled(!inputs.contains(control))
                    .help("Close this control at the playhead and reopen it over eight ticks")
            }
            Text("For gaze, map a signed control to eye yaw or pitch. Refine the baked keys on the clip timeline.")
                .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func key(blink: Bool) {
        let zero = [control: 0.0], peak = FaceSample(time: blink ? 4.0 / 60 : 0, weights: [control: amount])
        let frames = blink ? [FaceSample(time: 0, weights: zero), peak, FaceSample(time: 8.0 / 60, weights: zero)] : [peak]
        let tick = editor.posed?.clipTick ?? 0
        let pass = FaceTake(samples: frames, offset: tick - (blink ? 4 : 0))
        if editor.bakeFace(pass, actor: actor, clip: name) != nil { editor.setClipTick(tick) }
    }

    @ViewBuilder private var speech: some View {
        HStack {
            Button("Import take…") { readTake() }
            Text(source.isEmpty ? "Cues or capture · JSON" : source).lineLimit(1).truncationMode(.middle)
        }
        if !source.isEmpty {
            HStack {
                setting("Offset · t", value: Double(take.offset ?? 0)) { take.offset = Int(max(-216000, min(216000, $0)).rounded()) }
                setting("Gain", value: take.strength ?? 1) { take.strength = $0 }
            }
            HStack {
                setting("Blend · t", value: Double(take.blend ?? 2)) { take.blend = Int(max(0, min(30, $0)).rounded()) }
                setting("Smooth · t", value: Double(take.smoothing ?? 0)) { take.smoothing = Int(max(0, min(12, $0)).rounded()) }
            }
            Button("Bake into \(name)") { bake(take) }
            Text("Replaces mapped keys inside the take. Duplicate the clip to keep a second version.")
                .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
        Picker("Dialogue", selection: $dialogue) {
            Text("None").tag("")
            ForEach(editor.game.soundNames, id: \.self) { key in Text(key).tag(key) }
        }
        if let sound = editor.game.sound(dialogue) {
            setting("Audio start · ticks", value: Double(dialogueStart)) { dialogueStart = Int(max(-216000, min(216000, $0)).rounded()) }
            HStack {
                Button(editor.posed?.playing == true ? "Stop" : "Play with dialogue") {
                    let track = EditAudioClip(audio: dialogue, start: max(0, dialogueStart),
                                              trimStart: Double(max(0, -dialogueStart)) / 60)
                    editor.togglePosePlayback(dialogue: track)
                }
                Button("Load jaw levels") {
                    var draft = FaceTake.jawEnvelope(sound)
                    draft.offset = dialogueStart
                    source = "Audio level · jawOpen"
                    take = draft
                    note = "Jaw preview loaded. Bake to write editable jawOpen keys."
                }.disabled(!inputs.contains("jawOpen"))
            }
            Text("Guide audio only. Level jaw uses RMS loudness, with no phoneme recognition.")
                .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func setting(_ title: String, value: Double, change: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 4) {
            Text(title)
            NumberField(value: value, fieldLabel: title, update: change).frame(minWidth: 40)
        }
    }

    private func readTake() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count <= 32 * 1024 * 1024 else { throw TrackError("Face JSON must fit in 32 MiB") }
            take = try JSONDecoder().decode(FaceTake.self, from: data)
            dialogueStart = min(216000, max(-216000, take.offset ?? 0))
            source = url.lastPathComponent
            note = "\(take.cues?.count ?? 0) cues · \(take.samples?.count ?? 0) capture frames"
        } catch { editor.report(error) }
    }

    private func bake(_ input: FaceTake) {
        guard let result = editor.bakeFace(input, actor: actor, clip: name) else { return }
        note = "\(result.outputs) outputs · \(result.from)…\(result.through)t"
        if !result.unmapped.isEmpty { note += "\nUnmapped · " + result.unmapped.joined(separator: ", ") }
    }
}
#endif
