#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// View-only framing shared by the ruler, dope sheet and graph.
struct TimelineFraming: Equatable {
    var axis: TimeAxis?
    var scroll = 0.0
    var graph: GraphMapping?
}

/// The timeline under the viewport: header, track list, and the dope sheet or graph.
struct TimelinePanel: View {
    @ObservedObject var editor: Editor
    @State private var framing = TimelineFraming()
    @State private var resizeFrom: Double?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !editor.playing)) { _ in
            let doc = editor.timelineDocument
            VStack(spacing: 0) {
                resizeHandle
                TimelineHeader(editor: editor, framing: $framing, doc: doc)
                Divider()
                if let doc {
                    let rows = TimelineRows.build(doc, expanded: editor.timeline.expanded)
                    if editor.timeline.loop == nil, let sequence = editor.sequence, editor.timeline.mode != .graph {
                        ShotLane(editor: editor, sequence: sequence, axis: framing.axis)
                        Divider()
                    }
                    if editor.timeline.loop == nil, let sequence = editor.sequence {
                        CacheLane(editor: editor, sequence: sequence, axis: editor.timeline.mode == .graph ? nil : framing.axis)
                        Divider()
                    }
                    HStack(spacing: 0) {
                        TrackList(editor: editor, doc: doc, rows: rows, scroll: framing.scroll).frame(width: 250)
                        Divider()
                        if editor.timeline.mode == .graph {
                            GraphEditor(editor: editor, doc: doc, framing: $framing, time: shownTick)
                        } else {
                            DopeSheet(editor: editor, doc: doc, rows: rows, framing: $framing, time: shownTick)
                        }
                    }
                } else {
                    empty
                }
            }.frame(height: editor.timeline.height).background(Ink.raised)
                .onChange(of: editor.timelineName) { framing = TimelineFraming() }
        }
    }

    /// While a preview runs the playhead follows its clock.
    private var shownTick: Int {
        if editor.timeline.loop == nil, editor.playing, let playback = editor.game.playback { return playback.tick }
        return editor.playhead
    }

    private var resizeHandle: some View {
        Rectangle().fill(Ink.border).frame(height: 1).padding(.vertical, 2).frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = resizeFrom ?? editor.timeline.height
                    resizeFrom = start
                    let next = start - value.translation.height
                    editor.timeline.height = min(TimelineState.heights.upperBound, max(TimelineState.heights.lowerBound, next))
                }.onEnded { _ in resizeFrom = nil })
            .accessibilityLabel("Resize timeline")
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "timeline.selection").font(.system(size: 22)).foregroundStyle(Ink.muted)
            Text("Choose a sequence or a loop to animate.").foregroundStyle(Ink.muted)
            HStack {
                Button("New sequence") { editor.newSequence(nextName("Sequence", editor.game.cutscenes.keys)) }
                Button("New loop") { editor.newLoop(nextName("Loop", editor.game.animations.keys), seconds: 4) }
            }.controlSize(.small)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// "Name 1", "Name 2"… whichever is free first.
func nextName(_ stem: String, _ taken: some Sequence<String>) -> String {
    let used = Set(taken)
    return (1...).lazy.map { "\(stem) \($0)" }.first { !used.contains($0) }!
}

/// Fixed-width tag text for the timeline header.
private struct Readout: View {
    let text: String
    var tint = Ink.mint
    var body: some View { Text(text).font(.system(size: 11, design: .monospaced)).foregroundStyle(tint).lineLimit(1).fixedSize() }
}

struct TimelineHeader: View {
    @ObservedObject var editor: Editor
    @Binding var framing: TimelineFraming
    let doc: TimelineDocument?
    @State private var naming: String?
    @State private var renaming = false

