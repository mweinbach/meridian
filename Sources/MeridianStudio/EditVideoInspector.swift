#if os(macOS)
import Meridian
import SwiftUI

extension Editor {
    func addPictureTrack(_ source: EditClip) {
        guard let cut = openEdit else { return }
        var clip = source
        clip.dissolve = nil
        let lane = min(63, ((cut.videoTracks ?? []).map(\.track).max() ?? 0) + 1)
        updateEdit("Add picture above cut") { current in
            var next = current
            next.videoTracks = (current.videoTracks ?? []) + [EditVideoClip(clip: clip, at: shots.editTick, track: lane)]
            return next
        }
    }

    func changePictureTrack(_ i: Int, _ label: String, _ change: (inout EditVideoClip) -> Void) {
        updateEdit(label) { current in
            guard var tracks = current.videoTracks, tracks.indices.contains(i) else { return current }
            change(&tracks[i])
            var next = current
            next.videoTracks = tracks
            return next
        }
    }
}

/// Available before there is a cut or sequence, so a movie can start a project.
struct VideoSourceMenu: View {
    @ObservedObject var editor: Editor
    let inspect: () -> Void

    var body: some View {
        Menu {
            Button("Import Movie…") { editor.importPanel(kind: "video", assign: false) }
            ForEach(editor.game.videos.keys.sorted(), id: \.self) { key in
                    Menu(key) {
                    Button(editor.openEdit == nil ? "New Edit from Movie" : "Insert in Main Cut") {
                        editor.appendPicture(EditClip(video: key))
                        editor.shots.previewEdit = true
                    }
                    if editor.openEdit != nil {
                        Button("Place above Cut at Playhead") {
                            editor.addPictureTrack(EditClip(video: key))
                            editor.shots.previewEdit = true
                            inspect()
                        }
                    }
                }
            }
            if let cut = editor.openEdit, let i = editor.shots.clip, cut.clips.indices.contains(i) {
                let clip = cut.clips[i]
                Divider()
                Button("Layer \(clip.label) at Playhead") { editor.addPictureTrack(clip); inspect() }
            }
        } label: { Image(systemName: "film.stack") }
        .menuStyle(.borderlessButton).fixedSize().help("Import video, insert a movie or layer footage at the playhead")
    }
}

/// Independent placements keep their record start while the main storyline
/// ripples. Array indices identify clips even when their lanes are reordered.
struct VideoLaneInspector: View {
    @ObservedObject var editor: Editor
    let edit: Edit
    let timeline: EditTimeline
    @State private var selection = 0

    var body: some View {
        let items = edit.videoTracks ?? []
        if items.isEmpty {
            Text("Use the film menu to place footage or a selected shot above the cut at the playhead.")
                .foregroundStyle(Ink.muted)
        } else {
            let index = min(selection, items.count - 1)
            let item = items[index]
            let span = timeline.allSpans[edit.clips.count + index]
            Picker("Picture", selection: Binding(get: { index }, set: { selection = $0 })) {
                ForEach(items.indices, id: \.self) { i in
                    Text("V\(items[i].track + 1) · \(items[i].clip.label) @ \(items[i].at)").tag(i)
                }
            }
            .controlSize(.small)
            HStack {
                Button("Go to In") { editor.setEditTick(item.at) }
                Button("Move to Playhead") {
                    editor.changePictureTrack(index, "Move picture") { $0.at = editor.shots.editTick }
                }
            }
            .controlSize(.small)
            Text("\(span.length) record ticks · \(span.source.count) source ticks").foregroundStyle(Ink.muted)
            property("Lane above cut", Double(item.track)) { value in
                editor.changePictureTrack(index, "Video lane") { $0.track = Int(min(63, max(1, value.rounded()))) }
            }
            property("Record start", Double(item.at)) { value in
                editor.changePictureTrack(index, "Move picture") { $0.at = Int(min(5_184_000, max(0, value.rounded()))) }
            }
            property("Source in", Double(span.source.lowerBound)) { value in
                editor.changePictureTrack(index, "Trim head") { layer in
                    let point = Int(min(Double(span.source.upperBound - 1), max(Double(span.available.lowerBound), value.rounded())))
                    layer.clip.trimStart = point - span.available.lowerBound
                }
            }
            property("Source out", Double(span.source.upperBound)) { value in
                editor.changePictureTrack(index, "Trim tail") { layer in
                    let point = Int(max(Double(span.source.lowerBound + 1), min(Double(span.available.upperBound), value.rounded())))
                    layer.clip.trimEnd = span.available.upperBound - point
                }
            }
            property("Speed ×", item.clip.effectiveSpeed) { value in
                editor.changePictureTrack(index, "Video speed") { layer in
                    layer.clip.speedCurve = nil
                    layer.clip.speed = value == 1 ? nil : value
                }
            }
            property("Linked gain", Double(item.clip.gain ?? 1)) { value in
                editor.changePictureTrack(index, "Linked sound") { $0.clip.gain = Float(value) }
            }
            property("Opacity", Double(item.opacity ?? 1)) { value in
                editor.changePictureTrack(index, "Video opacity") { $0.opacity = Float(value) }
            }
            property("Scale", Double(item.scale ?? 1)) { value in
                editor.changePictureTrack(index, "Video scale") { $0.scale = Float(value) }
            }
            ForEach(0..<2, id: \.self) { axis in
                property(axis == 0 ? "Center X" : "Center Y", Double(item.position?[axis] ?? 0.5)) { value in
                    editor.changePictureTrack(index, "Move video") { layer in
                        var xy = layer.position ?? [0.5, 0.5]
                        xy[axis] = Float(value)
                        layer.position = xy
                    }
                }
            }
            Button("Remove Picture", role: .destructive) {
                editor.updateEdit("Remove picture") { cut in
                    var next = cut
                    next.videoTracks?.remove(at: index)
                    if next.videoTracks?.isEmpty == true { next.videoTracks = nil }
                    return next
                }
                selection = 0
            }
        }
    }

    private func property(_ label: String, _ value: Double, change: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(label).foregroundStyle(Ink.muted)
            Spacer()
            NumberField(value: value, fieldLabel: label) { change($0) }.frame(width: 85)
        }
    }
}
#endif
