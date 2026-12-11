import Foundation
import Meridian

/// NativeActivity puts its saved bytes in a Binder transaction. Keep ordinary
/// scenes inline, but store large snapshots in one atomically replaced slot.
struct ActivityState {
    let directory: URL
    private var file: URL { directory.appendingPathComponent("Meridian.activity") }
    private static let marker = Data("Meridian.activity:".utf8)

    func save(_ snapshot: Data) throws -> Data {
        guard snapshot.count > 64 * 1024 else { return snapshot }
        let token = Self.marker + Data(UUID().uuidString.utf8)
        try (token + snapshot).write(to: file, options: .atomic)
        return token
    }

    func restore(_ state: Data) throws -> Data {
        // Older builds also inlined large JSON snapshots.
        guard state.starts(with: Self.marker) else { return state }
        let stored = try Data(contentsOf: file, options: .mappedIfSafe)
        // A stale Activity must never restore another session's progress.
        guard stored.starts(with: state) else { throw SceneError.invalidSnapshot }
        return stored.dropFirst(state.count)
    }
}
