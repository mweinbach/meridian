#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// Export on an isolated scene, using the same scene and sequence as Studio's
/// cache inspector. Explicit cache selection never falls back to a live run.
struct SmokeSequenceExport: View {
    @ObservedObject var editor: Editor
    let domain: String
    @State private var first = 0
    @State private var last = 60
    @State private var every = 1
    @State private var baked = true
    @State private var task: Task<Void, Never>?

    var body: some View {
        DisclosureGroup("Export VDB sequence") {
            if let sequence = editor.sequence {
                Text(editor.sequenceName + " · 60 Hz · 0...\(sequence.duration)")
                    .font(.caption)
                Toggle("Read sequence bake", isOn: $baked)
                HStack {
                    TextField("First", value: $first, format: .number)
                    TextField("Last", value: $last, format: .number)
                    TextField("Every", value: $every, format: .number)
                }
                Text("First / last tick / interval").font(.caption)
                if task != nil {
                    Button("Cancel export") { task?.cancel() }
                } else {
                    Button("Export tick range…") { start() }
                        .disabled(editor.playing || first < 0 || first > last || last > sequence.duration || every < 1)
                }
            } else {
                Text("Open a sequence to export a tick range.").font(.caption)
            }
        }
    }

    private func start() {
        let panel = NSSavePanel()
        panel.title = "Export OpenVDB Sequence to a New Folder"
        panel.nameFieldStringValue = "Smoke VDB"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let input = baked ? editor.sequenceCacheURL : nil
        if baked && input == nil {
            editor.message = "Bake the open sequence first or turn off Read sequence bake."
            return
        }
        do {
            let game = try editor.game.fork()
            let sequence = editor.sequenceName
            editor.message = "Exporting smoke for \(sequence)…"
            task = Task { @MainActor in
                defer { task = nil }
                do {
                    let count = try await Self.run(try game.fork(), id: domain, url: url, first: first,
                                                   last: last, every: every, cache: input, sequence: sequence)
                    editor.message = "Exported \(count) VDB frames and manifest.json to \(url.lastPathComponent)."
                } catch is CancellationError {
                    editor.message = "Cancelled OpenVDB sequence export."
                } catch { editor.report(error) }
            }
        } catch { editor.report(error) }
    }

    @concurrent static func run(_ game: sending Game, id: String, url: URL, first: Int, last: Int, every: Int,
                                cache: URL?, sequence: String) async throws -> Int {
        try game.exportSmokeVDBSequence(entity: id, to: url, firstTick: first, lastTick: last,
                                        every: every, cache: cache, sequence: sequence).frames.count
    }
}
#endif
