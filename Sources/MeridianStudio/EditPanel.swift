#if os(macOS)
import SwiftUI
import Meridian

private enum EditInspectorTab: String, CaseIterable, Identifiable {
    case clip = "Clip", grade = "Grade", overlays = "Overlays", audio = "Audio"
    var id: String { rawValue }
}

/// The edit under the viewport: which edit, its rate, handles, transport,
/// timecode and export, above the clip track, its audio row, and a collapsible
/// inspector for clip speed, grading, overlays and extra audio tracks.
struct EditPanel: View {
    @ObservedObject var editor: Editor
    @State private var mode = EditDragMode.ripple
    @State private var inspector: EditInspectorTab? = nil

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            header
            Divider()
            if let cut = editor.openEdit, let timeline = try? cut.timeline(editor.game.cutscenes) {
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
        }.frame(height: inspector == nil ? 168 : 244).background(Ink.raised)
    }

    private var header: some View {
        let cut = editor.openEdit, fps = cut?.fps ?? 24, duration = editor.openEditTimeline?.duration ?? 0
        return HStack(spacing: 4) {
            Text("Edit").panelHeading()
            Menu {
                ForEach(editor.game.edits.keys.sorted(), id: \.self) { name in Button(name) { editor.openEditNamed(name) } }
                Divider()
                Button("New Edit from Shots", action: editor.newEdit).disabled(editor.sequence == nil)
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
            Text("\(EditExport.record(editor.shots.editTick, fps: fps)) / \(EditExport.timecode(duration * fps / 60, fps: fps))")
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.text)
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
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 4).fill(active ? Ink.inset : .clear))
                    }
                }
                Divider().frame(height: 16).padding(.horizontal, 2)
                Menu {
                    ForEach(FrameRate.choices, id: \.self) { rate in Button("\(rate) fps") { editor.setEditFPS(rate) } }
                } label: { Text("\(fps) fps") }.menuStyle(.borderlessButton).fixedSize()
                Text("Handles").foregroundStyle(Ink.muted)
                NumberField(value: Double((cut?.handles ?? 0) * fps / 60), fieldLabel: "Handles in frames") { v in
                    editor.setEditHandles(Int(v.rounded()) * 60 / fps)
                }.frame(width: 50)
                GlyphButton("plus.rectangle.on.rectangle", "Add the active shot to the edit") {
                    if let shot = editor.activeShot { editor.appendClip(ShotReference(sequence: editor.sequenceName, shot: shot.name)) }
                }.disabled(editor.activeShot == nil)
                Menu {
                    Button("Export EDL…") { editor.exportEdit(otio: false) }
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
        let grid = Double(EditOperations.grid(edit))
        if drag == nil {
            let hit = layout.hit(value.startLocation)
            drag = (hit, edit, hit == nil)
            switch hit {
            case .clip(let i), .head(let i), .tail(let i), .dissolve(let i), .fadeIn(let i), .fadeOut(let i): editor.shots.clip = i
            case nil: break
            }
        }
        guard let drag else { return }
        let delta = Int((Double(value.translation.width) * layout.axis.ticksPerPoint / grid).rounded()) * Int(grid)
        let ops = editor.editOperations
        switch drag.hit {
        case nil:
            editor.setEditTick(Int(layout.axis.tick(Double(value.location.x)).rounded()))
        case .clip(let i):
            if mode == .slip { editor.dragEdit(from: drag.start) { try ops.slipping(i, by: -delta, in: $0) } }
            else if abs(value.translation.width) > 4 { dropSlot = layout.slot(at: Double(value.location.x)) }
            else { editor.setEditTick(timeline.spans[i].record.lowerBound) }
        case .head(let i): editor.dragEdit(from: drag.start) { try ops.trimming(i, tail: false, by: -delta, mode: mode, in: $0) }
        case .tail(let i): editor.dragEdit(from: drag.start) { try ops.trimming(i, tail: true, by: delta, mode: mode, in: $0) }
        case .dissolve(let i):
            let length = (drag.start.clips[i].dissolve ?? 0) + delta
            editor.dragEdit(from: drag.start) { try ops.setting(.dissolve, ticks: length, on: i, in: $0) }
        case .fadeIn(let i):
            let length = (drag.start.clips[i].fadeIn ?? 0) + delta
            editor.dragEdit(from: drag.start) { try ops.setting(.fadeIn, ticks: length, on: i, in: $0) }
        case .fadeOut(let i):
            let length = (drag.start.clips[i].fadeOut ?? 0) - delta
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
            if let image = thumbnails.image(sequence: span.clip.sequence, shot: span.clip.shot, tick: span.source.lowerBound,
                                            in: editor.game, token: editor.token) {
                let thumb = CGRect(x: rect.minX + 2, y: rect.minY + 2, width: min(rect.width - 4, (rect.height - 4) * 16 / 9), height: rect.height - 4)
                if thumb.width > 8 {
                    var inner = context
                    inner.clip(to: Path(thumb))
                    inner.draw(Image(decorative: image, scale: 1), in: CGRect(x: thumb.minX, y: thumb.minY, width: thumb.height * 16 / 9, height: thumb.height))
                }
            }
            context.stroke(Path(roundedRect: rect, cornerRadius: 4), with: .color(picked ? Ink.mint : Ink.border), lineWidth: picked ? 1.5 : 1)
            let textX = rect.minX + min(rect.width - 4, (rect.height - 4) * 16 / 9) + 6
            if rect.maxX - textX > 30 {
                var inner = context
                inner.clip(to: Path(rect))
                inner.draw(Text(span.clip.label).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.text),
                           at: CGPoint(x: textX, y: rect.minY + 12), anchor: .leading)
                var badges = [String]()
                if let speed = span.clip.speed, speed != 1.0 { badges.append(String(format: "%.2g×", speed)) }
                if let grade = span.clip.grade { badges.append(grade.isEnabled ? "Grade" : "Grade off") }
                let subtitle = badges.isEmpty ? span.clip.sequence : "\(span.clip.sequence) · \(badges.joined(separator: " · "))"
                inner.draw(Text(subtitle).font(.system(size: 10)).foregroundStyle(badges.isEmpty ? Ink.muted : Ink.gold),
                           at: CGPoint(x: textX, y: rect.minY + 27), anchor: .leading)
                inner.draw(Text(EditExport.timecode(span.source.lowerBound * fps / 60, fps: fps)).font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(Ink.muted), at: CGPoint(x: textX, y: rect.minY + 42), anchor: .leading)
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
        if let d = span.clip.dissolve { ramp(from: axis.x(Double(r.lowerBound)), to: axis.x(Double(r.lowerBound + d)), rising: true, color: Ink.gold) }
        if let f = span.clip.fadeIn { ramp(from: axis.x(Double(r.lowerBound)), to: axis.x(Double(r.lowerBound + f)), rising: true, color: .black) }
        if let f = span.clip.fadeOut { ramp(from: axis.x(Double(r.upperBound - f)), to: axis.x(Double(r.upperBound)), rising: false, color: .black) }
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
        if let overlays = edit.overlays, !overlays.isEmpty {
            let row = CGRect(x: 0, y: extraY, width: layout.axis.x(Double(timeline.duration)) + 1, height: 14)
            context.fill(Path(row), with: .color(Ink.inset))
            context.draw(Text("T1").font(.system(size: 8, weight: .bold)).foregroundStyle(Ink.muted),
                         at: CGPoint(x: 4, y: row.midY), anchor: .leading)
            for item in overlays {
                let x0 = layout.axis.x(Double(item.start))
                let x1 = layout.axis.x(Double(item.start + item.duration))
                let bar = CGRect(x: x0, y: row.minY + 2, width: max(4, x1 - x0), height: row.height - 4)
                context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(Ink.gold.opacity(0.65)))
            }
            extraY += 18
        }
        if let tracks = edit.audioTracks, !tracks.isEmpty {
            let row = CGRect(x: 0, y: extraY, width: layout.axis.x(Double(timeline.duration)) + 1, height: 14)
            context.fill(Path(row), with: .color(Ink.inset))
            context.draw(Text("A2").font(.system(size: 8, weight: .bold)).foregroundStyle(Ink.muted),
                         at: CGPoint(x: 4, y: row.midY), anchor: .leading)
            for item in tracks {
                let dur = item.duration ?? max(1, timeline.duration - item.start)
                let x0 = layout.axis.x(Double(item.start))
                let x1 = layout.axis.x(Double(item.start + dur))
                let bar = CGRect(x: x0, y: row.minY + 2, width: max(4, x1 - x0), height: row.height - 4)
                context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(Ink.mint.opacity(0.55)))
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                switch tab {
                case .clip: clipSection
                case .grade: gradeSection
                case .overlays: overlaysSection
                case .audio: audioSection
                }
            }.padding(8)
        }.font(.system(size: 11)).background(Ink.raised)
    }

    @ViewBuilder private var clipSection: some View {
        if let idx = editor.shots.clip, idx < timeline.spans.count {
            let span = timeline.spans[idx]
            let clip = span.clip
            let fps = edit.fps ?? 24
            Text("Clip \(idx + 1): \(clip.label)").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.text)
            HStack(spacing: 6) {
                Text("Speed").foregroundStyle(Ink.muted)
                Slider(value: Binding(
                    get: { log2(clip.effectiveSpeed) },
                    set: { editor.setClipSpeed(pow(2, $0), on: idx) }
                ), in: log2(0.1)...log2(16.0))
                NumberField(value: clip.effectiveSpeed, fieldLabel: "Speed multiplier") { editor.setClipSpeed($0, on: idx) }
                    .frame(width: 52)
                Text("×").foregroundStyle(Ink.muted)
            }
            Text("Duration: \(span.length) ticks (\(EditExport.timecode(span.length * fps / 60, fps: fps)))")
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
            Divider()
            gradeControls(
                title: "Clip Grade",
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
            stack: edit.grade,
            onToggle: editor.toggleEditGradeEnabled,
            onCopyScene: editor.copySceneGradeToEdit,
            onPreset: { editor.setEditGrade($0, label: "Edit grade preset") },
            onClear: { editor.setEditGrade(nil, label: "Clear edit grade") }
        )
    }

    private func gradeControls(title: String, stack: CompositeStack?,
                               onToggle: @escaping () -> Void,
                               onCopyScene: @escaping () -> Void,
                               onPreset: @escaping (CompositeStack) -> Void,
                               onClear: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.text)
                Spacer()
                if let stack {
                    Text(stack.isEnabled ? "\(stack.layers.count) layer\(stack.layers.count == 1 ? "" : "s")" : "Disabled")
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
            Button("Edit in Look & Grade") { editor.showingCompositor = true }.controlSize(.small)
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
                ForEach(list.indices, id: \.self) { i in
                    overlayRow(index: i, item: list[i])
                    if i + 1 < list.count { Divider() }
                }
            }
        }
    }

    private func overlayRow(index i: Int, item: EditOverlay) -> some View {
        let pos = item.effectivePosition
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(item.kind == .text ? "Text" : "Image") #\(i + 1)")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.gold)
                Spacer()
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
