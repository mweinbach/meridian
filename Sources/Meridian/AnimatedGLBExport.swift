import Foundation

public extension Game {
    /// Repack a skinned model's source file as one GLB with its authored clips
    /// appended as glTF animations, for Blender and other tools. Meshes, skins,
    /// materials, imported clips and extensions are kept as written; images
    /// and external buffers are embedded. Clips are sampled at 60 Hz as
    /// absolute local TRS and morph weights with linear interpolation.
    func exportAnimatedModel(_ key: String, assetRoot: URL, clips names: [String]? = nil) throws -> Data {
        guard let model = assets.models[key], let scene = model.scene,
              boundSource(key) != nil || assets.files[key]?.kind == "model" else {
            throw TrackError("Model \(key) is not an imported, animated model")
        }
        let authored = model.authoredClipNames
        let chosen = names ?? authored
        for name in chosen where !authored.contains(name) { throw TrackError("Model \(key) has no authored clip \(name)") }
        // A bound shape has no file: its model was built from these bytes.
        if let data = boundSource(key) { return try AnimatedGLB.export(data, root: assetRoot, scene: scene, clips: chosen) }
        let url = try SceneAsset.resolve(assets.files[key]!.path, root: assetRoot)
        return try AnimatedGLB.export(Data(contentsOf: url, options: .mappedIfSafe), root: url.deletingLastPathComponent(),
                                      scene: scene, clips: chosen)
    }
}

enum AnimatedGLB {
    typealias Object = [String: Any]

    static func export(_ data: Data, root: URL, scene: GLTFScene, clips: [String]) throws -> Data {
        let source = try GLTFSource(data, root: root)
        guard var json = try JSONSerialization.jsonObject(with: GLTFSource.chunks(data).0) as? Object else {
            throw GLTFError("Expected a glTF JSON object")
        }
        var bin = Data()
        func append(_ bytes: Data) -> Int {
            while bin.count % 4 != 0 { bin.append(0) }
            let offset = bin.count
            bin.append(bytes)
            return offset
        }
        var views = json["bufferViews"] as? [Object] ?? []
        for i in views.indices {
            views[i]["byteOffset"] = append(try source.view(i))
            views[i]["buffer"] = 0
        }
        var images = json["images"] as? [Object] ?? []
        for i in images.indices {
            guard let uri = images[i]["uri"] as? String else { continue }
            let bytes = try GLTFSource.resolve(uri, root: root)
            views.append(["buffer": 0, "byteOffset": append(bytes), "byteLength": bytes.count])
            images[i]["uri"] = nil
            images[i]["bufferView"] = views.count - 1
            images[i]["mimeType"] = images[i]["mimeType"] ?? mime(uri, bytes)
        }
        if !images.isEmpty { json["images"] = images }

        var accessors = json["accessors"] as? [Object] ?? []
        var animations = json["animations"] as? [Object] ?? []
        func floats(_ values: [Float], type: String, bounds: Bool = false) -> Int {
            let bytes = values.withUnsafeBufferPointer { Data(buffer: $0) }
            views.append(["buffer": 0, "byteOffset": append(bytes), "byteLength": bytes.count])
            let width = ["SCALAR": 1, "VEC3": 3, "VEC4": 4][type] ?? 1
            var accessor: Object = ["bufferView": views.count - 1, "componentType": 5126,
                                    "count": values.count / width, "type": type]
            if bounds { accessor["min"] = [values.min() ?? 0]; accessor["max"] = [values.max() ?? 0] }
            accessors.append(accessor)
            return accessors.count - 1
        }
        for name in clips {
            guard let clip = scene.clips.first(where: { $0.name == name }), let authored = clip.authored else { continue }
            let ticks = Int(authored.ticks.rounded(.up))
            let samples = try (0...ticks).map { t in
                try scene.sampled(PoseSample(current: ClipSample(clip: name, time: Float(min(Double(t), authored.ticks) / 60), loop: false)))
            }
            let times = floats((0..<samples.count).map { Float(min(Double($0), authored.ticks) / 60) }, type: "SCALAR", bounds: true)
            var channels: [Object] = [], samplers: [Object] = []
            func channel(_ node: Int, _ path: String, _ values: [Float], _ type: String) {
                samplers.append(["input": times, "output": floats(values, type: type), "interpolation": "LINEAR"])
                channels.append(["sampler": samplers.count - 1, "target": ["node": node, "path": path]])
            }
            for joint in authored.joints {
                let n = joint.node
                if joint.rotation != nil {
                    var walked: [V4] = []
                    for pose in samples {
                        var q = pose[n].rotation
                        if let last = walked.last, (q * last).sum() < 0 { q = -q }
                        walked.append(q)
                    }
                    channel(n, "rotation", walked.flatMap { [$0.x, $0.y, $0.z, $0.w] }, "VEC4")
                }
                if joint.translation != nil { channel(n, "translation", samples.flatMap { [$0[n].translation.x, $0[n].translation.y, $0[n].translation.z] }, "VEC3") }
                if joint.scale != nil { channel(n, "scale", samples.flatMap { [$0[n].scale.x, $0[n].scale.y, $0[n].scale.z] }, "VEC3") }
            }
            for node in Set(authored.morphs.map(\.node)).sorted() {
                channel(node, "weights", samples.flatMap { $0[node].weights }, "SCALAR")
            }
            guard !channels.isEmpty else { continue }
            animations.append(["name": name, "channels": channels, "samplers": samplers])
        }
        while bin.count % 4 != 0 { bin.append(0) }
        json["bufferViews"] = views.isEmpty ? nil : views
        json["accessors"] = accessors.isEmpty ? nil : accessors
        json["animations"] = animations.isEmpty ? nil : animations
        json["buffers"] = bin.isEmpty ? nil : [["byteLength": bin.count]]
        var asset = json["asset"] as? Object ?? ["version": "2.0"]
        asset["generator"] = "Meridian"
        json["asset"] = asset
        return try container(JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]), bin)
    }

    static func mime(_ uri: String, _ bytes: Data) -> String {
        if bytes.starts(with: [0xFF, 0xD8]) { return "image/jpeg" }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if uri.hasPrefix("data:"), let end = uri.firstIndex(of: ";") { return String(uri[uri.index(uri.startIndex, offsetBy: 5)..<end]) }
        return "image/png"
    }

    static func container(_ json: Data, _ bin: Data) -> Data {
        var text = json
        while text.count % 4 != 0 { text.append(0x20) }
        var out = Data()
        func word(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { out.append(contentsOf: $0) } }
        word(0x46546C67)
        word(2)
        word(12 + 8 + text.count + (bin.isEmpty ? 0 : 8 + bin.count))
        word(text.count)
        word(0x4E4F534A)
        out.append(text)
        if !bin.isEmpty {
            word(bin.count)
            word(0x004E4942)
            out.append(bin)
        }
        return out
    }
}
