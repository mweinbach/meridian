import Foundation
import Meridian

struct ProjectOverview: Encodable {
    struct TreeNode: Encodable {
        let id, mesh: String
        let parent: String?
        let hidden: Bool?
    }
    struct Sequence: Encodable {
        let name: String
        let seconds: Double
        let cameraKeys, cues: Int
    }
    struct Work: Encodable {
        let ready, claimed, submitted: [String]
        let merged: Int
    }
    let projectPath: String?
    let manifest: GameProject.Manifest?
    let activeScene: String?
    let unsavedChanges, sceneChangedOnDisk, settingsChangedOnDisk: Bool
    let availableProjects: [String]
    let work: Work?
    let tick, entityCount, assetCount, lightCount, triggerCount: Int
    let camera: Camera
    let physics: WorldPhysics
    let physicalMaterials: [String]
    let usesRecordedAudio: Bool
    let avatar: PlayerAvatar?
    let skyLight: SkyLight?
    let environmentPresets: [String]
    let currentPreset: String?
    let weather: Weather?
    let mission: MissionStatus?
    let playback: CutsceneStatus?
    let sequences: [Sequence]
    let hierarchy: [TreeNode]
    let assets: [String: SceneAsset]
    let materials: [String]
    let missingFiles: [String]
    let shapes: [String]
    let lastFrame: FrameMetrics?
}

struct ProjectFileList: Encodable {
    struct File: Encodable {
        let path: String
        let bytes: Int
        let registeredAs: [String]
    }
    let total, offset: Int
    let nextOffset: Int?
    let files: [File]
}

struct AssetReport: Encodable {
    struct Level: Encodable {
        let vertices, triangles: Int
        let error: Float
    }
    struct Part: Encodable {
        let index, vertices, triangles: Int
        let material: String?
        let surface: String
        let maps: [String]
        let levels: [Level]
    }
    let name: String
    let asset: SceneAsset?
    let shape: ShapeRecipe?
    let entities: [String]
    let parts: [Part]?
    let clips: [String: Float]?
    let joints: [String]?
    let pixels: [Int]?
    let pixelFormat: String?
    let mipLevels, pixelBytes: Int?
    let averageRadiance: V3?
    let guides: Int?
    let sampleRate: Int?
    let video: VideoInfo?
    let seconds: Double?
    let dependencies: [String]
}

extension AgentSession {
    private func relative(_ url: URL, to base: URL) -> String {
        url.path == base.path ? "." : String(url.path.dropFirst(base.path.count + 1))
    }

