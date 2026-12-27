#if os(macOS)
import SwiftUI
import Meridian

/// The open sequence's shots: thumbnails, names, ranges and cameras, with the
/// active shot's look and visibility below. Rows drag onto the edit's track.
struct ShotPanel: View {
    @ObservedObject var editor: Editor
    @ObservedObject var thumbnails: ShotThumbnails

    init(editor: Editor) {
        self.editor = editor
        thumbnails = editor.shotCache.thumbnails
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                Text("Shots").panelHeading()
                Text(editor.sequenceName).font(.system(size: 11)).foregroundStyle(Ink.muted).lineLimit(1)
                Spacer()
                GlyphButton("plus", "Add a shot at the playhead", action: editor.addShot).disabled(editor.sequence == nil)
                GlyphButton("scissors", "Split the shot at the playhead", action: editor.splitShot).disabled(editor.activeShot == nil)
                GlyphButton("xmark", "Close") { editor.shots.showingShots = false }
            }.padding(.horizontal, 12).frame(height: 42)
            Divider()
            if let sequence = editor.sequence {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array((sequence.shots ?? []).enumerated()), id: \.element.name) { index, shot in
                            row(shot, index: index, count: sequence.shots?.count ?? 0)
                        }
                        if sequence.shots?.isEmpty != false {
                            Text("No shots yet. A shot gives a span of the sequence its own camera, look and visibility. Add one at the playhead.")
                                .font(.system(size: 11)).foregroundStyle(Ink.muted).padding(14).fixedSize(horizontal: false, vertical: true)
                        }
                        if let shot = editor.activeShot { ShotDetail(editor: editor, shot: shot).id(shot.name) }
                    }.padding(.bottom, 14)
                }
            } else {
                Text("Open a sequence in the timeline  ⇧⌘T").font(.system(size: 11)).foregroundStyle(Ink.muted).padding(14)
                Spacer()
            }
        }
    }

    private func row(_ shot: Shot, index: Int, count: Int) -> some View {
        let active = editor.activeShot?.name == shot.name, rate = editor.timeline.rate
        return HStack(alignment: .top, spacing: 8) {
            thumbnail(shot)
            VStack(alignment: .leading, spacing: 3) {
                Entry(value: shot.name, numeric: false) { editor.renameShot(shot.name, to: $0) }.frame(height: 18)
                Text("\(rate.timecode(shot.start)) · \(Int(rate.frame(Double(shot.duration)).rounded()))f")
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
                Menu {
                    Button("Sequence camera") { editor.updateShot(shot.name, label: "Camera of \(shot.name)") { $0.camera = nil } }
                    ForEach(editor.game.cameraIDs, id: \.self) { id in
                        Button(id) { editor.updateShot(shot.name, label: "Camera of \(shot.name)") { $0.camera = id } }
                    }
                } label: {
                    Label(shot.camera ?? "Sequence camera", systemImage: "video").font(.system(size: 10)).lineLimit(1).truncationMode(.tail)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 0) {
                GlyphButton(editor.shots.pinned == shot.name ? "pin.fill" : "pin", "Pin: work on \(shot.name) alone",
                            active: editor.shots.pinned == shot.name) { editor.pin(shot.name) }
                HStack(spacing: 0) {
                    GlyphButton("chevron.up", "Move earlier") { editor.moveShot(shot.name, by: -1) }.disabled(index == 0)
                    GlyphButton("chevron.down", "Move later") { editor.moveShot(shot.name, by: 1) }.disabled(index + 1 >= count)
                }.scaleEffect(0.85)
            }
        }.padding(.horizontal, 10).padding(.vertical, 7)
            .background(active ? Ink.mint.opacity(0.1) : .clear)
            .overlay(alignment: .leading) { if active { Rectangle().fill(Ink.mint).frame(width: 2) } }
            .contentShape(Rectangle())
            .onTapGesture { editor.activateShot(shot.name) }
            .draggable(ShotReference(sequence: editor.sequenceName, shot: shot.name).text)
            .contextMenu {
                Button("Go to \(shot.name)") { editor.activateShot(shot.name) }
                Button(editor.shots.pinned == shot.name ? "Unpin" : "Pin") { editor.pin(shot.name) }
                Button("Add to edit") { editor.appendClip(ShotReference(sequence: editor.sequenceName, shot: shot.name)) }
                Divider()
                Button("Delete \(shot.name)", role: .destructive) { editor.deleteShot(shot.name) }
            }
    }

    private func thumbnail(_ shot: Shot) -> some View {
        let image = thumbnails.image(sequence: editor.sequenceName, shot: shot.name, tick: shot.start + shot.duration / 2,
                                     in: editor.game, token: editor.token)
        return ZStack {
            Rectangle().fill(Ink.inset)
            if let image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill) }
            else { ProgressView().controlSize(.mini) }
        }.frame(width: 80, height: 45).clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Ink.border))
    }
}

