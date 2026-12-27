import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Stable hashes for the queue and the frame store. Never materialize a second
/// copy of an entire EXR, texture, or simulation cache just to hash it.
package enum RenderDigest {
    package static func of(_ data: Data) -> String {
        #if canImport(CryptoKit)
        return CryptoKit.SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        var hash = SHA256Digest()
        for offset in stride(from: 0, to: data.count, by: 1 << 20) {
            hash.update(data[offset..<min(offset + (1 << 20), data.count)])
        }
        return hash.finish()
        #endif
    }

    static func file(_ url: URL) throws -> String {
        try of(Data(contentsOf: url, options: .mappedIfSafe))
    }
}

extension Game {
    /// Render starts can be live, unsaved documents, or already advanced to a
    /// shot. Include active smoke, which a normal document save omits.
    package func renderSnapshot() throws -> Data {
        guard smokeVolumeCount > 0 else { return try save() }
        var state = try snapshot(startingWith: playback)
        state.smokeStates = encodedSmokeStates()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(state)
    }

    package func restoreRenderSnapshot(_ data: Data, root: URL, overlay: URL?) throws {
        let state = try JSONDecoder().decode(Snapshot.self, from: data)
        try restore(state, root: root, overlay: overlay)
        if let smoke = state.smokeStates { restoreCachedSmokeStates(smoke) }
    }

    /// Scene JSON names files by relative path. Bind the render to their
    /// content, including glTF sidecars, in-memory edits and compositor inputs.
    package func renderAssetKey(_ plan: RenderJobPlan, base: URL) throws -> String {
        let root = Compositor.jobAssetRoot(scene: plan.item.scene, base: base)
        var hash = SHA256Digest()
        for (key, asset) in meridianAssets.sorted(by: { $0.key < $1.key }) {
            try Task.checkCancellation()
            hash.update(key)
            if let sculpt = sculptFileKey(key) {
                hash.update(sculpt)
                continue
            }
            let file = try SceneAsset.resolve(asset.path, root: assets.fileRoots[key] ?? root)
            if let movie = assets.videos[key] {
                // Reject offline/changed sources even on a resumed job. Frames
                // from the old 8-bit image generator need a different key.
                let original = try movie.file(forPreview: false, key: key)
                let identity = try VideoStamp.digest(original.url)
                if let link = asset.videoLink, link.sourceSHA256 != identity {
                    throw TrackError("Movie '\(key)' changed since it was linked. Restore or relink the original before rendering.")
                }
                hash.update("scene-linear-movie-v1")
                hash.update(identity)
            } else { hash.update(try RenderDigest.file(file)) }
            for path in try SceneAsset.dependencies(of: file) {
                hash.update(path)
                hash.update(try RenderDigest.file(SceneAsset.resolve(path, root: file.deletingLastPathComponent())))
            }
        }

        // A live Game may have buffers registered without a SceneAsset, or a
        // previously loaded mesh or texture whose on-disk source has changed.
        var live = StackDigest()
        for (key, mesh) in assets.meshes.sorted(by: { $0.key < $1.key }) {
            hash.update(key)
            live.mix(StackDigest(mesh))
        }
        for (key, texture) in assets.textures.sorted(by: { $0.key < $1.key }) {
            hash.update(key)
            live.mix(StackDigest(texture))
        }
        for (key, model) in assets.models.sorted(by: { $0.key < $1.key }) {
            hash.update(key)
            for part in model.parts {
                live.mix(StackDigest(part.mesh))
                let m = part.material
                live.mix(m.color)
                live.mix(m.emission)
                live.mix(m.metallic)
                live.mix(m.roughness)
                live.mix(m.kind.rawValue)
                live.mix(m.alphaCutoff)
                for map in [m.albedo, m.normalMap, m.orm, m.emissionMap, m.clearcoatMap, m.sheenMap, m.transmissionMap, m.opacityMap] {
                    if let map { live.mix(StackDigest(map)) } else { live.mix(0) }
                }
            }
        }
        hash.update(values: [live.a, live.b])

        var grades = [CompositeStack?]()
        if RenderEdit.handles(plan) {
            let edit = try RenderEdit.edit(for: plan, in: self)
            grades.append(Compositor.activeEditGrade(item: plan.item.grade, edit: edit.grade))
            for clip in edit.pictureClips {
                let sequence = cutscenes[clip.sequence]
                let shot = clip.shot.flatMap { sequence?.shot(named: $0) }
                let env = clip.video == nil ? (shot?.base(environment, presets: environmentPresets) ?? environment) : nil
                grades.append(Compositor.activeClipGrade(item: plan.item.grade, clip: clip.grade,
                                                         shot: shot?.grade, environment: env?.grade))
                if clip.shot == nil, clip.grade == nil, plan.item.grade == nil {
                    for take in sequence?.shots ?? [] {
                        grades.append(take.base(environment, presets: environmentPresets)?.grade)
                    }
                }
            }
        } else {
            let shot = plan.item.sequence.flatMap { cutscenes[$0] }.flatMap { cut in
                plan.item.shot.flatMap { cut.shot(named: $0) }
            }
            let env = shot?.base(environment, presets: environmentPresets) ?? currentEnvironment
            grades.append(plan.grade(for: shot, environment: env))
        }
        var paths = Set<String>()
        for case let grade? in grades where grade.isEnabled {
            paths.formUnion(grade.lutPaths())
            if let graph = grade.graph {
                for node in graph.activeNodes where node.kind == .image {
                    if let path = node.path { paths.insert(path) }
                }
            }
        }
        for path in paths.sorted() {
            hash.update(path)
            let url = try SceneAsset.resolve(path, root: root)
            hash.update(try RenderDigest.file(url))
        }
        return hash.finish()
    }
}

