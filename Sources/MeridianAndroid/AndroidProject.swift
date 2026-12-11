#if os(Android)
import CAndroidApp
import Foundation
import Meridian

enum AndroidProject {
    private static func storage(_ activity: UnsafeMutablePointer<ANativeActivity>) throws -> ActivityState {
        guard let path = activity.pointee.internalDataPath else { throw SceneError.invalidSnapshot }
        return ActivityState(directory: URL(fileURLWithPath: String(cString: path), isDirectory: true))
    }

    static func save(_ game: Game, activity: UnsafeMutablePointer<ANativeActivity>) throws -> Data {
        try storage(activity).save(game.save())
    }

    static func load(_ game: Game, activity: UnsafeMutablePointer<ANativeActivity>, saved: Data?) throws {
        try loadBundle(game, activity: activity)
        guard let saved else { return }
        // Reuse the packaged assets and preserve the pristine restart state.
        do { try game.load(storage(activity).restore(saved), asProgress: true) }
        catch { __android_log_write(Int32(ANDROID_LOG_WARN.rawValue), "Meridian", "Discarding incompatible saved state: \(error)") }
    }

    /// The APK's uncompressed resources can be mapped by AssetManager. Extract
    /// into private storage only during import to resolve relative glTF paths.
    private static func loadBundle(_ game: Game, activity: UnsafeMutablePointer<ANativeActivity>) throws {
        let manager = activity.pointee.assetManager
        func withResource<T>(_ path: String, _ use: (Data) throws -> T) throws -> T? {
            guard let asset = AAssetManager_open(manager, path, Int32(AASSET_MODE_BUFFER)) else { return nil }
            defer { AAsset_close(asset) }
            guard let pointer = AAsset_getBuffer(asset) else { throw SceneError.invalidAsset(path) }
            let view = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: pointer), count: Int(AAsset_getLength(asset)), deallocator: .none)
            return try use(view)
        }
        guard let files = try withResource("resources.json", { try JSONDecoder().decode([String].self, from: $0) }) else { return }
        let root = try storage(activity).directory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for file in files {
            let url = try SceneAsset.resolve(file, root: root)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard try withResource(file, { try $0.write(to: url) }) != nil else { throw SceneError.missingAsset(file) }
        }
        guard try withResource("main.scene.json", { try game.load($0, assetRoot: root) }) != nil else {
            throw SceneError.invalidSnapshot
        }
        if game.mission != nil { try game.markLevelStart() }
    }
}
#endif
