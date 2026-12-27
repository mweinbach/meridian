#if os(macOS)
import SwiftUI
import Meridian

enum EditInspectorTab: String, CaseIterable, Identifiable {
    case clip = "Clip", video = "Video", grade = "Grade", overlays = "Overlays", audio = "Audio"
    var id: String { rawValue }
}

/// The edit under the viewport: which edit, its rate, handles, transport,
/// timecode and export, above the clip track, its audio row, and a collapsible
/// inspector for clip speed, grading, overlays and extra audio tracks.
struct EditPanel: View {
    @ObservedObject var editor: Editor
    @State private var mode = EditDragMode.ripple
    @State private var inspector: EditInspectorTab?

    init(editor: Editor, inspector: EditInspectorTab? = nil) {
        self.editor = editor
        _inspector = State(initialValue: inspector)
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            header
            Divider()
            if let cut = editor.openEdit, let timeline = editor.openEditTimeline {
                HStack(spacing: 0) {
                    EditTrack(editor: editor, thumbnails: editor.shotCache.thumbnails, edit: cut, timeline: timeline, mode: mode)
                    if let tab = inspector {
                        Divider()
                        EditInspector(editor: editor, edit: cut, timeline: timeline, tab: tab)
                            .frame(width: 290)
                    }
                }
            } else {
                Text(editor.game.edits.isEmpty ? "No edits yet. Cut one from the open sequence's shots, or drag shots here from the shot list."
                     : "Choose an edit.").font(.system(size: 11)).foregroundStyle(Ink.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .dropDestination(for: String.self) { items, _ in
                        let refs = items.compactMap(ShotReference.init)
                        for ref in refs { editor.appendClip(ref) }
                        return !refs.isEmpty
                    }
            }
        }.frame(height: panelHeight).background(Ink.raised)
    }

    private var panelHeight: CGFloat {
        let base: CGFloat = inspector == nil ? 176 : 268
        guard let cut = editor.openEdit else { return base }
        let overlayLanes = Set((cut.overlays ?? []).map(\.effectiveTrack)).count
        let audioExtra = cut.audioTracks?.isEmpty == false ? 28 : 0
        let videoExtra = Set((cut.videoTracks ?? []).map(\.track)).count * 18
        let needed = CGFloat(34 + 22 + 4 + 58 + 10 + 30 + 8 + overlayLanes * 17 + (overlayLanes > 0 ? 2 : 0) + audioExtra)
        return max(base, min(360, needed + CGFloat(videoExtra)))
    }

    private var header: some View {
        let cut = editor.openEdit, fps = cut?.fps ?? 24, duration = editor.openEditTimeline?.duration ?? 0
        return HStack(spacing: 4) {
            Text("Edit").panelHeading()
            VideoSourceMenu(editor: editor) { inspector = .video }
            if cut != nil { EditGroupMenu(editor: editor) { inspector = .clip } }
            Menu {
                ForEach(editor.game.edits.keys.sorted(), id: \.self) { name in Button(name) { editor.openEditNamed(name) } }
                Divider()
                Button("New Edit from Shots", action: editor.newEdit).disabled(editor.sequence == nil)
                Button("Import OpenTimelineIO…", action: editor.importOpenTimelineIO)
            } label: { Text(editor.shots.edit ?? "None").lineLimit(1) }.menuStyle(.borderlessButton).fixedSize()
            if let name = editor.shots.edit {
                Entry(value: name, numeric: false) { editor.renameEdit(name, to: $0) }.frame(width: 90, height: 22).padding(.horizontal, 6).well()
            }
            Divider().frame(height: 16).padding(.horizontal, 4)
            GlyphButton("backward.end", "Go to start") { editor.setEditTick(0) }.disabled(cut == nil)
            GlyphButton(editor.shots.playingEdit ? "pause.fill" : "play.fill", "Play the edit in the viewport",
                        active: editor.shots.playingEdit, action: editor.toggleEditPlayback).disabled(cut == nil || editor.playing)
            GlyphButton("repeat", "Loop play", active: editor.shots.loopEdit) { editor.shots.loopEdit.toggle() }
            GlyphButton(editor.shots.muteEdit ? "speaker.slash.fill" : "speaker.wave.2.fill", "Mute the edit's sound",
                        active: editor.shots.muteEdit) { editor.shots.muteEdit.toggle() }
            Text("\(EditExport.record(editor.shots.editTick, fps: fps)) / \(EditExport.timecode(EditFrameGrid(fps).display(duration), fps: fps))")
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.text).lineLimit(1).fixedSize()
            GlyphButton("eye", "Show the edit in the viewport", active: editor.shots.previewEdit) { editor.shots.previewEdit.toggle() }
            Divider().frame(height: 16).padding(.horizontal, 4)
            Picker("", selection: $mode) {
                ForEach(EditDragMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 150).help("Edge drags ripple or roll; slip moves a clip's source under it")
            Spacer()
            if cut != nil {
                HStack(spacing: 2) {
                    ForEach(EditInspectorTab.allCases) { tab in
                        let active = inspector == tab
                        Button(tab.rawValue) { inspector = active ? nil : tab }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? Ink.mint : Ink.muted)
                            .lineLimit(1).fixedSize()
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 4).fill(active ? Ink.inset : .clear))
                    }
                }
                Divider().frame(height: 16).padding(.horizontal, 2)
                Menu {
                    ForEach(FrameRate.choices, id: \.self) { rate in Button("\(rate) fps") { editor.setEditFPS(rate) } }
                } label: { Text("\(fps) fps") }.menuStyle(.borderlessButton).fixedSize()
                Text("Handles").foregroundStyle(Ink.muted).lineLimit(1).fixedSize()
                NumberField(value: Double(EditFrameGrid(fps).frame(cut?.handles ?? 0)), fieldLabel: "Handles in frames") { v in
                    editor.setEditHandles(EditFrameGrid(fps).tick(Int(v.rounded())))
                }.frame(width: 50)
                GlyphButton("plus.rectangle.on.rectangle", "Add the active shot to the edit") {
                    if let shot = editor.activeShot { editor.appendClip(ShotReference(sequence: editor.sequenceName, shot: shot.name)) }
                }.disabled(editor.activeShot == nil)
                Menu {
                    Button("Export EDL…") { editor.exportEdit(otio: false) }
                    Button("Export EDL from Rendered Reference…") { editor.exportEdit(otio: false, reference: true) }
                    Button("Export OpenTimelineIO…") { editor.exportEdit(otio: true) }
                    Divider()
                    Button("Delete Edit", role: .destructive, action: editor.deleteEdit)
                } label: { Image(systemName: "square.and.arrow.up") }.menuStyle(.borderlessButton).fixedSize()
            }
            GlyphButton("xmark", "Close the edit") { editor.stopEditPlayback(); editor.shots.showingEdit = false }
        }.font(.system(size: 11, weight: .medium)).padding(.horizontal, 10).frame(height: 34)
    }
}

