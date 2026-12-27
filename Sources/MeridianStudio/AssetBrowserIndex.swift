#if os(macOS)
import Foundation
import Meridian

enum AssetBrowserCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case all = "All"
    case models = "Models"
    case shapes = "Shapes"
    case materials = "Materials"
    case textureGraphs = "Texture Graphs"
    case textures = "Textures"
    case sculpts = "Sculpts"
    case grooms = "Grooms"
    case environments = "Environments"
    case poseClips = "Pose Clips"
    case audio = "Audio"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .models: "cube.transparent"
        case .shapes: "cube"
        case .materials: "circle.hexagongrid"
        case .textureGraphs: "point.3.connected.trianglepath.dotted"
        case .textures: "photo"
        case .sculpts: "scribble.variable"
        case .grooms: "wind"
        case .environments: "sun.horizon"
        case .poseClips: "figure.walk"
        case .audio: "waveform"
        }
    }

    var shortLabel: String {
        switch self {
        case .textureGraphs: "Graph"
        case .environments: "Env"
        case .poseClips: "Pose"
        case .materials: "Material"
        case .textures: "Texture"
        case .models: "Model"
        case .shapes: "Shape"
        case .sculpts: "Sculpt"
        case .grooms: "Groom"
        case .audio: "Audio"
        case .all: "All"
        }
    }

    var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

enum AssetBrowserSort: String, CaseIterable, Identifiable, Sendable {
    case name = "Name"
    case kind = "Kind"
    case usage = "Usage"

    var id: String { rawValue }
}

enum AssetBrowserLayout: String, CaseIterable, Sendable {
    case grid, list
}

struct AssetBrowserItem: Identifiable, Equatable, Sendable {
    enum Detail: Equatable, Sendable {
        case model(parts: Int, triangles: Int, isBuiltIn: Bool, isObj: Bool)
        case shape(kind: String, triangles: Int)
        case material(roughness: Float, metallic: Float, shading: String)
        case textureGraph(nodes: Int, outputs: Int, bakedColorKey: String?)
        case texture(width: Int, height: Int, role: String)
        case sculpt(triangles: Int, vertices: Int)
        case groom(guides: Int)
        case environment(isPreset: Bool, active: Bool, width: Int?, height: Int?)
        case poseClip(model: String, seconds: Double, joints: Int)
        case audio(seconds: Double, sampleRate: Int)
        case diskFile(importKind: String, bytes: Int64)
    }

    let id: String
    let name: String
    let category: AssetBrowserCategory
    let subtitle: String
    let usageCount: Int
    let fileURL: URL?
    let isRegistered: Bool
    let detail: Detail
}

