#if os(macOS)
import Foundation
import Meridian

/// The Bake panel's state: which objects bake onto which, the maps, the size
/// and the cage. The bake runs on a worker thread with the models gathered
/// when it starts, so the editor stays usable; the result is written and
/// registered through the same engine calls as the bakeDetail operation.
@MainActor final class DetailBakeSession: ObservableObject {
    /// The light object whose texture layout receives the maps.
    let low: String
    @Published var high: [String] = [] { didSet { refreshCage() } }
    @Published var name: String
    /// Maps beyond color, normal and orm, which every bake makes.
    @Published var extra: Set<DetailBakeMap> = []
    @Published var width = 1024
    @Published var height = 1024
    @Published var samples = 4
    @Published var automaticCage = true { didSet { refreshCage() } }
    @Published var cageDistance: Float = 0.02 { didSet { refreshCage() } }
    @Published var hardEdges = false { didSet { refreshCage() } }
    /// Put the baked set on the low object when the bake finishes.
    @Published var assign = true
    @Published private(set) var progress: Double?
    @Published private(set) var cancelling = false
    @Published private(set) var report: DetailBakeReport?
    /// The cage as segments in the low model's own space, drawn by `DetailBakeOverlay`.
    private(set) var outline: [(V3, V3)] = []
    private weak var editor: Editor?
    private var task: Task<Void, Never>?
    private var cageTask: Task<Void, Never>?
    private var stop: StopFlag?

    /// Segments drawn at most, so a dense cage stays cheap to show.
    nonisolated static let outlineBudget = 24_000

    init(low: String, editor: Editor) {
        self.low = low
        self.editor = editor
        name = editor.game.entities[low].map { $0.mesh + " Bake" } ?? "Bake"
        // Start from the other mesh objects that share the low object's place.
        if let me = editor.game.entities[low] {
            high = editor.game.entities.values.filter { $0.id != low && $0.position == me.position && Self.meshKey($0, editor.game) != nil }
                .map(\.id).sorted()
        }
        refreshCage()
    }

    /// The mesh or model asset an object draws, if it is one a bake can read.
    static func meshKey(_ entity: Entity, _ game: Game) -> String? {
        game.mesh(entity.mesh) != nil || game.model(entity.mesh) != nil ? entity.mesh : nil
    }

    /// Objects that can be a high source: every other drawn mesh.
    func candidates(_ game: Game) -> [String] {
        game.entities.values.filter { $0.id != low && Self.meshKey($0, game) != nil }.map(\.id).sorted()
    }

    var maps: [DetailBakeMap] { DetailBakeMap.materialSet + DetailBakeMap.allCases.filter { extra.contains($0) && !DetailBakeMap.materialSet.contains($0) } }

    var options: DetailBakeOptions {
        var options = DetailBakeOptions(maps: maps, width: width, height: height, samples: samples)
        options.cageDistance = automaticCage ? nil : cageDistance
        options.hardEdges = hardEdges
        return options
    }

    var running: Bool { task != nil }

    /// The predicted memory and time for the current choices, or nil while they cannot bake.
    func estimate() -> DetailBake.Estimate? {
        guard let editor, !high.isEmpty, let input = try? input(editor.game) else { return nil }
        return try? DetailBake.estimate(input, options: options)
    }

    private func input(_ game: Game) throws -> DetailBakeInput {
        guard let lowEntity = game.entities[low], let lowKey = Self.meshKey(lowEntity, game) else {
            throw StudioError.message("\(low) no longer draws a mesh or model")
        }
        let keys = try high.map { id -> String in
            guard let entity = game.entities[id], let key = Self.meshKey(entity, game) else { throw StudioError.message("\(id) does not draw a mesh or model") }
            return key
        }
        return try game.detailBakeInput(high: keys, low: lowKey)
    }

    /// The texture folder of the open project, or Assets beside the scene.
    private func folder(_ editor: Editor) -> String {
        let base = (try? GameProject(opening: editor.root)).flatMap { try? $0.manifest.expand("@textures") } ?? "Assets"
        return base + "/" + name
    }