    /// Discover manifests near the workspace root. Large project inventories
    /// are paginated separately and never require scanning unrelated packages.
    private func nearbyProjects() -> [String] {
        let manager = FileManager.default
        guard let scan = manager.enumerator(at: workspace, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var names: [String] = []
        for case let url as URL in scan {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true else { scan.skipDescendants(); continue }
            if values.isDirectory == true {
                if scan.level >= 4 || ["node_modules", "dist", "DerivedData"].contains(url.lastPathComponent) {
                    scan.skipDescendants()
                }
            } else if url.lastPathComponent == GameProject.filename {
                names.append(relative(url.deletingLastPathComponent(), to: workspace))
            }
        }
        return names.sorted()
    }

    func projectOverview() throws -> ProjectOverview {
        let keys = game.entities.keys.sorted()
        let shots = game.cutscenes.keys.sorted().compactMap { name -> ProjectOverview.Sequence? in
            guard let shot = game.cutscenes[name] else { return nil }
            return ProjectOverview.Sequence(name: name, seconds: Double(shot.duration) / 60,
                                            cameraKeys: shot.cameras.count, cues: shot.cues?.count ?? 0)
        }
        var missing = [String]()
        for asset in game.meridianAssets.values {
            let url = try? SceneAsset.resolve(asset.path, root: root)
            if url.map({ FileManager.default.fileExists(atPath: $0.path) }) != true { missing.append(asset.path) }
        }
        let projectURL = link?.project.root
        let dirty = try link.map { try game.save() != $0.saved } ?? false
        let different = link.map { (try? GameProject(opening: $0.project.root).manifest) != $0.project.manifest } ?? false
        var work: ProjectOverview.Work?
        if let link, let board = try? WorkStore(project: link.project, scene: link.scene).read(),
           !board.tasks.isEmpty {
            let tasks = board.tasks.filter { $0.scene == link.scene }
            work = try ProjectOverview.Work(ready: board.view(scene: link.scene).ready,
                claimed: tasks.filter { $0.status == .claimed && !$0.expired }.map(\.task),
                submitted: tasks.filter { $0.status == .submitted }.map(\.task),
                merged: tasks.filter { $0.status == .merged }.count)
        }
        return try ProjectOverview(projectPath: projectURL.map { relative($0, to: workspace) },
            manifest: link?.project.manifest, activeScene: link?.scene, unsavedChanges: dirty,
            sceneChangedOnDisk: link?.changedOnDisk() ?? false, settingsChangedOnDisk: different,
            availableProjects: link == nil ? nearbyProjects() : [], work: work,
            tick: game.tick, entityCount: keys.count, assetCount: game.meridianAssets.count,
            lightCount: game.environment.lights.count + game.entities.values.filter { $0.light != nil }.count,
            triggerCount: game.triggers.count, camera: game.viewCamera, physics: game.physics,
            physicalMaterials: game.physicalMaterials.keys.sorted(), usesRecordedAudio: game.usesRecordedAudio,
            avatar: game.avatar, skyLight: game.currentEnvironment.skyLight,
            environmentPresets: game.environmentPresets.keys.sorted(), currentPreset: game.currentPreset,
            weather: game.currentEnvironment.weather,
            mission: game.missionStatus, playback: game.cutsceneStatus, sequences: shots,
            hierarchy: keys.prefix(128).map { id in
                let item = game.entities[id]!
                return ProjectOverview.TreeNode(id: id, mesh: item.mesh, parent: item.parent, hidden: item.hidden)
            }, assets: game.meridianAssets, materials: materialNames, missingFiles: missing.sorted(),
            shapes: game.shapes.keys.sorted(), lastFrame: frame)
    }

    private var materialNames: [String] {
        let assets = game.meridianAssets
        return assets.keys.compactMap { key -> String? in
            guard key.hasSuffix("/color"), assets[key]?.kind == "texture" else { return nil }
            let name = String(key.dropLast(6))
            guard assets[name + "/normal"]?.kind == "normal", assets[name + "/orm"]?.kind == "orm" else { return nil }
            return name
        }.sorted()
    }

    func projectFiles(_ a: Arguments) throws -> ProjectFileList {
        let project = try project()
        let offset = try a.integer("offset", default: 0), limit = try a.integer("limit", default: 80)
        let query = try a.string("query", default: "")
        guard offset >= 0, (1...500).contains(limit) else { throw Fault("Expected offset >= 0 and limit in 1...500") }
        let directory: URL
        if let name = try a.optionalString("folder") {
            guard let folder = project.manifest.folders[name] else { throw Fault("Unknown folder \(name)") }
            directory = try project.resolve(folder)
        } else { directory = root }
        let attributes: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let scan = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(attributes),
                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants])
        let byPath = Dictionary(grouping: game.meridianAssets.keys, by: { game.meridianAssets[$0]!.path })
        var matches: [ProjectFileList.File] = []
        if let scan {
            for case let url as URL in scan {
                let properties = try url.resourceValues(forKeys: attributes)
                if properties.isSymbolicLink == true { scan.skipDescendants(); continue }
                guard properties.isRegularFile == true else { continue }
                let path = relative(url, to: project.root)
                if !query.isEmpty && !path.localizedCaseInsensitiveContains(query) { continue }
                matches.append(.init(path: path, bytes: properties.fileSize ?? 0, registeredAs: byPath[path]?.sorted() ?? []))
            }
        }
        matches.sort { $0.path < $1.path }
        let items = Array(matches.dropFirst(offset).prefix(limit))
        let next = offset + items.count
        return ProjectFileList(total: matches.count, offset: offset, nextOffset: next < matches.count ? next : nil, files: items)
    }

    func assetInfo(_ name: String) throws -> AssetReport {
        let asset = game.meridianAssets[name], shape = game.shapes[name]
        let probe = game.environmentProbe(name)
        let model = game.model(name), image = game.texture(name) ?? probe?.panorama, sound = game.sound(name)
        let texture = image?.levels.first
        let format = texture.map { level in
            switch level.storage {
            case .linear: "rgba32_float"
            case .rgba8(_, let sRGB): sRGB ? "rgba8_srgb" : "rgba8_unorm"
            case .gray16: "r16_unorm"
            case .tiled(let pages): pages.sRGB ? "rgba8_srgb" : "rgba8_unorm"
            }
        }
        let parts = model?.parts ?? game.mesh(name).map { [Model.Part(mesh: $0, material: Material())] }
        guard asset != nil || shape != nil || parts != nil else { throw Fault("No asset named \(name)", code: "notFound") }
        let users = game.entities.values.filter { source in
            let entity = game.appearance(of: source)
            let height = entity.visualMaterial.flatMap(game.visualMaterial(named:))?.height
            return [entity.mesh, entity.texture, entity.normalMap, entity.orm, entity.emissionMap, height, entity.audio?.clip,
             entity.retarget?.source, entity.vibration?.mesh].contains(name)
        }.map(\.id).sorted()
        let stats = parts?.enumerated().map { i, part in
            let m = part.material
            let maps = [m.albedo == nil ? nil : "color", m.normalMap == nil ? nil : "normal", m.orm == nil ? nil : "orm"]
            let levels = part.mesh.detailLevels.map {
                AssetReport.Level(vertices: $0.mesh.vertices.count, triangles: $0.mesh.indices.count / 3, error: $0.error)
            }
            return AssetReport.Part(index: i, vertices: part.mesh.vertices.count, triangles: part.mesh.indices.count / 3,
                                    material: part.materialName, surface: String(describing: m.kind),
                                    maps: maps.compactMap { $0 }, levels: levels)
        }
        var dependencies: [String] = []
        if let asset, asset.kind == "model" {
            let url = try SceneAsset.resolve(asset.path, root: root)
            dependencies = try SceneAsset.dependencies(of: url).map {
                relative(url.deletingLastPathComponent().appendingPathComponent($0), to: root)
            }
        }
        return AssetReport(name: name, asset: asset, shape: shape, entities: users, parts: stats,
                           clips: model?.animationDurations, joints: model?.jointNames,
                           pixels: texture.map { [$0.width, $0.height] }, pixelFormat: format,
                           mipLevels: image?.levels.count, pixelBytes: image?.storageByteCount, averageRadiance: probe?.average,
                           guides: game.groom(name)?.guides.count, sampleRate: sound?.sampleRate,
                           video: game.videos[name], seconds: sound?.duration ?? game.videos[name].map { Double($0.ticks) / 60 },
                           dependencies: dependencies)
    }
}
