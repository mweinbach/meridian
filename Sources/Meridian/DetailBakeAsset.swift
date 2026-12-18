import Foundation

extension DetailBakeMap {
    /// The maps `put` with a material name reads: base colour, tangent normal and packed ORM.
    public static let materialSet: [DetailBakeMap] = [.color, .normal, .orm]

    /// Maps that may be written as 32-bit float OpenEXR instead of PNG.
    public static let floatMaps: Set<DetailBakeMap> = [.height, .normal, .objectNormal, .bentNormal, .position, .emission]

    /// The project asset kind the map registers as: colour maps decode from
    /// sRGB, the rest stay linear.
    public var assetKind: String {
        switch self {
        case .color, .id, .emission: "texture"
        case .normal, .objectNormal, .bentNormal, .position: "normal"
        case .height: "height"
        default: "orm"
        }
    }
}

/// How the files of a bake are written: PNG depth for the non-colour maps,
/// and which maps go to OpenEXR. Height is never below 16 bits.
public struct DetailBakeFiles: Sendable, Equatable {
    public var bits = 8
    public var exr: Set<DetailBakeMap> = []

    public init(bits: Int = 8, exr: Set<DetailBakeMap> = []) {
        self.bits = bits
        self.exr = exr
    }

    public func validate(_ maps: [DetailBakeMap]) throws {
        guard bits == 8 || bits == 16 else { throw ModelingError("bits must be 8 or 16, not \(bits)") }
        for map in exr.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard DetailBakeMap.floatMaps.contains(map) else {
                throw ModelingError("Only height, normal, objectNormal, bentNormal, position and emission can be written as EXR, not \(map.rawValue)")
            }
            guard maps.contains(map) else { throw ModelingError("exr lists \(map.rawValue), which the bake does not make") }
        }
    }

    /// The file name of one map in the bake's folder.
    public func file(_ map: DetailBakeMap) -> String { map.rawValue + (exr.contains(map) ? ".exr" : ".png") }

    func data(_ result: DetailBakeResult, _ map: DetailBakeMap) throws -> Data {
        if exr.contains(map) { return try result.exr(map) }
        return try result.png(map, bits: map == .height ? 16 : (map.isColor ? 8 : bits))
    }
}

/// The models a bake reads, gathered from a scene so the bake itself can
/// run on another thread.
public struct DetailBakeInput: Sendable {
    public let high: [DetailBakePart]
    public let low: [DetailBakePart]
    public let cage: [Mesh]?

    public init(high: [DetailBakePart], low: [DetailBakePart], cage: [Mesh]? = nil) {
        self.high = high
        self.low = low
        self.cage = cage
    }
}

extension DetailBake {
    public static func bake(_ input: DetailBakeInput, options: DetailBakeOptions, progress: Progress? = nil) throws -> DetailBakeResult {
        try bake(high: input.high, low: input.low, options: options, cage: input.cage, progress: progress)
    }

    public static func cage(_ input: DetailBakeInput, options: DetailBakeOptions) throws -> [Mesh] {
        try cage(high: input.high, low: input.low, options: options, cage: input.cage)
    }

    public static func estimate(_ input: DetailBakeInput, options: DetailBakeOptions) throws -> Estimate {
        try estimate(high: input.high, low: input.low, options: options)
    }
}

/// What a bake registered: one asset per map under `<name>/<map>`.
public struct DetailBakeOutput: Sendable {
    public let name: String
    public let folder: String
    public let assets: [String: SceneAsset]
}

extension Game {
    /// The parts of a mesh, shape or model asset as bake input, each model part
    /// named by its material so `match: "name"` can pair them.
    public func detailBakeParts(_ key: String) throws -> [DetailBakePart] {
        if let model = model(key) {
            return model.parts.map { DetailBakePart(mesh: $0.mesh, material: $0.material, name: $0.materialName) }
        }
        guard let mesh = mesh(key) else { throw ModelingError("No mesh, shape or model named \(key)") }
        return [DetailBakePart(mesh: mesh)]
    }