/// The clip track: drawn in a canvas, edited with one drag gesture.
private struct EditTrack: View {
    @ObservedObject var editor: Editor
    @ObservedObject var thumbnails: ShotThumbnails
    let edit: Edit
    let timeline: EditTimeline
    let mode: EditDragMode
    @State private var drag: (hit: EditLayout.Hit?, start: Edit, scrub: Bool)?
    @State private var dropSlot: Int?

    var body: some View {
        GeometryReader { geometry in
            let layout = EditLayout(spans: timeline.spans, axis: .fitting(0, Double(max(1, timeline.duration)), width: geometry.size.width, margin: 16))
            Canvas { context, size in draw(context, size: size, layout: layout) }
                .gesture(DragGesture(minimumDistance: 0).onChanged { changed($0, layout: layout) }.onEnded { _ in ended() })
                .dropDestination(for: String.self) { items, location in
                    dropSlot = nil
                    let refs = items.compactMap(ShotReference.init)
                    var slot = layout.slot(at: location.x)
                    for ref in refs { editor.appendClip(ref, at: slot); slot += 1 }
                    return !refs.isEmpty
                } isTargeted: { if !$0 { dropSlot = nil } }
                .contextMenu { if let clip = editor.shots.clip, clip < timeline.spans.count { menu(clip) } }
        }
    }

    @ViewBuilder private func menu(_ clip: Int) -> some View {
        let second = 60
        Button("Cut") { editor.setTransition(.cut, ticks: 0, on: clip) }
        Button("Dissolve, 1 second") { editor.setTransition(.dissolve, ticks: second, on: clip) }.disabled(clip == 0)
        Button("Fade In, 1 second") { editor.setTransition(.fadeIn, ticks: second, on: clip) }
        Button("Fade Out, 1 second") { editor.setTransition(.fadeOut, ticks: second, on: clip) }
        Button("Remove Fade Out") { editor.setTransition(.fadeOut, ticks: 0, on: clip) }.disabled(edit.clips[clip].fadeOut == nil)
        Divider()
        Button("Remove Clip", role: .destructive) { editor.removeClip(clip) }
    }

    private func changed(_ value: DragGesture.Value, layout: EditLayout) {
        let rate = FrameRate(fps: edit.fps ?? 24)
        if drag == nil {
            let hit = layout.hit(value.startLocation)
            drag = (hit, edit, hit == nil)
            switch hit {
            case .clip(let i), .head(let i), .tail(let i), .dissolve(let i), .fadeIn(let i), .fadeOut(let i): editor.shots.clip = i
            case nil: break
            }
        }
        guard let drag else { return }
        let frames = Int(rate.frame(Double(value.translation.width) * layout.axis.ticksPerPoint).rounded())
        let delta = rate.grid.tick(frames)
        let ops = editor.editOperations
        switch drag.hit {
        case nil:
            editor.setEditTick(Int(rate.snap(layout.axis.tick(Double(value.location.x)))))
        case .clip(let i):
            if mode == .slip { editor.dragEdit(from: drag.start) { try ops.slipping(i, by: -delta, in: $0) } }
            else if abs(value.translation.width) > 4 { dropSlot = layout.slot(at: Double(value.location.x)) }
            else { editor.setEditTick(timeline.spans[i].record.lowerBound) }
        case .head(let i): editor.dragEdit(from: drag.start) { try ops.trimming(i, tail: false, by: -delta, mode: mode, in: $0) }
        case .tail(let i): editor.dragEdit(from: drag.start) { try ops.trimming(i, tail: true, by: delta, mode: mode, in: $0) }
        case .dissolve(let i):
            let length = rate.grid.shifted(drag.start.clips[i].dissolve ?? 0, by: frames)
            editor.dragEdit(from: drag.start) { try ops.setting(.dissolve, ticks: length, on: i, in: $0) }
        case .fadeIn(let i):
            let length = rate.grid.shifted(drag.start.clips[i].fadeIn ?? 0, by: frames)
            editor.dragEdit(from: drag.start) { try ops.setting(.fadeIn, ticks: length, on: i, in: $0) }
        case .fadeOut(let i):
            let length = rate.grid.shifted(drag.start.clips[i].fadeOut ?? 0, by: -frames)
            editor.dragEdit(from: drag.start) { try ops.setting(.fadeOut, ticks: length, on: i, in: $0) }
        }
    }

    private func ended() {
        defer { drag = nil; dropSlot = nil }
        guard let drag else { return }
        switch drag.hit {
        case .clip(let i):
            if let slot = dropSlot { editor.moveClip(i, to: slot) } else if mode == .slip { editor.endEditDrag("Slip clip") }
        case .head, .tail: editor.endEditDrag("\(mode.rawValue) clip")
        case .dissolve, .fadeIn, .fadeOut: editor.endEditDrag("Transition length")
        case nil: break
        }
    }

