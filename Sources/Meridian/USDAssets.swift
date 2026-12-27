import Foundation

/// The layer and texture resolver share one namespace. A package never falls
/// back to the filesystem. A child layer can reach back up to the import root.
struct USDAssets {
    let root: String
    private let folder: URL?
    private let members: [String: Data]
    private let initial: Data

    init(_ url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        if data.starts(with: [0x50, 0x4b, 3, 4]) {
            let entries = try USDZip.entries(data)
            guard let first = entries.first else { throw USDError("The .usdz archive is empty") }
            guard let rootName = Self.resolve(first.name) else { throw USDError("Invalid USDZ root \(first.name)") }
            var files: [String: Data] = [:]
            for entry in entries {
                guard let name = Self.resolve(entry.name), files[name] == nil else {
                    throw USDError("Invalid or duplicate USDZ entry \(entry.name)")
                }
                files[name] = entry.data
            }
            root = rootName
            initial = first.data
            folder = nil
            members = files
        } else {
            root = url.lastPathComponent
            initial = data
            folder = url.deletingLastPathComponent()
            members = [:]
        }
    }

    static func resolve(_ path: String, from layer: String = "") -> String? {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains(":"), !path.contains("\\"),
              !path.utf8.contains(0) else { return nil }
        var parts = Array(layer.split(separator: "/").dropLast())
        for part in path.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": guard !parts.isEmpty else { return nil }; parts.removeLast()
            default: parts.append(part)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    func read(_ path: String) -> Data? {
        guard let key = Self.resolve(path) else { return nil }
        if key == root { return initial }
        guard let folder else { return members[key] }
        guard let url = try? SceneAsset.resolve(key, root: folder) else { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    /// Only enumerate the directory of a UDIM pattern, never a whole project.
    func siblings(of path: String) -> [String] {
        guard let key = Self.resolve(path) else { return [] }
        let directory = key.split(separator: "/").dropLast().joined(separator: "/")
        if let folder {
            let url = directory.isEmpty ? folder : try? SceneAsset.resolve(directory, root: folder)
            guard let url, let files = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return [] }
            return files.map { directory.isEmpty ? $0 : directory + "/" + $0 }
        }
        return members.keys.filter { $0.split(separator: "/").dropLast().joined(separator: "/") == directory }
    }
}
