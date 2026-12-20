import Foundation

extension SurfaceCook {
    private typealias Object = [String: Any]

    /// Rewrite image payloads in the original glTF. Exporting a rendered model
    /// here would bake the pose and discard joints, morph targets and animation.
    mutating func cookModel(_ file: URL) throws {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let (json, bin) = try GLTFSource.chunks(data)
        let document = try JSONDecoder().decode(GLTFDocument.self, from: json)
        let root = file.deletingLastPathComponent()
        func external(_ uri: String) throws -> URL {
            guard let path = uri.removingPercentEncoding else { throw SceneError.invalidAsset(file.path) }
            return try SceneAsset.resolve(path, root: root)
        }
        for buffer in document.buffers ?? [] {
            if let uri = buffer.uri, !uri.hasPrefix("data:") { files[try external(uri)] = .preserve }
        }
        guard let images = document.images, !images.isEmpty,
              var fields = try JSONSerialization.jsonObject(with: json) as? Object,
              var imageRows = fields["images"] as? [Object] else { return }

        // Unknown chunks and extensions can carry absolute offsets into the
        // binary buffer. Keep such containers intact.
        let glb = data.count != json.count
        let known = ["KHR_mesh_quantization", "KHR_texture_transform", "KHR_materials_emissive_strength",
                     "KHR_materials_ior", "KHR_materials_specular", "KHR_materials_clearcoat",
                     "KHR_materials_sheen", "KHR_materials_transmission", "KHR_materials_volume",
                     "KHR_materials_anisotropy"]
        let extensions = fields["extensionsUsed"] as? [String] ?? []
        guard extensions.allSatisfy(known.contains),
              !glb || data.count == 20 + json.count + (bin.map { 8 + $0.count } ?? 0) else {
            for image in images {
                if let uri = image.uri, !uri.hasPrefix("data:") { files[try external(uri)] = .preserve }
            }
            return
        }

        let uses = Self.imageUses(document)
        var views: [Int: Sampling] = [:], changed = false
        for (index, image) in images.enumerated() {
            guard let use = uses[index] else { continue }
            if let view = image.bufferView {
                views[view] = use.merging(views[view])
            } else if let uri = image.uri {
                if uri.hasPrefix("data:") {
                    let bytes = try GLTFSource.resolve(uri, root: root)
                    if let cooked = try use.encode(bytes, limit: limit) {
                        imageRows[index]["uri"] = Self.replacingData(in: uri, with: cooked)
                        changed = true
                    }
                } else {
                    let path = try external(uri)
                    files[path] = use.merging(files[path])
                }
            }
        }
        fields["images"] = imageRows
        // A view shared with a vertex, skin, or animation accessor is never an
        // image-only allocation. Leave those bytes untouched.
        for a in document.accessors ?? [] {
            for view in [a.bufferView, a.sparse?.indices.bufferView, a.sparse?.values.bufferView].compactMap({ $0 }) {
                views[view] = nil
            }
        }

        var binary = bin
        if !views.isEmpty, let buffers = document.buffers, let layout = document.bufferViews,
           var bufferRows = fields["buffers"] as? [Object], var viewRows = fields["bufferViews"] as? [Object] {
            let targets = Set(layout.indices.filter { views[$0] != nil }.map { layout[$0].buffer })
            for index in targets where buffers.indices.contains(index) {
                let buffer = buffers[index]
                let bytes: Data
                if let uri = buffer.uri {
                    // External binary buffers can belong to several models.
                    guard uri.hasPrefix("data:") else { continue }
                    bytes = try GLTFSource.resolve(uri, root: root)
                } else if index == 0, let bin { bytes = bin }
                else { continue }
                guard buffer.byteLength > 0, buffer.byteLength <= bytes.count,
                      let result = try repack(bytes.prefix(buffer.byteLength), buffer: index,
                                              layout: layout, uses: views, rows: &viewRows) else { continue }
                bufferRows[index]["byteLength"] = result.count
                if let uri = buffer.uri { bufferRows[index]["uri"] = Self.replacingData(in: uri, with: result) }
                else { binary = result }
                changed = true
            }
            fields["buffers"] = bufferRows
            fields["bufferViews"] = viewRows
        }
        guard changed else { return }
        let encoded = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
        let result = try glb ? Self.container(json: encoded, bin: binary) : encoded
        try result.write(to: file, options: .atomic)
    }