    /// The parts a bake reads from the assets named `high` and `low`, each
    /// at rest in its own model space. `cage`, when given, names a mesh or
    /// model with the low model's vertices pushed outward.
    public func detailBakeInput(high: [String], low: String, cage: String? = nil) throws -> DetailBakeInput {
        guard !high.isEmpty else { throw ModelingError("Name at least one high model") }
        return DetailBakeInput(high: try high.flatMap { try detailBakeParts($0) }, low: try detailBakeParts(low),
                               cage: try cage.map { try detailBakeParts($0).map(\.mesh) })
    }

    /// Bake from the assets named `high` onto the asset named `low`.
    public func bakeDetail(high: [String], low: String, cage: String? = nil, options: DetailBakeOptions,
                           progress: DetailBake.Progress? = nil) throws -> DetailBakeResult {
        try DetailBake.bake(detailBakeInput(high: high, low: low, cage: cage), options: options, progress: progress)
    }

    /// Check that every map of a bake can register under `<name>/<map>`, before anything is written.
    public func checkDetailBake(name: String, maps: [DetailBakeMap], folder: String, files: DetailBakeFiles, assetRoot: URL) throws {
        guard !name.isEmpty, !name.contains("/") else { throw ModelingError("Give the bake a name without a slash") }
        for map in DetailBakeMap.materialSet where !maps.contains(map) {
            throw ModelingError("A bake registered as a material set needs the \(map.rawValue) map")
        }
        try files.validate(maps)
        for map in maps {
            let key = name + "/" + map.rawValue
            if mesh(key) != nil || model(key) != nil { throw ModelingError("\(key) already names a mesh or model") }
            if let existing = meridianAssets[key], existing.kind != map.assetKind {
                throw ModelingError("\(key) is already a \(existing.kind) asset, not \(map.assetKind)")
            }
            let path = folder + "/" + files.file(map)
            _ = try SceneAsset.resolve(path, root: assetRoot)
            if meridianAssets.contains(where: { $0.key != key && $0.value.path == path }) {
                throw ModelingError("\(path) is used by another project asset")
            }
        }
    }

    /// Write the maps of a finished bake through `publish`, which receives
    /// each project-relative path with its bytes and must put them on disk,
    /// then register them as `<name>/<map>` so `put` with `material: name`
    /// uses the set. Nothing registers if any file fails to write.
    package func registerDetailBake(_ result: DetailBakeResult, name: String, folder: String, files: DetailBakeFiles,
                                    assetRoot: URL, publish: ([String: Data]) throws -> Void) throws -> DetailBakeOutput {
        let maps = DetailBakeMap.allCases.filter { result.maps.contains($0) }
        try checkDetailBake(name: name, maps: maps, folder: folder, files: files, assetRoot: assetRoot)
        var outputs: [String: Data] = [:], assets: [String: SceneAsset] = [:]
        for map in maps {
            let path = folder + "/" + files.file(map)
            outputs[path] = try files.data(result, map)
            assets[name + "/" + map.rawValue] = SceneAsset(kind: map.assetKind, path: path)
        }
        // The record leaves out timings, so the same bake writes the same bytes.
        var record = result.report
        record.seconds = DetailBakeReport.Seconds()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        outputs[folder + "/bake.json"] = try encoder.encode(record)
        try publish(outputs)
        for key in assets.keys.sorted() { try register(assets[key]!, as: key, assetRoot: assetRoot) }
        return DetailBakeOutput(name: name, folder: folder, assets: assets)
    }
}

extension Entity {
    /// Draw with the texture set registered as `<name>/color`, `/normal`,
    /// `/orm` and, when `emission`, `/emission`. The factors go to one so the
    /// maps alone decide the look.
    public mutating func useTextureSet(_ name: String, emission: Bool) {
        texture = name + "/color"
        normalMap = name + "/normal"
        orm = name + "/orm"
        emissionMap = emission ? name + "/emission" : nil
        roughness = 1
        metallic = 1
        color = V3(repeating: 1)
    }
}