    /// Rebuild the cage outline on a worker thread after a change; the newest request wins.
    func refreshCage() {
        cageTask?.cancel()
        guard let editor, !high.isEmpty, let input = try? input(editor.game) else {
            outline = []
            editor?.viewport?.refreshGuides()
            return
        }
        let options = options
        cageTask = Task { [weak self] in
            let segments = await Self.outline(input, options: options)
            guard !Task.isCancelled, let self else { return }
            self.outline = segments
            self.editor?.viewport?.refreshGuides()
        }
    }

    @concurrent private static func outline(_ input: DetailBakeInput, options: DetailBakeOptions) async -> [(V3, V3)] {
        guard let cage = try? DetailBake.cage(input, options: options) else { return [] }
        var segments: [(V3, V3)] = []
        for mesh in cage {
            var seen = Set<SIMD2<UInt32>>()
            for t in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
                for (a, b) in [(mesh.indices[t], mesh.indices[t + 1]), (mesh.indices[t + 1], mesh.indices[t + 2]), (mesh.indices[t + 2], mesh.indices[t])] {
                    guard segments.count < outlineBudget, seen.insert(SIMD2(min(a, b), max(a, b))).inserted else { continue }
                    segments.append((mesh.vertices[Int(a)].position, mesh.vertices[Int(b)].position))
                }
            }
        }
        return segments
    }

    func start() {
        guard let editor, task == nil else { return }
        let options = options, files = DetailBakeFiles(), folder = folder(editor), name = name
        let input: DetailBakeInput
        do {
            guard !high.isEmpty else { throw StudioError.message("Pick at least one high object to bake from") }
            try options.validate()
            try editor.game.checkDetailBake(name: name, maps: options.maps, folder: folder, files: files, assetRoot: editor.root)
            input = try self.input(editor.game)
        } catch { editor.report(error); return }
        let stop = StopFlag()
        self.stop = stop
        progress = 0
        cancelling = false
        report = nil
        let update: @Sendable (Double) -> Bool = { fraction in
            Task { @MainActor [weak self] in if let self, self.progress != nil { self.progress = max(self.progress ?? 0, fraction) } }
            return !stop.stopped
        }
        task = Task { [weak self] in
            let outcome: Result<DetailBakeResult, Error>
            do { outcome = .success(try await Self.run(input, options: options, progress: update)) } catch { outcome = .failure(error) }
            guard let self else { return }
            self.task = nil
            self.progress = nil
            switch outcome {
            case .success(let result):
                self.publish(result, folder: folder, files: files)
            case .failure(let error):
                if !self.cancelling { self.editor?.report(error) }
            }
            self.cancelling = false
        }
    }

    func cancel() {
        cancelling = true
        stop?.stop()
    }

    @concurrent private static func run(_ input: DetailBakeInput, options: DetailBakeOptions,
                                        progress: @escaping DetailBake.Progress) async throws -> DetailBakeResult {
        try DetailBake.bake(input, options: options, progress: progress)
    }

    /// Write the maps, register them as `<name>/<map>` and, when asked, put the set on the low object, as one undoable edit.
    private func publish(_ result: DetailBakeResult, folder: String, files: DetailBakeFiles) {
        guard let editor else { return }
        let root = editor.root, name = name, low = low, assign = assign
        editor.edit("Bake detail") { game in
            _ = try game.registerDetailBake(result, name: name, folder: folder, files: files, assetRoot: root) { outputs in
                for path in outputs.keys.sorted() {
                    let url = try SceneAsset.resolve(path, root: root)
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try outputs[path]!.write(to: url, options: .atomic)
                }
            }
            if assign, var item = game.entities[low] {
                item.useTextureSet(name, emission: result.maps.contains(.emission))
                try game.upsert(item)
            }
        }
        report = result.report
    }

    func close() {
        cancel()
        cageTask?.cancel()
    }
}

/// A stop request the bake's worker threads read between bands.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var stopped: Bool { lock.withLock { value } }
    func stop() { lock.withLock { value = true } }
}

extension Editor {
    /// Open the Bake panel for the selected object as the low model.
    func openDetailBake() {
        guard let item = entity, DetailBakeSession.meshKey(item, game) != nil else { return }
        detailBake?.close()
        detailBake = DetailBakeSession(low: item.id, editor: self)
    }

    func closeDetailBake() {
        detailBake?.close()
        detailBake = nil
    }
}
#endif
