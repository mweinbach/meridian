import Foundation

/// A receipt belongs to one numbered beauty and its separate passes. Validate
/// the entire requested range before writing anything, including on strict jobs.
struct RenderFrameStore {
    private struct Stamp: Codable, Equatable {
        let bytes: Int
        let digest: String
        let header: Data

        init(_ url: URL) throws {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            bytes = data.count
            digest = RenderDigest.of(data)
            // PNG signature or EXR magic + version. The channels immediately
            // following it can differ between the beauty and a partial pass.
            header = data.prefix(8)
        }

        func isTruncation(of original: Stamp) -> Bool {
            bytes < original.bytes && original.header.count == 8 && original.header.starts(with: header)
        }
    }

    private struct Receipt: Codable {
        let key: String
        let index: Int
        let outputs: [String: Stamp]
        // The old files may still be present if installation stopped between
        // passes. They prove ownership but never qualify the new job for reuse.
        let previous: [String: Stamp]
    }

    private let plan: RenderJobPlan
    private let base: URL
    private let key: String
    private(set) var skipped = Set<Int>()

    init(_ plan: RenderJobPlan, game: Game, base: URL, renderer: FrameRenderer, ticks: Int,
         edit: Edit? = nil, frames: Range<Int>) throws {
        self.plan = plan
        self.base = URL(fileURLWithPath: base.path, isDirectory: true)
        key = try plan.renderKey(game: game, base: self.base, renderer: renderer, ticks: ticks, edit: edit)
        if !plan.overwrite {
            for frame in frames {
                try Task.checkCancellation()
                if try check(frame).matches { skipped.insert(frame) }
            }
        }
    }

    private func url(_ path: String) -> URL {
        URL(fileURLWithPath: path, relativeTo: base).standardizedFileURL
    }

    private func outputs(_ frame: Int) -> [URL] {
        let beauty = url(plan.path(frame: frame))
        guard plan.passFiles else { return [beauty] }
        return [beauty] + plan.passes.map { url(plan.path(frame: frame, pass: $0)) }
    }

    private func receipt(_ frame: Int) -> URL {
        let beauty = url(plan.path(frame: frame))
        return beauty.deletingLastPathComponent().appendingPathComponent(".meridian-resume")
            .appendingPathComponent(beauty.lastPathComponent + ".json")
    }

    /// The numbering run can be in a directory component. Then several EXR
    /// passes have the same basename and must get distinct staging names.
    private func storageName(_ file: URL, frame: Int) -> String {
        let beauty = url(plan.path(frame: frame))
        if file.deletingLastPathComponent() == beauty.deletingLastPathComponent() { return file.lastPathComponent }
        return RenderDigest.of(Data(file.path.utf8)) + "." + file.pathExtension
    }

    private func check(_ frame: Int) throws -> (matches: Bool, owned: [String: Stamp]) {
        let files = FileManager.default
        let expected = outputs(frame)
        let present = expected.filter { files.fileExists(atPath: $0.path) }
        guard let first = present.first else { return (false, [:]) }
        guard plan.resume else { throw RenderJobError("\(first.path) exists; set resume or overwrite") }
        func conflict(_ file: URL) -> RenderJobError {
            RenderJobError("\(file.path) has missing or mismatched render provenance. Use a different output or set overwrite to replace it.")
        }
        guard let data = try? Data(contentsOf: receipt(frame)),
              let record = try? JSONDecoder().decode(Receipt.self, from: data) else { throw conflict(first) }
        var matches = record.key == key && record.index == frame && present.count == expected.count
        var owned = record.previous.merging(record.outputs) { _, latest in latest }
        for file in present {
            let name = storageName(file, frame: frame)
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw conflict(file) }
            let stamp = try Stamp(file)
            if stamp != record.outputs[name] {
                let known = [record.outputs[name], record.previous[name]].compactMap { $0 }
                guard known.contains(stamp) || known.contains(where: { stamp.isTruncation(of: $0) && !FrameFile.isComplete(file) })
                else { throw conflict(file) }
                matches = false
            }
            owned[name] = stamp
        }
        return (matches, owned)
    }

    /// Stage the complete set on the destination volume. Publish its hashes
    /// before the atomic renames so even a crash midway can be retried safely.
    func write(_ frame: Int, _ encode: ((String) -> URL) throws -> Void) throws {
        let files = FileManager.default
        let marker = receipt(frame)
        let stage = marker.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: stage) }
        func temp(_ path: String) -> URL { stage.appendingPathComponent(storageName(url(path), frame: frame)) }
        try encode(temp)
        let destinations = outputs(frame)
        var stamps = [String: Stamp]()
        for file in destinations {
            let name = storageName(file, frame: frame)
            stamps[name] = try Stamp(stage.appendingPathComponent(name))
        }
        try Task.checkCancellation()
        let old: [String: Stamp]
        if plan.overwrite { old = [:] }
        else { old = try check(frame).owned }
        let record = Receipt(key: key, index: frame, outputs: stamps, previous: old)
        try JSONEncoder().encode(record).write(to: marker, options: .atomic)
        for file in destinations {
            if file.deletingLastPathComponent() != marker.deletingLastPathComponent().deletingLastPathComponent() {
                try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            try files.install(stage.appendingPathComponent(storageName(file, frame: frame)), at: file)
        }
    }
}
