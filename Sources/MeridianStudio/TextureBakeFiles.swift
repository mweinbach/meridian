#if os(macOS)
import Foundation
import Meridian

/// Asset keys and paths alone cannot distinguish two renders of the same graph.
/// Keep only changed files, within the scene history's usual byte budget.
struct TextureBakeFiles {
    private struct Change {
        let path: String
        let before: Data?
        let after: Data
    }
    private var changes: [Change] = []
    var footprint: Int { changes.reduce(0) { $0 + ($1.before?.count ?? 0) + $1.after.count } }
    var isEmpty: Bool { changes.isEmpty }

    init(_ files: [String: Data], root: URL) throws {
        for (path, data) in files.sorted(by: { $0.key < $1.key }) {
            let url = try SceneAsset.resolve(path, root: root)
            let old = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url, options: .mappedIfSafe) : nil
            if old != data { changes.append(Change(path: path, before: old, after: data)) }
        }
    }

    enum Operation { case publish, undo, redo }

    /// Undo unlinks new assets from the scene but leaves newly created library files available.
    /// A failed publish rolls back even those. Never overwrite an intervening external edit.
    func apply(at root: URL, _ operation: Operation, _ action: () throws -> Void) throws {
        var written: [(URL, Data?)] = []
        do {
            for change in changes {
                let url = try SceneAsset.resolve(change.path, root: root)
                let expected, next: Data?
                switch operation {
                case .publish: (expected, next) = (change.before, change.after)
                case .undo: (expected, next) = (change.after, change.before)
                case .redo: (expected, next) = (change.before ?? change.after, change.after)
                }
                if let expected {
                    guard try Data(contentsOf: url, options: .mappedIfSafe) == expected else {
                        throw StudioError.message("\(change.path) changed on disk. Reload the project before changing the bake.")
                    }
                } else {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                }
                guard let next, expected != next else { continue }
                try next.write(to: url, options: expected == nil ? .withoutOverwriting : .atomic)
                written.append((url, expected))
            }
            try action()
        } catch {
            for (url, previous) in written.reversed() {
                if let previous { try previous.write(to: url, options: .atomic) }
                else { try FileManager.default.removeItem(at: url) }
            }
            throw error
        }
    }
}
#endif
