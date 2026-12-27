#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// The open sequence's cache: status with the core's reasons, the file, bake
/// controls, precision, offline quality and in-game baked playback. Quality
/// and playback are session settings; the saved scene never holds them.
struct CachePanel: View {
    @ObservedObject var editor: Editor
    @ObservedObject var caches: CacheSession
    let sequence: Cutscene

    init(editor: Editor, sequence: Cutscene) {
        self.editor = editor
        caches = editor.caches
        self.sequence = sequence
    }

    var body: some View {
        let state = caches.lane(editor.sequenceName) ?? CacheLaneState(kind: .checking, needed: sequence.duration + 1)
        let url = editor.sequenceCacheURL
        let info = url.flatMap { state.kind == .baking ? nil : SimulationCache.info(of: $0) }
        VStack(alignment: .leading, spacing: 10) {
            Label("Simulation cache · \(editor.sequenceName)", systemImage: "externaldrive").font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 3) {
                Text(state.summary).foregroundStyle(state.tint)
                ForEach(state.reasons, id: \.self) { Text($0).font(.system(size: 11, design: .monospaced)).textSelection(.enabled) }
                if let info {
                    Text("\(ByteCountFormatter.string(fromByteCount: Int64(info.bytes), countStyle: .file)) · "
                         + (info.lossless ? "lossless" : "lossy") + " · " + quality(info.quality)
                         + String(format: " · baked in %.1f s", info.bakeSeconds)).foregroundStyle(Ink.muted)
                }
                if let url {
                    HStack {
                        Text(url.path).lineLimit(1).truncationMode(.head).foregroundStyle(Ink.muted).help(url.path)
                        Spacer()
                        if info != nil { Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.controlSize(.small) }
                    }
                }
            }.font(.system(size: 11))
            actions(state)
            if let plan = caches.timelines[editor.sequenceName] {
                SolverTracks(plan: plan, state: state)
            }
            Divider()
            Picker("Precision", selection: $caches.floatBits) {
                Text("Lossless").tag(Int?.none)
                Text("Lossy, 12-bit").tag(Int?.some(12))
            }.pickerStyle(.segmented)
            Text(caches.floatBits == nil ? "Every frame is exact. The viewport and in-game playback can play it."
                 : "Lossy caches are smaller and for renders only. The viewport and in-game playback step live instead.")
                .font(.system(size: 10.5)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            CacheQualityFields(quality: $caches.quality)
            Divider()
            Toggle("Play sequences from their caches in game", isOn: $caches.bakedPlayback)
                .help("Session only. A sequence plays from its lossless, scene-quality cache when it starts at its first tick and matches.")
        }.padding(14).frame(width: 360).background(Ink.surface).foregroundStyle(Ink.text).font(.system(size: 12))
            .toggleStyle(.checkbox).preferredColorScheme(.dark)
            .task { await caches.refresh(editor, recheck: true) }
    }

    @ViewBuilder private func actions(_ state: CacheLaneState) -> some View {
        let busy = caches.bake != nil || editor.playing
        HStack {
            CacheActions(editor: editor, caches: caches, state: state)
            Spacer()
            switch state.kind {
            case .missing: Button("Bake") { caches.start(.bake, editor: editor) }.disabled(busy)
            case .partial: Button("Resume") { caches.start(.resume, editor: editor) }.disabled(busy)
            default: EmptyView()
            }
            if let shots = sequence.shots, !shots.isEmpty {
                Menu("Bake Through") {
                    ForEach(shots, id: \.name) { shot in
                        Button("Shot \(shot.name)") { caches.start(state.kind == .missing ? .bake : .resume, editor: editor, shot: shot.name) }
                    }
                }.fixedSize().disabled(busy || ![.missing, .partial, .ready].contains(state.kind))
                    .help("Bake the sequence's cache until it covers the shot")
            }
            Button("Rebake") { caches.start(.rebake, editor: editor) }.disabled(busy || state.kind == .missing)
            Button("Delete", role: .destructive) { caches.delete(editor: editor) }
                .disabled(busy || state.kind == .missing || state.kind == .checking)
        }.controlSize(.small).help(editor.playing ? "Stop the preview to bake the authored scene" : "")
    }

    private func quality(_ quality: SimulationQuality?) -> String {
        guard let quality, !quality.isExact else { return "scene quality" }
        var summary = "rate \(quality.rate ?? 1)×"
        if let steps = quality.deformableSubsteps { summary += ", \(steps) deformable steps" }
        if let budget = quality.deformableBudget { summary += ", \(budget)k budget" }
        return summary
    }
}

