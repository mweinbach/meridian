#if os(macOS)
import Meridian
import SwiftUI

/// Compact `Raster` / `Rendered` toggle and settings popover for the Studio header.
/// Stays enabled when nothing is selected because it affects the whole viewport.
struct ViewportRenderBar: View {
    @ObservedObject var editor: Editor
    @State private var showingSettings = false

    static let symbols = (raster: "cube", rendered: "sparkles", settings: "chevron.down",
                          done: "checkmark", restart: "arrow.clockwise")

    var body: some View {
        let tracing = editor.viewportRender.mode == .pathTrace
        HStack(spacing: 2) {
            segment(.raster, Self.symbols.raster, active: !tracing, hint: "Raster viewport (real-time)  ⇧Z")
            segment(.pathTrace, Self.symbols.rendered, active: tracing, hint: "Rendered viewport (path traced)  ⇧Z")
            if tracing {
                ViewportPathTracePill(status: editor.pathTraceStatus, target: editor.viewportRender.samples) {
                    showingSettings.toggle()
                }
            } else {
                Button { showingSettings.toggle() } label: {
                    Image(systemName: Self.symbols.settings).font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Ink.muted).frame(width: 20, height: 25).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Path-traced viewport settings")
                    .accessibilityLabel("Path-traced viewport settings")
            }
        }.padding(3).well().disabled(editor.playing)
            .popover(isPresented: $showingSettings, arrowEdge: .bottom) {
                ViewportRenderPopover(editor: editor, status: editor.pathTraceStatus)
            }
    }

    private func segment(_ mode: ViewportRenderMode, _ icon: String, active: Bool, hint: String) -> some View {
        Button {
            if editor.viewportRender.mode != mode { editor.viewportRender.mode = mode }
        } label: {
            Label(mode.rawValue, systemImage: icon)
                .font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
                .foregroundStyle(active ? (mode == .pathTrace ? Ink.mint : Ink.text) : Ink.muted)
                .padding(.horizontal, 8).frame(height: 25)
                .background(active ? (mode == .pathTrace ? Ink.mint.opacity(0.16) : Color.white.opacity(0.13)) : .clear,
                            in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(hint).accessibilityLabel(hint)
    }
}

/// Observes `ViewportPathTraceStatus` directly so per-sample progress updates
/// do not invalidate the enclosing toolbar or `Workspace`.
private struct ViewportPathTracePill: View {
    @ObservedObject var status: ViewportPathTraceStatus
    let target: Int
    let action: () -> Void

    var body: some View {
        let progress = status.progress
        let total = progress?.target ?? target
        let completed = progress?.completed ?? 0
        let converged = !status.pausedForInteraction && (progress?.converged ?? false)
        Button(action: action) {
            HStack(spacing: 4) {
                if status.pausedForInteraction {
                    Text("Preview").foregroundStyle(Ink.muted)
                } else if converged {
                    Image(systemName: ViewportRenderBar.symbols.done).font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Ink.mint)
                    Text("Done").foregroundStyle(Ink.mint)
                } else {
                    Text("\(completed) / \(total) spp").monospacedDigit().foregroundStyle(Ink.text)
                }
                Image(systemName: ViewportRenderBar.symbols.settings).font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Ink.muted)
            }.font(.system(size: 10, weight: .medium)).lineLimit(1).fixedSize()
                .padding(.horizontal, 7).frame(height: 25)
                .background(converged ? Ink.mint.opacity(0.12) : Color.white.opacity(0.07),
                            in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .help(converged ? "Converged at \(total) spp — click for settings" : "Path tracing progress — click for settings")
            .accessibilityLabel(converged ? "Path tracing done, \(total) samples" : "Path tracing \(completed) of \(total) samples")
    }
}

private struct ViewportRenderPopover: View {
    @ObservedObject var editor: Editor
    @ObservedObject var status: ViewportPathTraceStatus
    @State private var clampText: String

    init(editor: Editor, status: ViewportPathTraceStatus) {
        self.editor = editor
        self.status = status
        _clampText = State(initialValue: ViewportRenderSettings.formatClamp(editor.viewportRender.clamp))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label("Viewport Render", systemImage: ViewportRenderBar.symbols.rendered)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("⇧Z").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.muted)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Ink.inset, in: RoundedRectangle(cornerRadius: 4))
            }
            Picker("", selection: $editor.viewportRender.mode) {
                ForEach(ViewportRenderMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }.pickerStyle(.segmented).labelsHidden()
            Divider()
            row("Samples") {
                NumberField(value: Double(editor.viewportRender.samples), fieldLabel: "Samples") { value in
                    editor.viewportRender.samples = Int(value.rounded())
                }.frame(width: 84)
            }
            row("Bounces") {
                NumberField(value: Double(editor.viewportRender.bounces), fieldLabel: "Bounces") { value in
                    editor.viewportRender.bounces = Int(value.rounded())
                }.frame(width: 84)
            }
            row("Denoise") {
                Toggle("", isOn: $editor.viewportRender.denoise).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            row("Clamp") {
                TextField("Off", text: $clampText)
                    .textFieldStyle(.roundedBorder).frame(width: 84).multilineTextAlignment(.trailing)
                    .onSubmit(commitClamp)
                    .onChange(of: editor.viewportRender.clamp) { _, next in
                        let formatted = ViewportRenderSettings.formatClamp(next)
                        if ViewportRenderSettings.parseClamp(clampText) != next { clampText = formatted }
                    }
                    .help("Max bounced luminance past the first blurry surface (blank = off)")
            }
            ViewportAdaptiveSamplingFields(editor: editor)
            Divider()
            row("View") {
                Picker("", selection: $editor.viewportRender.viewTransform) {
                    Text("Default").tag(DisplayTransform?.none)
                    ForEach(ViewportRenderSettings.liveTransforms, id: \.self) { t in
                        Text(t.title).tag(DisplayTransform?.some(t))
                    }
                }.labelsHidden().frame(width: 118)
            }
            row("Live grade") {
                Toggle("", isOn: $editor.viewportRender.liveGrade).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            if editor.viewportRender.mode == .pathTrace {
                Divider()
                HStack(spacing: 6) {
                    if let progress = status.progress, !status.pausedForInteraction {
                        Text(progress.converged ? "Converged (\(progress.target) spp)" : "\(progress.completed) / \(progress.target) spp")
                            .monospacedDigit().foregroundStyle(progress.converged ? Ink.mint : Ink.muted)
                    } else if status.pausedForInteraction {
                        Text("Raster preview while interacting").foregroundStyle(Ink.muted)
                    }
                    Spacer()
                    Button {
                        commitClamp()
                        editor.viewport?.resetPathTracer()
                        editor.pathTraceStatus.update(completed: 0, target: editor.viewportRender.samples)
                        editor.invalidate()
                    } label: {
                        Label("Restart", systemImage: ViewportRenderBar.symbols.restart)
                    }.controlSize(.small)
                }.font(.system(size: 11))
            }
            Text("Rendered traces scene materials and lighting; modeling shading views apply in Raster mode.")
                .font(.system(size: 10)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }.padding(12).frame(width: 244).background(Ink.surface).foregroundStyle(Ink.text)
            .font(.system(size: 11)).preferredColorScheme(.dark)
            .onDisappear(perform: commitClamp)
    }

    private func commitClamp() {
        let parsed = ViewportRenderSettings.parseClamp(clampText)
        editor.viewportRender.clamp = parsed
        clampText = ViewportRenderSettings.formatClamp(parsed)
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(label).foregroundStyle(Ink.muted)
            Spacer()
            content()
        }
    }
}
#endif
