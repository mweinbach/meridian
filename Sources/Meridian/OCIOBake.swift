import Foundation

/// A single, offline-baked OpenColorIO input processor. The config and processor
/// names are provenance, never URLs or programs for Meridian to execute.
public struct OCIOBake: Codable, Equatable, Sendable {
    public static let capabilities = "OpenColorIO baked input · 2–65³ Iridas .cube · tetrahedral · scene-linear output. Live .ocio configs, shapers and display processors are unsupported."
    public let path: String
    public let config: String
    public let input: String
    public let output: String
    public let outputSpace: SceneColorSpace
    public let digest: String

    private init(path: String, config: String, input: String, output: String,
                 outputSpace: SceneColorSpace, digest: String) {
        self.path = path
        self.config = config
        self.input = input
        self.output = output
        self.outputSpace = outputSpace
        self.digest = digest
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        try c.rejectUnknown(["path", "config", "input", "output", "outputSpace", "digest"], context: "ocio")
        func label(_ key: String) throws -> String {
            guard let value = try c.decodeIfPresent(String.self, forKey: AnyCodingKey(key)) else {
                throw CompositeError("OpenColorIO: missing ocio.\(key). \(Self.capabilities)")
            }
            return value
        }
        guard let space = try SceneColorSpace(rawValue: label("outputSpace")) else {
            throw CompositeError("OpenColorIO: outputSpace must identify a supported scene-linear gamut.")
        }
        try self.init(path: label("path"), config: label("config"), input: label("input"),
                      output: label("output"), outputSpace: space, digest: label("digest"))
        try validate()
    }

    func validate() throws {
        for (key, value) in [("config", config), ("input", input), ("output", output)] {
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.count <= 256 else {
                throw CompositeError("OpenColorIO: missing or invalid \(key) name. Save the config ID/version and both processor space names.")
            }
        }
        try Self.checkPath(path)
        guard digest.utf8.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw CompositeError("OpenColorIO: expected the baked .cube digest from import (64 lowercase SHA-256 digits).")
        }
    }

    private static func checkPath(_ path: String) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.lowercased().hasSuffix(".cube"), !path.utf8.contains(0), !path.contains(":"),
              !path.contains("\\"), !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            throw CompositeError("OpenColorIO: expected a workspace-relative baked .cube at '\(path)'. \(capabilities)")
        }
    }

    /// Explicitly pin a processor at authoring time. Rendering can never repin it.
    public static func importing(_ path: String, root: URL, config: String, input: String,
                                 output: String, outputSpace: SceneColorSpace) throws -> OCIOBake {
        try checkPath(path)
        let lut = try load(path: path, config: config) { try Compositor.loadLUT($0, root: root) }
        let bake = OCIOBake(path: path, config: config, input: input, output: output,
                            outputSpace: outputSpace, digest: lut.digest)
        try bake.validate()
        return bake
    }

    private static func load(path: String, config: String, resolve: (String) throws -> CubeLUT) throws -> CubeLUT {
        do { return try resolve(path) }
        catch {
            throw CompositeError("OpenColorIO '\(config)' needs baked input '\(path)'. Restore the file or import a new bake. \(error.localizedDescription)")
        }
    }

    public func processor(resolve: (String) throws -> CubeLUT) throws -> CubeLUT {
        try validate()
        let lut = try Self.load(path: path, config: config, resolve: resolve)
        guard digest == lut.digest else {
            throw CompositeError("OpenColorIO '\(config)' bake '\(path)' changed. Expected \(digest), found \(lut.digest). Restore it or reimport explicitly.")
        }
        return lut
    }
}
