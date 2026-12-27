#if os(macOS)
import SwiftUI
import Meridian

/// Both the initial pair and subsequent angles use the document's registered
/// sources. A shot is a pinned take, a sequence follows its normal cameras.
private struct AngleSources: View {
    let editor: Editor
    let choose: (EditAngle) -> Void

    var body: some View {
        ForEach(editor.game.cutscenes.keys.sorted(), id: \.self) { name in
            Menu(name) {
                Button("Whole sequence") { choose(EditAngle(id: "B", sequence: name)) }
                ForEach(editor.game.cutscenes[name]?.shots ?? [], id: \.name) { shot in
                    Button(shot.name) { choose(EditAngle(id: "B", sequence: name, shot: shot.name)) }
                }
            }
        }
        ForEach(editor.game.videos.keys.sorted(), id: \.self) { name in
            Button("Movie · \(name)") { choose(EditAngle(id: "B", video: name)) }
        }
    }
}

struct EditGroupMenu: View {
    @ObservedObject var editor: Editor
    let inspect: () -> Void

    var body: some View {
        Menu {
            if let name = editor.shots.edit {
                Button("New Parent from This Edit") { editor.insertNest(name, newParent: true) }
                Menu("Insert Nested Edit") {
                    ForEach(editor.game.edits.keys.sorted().filter { $0 != name }, id: \.self) { key in
                        Button(key) { editor.insertNest(key) }
                    }
                }
            }
            if let cut = editor.openEdit, let i = editor.shots.clip, cut.clips.indices.contains(i) {
                Divider()
                if cut.clips[i].isCompound {
                    Button("Inspect Group") { inspect() }
                    Button("Split Group at Playhead") { editor.splitGroup(i) }
                    Button("Flatten Group") { editor.flattenGroup(i) }
                    Button("Flatten Group in a Copy") { editor.flattenGroupInCopy(i) }
                } else if cut.clips[i].masterAudio == nil {
                    Menu("Make Multicam with…") {
                        AngleSources(editor: editor) { camera in
                            editor.updateEdit("Make multicam") { try editor.editOperations.grouping(i, with: camera, in: $0) }
                            inspect()
                        }
                    }
                }
            }
        } label: { Image(systemName: "rectangle.stack") }
        .menuStyle(.borderlessButton).fixedSize().help("Nested edits and multicam")
    }
}

struct EditGroupInspector: View {
    @ObservedObject var editor: Editor
    let span: EditTimeline.Span

    var body: some View {
        Text(span.clip.label).fontWeight(.semibold)
        Text("Source \(span.source.lowerBound)–\(span.source.upperBound) of \(span.sequenceDuration) ticks")
        if let name = span.clip.nestedEdit {
            Button("Open \(name)") { editor.openEditNamed(name) }
        }
        if let group = span.clip.multicam { cameras(group) }
        Divider()
        HStack {
            Button("Split at Playhead") { editor.splitGroup(span.index) }
            Button("Flatten") { editor.flattenGroup(span.index) }
        }
    }

    @ViewBuilder private func cameras(_ group: EditMulticam) -> some View {
        let tick = editor.shots.editTick
        let inside = span.record.contains(tick)
        let local = span.source.lowerBound + tick - span.record.lowerBound
        Text("Cut picture at playhead").fontWeight(.semibold)
        ForEach(group.angles) { take in
            HStack {
                Button(take.id) { editor.switchCamera(take.id, on: span.index) }
                    .disabled(!inside)
                    .foregroundStyle(inside && group.angle(at: local) == take.id ? Ink.mint : Ink.text)
                Text([take.video, take.sequence, take.shot].compactMap { $0 }.joined(separator: " · ")).lineLimit(1)
                Spacer()
                NumberField(value: Double(take.offset), fieldLabel: "Sync offset in ticks") { value in
                    editor.changeMulticam(span.index, label: "Synchronize take") { group in
                        if let i = group.angles.firstIndex(where: { $0.id == take.id }) {
                            group.angles[i].offset = Int(max(0, min(5_184_000, value)).rounded())
                        }
                    }
                }.frame(width: 56)
            }
        }
        Text("Offsets in ticks from each take’s start").foregroundStyle(Ink.muted)
        Menu("Add Angle") {
            AngleSources(editor: editor) { source in
                editor.changeMulticam(span.index, label: "Add camera angle") { group in
                    var take = source
                    take.id = "Cam \(group.angles.count + 1)"
                    group.angles.append(take)
                }
            }
        }.disabled(group.angles.count >= 32)
        Menu("Audio master · \(group.master)") {
            ForEach(group.angles) { take in
                Button(take.id) {
                    editor.changeMulticam(span.index, label: "Change audio master") { $0.master = take.id }
                }
            }
        }
        NumberField(value: Double(span.clip.gain ?? 1), fieldLabel: "Master source gain") { value in
            editor.updateEdit("Multicam source gain") { cut in
                guard cut.clips.indices.contains(span.index), cut.clips[span.index].multicam != nil else { return cut }
                var next = cut
                next.clips[span.index].gain = Float(min(4, max(0, value)))
                return next
            }
        }
        Text("\(group.switches.count) picture decisions").foregroundStyle(Ink.muted)
        ForEach(group.switches.filter { span.source.contains($0.tick) }, id: \.tick) { cut in
            let record = span.record.lowerBound + cut.tick - span.source.lowerBound
            HStack {
                Button("Tick \(record) · \(cut.angle)") { editor.setEditTick(record) }
                if cut.tick != 0 {
                    Button("Remove") {
                        editor.changeMulticam(span.index, label: "Remove camera switch") { group in
                            group.switches.removeAll { $0.tick == cut.tick }
                        }
                    }
                }
            }
        }
    }
}
#endif
