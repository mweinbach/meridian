#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// Header button that opens the render panel and shows the running job's progress.
struct RenderButton: View {
    @ObservedObject var editor: Editor
    @ObservedObject var queue: RenderQueue
    let renderer: AppleRenderer

    init(editor: Editor, renderer: AppleRenderer) {
        self.editor = editor
        self.queue = editor.renders
        self.renderer = renderer
    }

    var body: some View {
        let busy = queue.entries.contains { $0.status == .running }
        GlyphButton(busy ? "square.stack.3d.down.forward.fill" : "square.stack.3d.down.forward", "Render queue  ⌥⌘R",
                    active: editor.showingRenders || busy) { editor.showingRenders.toggle() }
            .popover(isPresented: $editor.showingRenders, arrowEdge: .bottom) { RenderPanel(editor: editor, queue: queue) }
    }
}

/// Build render jobs and watch them run. Jobs render forks of the scene, so
/// editing carries on and nothing here changes the document.
struct RenderPanel: View {
    @ObservedObject var editor: Editor
    @ObservedObject var queue: RenderQueue

    private var draft: Binding<RenderDraft> {
        Binding(get: { editor.renderDraft ?? defaultDraft }, set: { editor.renderDraft = $0 })
    }

    private var defaultDraft: RenderDraft {
        let folder = editor.document?.deletingLastPathComponent().appendingPathComponent("Renders")
            ?? FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Meridian")
        let sequence = editor.sequence == nil ? editor.game.cutscenes.keys.sorted().first : editor.sequenceName
        var draft = RenderDraft(sequence: sequence, folder: folder)
        draft.name = sequence ?? "World"
        if sequence == nil { draft.frames = 120 }
        return draft
    }

    var body: some View {
        let form = draft.wrappedValue
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Render", systemImage: "square.stack.3d.down.forward").font(.system(size: 13, weight: .semibold))
                Spacer()
                if queue.entries.contains(where: { $0.clearable }) {
                    Button("Clear finished", action: queue.clearFinished).controlSize(.small)
                }
            }.padding(.horizontal, 13).frame(height: 40)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let warning = queue.storageWarning {
                        Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(Ink.gold)
                            .fixedSize(horizontal: false, vertical: true).padding(12)
                    }
                    RenderForm(editor: editor, draft: draft)
                    HStack(alignment: .top) {
                        if let problem = form.problem {
                            Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Ink.gold)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if let frames = form.frameCount(in: editor.game) {
                            Text("\(frames) frames · \(form.width)×\(form.height) · \(form.pictureRate.description) fps").foregroundStyle(Ink.muted)
                        }
                        Spacer()
                        Button("Add to queue") { enqueue(form) }.keyboardShortcut(.defaultAction)
                            .disabled(form.problem != nil || editor.playing)
                            .help(editor.playing ? "Stop the preview to render the authored scene" : "Render in the background")
                    }.padding(.horizontal, 14).padding(.vertical, 10)
                    Divider()
                    RenderFarmControls(queue: queue)
                    if !queue.entries.isEmpty {
                        Divider()
                        Text("Queue").panelHeading().padding(.horizontal, 14).padding(.top, 10)
                        ForEach(queue.entries, id: \.id) { entry in RenderRow(queue: queue, entry: entry) }
                    }
                }.padding(.bottom, 8)
            }
        }.frame(width: 400, height: 620).background(Ink.surface).foregroundStyle(Ink.text).font(.system(size: 12))
            .preferredColorScheme(.dark)
    }

    private func enqueue(_ form: RenderDraft) {
        let item = form.item(), base = form.folder
        guard item.cache != nil, item.bake != true else { return add(item, base: base, warnings: []) }
        Task {
            // Check the cache off the main actor first, so the row is flagged before the job starts.
            guard let scene = try? editor.game.fork() else { return add(item, base: base, warnings: []) }
            let warnings = await RenderCacheCheck.warnings(item, base: base, scene: scene)
            add(item, base: base, warnings: warnings)
        }
    }

    private func add(_ item: RenderJobItem, base: URL, warnings: [String?]) {
        do {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            let entries = try queue.enqueueAll(item, from: editor.game, base: base,
                                               assetRoot: editor.root, copyAssets: editor.root == editor.staging)
            for (entry, warning) in zip(entries, warnings) { entry.cacheWarning = warning }
        } catch { editor.report(error) }
    }
}

/// One queued shot: progress, time left and its controls.
struct RenderRow: View {
    @ObservedObject var queue: RenderQueue
    @ObservedObject var entry: RenderEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text(entry.plan.name).fontWeight(.semibold).lineLimit(1)
                Text(entry.plan.renderer.rawValue).foregroundStyle(Ink.muted)
                Spacer()
                switch entry.status {
                case .queued, .running:
                    GlyphButton("xmark.circle", "Cancel after this frame") { queue.cancel(entry) }
                case .interrupted, .failed, .cancelled:
                    GlyphButton("arrow.clockwise", "Retry the queued scene with its original output settings") { queue.resume(entry) }
                    GlyphButton("trash", "Remove from the queue") { queue.remove(entry) }
                case .done:
                    GlyphButton("magnifyingglass", "Reveal in Finder") { queue.reveal(entry) }
                    GlyphButton("trash", "Remove from the queue") { queue.remove(entry) }
                }
            }
            if let warning = entry.cacheWarning, entry.status == .queued || entry.status == .running {
                Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(Ink.gold).font(.system(size: 10.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ProgressView(value: entry.fraction).tint(tint)
            if let history = entry.temporal, entry.status == .done, history.historyBytes > 0 {
                let tested = history.reusedPixels + history.rejectedPixels
                let reused = tested == 0 ? "no adjacent poses" : "\(100 * history.reusedPixels / tested)% reuse"
                Text("Temporal · \(reused) · \(history.resets) resets · \(history.warmupFrames) warmups")
                    .font(.caption).foregroundStyle(Ink.muted)
            }
            HStack {
                Text(status).foregroundStyle(Ink.muted).lineLimit(2)
                Spacer()
                Text("\(entry.frame) / \(entry.frames)").monospacedDigit().foregroundStyle(Ink.muted)
            }.font(.system(size: 10.5))
        }.padding(.horizontal, 14).padding(.vertical, 7)
            .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch entry.status {
        case .queued: "clock"; case .running: "play.circle"; case .done: "checkmark.circle"
        case .failed: "exclamationmark.triangle"; case .cancelled, .interrupted: "pause.circle"
        }
    }

    private var tint: Color {
        switch entry.status { case .failed: Ink.axes[0]; case .cancelled, .queued: Ink.muted; default: Ink.mint }
    }

    private var status: String {
        switch entry.status {
        case .queued: return "Waiting"
        case .interrupted: return "Interrupted · Retry to continue"
        case .running:
            let left = entry.remaining.map { " · \(Duration.seconds($0).formatted(.time(pattern: .hourMinuteSecond))) left" } ?? ""
            return "Rendering\(left)" + (entry.skipped > 0 ? " · \(entry.skipped) already on disk" : "")
        case .done: return "Done · \(entry.outputURL.lastPathComponent)"
        case .failed(let message): return message
        case .cancelled: return "Stopped at frame \(entry.frame)"
        }
    }
}
#endif