    var body: some View {
        let state = editor.timeline, rate = state.rate
        let time = editor.timeline.loop == nil && editor.playing ? editor.game.playback?.tick ?? editor.playhead : editor.playhead
        HStack(spacing: 4) {
            target
            if state.loop != nil {
                GlyphButton("pencil", "Rename loop") { naming = editor.timelineName; renaming = true }
                GlyphButton("trash", "Delete loop", action: editor.deleteLoop)
            }
            Divider().frame(height: 16).padding(.horizontal, 3)
            GlyphButton("backward.end.fill", "Go to start") { editor.setPlayhead(0) }.disabled(doc == nil)
            GlyphButton("chevron.left", "Previous frame  ←") { editor.setPlayhead(Int(rate.step(Double(editor.playhead), by: -1))) }
                .disabled(doc == nil)
            if state.loop == nil {
                let running = editor.resumeAfterSeek ?? (editor.playing && editor.game.playback?.paused == false)
                GlyphButton(running ? "pause.fill" : "play.fill", running ? "Pause preview" : "Play preview",
                            active: running, action: editor.playOrPauseSequence).disabled(editor.sequence == nil)
                GlyphButton("stop.fill", "End preview and restore the scene", action: editor.togglePlay)
                    .disabled(!editor.playing || editor.testingPhysics)
            } else {
                GlyphButton(editor.shots.playingLoop ? "pause.fill" : "play.fill", editor.shots.playingLoop ? "Pause loop" : "Play loop",
                            active: editor.shots.playingLoop, action: editor.toggleLoopPlayback).disabled(doc == nil)
            }
            GlyphButton("chevron.right", "Next frame  →") { editor.setPlayhead(Int(rate.step(Double(editor.playhead), by: 1))) }
                .disabled(doc == nil)
            Readout(text: rate.timecode(time))
            Readout(text: "f \(Int(rate.frame(Double(time)).rounded(.down)))", tint: Ink.muted)
            if let doc {
                // The total gives way first when the toolbar is tight; the Length field still states it.
                ViewThatFits(in: .horizontal) {
                    Readout(text: "/ \(rate.timecode(doc.duration))", tint: Ink.muted)
                    Color.clear.frame(width: 0, height: 0)
                }.layoutPriority(1)
            }
            if editor.resumeAfterSeek != nil { ProgressView().controlSize(.mini) }
            Spacer(minLength: 6)
            if let doc { timing(doc) }
            Picker("", selection: $editor.timeline.rate) {
                ForEach(FrameRate.choices, id: \.self) { Text("\($0) fps").tag(FrameRate(fps: $0)) }
            }.labelsHidden().frame(width: 74).controlSize(.small).help("Display rate. Keys stay on the 60 Hz tick clock.")
            Picker("", selection: $editor.timeline.mode) {
                ForEach(TimelineState.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 150).controlSize(.small)
            Divider().frame(height: 16).padding(.horizontal, 3)
            GlyphButton("record.circle", state.autoKey ? "Auto-key on: edits write keys at the playhead" : "Auto-key off",
                        active: state.autoKey) { editor.timeline.autoKey.toggle() }
            Menu {
                Picker("Keying set", selection: $editor.timeline.keyingSet) {
                    ForEach(KeyingSet.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.inline)
                Divider()
                Button("Insert keys  I") { editor.insertKeys() }
                if state.loop == nil { Button("Key the sequence camera") { editor.keyCamera() } }
            } label: { Image(systemName: "key").foregroundStyle(Ink.muted) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Keying set: \(state.keyingSet.rawValue)")
            GlyphButton("bookmark", "Add or remove a marker at the playhead  M", active: editor.markers.contains { $0.tick == editor.playhead },
                        action: editor.toggleMarker).disabled(doc == nil)
            MotionPathControls(editor: editor)
            if state.loop == nil {
                GlyphButton("video", "Look through the sequence camera", active: state.lookThrough) { editor.timeline.lookThrough.toggle() }
            }
            GlyphButton("chevron.down", "Hide timeline  ⇧⌘T") { editor.showingTimeline = false }
        }.padding(.horizontal, 10).frame(height: 34)
            .alert(renaming ? "Rename loop" : "New loop", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                TextField("Name", text: Binding(get: { naming ?? "" }, set: { naming = $0 }))
                Button(renaming ? "Rename" : "Create") {
                    if let name = naming { renaming ? editor.renameLoop(to: name) : editor.newLoop(name, seconds: 4) }
                    naming = nil
                }
                Button("Cancel", role: .cancel) { naming = nil }
            }
    }

    private var target: some View {
        let sequences = editor.game.cutscenes.keys.sorted()
        var loops = editor.game.animations.keys.sorted()
        if let draft = editor.timeline.draft, !loops.contains(draft.name) { loops.append(draft.name) }
        return Menu {
            Section("Sequences") {
                ForEach(sequences, id: \.self) { name in Button(name) { editor.chooseSequenceTimeline(name) } }
                Button("New sequence") { editor.newSequence(nextName("Sequence", editor.game.cutscenes.keys)) }
            }
            Section("World loops") {
                ForEach(loops, id: \.self) { name in Button(name) { editor.chooseLoop(name) } }
                Button("New loop…") { renaming = false; naming = nextName("Loop", editor.game.animations.keys) }
            }
        } label: {
            Label(editor.timelineDocument == nil ? "No sequence" : editor.timelineName,
                  systemImage: editor.timeline.loop == nil ? "film" : "repeat")
                .font(.system(size: 12, weight: .semibold)).lineLimit(1)
        }.menuStyle(.borderlessButton).fixedSize().help("Sequence or world loop to edit")
    }

    @ViewBuilder private func timing(_ doc: TimelineDocument) -> some View {
        let rate = editor.timeline.rate
        HStack(spacing: 4) {
            Text("Length").foregroundStyle(Ink.muted).lineLimit(1).fixedSize()
            NumberField(value: rate.frame(Double(doc.duration)).rounded(), fieldLabel: "Length in frames") { frames in
                let ticks = Int(rate.tick(frame: frames.rounded()))
                guard (1...5_184_000).contains(ticks) else { editor.message = "Use one frame to one day."; return }
                if editor.timeline.loop != nil { editor.setLoopTiming(duration: ticks) }
                else { editor.updateSequence { $0.duration = ticks } }
            }.frame(width: 62)
            if let name = editor.timeline.loop {
                Text("Offset").foregroundStyle(Ink.muted).lineLimit(1).fixedSize()
                NumberField(value: rate.frame(Double(editor.game.animations[name]?.offset ?? 0)).rounded(),
                            fieldLabel: "Loop offset in frames") { frames in
                    editor.setLoopTiming(offset: Int(rate.tick(frame: frames.rounded())))
                }.frame(width: 52).disabled(editor.game.animations[name] == nil)
            }
        }.font(.system(size: 11))
    }
}
#endif