/// A shot named by sequence, as dragged from the shot list.
struct ShotReference: Equatable {
    let sequence: String
    let shot: String
    var text: String { "meridian-shot:\(sequence)\u{1F}\(shot)" }

    init(sequence: String, shot: String) { self.sequence = sequence; self.shot = shot }
    init?(_ text: String) {
        guard text.hasPrefix("meridian-shot:") else { return nil }
        let parts = text.dropFirst("meridian-shot:".count).split(separator: "\u{1F}", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        sequence = String(parts[0]); shot = String(parts[1])
    }
}

/// The active shot's range, look overrides and visibility.
private struct ShotDetail: View {
    @ObservedObject var editor: Editor
    let shot: Shot

    var body: some View {
        let name = shot.name, rate = editor.timeline.rate
        GroupPanel(name, "film") {
            HStack(spacing: 6) {
                number("Start · f", rate.frame(Double(shot.start))) { v in
                    editor.retimeShot(name, start: Int(rate.tick(frame: v.rounded())), end: shot.end)
                }
            }
            number("End · f", rate.frame(Double(shot.end))) { v in editor.retimeShot(name, start: shot.start, end: Int(rate.tick(frame: v.rounded()))) }
            DisclosureGroup("Camera trim") {
                ForEach(0..<3, id: \.self) { axis in
                    number(["Right · m", "Up · m", "Back · m"][axis], (shot.cameraOffset ?? .zero)[axis]) { v in
                        editor.updateShot(name, label: "Reframe \(name)") { take in
                            var offset = take.cameraOffset ?? .zero
                            offset[axis] = v
                            take.cameraOffset = offset == .zero ? nil : offset
                        }
                    }
                }
                number("Roll · °", Double(shot.rollOffset ?? 0) * 180 / .pi) { v in
                    editor.updateShot(name, label: "Bank \(name)") { $0.rollOffset = v == 0 ? nil : Float(v * .pi / 180) }
                }
            }
            number("Exposure · EV", Double(shot.exposure ?? 0)) { v in editor.updateShot(name, label: "Exposure of \(name)") { $0.exposure = v == 0 ? nil : Float(v) } }
            choice("Look", value: shot.environment, options: editor.game.environmentPresets.keys.sorted(), fallback: "World") { look in
                editor.updateShot(name, label: "Look of \(name)") { $0.environment = look }
            }
            HStack {
                Toggle("Lens override", isOn: Binding(get: { shot.lens != nil }, set: { on in
                    editor.updateShot(name, label: "Lens of \(name)") { $0.lens = on ? CameraLens(fStop: 2.8) : nil }
                }))
                Spacer()
            }
            if let lens = shot.lens {
                number("f-stop", Double(lens.fStop)) { v in editor.updateShot(name, label: "Lens of \(name)") { $0.lens?.fStop = Float(max(0.5, v)) } }
                number("Focus · m (0 = camera's)", Double(lens.focusDistance ?? 0)) { v in
                    editor.updateShot(name, label: "Lens of \(name)") { $0.lens?.focusDistance = v <= 0 ? nil : Float(v) }
                }
            }
            visibility("Hide", ids: shot.hide ?? [], other: shot.show ?? []) { ids in
                editor.updateShot(name, label: "Hide in \(name)") { $0.hide = ids.isEmpty ? nil : ids }
            }
            visibility("Show", ids: shot.show ?? [], other: shot.hide ?? []) { ids in
                editor.updateShot(name, label: "Show in \(name)") { $0.show = ids.isEmpty ? nil : ids }
            }
            HStack {
                Spacer()
                Button("Delete shot", role: .destructive) { editor.deleteShot(name) }
            }
        }
    }

    private func visibility(_ title: String, ids: [String], other: [String], update: @escaping ([String]) -> Void) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(title).foregroundStyle(Ink.muted).frame(width: 60, alignment: .leading)
            Menu {
                ForEach(editor.game.entities.keys.filter { !other.contains($0) }.sorted(), id: \.self) { id in
                    Button { update(ids.contains(id) ? ids.filter { $0 != id } : (ids + [id]).sorted()) } label: {
                        if ids.contains(id) { Label(id, systemImage: "checkmark") } else { Text(id) }
                    }
                }
            } label: {
                Text(ids.isEmpty ? "Nothing" : ids.joined(separator: ", ")).lineLimit(2).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.menuStyle(.borderlessButton).padding(.horizontal, 8).frame(minHeight: 25).well()
        }
    }
}
#endif