/// Live index of scene assets and project-folder files for the Studio Asset Browser.
enum AssetBrowserIndex {
    static func items(in game: Game, root: URL?) -> [AssetBrowserItem] {
        var meshUsage: [String: Int] = [:]
        var materialUsage: [String: Int] = [:]
        var textureUsage: [String: Int] = [:]
        var clipUsage: [String: Int] = [:]
        var audioUsage: [String: Int] = [:]
        var envUsage: [String: Int] = [:]
        var shapeRefUsage: [String: Int] = [:]

        for entity in game.entities.values {
            meshUsage[entity.mesh, default: 0] += 1
            if let source = entity.retarget?.source { meshUsage[source, default: 0] += 1 }
            if let clip = entity.retarget?.clip { clipUsage[clip, default: 0] += 1 }
            if let anim = entity.animation { clipUsage[anim, default: 0] += 1 }
            for key in entity.clips ?? [] {
                if let clip = key.clip { clipUsage[clip, default: 0] += 1 }
            }
            if let mat = entity.visualMaterial { materialUsage[mat, default: 0] += 1 }
            if let t = entity.texture { textureUsage[t, default: 0] += 1 }
            if let t = entity.normalMap { textureUsage[t, default: 0] += 1 }
            if let t = entity.orm { textureUsage[t, default: 0] += 1 }
            if let t = entity.emissionMap { textureUsage[t, default: 0] += 1 }
            if let clip = entity.audio?.clip { audioUsage[clip, default: 0] += 1 }
        }
        for look in game.visualMaterials.values {
            if let t = look.texture { textureUsage[t, default: 0] += 1 }
            if let t = look.normalMap { textureUsage[t, default: 0] += 1 }
            if let t = look.orm { textureUsage[t, default: 0] += 1 }
            if let t = look.height { textureUsage[t, default: 0] += 1 }
            if let t = look.emissionMap { textureUsage[t, default: 0] += 1 }
        }
        for shot in game.cutscenes.values {
            for keys in shot.clips?.values ?? [:].values {
                for key in keys {
                    if let clip = key.clip { clipUsage[clip, default: 0] += 1 }
                }
            }
        }
        for bank in game.footstepSounds.values {
            for key in bank { audioUsage[key, default: 0] += 1 }
        }
        for edit in game.edits.values {
            for overlay in edit.overlays ?? [] where overlay.kind == .image {
                if let texture = overlay.texture { textureUsage[texture, default: 0] += 1 }
            }
            for track in edit.audioTracks ?? [] {
                audioUsage[track.audio, default: 0] += 1
            }
        }
        if let map = game.environment.skyLight?.map { envUsage[map, default: 0] += 1 }
        for preset in game.environmentPresets.values {
            if let map = preset.skyLight?.map { envUsage[map, default: 0] += 1 }
        }
        for key in game.shapes.keys {
            for dep in game.shapeDependants(of: key) where dep != key {
                shapeRefUsage[key, default: 0] += 1
            }
        }

        func resolvedURL(for key: String) -> URL? {
            guard let root, let asset = game.meridianAssets[key] else { return nil }
            return try? SceneAsset.resolve(asset.path, root: root)
        }

        var registeredURLs = Set<URL>()
        for key in game.meridianAssets.keys {
            if let url = resolvedURL(for: key) { registeredURLs.insert(url.standardizedFileURL) }
        }

        var result = [AssetBrowserItem]()
        let shapeKeys = Set(game.shapes.keys)
        let sculptKeys = Set(game.sculpts.keys)
        let groomKeys = Set(game.groomNames)
        let modelKeys = Set(game.modelNames)

        // 1. Models (glTF/GLB + rigged + OBJ meshes + built-in cube/sphere).
        for key in game.modelNames {
            guard let model = game.model(key) else { continue }
            let tris = model.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }
            let parts = model.parts.count
            let subtitle = "\(formatCount(tris)) tris · \(parts) part\(parts == 1 ? "" : "s")"
            result.append(AssetBrowserItem(
                id: "model:\(key)", name: key, category: .models, subtitle: subtitle,
                usageCount: meshUsage[key] ?? 0, fileURL: resolvedURL(for: key),
                isRegistered: true,
                detail: .model(parts: parts, triangles: tris, isBuiltIn: false, isObj: false)
            ))
        }
        for key in game.meshNames where !modelKeys.contains(key) && !shapeKeys.contains(key) && !sculptKeys.contains(key) && !groomKeys.contains(key) {
            guard let mesh = game.mesh(key) else { continue }
            let tris = mesh.indices.count / 3
            let builtIn = game.meridianAssets[key] == nil && (key == "cube" || key == "sphere")
            let isObj = game.meridianAssets[key]?.kind == "mesh"
            let tag = builtIn ? "built-in" : (isObj ? "mesh" : "runtime")
            result.append(AssetBrowserItem(
                id: "mesh:\(key)", name: key, category: .models,
                subtitle: "\(formatCount(tris)) tris · \(tag)",
                usageCount: meshUsage[key] ?? 0, fileURL: resolvedURL(for: key),
                isRegistered: true,
                detail: .model(parts: 1, triangles: tris, isBuiltIn: builtIn, isObj: isObj)
            ))
        }

        // 2. Shapes.
        for key in game.shapes.keys.sorted() {
            guard let recipe = game.shapes[key] else { continue }
            let tris = game.geometryStorage(key)?.drawnTriangles ?? (game.mesh(key)?.indices.count ?? 0) / 3
            let usage = (meshUsage[key] ?? 0) + (shapeRefUsage[key] ?? 0)
            result.append(AssetBrowserItem(
                id: "shape:\(key)", name: key, category: .shapes,
                subtitle: "\(recipe.kind) · \(formatCount(tris)) tris",
                usageCount: usage, fileURL: nil, isRegistered: true,
                detail: .shape(kind: recipe.kind, triangles: tris)
            ))
        }

        // 3. Materials.
        for key in game.visualMaterials.keys.sorted() {
            guard let look = game.visualMaterials[key] else { continue }
            let shading = look.shading.map { String(describing: $0) } ?? "standard"
            let roughText = String(format: "r%.2f", look.roughness)
            let suffix = look.metallic > 0.5 ? " · metal" : (look.shading != nil ? " · \(shading)" : "")
            result.append(AssetBrowserItem(
                id: "material:\(key)", name: key, category: .materials,
                subtitle: roughText + suffix,
                usageCount: materialUsage[key] ?? 0, fileURL: nil, isRegistered: true,
                detail: .material(roughness: look.roughness, metallic: look.metallic, shading: shading)
            ))
        }