    private static func imageUses(_ document: GLTFDocument) -> [Int: Sampling] {
        var uses: [Int: Sampling] = [:]
        let textures = document.textures ?? []
        func record(_ info: GLTFDocument.TextureInfo?, _ use: Sampling) {
            guard let info, textures.indices.contains(info.index) else { return }
            let image = textures[info.index].source
            uses[image] = use.merging(uses[image])
        }
        for material in document.materials ?? [] {
            let pbr = material.pbrMetallicRoughness
            let alpha = pbr?.baseColorFactor?.w ?? 1
            let cutoff: Float
            switch material.alphaMode {
            case "MASK": cutoff = material.alphaCutoff ?? 0.5
            case "BLEND": cutoff = 0.5
            default: cutoff = 0
            }
            record(pbr?.baseColorTexture, .color(alpha > 0 && cutoff <= alpha ? cutoff / alpha : 0))
            record(material.emissiveTexture, .color(0))
            record(material.normalTexture, .linear)
            record(pbr?.metallicRoughnessTexture, .linear)
            record(material.occlusionTexture, .linear)
        }
        return uses
    }

    /// Copy untouched spans verbatim, including padding and unreferenced data.
    /// Every shift is a multiple of four so existing accessor alignment survives.
    private func repack(_ bytes: Data, buffer: Int, layout: [GLTFDocument.View],
                        uses: [Int: Sampling], rows: inout [Object]) throws -> Data? {
        let order = layout.indices.filter { layout[$0].buffer == buffer }
            .sorted { (layout[$0].byteOffset ?? 0) < (layout[$1].byteOffset ?? 0) }
        var end = 0
        for i in order {
            let start = layout[i].byteOffset ?? 0, length = layout[i].byteLength
            guard start >= end, length > 0, start <= bytes.count - length else { return nil }
            end = start + length
        }
        var result = Data(), cursor = 0
        for i in order {
            let start = layout[i].byteOffset ?? 0, length = layout[i].byteLength
            if result.count != cursor { rows[i]["byteOffset"] = start + (result.count - cursor) }
            guard let use = uses[i],
                  let image = try use.encode(bytes.dropFirst(start).prefix(length), limit: limit) else { continue }
            result.append(bytes.dropFirst(cursor).prefix(start - cursor))
            result.append(image)
            cursor = start + length
            while !(result.count - cursor).isMultiple(of: 4) { result.append(0) }
            rows[i]["byteLength"] = image.count
        }
        guard cursor > 0 else { return nil }
        result.append(bytes.dropFirst(cursor))
        return result
    }

    private static func replacingData(in uri: String, with data: Data) -> String {
        String(uri.prefix { $0 != "," }) + "," + data.base64EncodedString()
    }

    static func container(json: Data, bin: Data?) throws -> Data {
        var text = json
        while !text.count.isMultiple(of: 4) { text.append(32) }
        let binSize = ((bin?.count ?? 0) + 3) & ~3
        let count = 20 + text.count + (bin == nil ? 0 : 8 + binSize)
        guard count <= Int(UInt32.max) else { throw GLTFError("GLB exceeds 4 GiB") }
        var output = Data(capacity: count)
        func word(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { output.append(contentsOf: $0) } }
        word(0x46546c67)
        word(2)
        word(UInt32(count))
        word(UInt32(text.count))
        word(0x4e4f534a)
        output.append(text)
        if let bin {
            word(UInt32(binSize))
            word(0x004e4942)
            output.append(bin)
            while output.count < count { output.append(0) }
        }
        return output
    }
}
