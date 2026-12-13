#if os(macOS)
import AppKit
import Meridian
import SwiftUI
import UniformTypeIdentifiers

extension SubTickMode {
    var title: String {
        switch self { case .nearest: "Nearest tick"; case .blend: "Blend ticks"; case .velocity: "Follow velocities" }
    }
}

/// Render form rows for the simulation source and time sampling: a cache,
/// bake-if-needed, sub-tick presentation, shutter samples and curve, and a
/// frame range. The core's validation supplies every message.
struct RenderTimingFields: View {
    @ObservedObject var editor: Editor
    @Binding var draft: RenderDraft

    var body: some View {
        let timing = draft.timing
        GroupPanel("Time", "clock") {
            row("Simulation") {
                Menu(cacheTitle) {
                    Button("Step the simulation") { draft.timing.cache = .none; draft.timing.bake = false }
                    Button("The sequence's cache") { draft.timing.cache = .project(CacheSession.folder(root: editor.root)) }
                    Button("Choose a cache file…", action: chooseFile)
                }.menuStyle(.borderlessButton).fixedSize()
            }
            if timing.cache != .none {
                Toggle("Bake if missing, short or stale", isOn: $draft.timing.bake)
                if let status = cacheStatus {
                    Text(status).font(.system(size: 10.5)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            row("Between ticks") {
                Picker("", selection: $draft.timing.subTick) {
                    Text("Automatic").tag(SubTickMode?.none)
                    ForEach(SubTickMode.allCases, id: \.self) { Text($0.title).tag(SubTickMode?.some($0)) }
                }.labelsHidden().frame(width: 150).help("How the simulation is shown at times between its 60 Hz ticks")
            }
            Toggle("Shutter samples", isOn: Binding(get: { timing.shutterSamples != nil },
                                                    set: { draft.timing.shutterSamples = $0 ? 8 : nil }))
                .help("Motion blur from stratified time samples across the shutter; works at any shutter angle")
            if let samples = timing.shutterSamples {
                row("Samples") {
                    NumberField(value: Double(samples), fieldLabel: "Shutter samples") { draft.timing.shutterSamples = Int($0) }.frame(width: 110)
                }
                row("Curve") {
                    Picker("", selection: $draft.timing.shutterCurve) {
                        ForEach(ShutterCurve.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }.labelsHidden().frame(width: 110)
                }
            }
            Toggle("Only some frames", isOn: Binding(get: { timing.frameRange != nil }, set: {
                draft.timing.frameRange = $0 ? [1, max(1, draft.frameCount(in: editor.game) ?? 1)] : nil
            })).help("Render frames first to last, numbered as in the output files, to split a render or redo a few frames")
            if let range = timing.frameRange, range.count == 2 {
                row("Frames") {
                    NumberField(value: Double(range[0]), fieldLabel: "First frame") { draft.timing.frameRange?[0] = Int($0) }.frame(width: 60)
                    NumberField(value: Double(range[1]), fieldLabel: "Last frame") { draft.timing.frameRange?[1] = Int($0) }.frame(width: 60)
                }
            }
        }
    }

    private var cacheTitle: String {
        switch draft.timing.cache {
        case .none: "Stepped"
        case .project: "Sequence's cache"
        case .file(let url): url.lastPathComponent
        }
    }

    /// The timeline's status for the sequence's own cache, when Studio has checked it.
    private var cacheStatus: String? {
        guard case .project = draft.timing.cache, let name = draft.sequence ?? draft.cut.edit else { return nil }
        guard draft.cut.edit == nil, let lane = editor.caches.lane(name) else {
            return "Reads Caches/{sequence}.mcache in the project."
        }
        return "\(name): " + lane.detail.replacingOccurrences(of: "\n", with: " · ")
    }

    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack {
            Text(label).foregroundStyle(Ink.muted)
            Spacer()
            content().frame(minWidth: 100, alignment: .trailing)
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: SimulationCache.fileExtension) ?? .data]
        panel.directoryURL = CacheSession.folder(root: editor.root)
        panel.prompt = "Use Cache"
        if panel.runModal() == .OK, let url = panel.url { draft.timing.cache = .file(url) }
    }
}
#endif