        // 4. Texture Graphs on disk.
        if let root {
            for name in TextureGraphEditorState.listGraphs(in: root) {
                let loaded = try? TextureGraphEditorState.load(named: name, in: root)
                let nodes = loaded?.graph.nodes.count ?? 0
                let outputs = loaded?.graph.outputs.count ?? 0
                let bakedKey = game.texture("\(name)/color") != nil ? "\(name)/color" : nil
                let prefix = name + "/"
                let usage = textureUsage.reduce(0) { $1.key.hasPrefix(prefix) ? $0 + $1.value : $0 }
                let subtitle = "\(nodes) nodes · \(outputs) map\(outputs == 1 ? "" : "s")" + (bakedKey != nil ? " · baked" : "")
                if let url = loaded?.url { registeredURLs.insert(url.standardizedFileURL) }
                result.append(AssetBrowserItem(
                    id: "graph:\(name)", name: name, category: .textureGraphs,
                    subtitle: subtitle, usageCount: usage, fileURL: loaded?.url,
                    isRegistered: true,
                    detail: .textureGraph(nodes: nodes, outputs: outputs, bakedColorKey: bakedKey)
                ))
            }
        }

        // 5. Textures.
        for key in game.textureNames {
            guard let tex = game.texture(key), let level = tex.levels.first else { continue }
            let role = game.meridianAssets[key]?.kind ?? "texture"
            let roleLabel = role == "texture" ? "color" : role
            result.append(AssetBrowserItem(
                id: "texture:\(key)", name: key, category: .textures,
                subtitle: "\(level.width)×\(level.height) · \(roleLabel)",
                usageCount: textureUsage[key] ?? 0, fileURL: resolvedURL(for: key),
                isRegistered: true,
                detail: .texture(width: level.width, height: level.height, role: roleLabel)
            ))
        }

        // 6. Sculpts.
        for key in game.sculpts.keys.sorted() {
            guard let sculpt = game.sculpt(key) else { continue }
            result.append(AssetBrowserItem(
                id: "sculpt:\(key)", name: key, category: .sculpts,
                subtitle: "\(formatCount(sculpt.triangleCount)) tris",
                usageCount: meshUsage[key] ?? 0, fileURL: resolvedURL(for: key),
                isRegistered: true,
                detail: .sculpt(triangles: sculpt.triangleCount, vertices: sculpt.vertexCount)
            ))
        }

        // 7. Grooms.
        for key in game.groomNames {
            guard let groom = game.groom(key) else { continue }
            result.append(AssetBrowserItem(
                id: "groom:\(key)", name: key, category: .grooms,
                subtitle: "\(formatCount(groom.guides.count)) guides",
                usageCount: meshUsage[key] ?? 0, fileURL: resolvedURL(for: key),
                isRegistered: true,
                detail: .groom(guides: groom.guides.count)
            ))
        }

        // 8. Environments (HDR probes + presets).
        for key in game.environmentProbeNames {
            let level = game.environmentProbe(key)?.panorama.levels.first
            let subtitle = level.map { "\($0.width)×\($0.height) · HDR" } ?? "HDR probe"
            let active = game.environment.skyLight?.map == key
            result.append(AssetBrowserItem(
                id: "env-probe:\(key)", name: key, category: .environments,
                subtitle: subtitle, usageCount: envUsage[key] ?? 0, fileURL: resolvedURL(for: key),
                isRegistered: true,
                detail: .environment(isPreset: false, active: active, width: level?.width, height: level?.height)
            ))
        }
        let activePreset = game.currentPreset
        for key in game.environmentPresets.keys.sorted() {
            let active = activePreset == key
            result.append(AssetBrowserItem(
                id: "env-preset:\(key)", name: key, category: .environments,
                subtitle: active ? "Active preset" : "Preset",
                usageCount: active ? 1 : 0, fileURL: nil, isRegistered: true,
                detail: .environment(isPreset: true, active: active, width: nil, height: nil)
            ))
        }

        // 9. Pose Clips.
        for key in game.poseClips.keys.sorted() {
            guard let clip = game.poseClips[key] else { continue }
            let subtitle = String(format: "%.1fs · %d joints", clip.seconds, clip.joints.count)
            result.append(AssetBrowserItem(
                id: "pose:\(key)", name: key, category: .poseClips,
                subtitle: subtitle, usageCount: clipUsage[key] ?? 0, fileURL: nil,
                isRegistered: true,
                detail: .poseClip(model: clip.model, seconds: clip.seconds, joints: clip.joints.count)
            ))
        }