    private func draw(_ context: GraphicsContext, size: CGSize, layout: EditLayout) {
        let fps = edit.fps ?? 24, axis = layout.axis
        // Ruler: a label every whole second that fits.
        let seconds = max(1, Int((70 * axis.ticksPerPoint / 60).rounded(.up)))
        for s in stride(from: 0, through: timeline.duration / 60, by: seconds) {
            let x = axis.x(Double(s * 60))
            context.fill(Path(CGRect(x: x, y: EditLayout.ruler - 6, width: 1, height: 6)), with: .color(Ink.muted.opacity(0.6)))
            context.draw(Text(EditExport.record(s * 60, fps: fps)).font(.system(size: 9, design: .monospaced)).foregroundStyle(Ink.muted),
                         at: CGPoint(x: x + 2, y: 8), anchor: .leading)
        }
        for (i, span) in timeline.spans.enumerated() {
            let rect = layout.rect(i), picked = editor.shots.clip == i
            context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(Ink.inset))
            if !span.clip.isCompound, span.clip.video == nil, let image = thumbnails.image(sequence: span.clip.sequence, shot: span.clip.shot, tick: span.source.lowerBound,
                                            in: editor.game, token: editor.token) {
                let thumb = CGRect(x: rect.minX + 2, y: rect.minY + 2, width: min(rect.width - 4, (rect.height - 4) * 16 / 9), height: rect.height - 4)
                if thumb.width > 8 {
                    var inner = context
                    inner.clip(to: Path(thumb))
                    inner.draw(Image(decorative: image, scale: 1), in: CGRect(x: thumb.minX, y: thumb.minY, width: thumb.height * 16 / 9, height: thumb.height))
                }
            }
            context.stroke(Path(roundedRect: rect, cornerRadius: 4), with: .color(picked ? Ink.mint : Ink.border), lineWidth: picked ? 1.5 : 1)
            let textX = rect.minX + (span.clip.video == nil && !span.clip.isCompound ? min(rect.width - 4, (rect.height - 4) * 16 / 9) : 0) + 6
            if rect.maxX - textX > 30 {
                var inner = context
                inner.clip(to: Path(rect))
                inner.draw(Text(span.clip.label).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.text),
                           at: CGPoint(x: textX, y: rect.minY + 12), anchor: .leading)
                var badges = [String]()
                if span.clip.speedCurve != nil {
                    badges.append(String(format: "Ramp %.2g×", span.speedRamp?.averageSpeed ?? 1.0))
                } else if let speed = span.clip.speed, speed != 1.0 {
                    badges.append(String(format: "%.2g×", speed))
                }
                if let grade = span.clip.grade { badges.append(grade.isEnabled ? "Grade" : "Grade off") }
                let source = span.clip.multicam.map { "\($0.angles.count) angles · Sound \($0.master)" }
                    ?? (span.clip.nestedEdit != nil ? "Nested edit" : span.clip.video.map { "Movie · \($0)" } ?? span.clip.sequence)
                let subtitle = badges.isEmpty ? source : "\(source) · \(badges.joined(separator: " · "))"
                inner.draw(Text(subtitle).font(.system(size: 10)).foregroundStyle(badges.isEmpty ? Ink.muted : Ink.gold),
                           at: CGPoint(x: textX, y: rect.minY + 27), anchor: .leading)
                inner.draw(Text(EditExport.timecode(EditFrameGrid(fps).display(span.source.lowerBound), fps: fps)).font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(Ink.muted), at: CGPoint(x: textX, y: rect.minY + 42), anchor: .leading)
            }
            if let group = span.clip.multicam {
                for cut in group.switches where span.source.contains(cut.tick) && cut.tick > span.source.lowerBound {
                    let x = axis.x(Double(span.record.lowerBound + cut.tick - span.source.lowerBound))
                    context.fill(Path(CGRect(x: x, y: rect.minY, width: 1, height: rect.height)), with: .color(Ink.gold))
                }
            }
            if let curve = span.clip.speedCurve, rect.width > 12 {
                var rampPath = Path()
                let lo = log2(EditClip.speedRange.lowerBound), hi = log2(EditClip.speedRange.upperBound)
                let steps = max(8, min(64, Int(rect.width / 3)))
                let len = Double(max(1, span.length))
                let stripTop = rect.maxY - 14, stripBottom = rect.maxY - 3
                for s in 0...steps {
                    let u = Double(s) / Double(steps)
                    let v = min(EditClip.speedRange.upperBound, max(EditClip.speedRange.lowerBound, curve.value(at: u * len)))
                    let ny = (log2(v) - lo) / (hi - lo)
                    let p = CGPoint(x: rect.minX + 2 + u * (rect.width - 4), y: stripBottom - ny * (stripBottom - stripTop))
                    if s == 0 { rampPath.move(to: p) } else { rampPath.addLine(to: p) }
                }
                context.stroke(rampPath, with: .color(Ink.gold.opacity(0.85)), lineWidth: 1.2)
            }
            drawTransitions(context, span: span, rect: rect, axis: axis)
        }
        for (hit, point) in timeline.spans.indices.flatMap(layout.handles) {
            let color: Color = if case .dissolve = hit { Ink.gold } else { Ink.text }
            context.fill(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: .color(color))
        }
        drawAudio(context, layout: layout)
        if let slot = dropSlot {
            let x = slot < timeline.spans.count ? layout.rect(slot).minX : layout.rect(timeline.spans.count - 1).maxX
            context.fill(Path(CGRect(x: x - 1.5, y: EditLayout.ruler, width: 3, height: EditLayout.track + 8)), with: .color(Ink.gold))
        }
        let x = axis.x(Double(editor.shots.editTick))
        context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)), with: .color(Ink.mint))
    }

    /// A dissolve as a gold ramp over the incoming clip's head; fades as ramps to black.
    private func drawTransitions(_ context: GraphicsContext, span: EditTimeline.Span, rect: CGRect, axis: TimeAxis) {
        func ramp(from x0: Double, to x1: Double, rising: Bool, color: Color) {
            var path = Path()
            path.move(to: CGPoint(x: x0, y: rising ? rect.maxY : rect.minY))
            path.addLine(to: CGPoint(x: x1, y: rising ? rect.minY : rect.maxY))
            path.addLine(to: CGPoint(x: rising ? x0 : x1, y: rect.minY))
            path.closeSubpath()
            context.fill(path, with: .color(color.opacity(0.28)))
        }
        let r = span.record
        if let d = span.dissolveTicks { ramp(from: axis.x(Double(r.lowerBound)), to: axis.x(Double(r.lowerBound + d)), rising: true, color: Ink.gold) }
        if let f = span.fadeInTicks { ramp(from: axis.x(Double(r.lowerBound)), to: axis.x(Double(r.lowerBound + f)), rising: true, color: .black) }
        if let f = span.fadeOutTicks { ramp(from: axis.x(Double(r.upperBound - f)), to: axis.x(Double(r.upperBound)), rising: false, color: .black) }
    }

    /// Each clip's gain across the edit, so crossfades show as crossing curves.
    private func drawAudio(_ context: GraphicsContext, layout: EditLayout) {
        let band = layout.audioBand
        context.fill(Path(CGRect(x: 0, y: band.minY, width: layout.axis.x(Double(timeline.duration)) + 1, height: band.height)),
                     with: .color(Ink.inset))
        context.draw(Text("A1").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.muted), at: CGPoint(x: 4, y: band.minY + 8), anchor: .leading)
        let samples = max(2, Int(layout.axis.x(Double(timeline.duration)) / 3))
        for (clip, points) in timeline.gains(samples: samples).sorted(by: { $0.key < $1.key }) {
            var path = Path()
            for (n, point) in points.enumerated() {
                let p = CGPoint(x: layout.axis.x(point.tick), y: band.maxY - 2 - (band.height - 4) * point.gain)
                if n == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            context.stroke(path, with: .color(clip.isMultiple(of: 2) ? Ink.axes[2] : Ink.mint), lineWidth: 1.2)
        }
        var extraY = band.maxY + 4
        for lane in Set(timeline.videoSpans.compactMap { $0.videoTrack?.track }).sorted(by: >) {
            for span in timeline.videoSpans where span.videoTrack?.track == lane {
                let x = layout.axis.x(Double(span.record.lowerBound)), end = layout.axis.x(Double(span.record.upperBound))
                let bar = CGRect(x: x, y: extraY, width: max(2, end - x), height: 16)
                context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(Ink.mint.opacity(0.25)))
                var inside = context
                inside.clip(to: Path(bar))
                inside.draw(Text("V\(lane + 1)  \(span.clip.label)").font(.system(size: 9)).foregroundStyle(Ink.text),
                            at: CGPoint(x: x + 3, y: bar.midY), anchor: .leading)
            }
            extraY += 18
        }
        if let overlays = edit.overlays, !overlays.isEmpty {
            let laneTracks = Array(Set(overlays.map(\.effectiveTrack))).sorted(by: >)
            for lane in laneTracks {
                let row = CGRect(x: 0, y: extraY, width: layout.axis.x(Double(timeline.duration)) + 1, height: 15)
                context.fill(Path(row), with: .color(Ink.inset))
                context.draw(Text("T\(lane + 1)").font(.system(size: 8, weight: .bold)).foregroundStyle(Ink.muted),
                             at: CGPoint(x: 4, y: row.midY), anchor: .leading)
                for item in overlays where item.effectiveTrack == lane {
                    let x0 = layout.axis.x(Double(item.start))
                    let x1 = layout.axis.x(Double(item.start + item.duration))
                    let bar = CGRect(x: x0, y: row.minY + 2, width: max(4, x1 - x0), height: row.height - 4)
                    context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(Ink.gold.opacity(0.65)))
                    if bar.width > 28 {
                        var inner = context
                        inner.clip(to: Path(bar))
                        inner.draw(Text(item.label).font(.system(size: 8, weight: .medium)).foregroundStyle(Ink.inset),
                                   at: CGPoint(x: bar.minX + 3, y: bar.midY), anchor: .leading)
                    }
                }
                extraY += 17
            }
            extraY += 2
        }
        if let tracks = edit.audioTracks, !tracks.isEmpty {
            let row = CGRect(x: 0, y: extraY, width: layout.axis.x(Double(timeline.duration)) + 1, height: 24)
            context.fill(Path(row), with: .color(Ink.inset))
            context.draw(Text("A2").font(.system(size: 8, weight: .bold)).foregroundStyle(Ink.muted),
                         at: CGPoint(x: 4, y: row.midY), anchor: .leading)
            for item in tracks {
                let dur = item.duration ?? max(1, timeline.duration - item.start)
                let x0 = layout.axis.x(Double(item.start))
                let x1 = layout.axis.x(Double(item.start + dur))
                let bar = CGRect(x: x0, y: row.minY + 2, width: max(4, x1 - x0), height: row.height - 4)
                context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(Ink.mint.opacity(0.22)))
                context.stroke(Path(roundedRect: bar, cornerRadius: 2), with: .color(Ink.mint.opacity(0.55)), lineWidth: 0.75)
                var inner = context
                inner.clip(to: Path(bar))
                if let clip = editor.game.sound(item.audio), bar.width >= 6 {
                    let buckets = max(6, min(512, Int(bar.width.rounded())))
                    let peaks = editor.shotCache.waveformPeaks(
                        for: clip, audio: item.audio, buckets: buckets,
                        trimStart: item.trimStart ?? 0, durationSeconds: Double(dur) / 60.0,
                        loop: item.loop == true, token: editor.token
                    )
                    var wave = Path()
                    let midY = bar.midY
                    let halfH = max(1, (bar.height - 2) * 0.5)
                    for b in 0..<peaks.count {
                        let px = bar.minX + (Double(b) + 0.5) * bar.width / Double(peaks.count)
                        let top = midY - Double(peaks[b].max) * halfH
                        let bot = midY - Double(peaks[b].min) * halfH
                        wave.move(to: CGPoint(x: px, y: top))
                        wave.addLine(to: CGPoint(x: px, y: max(top + 0.6, bot)))
                    }
                    inner.stroke(wave, with: .color(Ink.mint.opacity(0.85)), lineWidth: 1)
                }
                if let curve = item.gainCurve, bar.width >= 8 {
                    var env = Path()
                    let steps = max(8, min(128, Int(bar.width / 2)))
                    let maxGain = Double(EditAudioClip.gainRange.upperBound)
                    let baseGain = Double(item.gain ?? 1.0)
                    for s in 0...steps {
                        let u = Double(s) / Double(steps)
                        let g = min(maxGain, max(0, baseGain * curve.value(at: u * Double(dur))))
                        let py = bar.maxY - 1 - (g / maxGain) * max(1, bar.height - 2)
                        let p = CGPoint(x: bar.minX + u * bar.width, y: py)
                        if s == 0 { env.move(to: p) } else { env.addLine(to: p) }
                    }
                    inner.stroke(env, with: .color(Ink.gold), lineWidth: 1.2)
                }
            }
        }
    }
}