/// Offline rate and solver knobs. Unset knobs keep the scene's own settings.
struct CacheQualityFields: View {
    @Binding var quality: SimulationQuality

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Offline quality").panelHeading()
            knob("Rate", \.rate, SimulationQuality.rates, fallback: 1, suffix: "× 60 Hz")
            knob("Rigid substeps", \.substeps, 1...16, fallback: 4)
            knob("Velocity iterations", \.velocityIterations, 1...128, fallback: 24)
            knob("Position iterations", \.positionIterations, 1...96, fallback: 10)
            knob("Liquid iterations", \.liquidIterations, 1...32, fallback: 4)
            knob("Fabric substeps", \.fabricSubsteps, 1...8, fallback: 2)
            knob("Deformable substeps", \.deformableSubsteps, Deformable.substepRange, fallback: 8)
            knob("Deformable budget", \.deformableBudget, 1...6400, fallback: 500, suffix: "k particle steps")
                .help("Per interacting group per tick. Each body gets at least one substep.")
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Ink.gold)
            }
            Text("Used by Bake and Rebake only, never by live play or the saved scene. Measured: rigid stacks change "
                 + "character at rate 1 and converge from rate 2 (rates 2, 4 and 8 agree to a millimetre), and doubling the "
                 + "rate beats four times the iterations. Fabric has converged at rate 1. Liquids converge in bulk but not "
                 + "at the surface. Each doubling roughly doubles the cost of cloth and liquids.")
                .font(.system(size: 10.5)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var problem: String? {
        do { try quality.validate(); return nil } catch { return error.localizedDescription }
    }

    private func knob(_ label: String, _ path: WritableKeyPath<SimulationQuality, Int?>, _ range: ClosedRange<Int>,
                      fallback: Int, suffix: String = "") -> some View {
        HStack {
            Toggle(label, isOn: Binding(get: { quality[keyPath: path] != nil },
                                        set: { quality[keyPath: path] = $0 ? fallback : nil }))
            Spacer()
            if let value = quality[keyPath: path] {
                Stepper("\(value)\(suffix.isEmpty ? "" : " " + suffix)", value: Binding(get: { value },
                        set: { quality[keyPath: path] = $0 }), in: range).monospacedDigit()
            } else {
                Text("Scene's").foregroundStyle(Ink.muted)
            }
        }
    }
}
/// All lanes own the same tick. Only a completed file may feed the viewport.
private struct SolverTracks: View {
    let plan: SimulationTimeline
    let state: CacheLaneState

    var body: some View {
        let done = state.kind == .baking ? state.frames : plan.reusable
        let count = state.kind == .baking ? state.needed : plan.target
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Simulation · 60 Hz").fontWeight(.semibold)
                Spacer()
                Text("Ticks 0–\(count - 1)").monospacedDigit()
            }
            ForEach(plan.tracks, id: \.name) { track in
                HStack(spacing: 6) {
                    Text(track.name).frame(width: 78, alignment: .leading)
                    ProgressView(value: Double(min(count, done)), total: Double(count))
                        .tint(state.kind == .stale ? Ink.mint : state.tint)
                    Text(done == 0 ? "—" : "0–\(min(count, done) - 1)")
                        .monospacedDigit().frame(minWidth: 56, alignment: .trailing)
                }.help(track.entities.joined(separator: ", "))
            }
            if state.kind != .baking {
                Text(plan.explanation).foregroundStyle(state.tint).fixedSize(horizontal: false, vertical: true)
            }
            Text("\(size(plan.decodedFrameBytes)) decoded per frame · ~\(size(plan.estimatedBytes)) on disk")
                .foregroundStyle(Ink.muted).help("Estimate from this file's mean frame size, or raw starting columns before the first bake")
            if plan.smokeSolverBytes > 0 {
                Text("\(size(plan.smokeSolverBytes)) for smoke solver grids").foregroundStyle(Ink.muted)
            }
            DisclosureGroup("Inputs and coupled solvers") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(plan.tracks, id: \.name) { track in
                            Text(track.name + " · " + track.entities.joined(separator: ", ")).fontWeight(.medium)
                            Text((["Scene", "sequence", "quality"] + track.inputs).joined(separator: " · "))
                                .foregroundStyle(Ink.muted)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.frame(height: 105)
            }
        }.font(.system(size: 11))
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
#endif