        // 10. Audio.
        for key in game.soundNames {
            guard let clip = game.sound(key) else { continue }
            let khz = clip.sampleRate / 1000
            let subtitle = String(format: "%.1fs · %d kHz", clip.duration, khz)
            result.append(AssetBrowserItem(
                id: "audio:\(key)", name: key, category: .audio,
                subtitle: subtitle, usageCount: audioUsage[key] ?? 0, fileURL: resolvedURL(for: key),
                isRegistered: true,
                detail: .audio(seconds: clip.duration, sampleRate: clip.sampleRate)
            ))
        }

        // 11. Unregistered project-folder files on disk (if present).
        if let root {
            result.append(contentsOf: scanProjectFiles(in: root, excluding: registeredURLs))
        }

        return result
    }

    static func filter(_ items: [AssetBrowserItem], category: AssetBrowserCategory,
                       query: String, sort: AssetBrowserSort) -> [AssetBrowserItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = items.filter { item in
            if category != .all && item.category != category { return false }
            if !trimmed.isEmpty {
                return item.name.localizedCaseInsensitiveContains(trimmed)
                    || item.subtitle.localizedCaseInsensitiveContains(trimmed)
                    || item.category.rawValue.localizedCaseInsensitiveContains(trimmed)
            }
            return true
        }
        return matching.sorted { a, b in
            switch sort {
            case .name:
                let cmp = a.name.localizedStandardCompare(b.name)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return a.category.order < b.category.order
            case .kind:
                if a.category.order != b.category.order { return a.category.order < b.category.order }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .usage:
                if a.usageCount != b.usageCount { return a.usageCount > b.usageCount }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }

    static func counts(for items: [AssetBrowserItem]) -> [AssetBrowserCategory: Int] {
        var map: [AssetBrowserCategory: Int] = [.all: items.count]
        for item in items { map[item.category, default: 0] += 1 }
        return map
    }

    static func formatCount(_ count: Int) -> String {
        if count >= 1_000_000 { return String(format: "%.1fM", Double(count) / 1_000_000) }
        if count >= 1_000 { return String(format: "%.1fk", Double(count) / 1_000) }
        return "\(count)"
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        if bytes >= 1_048_576 { return String(format: "%.1f MB", Double(bytes) / 1_048_576) }
        if bytes >= 1_024 { return "\(bytes / 1_024) KB" }
        return "\(bytes) B"
    }

    private static func scanProjectFiles(in root: URL, excluding registered: Set<URL>) -> [AssetBrowserItem] {
        let project = try? GameProject(opening: root)
        let folders: [(role: String, fallback: String, category: AssetBrowserCategory, importKind: String, extensions: Set<String>)] = [
            ("@models", "Models", .models, "mesh", ["obj", "glb", "gltf"]),
            ("@textures", "Textures", .textures, "texture", ["png", "ppm", "exr"]),
            ("@audio", "Audio", .audio, "audio", ["wav"]),
            ("@environments", "Environments", .environments, "environment", ["hdr", "exr"])
        ]
        let fm = FileManager.default
        var found = [AssetBrowserItem]()
        let limit = 400
        for entry in folders {
            let relative = (try? project?.manifest.expand(entry.role)) ?? entry.fallback
            guard let dir = try? SceneAsset.resolve(relative, root: root),
                  let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                                 options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in enumerator {
                if found.count >= limit { return found }
                let fileName = url.lastPathComponent
                if fileName == "material.json" || fileName.hasSuffix(".layout.json") { continue }
                let ext = url.pathExtension.lowercased()
                guard entry.extensions.contains(ext) else { continue }
                let std = url.standardizedFileURL
                if registered.contains(std) { continue }
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values?.isRegularFile == true else { continue }
                let bytes = Int64(values?.fileSize ?? 0)
                let label = url.deletingPathExtension().lastPathComponent
                found.append(AssetBrowserItem(
                    id: "disk:\(entry.role):\(std.path)",
                    name: label,
                    category: entry.category,
                    subtitle: "Disk · \(ext.uppercased()) · \(formatBytes(bytes))",
                    usageCount: 0,
                    fileURL: std,
                    isRegistered: false,
                    detail: .diskFile(importKind: entry.importKind, bytes: bytes)
                ))
            }
        }
        return found
    }
}
#endif