/// Compact inspector for the selected clip, master edit grade, overlays and extra audio tracks.
private struct EditInspector: View {
    @ObservedObject var editor: Editor
    let edit: Edit
    let timeline: EditTimeline
    let tab: EditInspectorTab
    @State private var curveDragEdit: Edit? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                switch tab {
                case .clip: clipSection
                case .video: VideoLaneInspector(editor: editor, edit: edit, timeline: timeline)
                case .grade: gradeSection
                case .overlays: overlaysSection
                case .audio: audioSection
                }
            }.padding(8)
        }.font(.system(size: 11)).background(Ink.raised)
    }

    @ViewBuilder private var clipSection: some View {
        if let idx = editor.shots.clip, timeline.spans.indices.contains(idx), edit.clips[idx].isCompound {
            EditGroupInspector(editor: editor, span: timeline.spans[idx])
        } else if let idx = editor.shots.clip, timeline.spans.indices.contains(idx) {
            let span = timeline.spans[idx]
            let clip = span.clip
            let fps = edit.fps ?? 24
            Text("Clip \(idx + 1): \(clip.label)").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.text)
            if let key = clip.video, let info = editor.game.videos[key] {
                Text("\(info.width) × \(info.height) · \(info.ticks) ticks · \(info.hasAudio ? "Linked sound" : "Silent")")
                NumberField(value: Double(clip.gain ?? 1), fieldLabel: "Source gain") { value in
                    editor.updateEdit("Movie gain") { edit in
                        var next = edit
                        next.clips[idx].gain = Float(min(4, max(0, value)))
                        return next
                    }
                }
            }
            HStack(spacing: 6) {
                Text("Speed").foregroundStyle(Ink.muted)
                Slider(value: Binding(
                    get: { log2(span.speedRamp?.averageSpeed ?? clip.effectiveSpeed) },
                    set: { editor.setClipSpeed(pow(2, $0), on: idx) }
                ), in: log2(0.1)...log2(16.0))
                .disabled(clip.speedCurve != nil)
                NumberField(value: span.speedRamp?.averageSpeed ?? clip.effectiveSpeed, fieldLabel: "Speed multiplier") {
                    editor.setClipSpeed($0, on: idx)
                }
                .frame(width: 52)
                .disabled(clip.speedCurve != nil)
                Text("×").foregroundStyle(Ink.muted)
            }
            HStack(spacing: 6) {
                Toggle("Speed Ramp", isOn: Binding(
                    get: { clip.speedCurve != nil },
                    set: { on in if (clip.speedCurve != nil) != on { editor.toggleClipSpeedCurve(on: idx) } }
                )).toggleStyle(.checkbox).controlSize(.small)
                Spacer()
                if clip.speedCurve != nil {
                    let len = Double(max(1, span.length))
                    Menu("Preset") {
                        Button("Ramp 0.5× → 2×") {
                            editor.setClipSpeedCurve(Curve(keys: [
                                CurveKey(tick: 0, value: 0.5, interpolation: .linear),
                                CurveKey(tick: len, value: 2.0, interpolation: .linear)
                            ]), on: idx)
                        }
                        Button("Ramp 2× → 0.5×") {
                            editor.setClipSpeedCurve(Curve(keys: [
                                CurveKey(tick: 0, value: 2.0, interpolation: .linear),
                                CurveKey(tick: len, value: 0.5, interpolation: .linear)
                            ]), on: idx)
                        }
                        Button("Dip 1× → 0.25× → 1×") {
                            editor.setClipSpeedCurve(Curve(keys: [
                                CurveKey(tick: 0, value: 1.0, interpolation: .linear),
                                CurveKey(tick: len * 0.5, value: 0.25, interpolation: .linear),
                                CurveKey(tick: len, value: 1.0, interpolation: .linear)
                            ]), on: idx)
                        }
                    }.controlSize(.mini).fixedSize()
                }
            }
            if let curve = clip.speedCurve {
                let domain = max(Double(span.length), (curve.keys.last?.tick ?? 1))
                EditCurveEditor(
                    curve: curve,
                    duration: domain,
                    valueRange: EditClip.speedRange,
                    logScale: true,
                    referenceValues: [0.25, 1.0, 4.0],
                    strokeColor: Ink.gold,
                    unit: "×",
                    waveform: nil,
                    onAddKey: { t, v in editor.addClipSpeedKey(on: idx, tick: t, value: v) },
                    onMoveKey: { k, t, v, startCurve in
                        let base = curveDragEdit ?? edit
                        if curveDragEdit == nil { curveDragEdit = base }
                        editor.moveClipSpeedKey(on: idx, key: k, tick: t, value: v, from: startCurve, startEdit: base)
                    },
                    onEndDrag: {
                        curveDragEdit = nil
                        editor.endEditDrag("Move speed key")
                    },
                    onRemoveKey: { k in editor.removeClipSpeedKey(on: idx, key: k) },
                    onSetInterpolation: { k, interp in editor.setClipSpeedKeyInterpolation(on: idx, key: k, interp) }
                )
            }
            let grid = EditFrameGrid(fps)
            let frames = grid.length(span.record) ?? grid.frame(span.length)
            Text("Duration: \(span.length) ticks (\(EditExport.timecode(frames, fps: fps)))")
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
            Divider()
            gradeControls(
                title: "Clip Grade",
                scope: .clip,
                stack: clip.grade,
                onToggle: { editor.toggleClipGradeEnabled(on: idx) },
                onCopyScene: { editor.copySceneGradeToClip(idx) },
                onPreset: { editor.setClipGrade($0, on: idx, label: "Clip grade preset") },
                onClear: { editor.setClipGrade(nil, on: idx, label: "Clear clip grade") }
            )
        } else {
            Text("Select a clip on the timeline to adjust its speed or grade.")
                .font(.system(size: 10)).foregroundStyle(Ink.muted)
        }
    }

    private var gradeSection: some View {
        gradeControls(
            title: "Master Edit Grade",
            scope: .master,
            stack: edit.grade,
            onToggle: editor.toggleEditGradeEnabled,
            onCopyScene: editor.copySceneGradeToEdit,
            onPreset: { editor.setEditGrade($0, label: "Edit grade preset") },
            onClear: { editor.setEditGrade(nil, label: "Clear edit grade") }
        )
    }

    private func gradeControls(title: String, scope: GradeScope, stack: CompositeStack?,
                               onToggle: @escaping () -> Void,
                               onCopyScene: @escaping () -> Void,
                               onPreset: @escaping (CompositeStack) -> Void,
                               onClear: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.text)
                Spacer()
                if let stack {
                    let summary = stack.graph.map { "\($0.nodes.count) nodes" }
                        ?? "\(stack.layers.count) layer\(stack.layers.count == 1 ? "" : "s")"
                    Text(stack.isEnabled ? summary : "Disabled")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(stack.isEnabled ? Ink.mint : Ink.muted)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 3).fill(Ink.inset))
                } else {
                    Text("None").font(.system(size: 9)).foregroundStyle(Ink.muted)
                }
            }
            HStack(spacing: 4) {
                Button("Copy Scene Grade", action: onCopyScene)
                    .disabled(editor.game.environment.grade == nil)
                Menu("Preset") {
                    Button("Warm Amber") {
                        onPreset(CompositeStack(transform: .agx, layers: [
                            CompositeLayer(name: "Warm", kind: .cdl(CDLGrade(slope: V3(1.18, 1.0, 0.82), saturation: 1.1)))
                        ]))
                    }
                    Button("Cool Slate") {
                        onPreset(CompositeStack(transform: .agx, layers: [
                            CompositeLayer(name: "Cool", kind: .cdl(CDLGrade(slope: V3(0.84, 0.98, 1.22), saturation: 1.05)))
                        ]))
                    }
                    Button("High Contrast AgX") {
                        onPreset(CompositeStack(transform: .agxPunchy, layers: [
                            CompositeLayer(name: "Contrast", kind: .contrast(ContrastGrade(contrast: 1.25)))
                        ]))
                    }
                }.fixedSize()
                if stack != nil {
                    Button(stack!.isEnabled ? "Off" : "On", action: onToggle)
                    Button("Clear", role: .destructive, action: onClear)
                }
            }.controlSize(.small)
            Button("Edit in Look & Grade") { editor.openGrade(scope) }.controlSize(.small)
        }
    }

    private var overlaysSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Overlays").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.text)
                Spacer()
                Button("+ Text") { editor.addOverlay(.text) }.controlSize(.small)
                Button("+ Image") { editor.addOverlay(.image) }.controlSize(.small)
                    .disabled(editor.game.textureNames.isEmpty)
            }
            let list = edit.overlays ?? []
            if list.isEmpty {
                Text("No overlays yet.").font(.system(size: 10)).foregroundStyle(Ink.muted)
            } else {
                let ordered = list.indices.sorted {
                    (list[$0].effectiveTrack, $0) > (list[$1].effectiveTrack, $1)
                }
                ForEach(ordered.indices, id: \.self) { pos in
                    let i = ordered[pos]
                    overlayRow(index: i, item: list[i])
                    if pos + 1 < ordered.count { Divider() }
                }
            }
        }
    }

    private func overlayRow(index i: Int, item: EditOverlay) -> some View {
        let pos = item.effectivePosition
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text("T\(item.effectiveTrack + 1)")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(Ink.inset)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Ink.gold))
                Text("\(item.kind == .text ? "Text" : "Image") #\(i + 1)")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.gold)
                Spacer()
                Text("Track").font(.system(size: 9)).foregroundStyle(Ink.muted)
                NumberField(value: Double(item.effectiveTrack), fieldLabel: "Overlay track 0...63") { v in
                    editor.setOverlayTrack(Int(v.rounded()), on: i)
                }.frame(width: 34)
                GlyphButton("arrow.down", "Lower overlay track") {
                    editor.setOverlayTrack(item.effectiveTrack - 1, on: i)
                }.disabled(item.effectiveTrack <= EditOverlay.trackRange.lowerBound)
                GlyphButton("arrow.up", "Raise overlay track") {
                    editor.setOverlayTrack(item.effectiveTrack + 1, on: i)
                }.disabled(item.effectiveTrack >= EditOverlay.trackRange.upperBound)
                GlyphButton("trash", "Remove overlay") { editor.removeOverlay(i) }
            }
            if item.kind == .text {
                Entry(value: item.text ?? "", numeric: false) { text in
                    guard !text.isEmpty else { return }
                    editor.updateOverlay(i, label: "Overlay text") { $0.text = String(text.prefix(EditOverlay.maximumTextLength)) }
                }.frame(height: 22).padding(.horizontal, 6).well()
                HStack(spacing: 4) {
                    Text("Size").foregroundStyle(Ink.muted)
                    NumberField(value: Double(item.effectiveFontSize), fieldLabel: "Font size") { v in
                        editor.updateOverlay(i) { $0.fontSize = Float(min(256, max(8, v))) }
                    }.frame(width: 46)
                    Text("Pad").foregroundStyle(Ink.muted)
                    NumberField(value: Double(item.effectivePadding), fieldLabel: "Padding") { v in
                        editor.updateOverlay(i) { $0.padding = Float(min(64, max(0, v))) }
                    }.frame(width: 42)
                    Text("BG α").foregroundStyle(Ink.muted)
                    NumberField(value: Double(item.effectiveBackgroundOpacity), fieldLabel: "Background opacity") { v in
                        editor.updateOverlay(i) { $0.backgroundOpacity = Float(min(1, max(0, v))) }
                    }.frame(width: 42)
                }
                HStack(spacing: 8) {
                    ColorPicker("Color", selection: colorBinding(item.effectiveColor) { c in
                        editor.updateOverlay(i, label: "Overlay color") { $0.color = c }
                    }, supportsOpacity: false)
                    ColorPicker("BG", selection: colorBinding(item.effectiveBackground) { c in
                        editor.updateOverlay(i, label: "Overlay background") { $0.background = c }
                    }, supportsOpacity: false)
                }
            } else {
                Picker("Texture", selection: Binding(
                    get: { item.texture ?? "" },
                    set: { key in editor.updateOverlay(i, label: "Overlay texture") { $0.texture = key } }
                )) {
                    ForEach(editor.game.textureNames, id: \.self) { Text($0).tag($0) }
                }.controlSize(.small)
                HStack(spacing: 4) {
                    Text("Scale").foregroundStyle(Ink.muted)
                    NumberField(value: Double(item.effectiveScale), fieldLabel: "Image scale") { v in
                        editor.updateOverlay(i) { $0.scale = Float(min(4, max(0.01, v))) }
                    }.frame(width: 52)
                }
            }
            HStack(spacing: 4) {
                Text("In").foregroundStyle(Ink.muted)
                NumberField(value: Double(item.start), fieldLabel: "Start tick") { v in
                    editor.updateOverlay(i) { $0.start = max(0, Int(v.rounded())) }
                }.frame(width: 44)
                Text("Dur").foregroundStyle(Ink.muted)
                NumberField(value: Double(item.duration), fieldLabel: "Duration ticks") { v in
                    editor.updateOverlay(i) {
                        let d = max(1, Int(v.rounded()))
                        $0.duration = d
                        if let fi = $0.fadeIn, fi > d { $0.fadeIn = d }
                        if let fo = $0.fadeOut, ($0.fadeIn ?? 0) + fo > d { $0.fadeOut = max(0, d - ($0.fadeIn ?? 0)) }
                    }
                }.frame(width: 44)
                Text("α").foregroundStyle(Ink.muted)
                NumberField(value: Double(item.effectiveOpacity), fieldLabel: "Opacity") { v in
                    editor.updateOverlay(i) { $0.opacity = Float(min(1, max(0, v))) }
                }.frame(width: 40)
            }
            HStack(spacing: 4) {
                Text("Fade").foregroundStyle(Ink.muted)
                NumberField(value: Double(item.fadeIn ?? 0), fieldLabel: "Fade in") { v in
                    editor.updateOverlay(i) { $0.fadeIn = max(0, min($0.duration - ($0.fadeOut ?? 0), Int(v.rounded()))) }
                }.frame(width: 40)
                NumberField(value: Double(item.fadeOut ?? 0), fieldLabel: "Fade out") { v in
                    editor.updateOverlay(i) { $0.fadeOut = max(0, min($0.duration - ($0.fadeIn ?? 0), Int(v.rounded()))) }
                }.frame(width: 40)
                Picker("", selection: Binding(
                    get: { item.effectiveAnchor },
                    set: { a in editor.updateOverlay(i) { $0.anchor = a } }
                )) {
                    ForEach(EditOverlayAnchor.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().controlSize(.small)
            }
            HStack(spacing: 4) {
                Text("Pos").foregroundStyle(Ink.muted)
                NumberField(value: Double(pos.x), fieldLabel: "Position X") { v in
                    editor.updateOverlay(i) { $0.position = [Float(min(1, max(0, v))), pos.y] }
                }.frame(width: 48)
                NumberField(value: Double(pos.y), fieldLabel: "Position Y") { v in
                    editor.updateOverlay(i) { $0.position = [pos.x, Float(min(1, max(0, v)))] }
                }.frame(width: 48)
            }
        }
    }

    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            EditMixerInspector(editor: editor, edit: edit, duration: timeline.duration)
            Divider()
            HStack {
                Text("Audio Tracks").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.text)
                Spacer()
                Menu("+ Audio") {
                    ForEach(editor.game.soundNames, id: \.self) { key in
                        Button(key) { editor.addAudioTrack(audio: key) }
                    }
                }.controlSize(.small).disabled(editor.game.soundNames.isEmpty)
            }
            let list = edit.audioTracks ?? []
            if list.isEmpty {
                Text("No extra audio tracks yet.").font(.system(size: 10)).foregroundStyle(Ink.muted)
            } else {
                ForEach(list.indices, id: \.self) { i in
                    audioRow(index: i, item: list[i])
                    if i + 1 < list.count { Divider() }
                }
            }
        }
    }

    private func audioRow(index i: Int, item: EditAudioClip) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Picker("", selection: Binding(
                    get: { item.audio },
                    set: { key in editor.updateAudioTrack(i, label: "Audio clip") { $0.audio = key } }
                )) {
                    ForEach(editor.game.soundNames, id: \.self) { Text($0).tag($0) }
                }.labelsHidden().controlSize(.small)
                GlyphButton("trash", "Remove audio track") { editor.removeAudioTrack(i) }
            }
            HStack(spacing: 4) {
                Text("In").foregroundStyle(Ink.muted)
                NumberField(value: Double(item.start), fieldLabel: "Start tick") { v in
                    editor.updateAudioTrack(i) { $0.start = max(0, Int(v.rounded())) }
                }.frame(width: 42)
                Text("Trim").foregroundStyle(Ink.muted)
                NumberField(value: item.trimStart ?? 0, fieldLabel: "Trim start seconds") { v in
                    editor.updateAudioTrack(i) { $0.trimStart = v <= 0 ? nil : v }
                }.frame(width: 42)
                Text("Dur").foregroundStyle(Ink.muted)
                NumberField(value: Double(item.duration ?? 0), fieldLabel: "Duration ticks (0 = auto)") { v in
                    editor.updateAudioTrack(i) {
                        let d = Int(v.rounded())
                        $0.duration = d <= 0 ? nil : d
                    }
                }.frame(width: 42)
            }
            HStack(spacing: 4) {
                Text("Fade").foregroundStyle(Ink.muted)
                NumberField(value: Double(item.fadeIn ?? 0), fieldLabel: "Fade in") { v in
                    editor.updateAudioTrack(i) { $0.fadeIn = max(0, Int(v.rounded())) }
                }.frame(width: 38)
                NumberField(value: Double(item.fadeOut ?? 0), fieldLabel: "Fade out") { v in
                    editor.updateAudioTrack(i) { $0.fadeOut = max(0, Int(v.rounded())) }
                }.frame(width: 38)
                Text("Gain").foregroundStyle(Ink.muted)
                NumberField(value: Double(item.gain ?? 1), fieldLabel: "Gain") { v in
                    editor.updateAudioTrack(i) { $0.gain = Float(min(4, max(0, v))) }
                }.frame(width: 40)
                Toggle("Loop", isOn: Binding(
                    get: { item.loop == true },
                    set: { on in editor.updateAudioTrack(i) { $0.loop = on ? true : nil } }
                )).toggleStyle(.checkbox).controlSize(.small)
            }
            let clipDuration: Double = {
                if let d = item.duration { return Double(d) }
                if let clip = editor.game.sound(item.audio) {
                    if item.loop == true { return Double(max(1, timeline.duration - item.start)) }
                    return max(1, (clip.duration - (item.trimStart ?? 0)) * 60.0)
                }
                return Double(max(1, timeline.duration - item.start))
            }()
            if let mix = edit.audioMix {
                EditClipRouting(editor: editor, mix: mix, index: i, track: item)
            }
            HStack {
                Toggle("Gain Curve", isOn: Binding(
                    get: { item.gainCurve != nil },
                    set: { on in if (item.gainCurve != nil) != on { editor.toggleAudioGainCurve(on: i, duration: clipDuration) } }
                )).toggleStyle(.checkbox).controlSize(.small)
                Spacer()
            }
            MixAutomation(editor: editor, lane: .clipPan(i), curve: item.panCurve, duration: clipDuration)
            if let curve = item.gainCurve {
                let peaks: [WaveformPeak]? = editor.game.sound(item.audio).map { clip in
                    editor.shotCache.waveformPeaks(
                        for: clip, audio: item.audio, buckets: 120,
                        trimStart: item.trimStart ?? 0, durationSeconds: clipDuration / 60.0,
                        loop: item.loop == true, token: editor.token
                    )
                }
                EditCurveEditor(
                    curve: curve,
                    duration: max(clipDuration, curve.keys.last?.tick ?? 1),
                    valueRange: 0...Double(EditAudioClip.gainRange.upperBound),
                    logScale: false,
                    referenceValues: [0, 1.0, 2.0, 4.0],
                    strokeColor: Ink.gold,
                    unit: "",
                    waveform: peaks,
                    onAddKey: { t, v in editor.addAudioGainKey(on: i, tick: t, value: v) },
                    onMoveKey: { k, t, v, startCurve in
                        let base = curveDragEdit ?? edit
                        if curveDragEdit == nil { curveDragEdit = base }
                        editor.moveAudioGainKey(on: i, key: k, tick: t, value: v, from: startCurve, startEdit: base)
                    },
                    onEndDrag: {
                        curveDragEdit = nil
                        editor.endEditDrag("Move gain key")
                    },
                    onRemoveKey: { k in editor.removeAudioGainKey(on: i, key: k) },
                    onSetInterpolation: { k, interp in editor.setAudioGainKeyInterpolation(on: i, key: k, interp) }
                )
            }
        }
    }

    private func colorBinding(_ value: V3, set: @escaping (V3) -> Void) -> Binding<Color> {
        Binding(
            get: { Color(.sRGB, red: Double(value.x), green: Double(value.y), blue: Double(value.z), opacity: 1) },
            set: { color in
                guard let ns = NSColor(color).usingColorSpace(.sRGB) else { return }
                set(V3(Float(ns.redComponent), Float(ns.greenComponent), Float(ns.blueComponent)))
            }
        )
    }
}
#endif
