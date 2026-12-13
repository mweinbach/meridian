import Foundation

public struct USDExportOptions: Sendable, Equatable {
    /// Entity subtree to export; nil exports every entity.
    public var root: String?
    /// Simulated ticks after the current state. A sequence defaults to its full length.
    public var ticks: Int?
    /// Play this cutscene from its first tick on the private copy.
    public var sequence: String?
    /// Ticks between samples. Time codes stay in 60 Hz ticks from the first sample.
    public var stride = 1
    /// Time-sample the points of skinned, cloth, hair, liquid and fractured geometry.
    public var deforming = false
    public var camera = true
    public var lights = true
    /// Image aspect used for the camera apertures.
    public var aspect: Float = 16.0 / 9.0

    public init(root: String? = nil, ticks: Int? = nil, sequence: String? = nil, stride: Int = 1,
                deforming: Bool = false, camera: Bool = true, lights: Bool = true, aspect: Float = 16.0 / 9.0) {
        self.root = root
        self.ticks = ticks
        self.sequence = sequence
        self.stride = stride
        self.deforming = deforming
        self.camera = camera
        self.lights = lights
        self.aspect = aspect
    }

    public static let maximumTicks = 216_000
}

/// A root `.usda` layer plus the files it references by relative path.
public struct USDPackage: Sendable {
    public let layer: String
    public let files: [(path: String, data: Data)]
    public let samples: Int

    /// Write `name.usda` and its texture folder, or a single `.usdz` archive.
    public func write(to url: URL) throws {
        let fm = FileManager.default
        switch url.pathExtension.lowercased() {
        case "usdz":
            let base = url.deletingPathExtension().lastPathComponent
            let entries = [(name: USDNames.identifier(base) + ".usda", data: Data(layer.utf8))] + files.map { ($0.path, $0.data) }
            try USDZip.archive(entries).write(to: url, options: .atomic)
        case "usda":
            let folder = url.deletingLastPathComponent()
            for (path, data) in files {
                let target = folder.appendingPathComponent(path)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: .atomic)
            }
            try Data(layer.utf8).write(to: url, options: .atomic)
        default: throw ModelingError("Export to .usda or .usdz")
        }
    }
}

extension Game {
    /// Simulate on a fork and write the transform hierarchy, meshes, materials,
    /// camera and lights. The caller's scene, clock and caches are never touched.
    public func exportUSD(_ options: USDExportOptions = USDExportOptions(), textureFolder: String = "textures") throws -> USDPackage {
        guard (1...600).contains(options.stride), options.ticks.map({ (0...USDExportOptions.maximumTicks).contains($0) }) != false,
              (0.1...10).contains(options.aspect) else { throw ModelingError("Use stride 1...600, ticks 0...216000 and aspect 0.1...10") }
        if let root = options.root, entities[root] == nil { throw ModelingError("No entity named \(root)") }
        let copy = try fork()
        var total = options.ticks ?? 0
        if let name = options.sequence {
            guard let shot = copy.cutscenes[name] else { throw ModelingError("No sequence named \(name)") }
            try copy.playCutscene(name)
            total = min(options.ticks ?? shot.duration - 1, shot.duration - 1)
        }
        var stage = USDStageWriter(options: options, textureFolder: textureFolder, game: copy)
        var time = 0
        while true {
            try stage.capture(copy, time: time)
            if time >= total { break }
            let n = min(options.stride, total - time)
            copy.step(ticks: n)
            time += n
        }
        return try stage.finish(endTime: time)
    }

    /// Entities in parent-before-child order with siblings sorted by ID.
    func exportOrder(root: String?) -> [String] {
        if let root { return entities[root] == nil ? [] : subtree(root) }
        var children: [String: [String]] = [:], roots: [String] = []
        for (id, e) in entities {
            if let parent = e.parent, entities[parent] != nil { children[parent, default: []].append(id) } else { roots.append(id) }
        }
        var order = roots.sorted(), i = 0
        while i < order.count {
            order.append(contentsOf: (children[order[i]] ?? []).sorted())
            i += 1
        }
        return order
    }
}
