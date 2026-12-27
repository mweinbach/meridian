#if os(macOS)
import Meridian
import SwiftUI

/// A thin bar over the tracks: the open sequence's baked ticks filled, the
/// rest empty, coloured by the cache's state. Hover for the status, click
/// for its reasons, the bake controls and the offline settings.
struct CacheLane: View {
    @ObservedObject var editor: Editor
    @ObservedObject var caches: CacheSession
    let sequence: Cutscene
    let axis: TimeAxis?
    @State private var showing = false

    init(editor: Editor, sequence: Cutscene, axis: TimeAxis?) {
        self.editor = editor
        caches = editor.caches
        self.sequence = sequence
        self.axis = axis
    }

    /// Recompute when the scene, the sequence or the file's known state changes.
    private struct Refresh: Equatable {
        let token: UUID, sequence: String, playing: Bool, known: Bool
    }

    var body: some View {
        let state = caches.lane(editor.sequenceName) ?? CacheLaneState(kind: .checking, needed: sequence.duration + 1)
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: "externaldrive").foregroundStyle(state.tint)
                Text("Cache").font(.system(size: 11, weight: .semibold))
                if editor.playing && caches.presenting {
                    Text("CACHED").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.inset)
                        .padding(.horizontal, 4).background(Ink.mint, in: Capsule())
                        .help("The viewport shows a frame restored from the cache, not stepped")
                }
                Spacer()
                CacheActions(editor: editor, caches: caches, state: state, compact: true)
                GlyphButton("slider.horizontal.3", "Cache status and settings") { showing = true }
                    .popover(isPresented: $showing, arrowEdge: .bottom) { CachePanel(editor: editor, sequence: sequence) }
            }.padding(.horizontal, 10).frame(width: 250)
            Divider()
            GeometryReader { geometry in
                let axis = axis ?? .fitting(0, Double(sequence.duration), width: geometry.size.width)
                Canvas { context, size in draw(context, size: size, axis: axis, state: state) }
                    .contentShape(Rectangle())
                    .onTapGesture { showing = true }
            }.help(state.detail)
        }.frame(height: 26).background(Ink.inset)
            .accessibilityElement(children: .contain).accessibilityLabel("Simulation cache: \(state.detail)")
            .task(id: Refresh(token: editor.token, sequence: editor.sequenceName, playing: editor.playing,
                              known: caches.lanes[editor.sequenceName] != nil)) {
                // Debounce a burst of edits; the check itself runs off the main actor.
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await caches.refresh(editor)
            }
    }

    private func draw(_ context: GraphicsContext, size: CGSize, axis: TimeAxis, state: CacheLaneState) {
        let band = CGRect(x: axis.x(0), y: size.height / 2 - 4, width: axis.x(Double(state.needed)) - axis.x(0), height: 8)
        context.fill(Path(roundedRect: band, cornerRadius: 2), with: .color(Ink.border))
        switch state.kind {
        case .stale, .damaged:
            context.fill(Path(roundedRect: band, cornerRadius: 2), with: .color(state.tint.opacity(0.45)))
            if state.frames > 0 {
                var reusable = band
                reusable.size.width = axis.x(Double(state.frames)) - axis.x(0)
                context.fill(Path(roundedRect: reusable, cornerRadius: 2), with: .color(Ink.mint))
            }
        case .ready, .partial, .baking:
            var filled = band
            filled.size.width = axis.x(Double(state.frames)) - axis.x(0)
            context.fill(Path(roundedRect: filled, cornerRadius: 2), with: .color(state.tint.opacity(0.8)))
        case .missing, .checking: break
        }
        context.stroke(Path(roundedRect: band, cornerRadius: 2), with: .color(state.tint.opacity(0.6)), lineWidth: 0.5)
        let x = axis.x(Double(editor.playhead))
        context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)), with: .color(Ink.mint))
    }
}

/// The primary bake control for a state, and Cancel with progress while baking.
struct CacheActions: View {
    @ObservedObject var editor: Editor
    @ObservedObject var caches: CacheSession
    let state: CacheLaneState
    var compact = false

    var body: some View {
        if let bake = caches.bake {
            if bake.sequence == editor.sequenceName {
                Text(progress(bake)).font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Ink.muted).lineLimit(1)
            }
            GlyphButton("xmark.circle", bake.cancelling ? "Stopping after this tick" : "Cancel and keep the previous cache",
                        action: caches.cancelBake).disabled(bake.cancelling)
        } else {
            switch state.kind {
            case .missing: GlyphButton("play.circle", "Bake the sequence") { caches.start(.bake, editor: editor) }.disabled(editor.playing)
            case .partial: GlyphButton("forward.circle", "Resume the bake") { caches.start(.resume, editor: editor) }.disabled(editor.playing)
            case .stale, .damaged: GlyphButton("arrow.clockwise.circle", "Rebake from the current scene") { caches.start(.rebake, editor: editor) }
                .disabled(editor.playing)
            case .ready, .checking, .baking: EmptyView()
            }
        }
    }

    private func progress(_ bake: CacheBakeProgress) -> String {
        let left = bake.remaining.map { " · " + Duration.seconds($0).formatted(.time(pattern: .minuteSecond)) } ?? ""
        return compact ? "\(bake.frames)/\(bake.target)\(left)" : "\(bake.frames) of \(bake.target) frames\(left) left"
    }
}

extension CacheLaneState {
    var tint: Color {
        switch kind {
        case .ready, .partial: Ink.mint
        case .stale: Ink.gold
        case .damaged: Ink.axes[0]
        case .baking: Ink.axes[2]
        case .missing, .checking: Ink.muted
        }
    }

    /// The status and, when stale or damaged, the core's reasons verbatim.
    var detail: String { ([summary] + reasons).joined(separator: "\n") }
}
#endif
