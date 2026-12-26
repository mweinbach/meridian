#if os(macOS)
import AppKit
import Meridian

/// One timer and at most one writer per Studio window. Sample the latest
/// committed revision at the end of the interval, even during continuous edits.
@MainActor final class SceneRecovery {
    static let location = URL.applicationSupportDirectory.appending(path: "Meridian Studio/Recovery", directoryHint: .isDirectory)
    private let directory: URL
    private let interval: Duration
    private var slot: RecoverySlot?
    // Paint and groom undo steps write asset files without changing the scene
    // token. A temporary workspace must also capture those file revisions.
    private struct Revision: Equatable {
        let token: UUID
        let assetEdit: Date?

        @MainActor init(_ editor: Editor) {
            token = editor.token
            assetEdit = editor.document == nil ? editor.history.undo.last?.time : nil
        }
    }

    private var captured: Revision?
    private(set) var work: Task<Void, Never>?

    init(directory: URL = location, interval: Duration = .seconds(10)) {
        self.directory = directory
        self.interval = interval
    }

    func changed(_ editor: Editor) {
        guard editor.dirty else { discard(for: editor); return }
        guard work == nil, captured != Revision(editor) else { return }
        work = Task(priority: .utility) { [weak self, weak editor, interval] in
            do { try await Task.sleep(for: interval) } catch { return }
            guard let self, let editor, !Task.isCancelled else { return }
            let revision = Revision(editor)
            do {
                if editor.pending == nil, captured != revision {
                    let image = try snapshot(editor)
                    let target = try slot ?? RecoverySlot.create(in: directory)
                    slot = target
                    try await target.write(image)
                    guard !Task.isCancelled else { return }
                    captured = revision
                }
            } catch {
                guard !Task.isCancelled else { return }
                editor.showNotice("Automatic recovery failed. Save your scene. \(error.localizedDescription)", duration: 10)
            }
            guard !Task.isCancelled else { return }
            work = nil
            changed(editor)
        }
    }

    func discard(for editor: Editor) {
        work?.cancel()
        work = nil
        captured = nil
        guard let slot else { return }
        self.slot = nil
        do { try slot.discard() }
        catch { editor.showNotice("Could not remove the recovery copy. \(error.localizedDescription)") }
    }

    private func snapshot(_ editor: Editor) throws -> RecoverySlot.Image {
        // Never serialize a running level, a test physics world or the looked-through camera.
        let source = editor.physicsOrigin?.game ?? editor.game
        let play = editor.beforePlay
        let encode: @Sendable () throws -> Data
        if let play { encode = { [data = play.data] in data } }
        else { encode = try editor.withFreeCamera { try source.preparedSave(startingWith: editor.opening) } }
        let assets = play?.files ?? source.meridianAssets
        var keys = [String: String]()
        for (key, asset) in assets where asset.kind == "sculpt" {
            keys[asset.path] = source.sculptFileKey(key)
        }
        let transient = editor.root.deletingLastPathComponent().standardizedFileURL == editor.staging.standardizedFileURL
        // Without a baseline there is no safe in-place save after restart.
        let record = RecoverySlot.Record(id: UUID(), date: Date(), name: editor.sceneName,
                                         document: editor.documentBytes == nil ? nil : editor.document,
                                         opening: editor.opening,
                                         project: transient ? nil : editor.root, sculptKeys: keys)
        return RecoverySlot.Image(record: record, original: editor.documentBytes, encode: encode, root: editor.root,
                                  files: assets, sculpts: play?.sculpts ?? source.sculpts,
                                  multires: play?.multires ?? source.multiresSculpts)
    }

    enum Decision { case recover, later, discard }

    /// Offer copies before opening the requested scene. A deleted or damaged
    /// original must not prevent recovery, even when it was passed on the CLI.
    func launch(url: URL?, audioEnabled: Bool = true, decide: @MainActor (RecoverySlot.Record, Bool) -> Decision,
                report: @MainActor (Error) -> Void = { _ = NSAlert(error: $0).runModal() }) throws -> Editor {
        let candidates: [RecoverySlot]
        do { candidates = try RecoverySlot.available(in: directory) }
        catch { report(error); candidates = [] }
        for candidate in candidates {
            do {
                let record = try candidate.read()
                let original = record.document.flatMap { _ in try? Data(contentsOf: candidate.original) }
                let conflict = record.document.map { original == nil || (try? Data(contentsOf: $0)) != original } ?? false
                switch decide(record, conflict) {
                case .later: continue
                case .discard: try candidate.discard()
                case .recover:
                    let editor = try Editor(url: nil, audioEnabled: audioEnabled)
                    try restore(record, from: candidate, original: original, into: editor)
                    return editor
                }
            } catch {
                report(error)
            }
        }
        let editor = try Editor(url: url, audioEnabled: audioEnabled)
        editor.recovery = self
        return editor
    }

    private func restore(_ record: RecoverySlot.Record, from candidate: RecoverySlot, original: Data?, into editor: Editor) throws {
        let folder = candidate.generation(record.id)
        let data = try Data(contentsOf: folder.appendingPathComponent("scene.json"))
        let assets = folder.appendingPathComponent("Assets", isDirectory: true)
        // Never silently fall back to an older project sculpt after a damaged copy.
        for path in record.sculptKeys.keys {
            let file = try SceneAsset.resolve(path, root: assets)
            guard FileManager.default.fileExists(atPath: file.path) else { throw SceneError.missingAsset(path) }
        }
        let next = Game(terrain: false)
        try next.load(data, assetRoot: record.project ?? assets, overlay: record.project == nil ? nil : assets)
        let root = record.project ?? editor.staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        if record.project == nil {
            // Imports must survive a second crash. Work on a private copy so future edits
            // cannot change the last published generation.
            try FileManager.default.createDirectory(at: editor.staging, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: assets, to: root)
        }
        editor.install(next, url: original == nil ? nil : record.document, root: root, name: record.name,
                       selection: next.entities.keys.sorted().first.map(Selection.entity) ?? .world)
        editor.opening = record.opening
        editor.markRecovered(original: original)
        slot = candidate
        captured = Revision(editor)
        editor.recovery = self
    }
}

extension SceneRecovery {
    static func prompt(_ record: RecoverySlot.Record, conflict: Bool) -> Decision {
        let alert = NSAlert()
        alert.messageText = "Recover “\(record.name)”?"
        let path = record.document?.path ?? "Unsaved scene"
        let detail = conflict ? "The original changed or is missing. Use Save As to keep your edits." :
            "Recovery opens your edits without saving over the original."
        alert.informativeText = "\(path)\n\(record.date.formatted())\n\n\(detail)"
        alert.addButton(withTitle: "Recover")
        alert.addButton(withTitle: "Later").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Discard Recovery")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .recover
        case .alertThirdButtonReturn: return .discard
        default: return .later
        }
    }
}
#endif