extension RenderJobPlan {
    /// Include the validated job, independent of scheduling, resume policy and
    /// the subset requested on this machine. Bump the version for incompatible
    /// changes to rendering or output defaults.
    func renderKey(game: Game, base: URL, renderer: FrameRenderer, ticks: Int, edit: Edit?) throws -> String {
        var input = item
        input.name = nil
        input.frameRange = nil
        input.bake = nil
        input.overwrite = nil
        input.resume = nil
        input.passes = passes
        input.passFiles = passFiles
        input.width = settings.width
        input.height = settings.height
        input.scale = settings.scale
        input.exposure = settings.exposure
        input.fps = fps
        input.firstFrame = firstFrame
        if format == .exr || (passFiles && !passes.isEmpty) { input.compression = compression }
        input.shutter = shutter
        input.startTick = startTick
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var hash = SHA256Digest()
        // Older track renders used source-space masks and retained occluded passes.
        hash.update(edit?.videoTracks?.isEmpty == false ? "meridian-frame-v2" : "meridian-frame-v1")
        hash.update(try encoder.encode(input))
        hash.update(RenderDigest.of(try game.renderSnapshot()))
        hash.update(try game.renderAssetKey(self, base: base))
        hash.update(renderer.name)
        hash.update(transform.rawValue)
        hash.update(compression.rawValue)
        hash.update("\(renderer.indirect) \(renderer.samples ?? 0) \(renderer.bounces ?? 0) \(ticks) \(timed)")
        hash.update("\(renderer.traced != nil) \(renderer.renderWithPasses != nil)")
        if let edit { hash.update(try encoder.encode(edit)) }
        if item.cache != nil {
            let sequences = edit?.pictureClips.compactMap { $0.video == nil ? $0.sequence : nil }
                ?? [item.sequence].compactMap { $0 }
            for sequence in Set(sequences).sorted() {
                guard let url = cacheURL(base: base, sequence: sequence) else { continue }
                hash.update(sequence)
                if FileManager.default.fileExists(atPath: url.path) { hash.update(try RenderDigest.file(url)) }
            }
        }
        return hash.finish()
    }
}
