import Foundation

public extension Game {
    /// Bake a presented entity and its visible descendants into a static GLB.
    /// The origin is the selected pivot, with orientation, scale, UV projection,
    /// current skinning, cloth and hair baked into each part. Scene logic, rigs,
    /// lights and audio stay in the editable Meridian project.
    ///
    /// A part whose box projection blends (`UVMapping.blend`), or whose bark
    /// carries a second set of coordinates at its forks, is unwrapped and its
    /// maps baked as the renderers read them, since glTF can only carry
    /// coordinates. `bakeBlend: false` writes the charted coordinates and any
    /// fork attribute instead.
    func exportGLB(entity id: String, descendants: Bool = true, cellSize: Float? = nil, bakeBlend: Bool = true) throws -> Data {
        guard let root = presentedEntity(id) else { throw ModelingError("No entity named \(id)") }
        var ids = [id]
        if descendants {
            var children: [String: [String]] = [:]
            for key in orderedIDs {
                if let parent = entities[key]?.parent { children[parent, default: []].append(key) }
            }
            var cursor = 0
            while cursor < ids.count {
                ids.append(contentsOf: children[ids[cursor]] ?? [])
                cursor += 1
            }
        }
        let writer = GLBWriter()
        for key in ids {
            guard let entity = presentedEntity(key), key == id || entity.hidden != true else { continue }
            var parts = draws(for: entity, eye: root.position)
            if entity.isFluid, let volume = parts.first, !volume.material.hasLiquidMaps {
                // Mapped volumes already have a chart. Replace only the
                // legacy speed/air UVs of an untextured volume for glTF.
                let vertices = volume.mesh.vertices.map { vertex in
                    Vertex(position: vertex.position, normal: vertex.normal, uv: V2(vertex.position.x, vertex.position.z))
                }
                let mesh = Mesh(deforming: volume.mesh, vertices: vertices)
                parts = [draw(entity, mesh: mesh, material: volume.material, part: 0, eye: root.position)]
            }
            parts = parts.map { $0.portableDraw() }
            if bakeBlend { parts = parts.map { BoxBlendBake.baked($0)?.draw ?? $0 } }
            if let cellSize {
                parts = try parts.map { draw in
                    let mesh = try draw.mesh.transformed(scale: draw.scale, yaw: draw.yaw).clustered(cellSize: cellSize)
                    return Draw(mesh: mesh, material: draw.material, offset: draw.offset)
                }
            }
            try writer.append(key, draws: parts)
        }
        return try writer.finish()
    }
}

/// One tightly packed glTF buffer with aligned views. A map used on multiple
/// instances is encoded only once per color space.
final class GLBWriter {
    typealias Object = [String: Any]
    struct ImageKey: Hashable {
        let texture: ObjectIdentifier
        let sRGB: Bool
    }

    // Plan the aligned views first. Immutable mesh references let finish()
    // pack one final GLB without a second BIN or temporary attribute arrays.
    private var bytes = 0
    private var aligned: Int { (bytes + 3) & ~3 }
    private var geometry: [(offset: Int, draw: Draw, name: String)] = []
    private var bitmaps: [(offset: Int, data: Data)] = []
    private var views: [Object] = [], accessors: [Object] = []
    private var meshes: [Object] = [], nodes: [Object] = []
    private var materials: [Object] = [], images: [Object] = []
    private var imageIndex: [ImageKey: Int] = [:]
    private var coverage = [[ObjectIdentifier?]: Texture2D]()
    private var extensionsUsed: Set<String> = []
    private var scaled: [ObjectIdentifier: (Texture2D, Float)] = [:]

    private func view(_ length: Int, target: Int? = nil) -> Int {
        let start = aligned
        var view: Object = ["buffer": 0, "byteOffset": start, "byteLength": length]
        if let target { view["target"] = target }
        views.append(view)
        bytes = start + length
        return views.count - 1
    }

    private func attribute(count: Int, components: Int, bounds: (low: V3, high: V3)? = nil) -> Int {
        let index = view(count * components * 4, target: 34962)
        var a: Object = ["bufferView": index, "componentType": 5126, "count": count,
                         "type": "VEC\(components)"]
        if let (lo, hi) = bounds {
            a["min"] = [lo.x, lo.y, lo.z]
            a["max"] = [hi.x, hi.y, hi.z]
        }
        accessors.append(a)
        return accessors.count - 1
    }

    private func image(_ map: Texture2D, sRGB: Bool = false) -> [String: Int] {
        let key = ImageKey(texture: ObjectIdentifier(map), sRGB: sRGB)
        if let index = imageIndex[key] { return ["index": index] }
        let index = images.count
        let data = map.png(sRGB: sRGB)
        bitmaps.append((aligned, data))
        let imageView = view(data.count)
        images.append(["bufferView": imageView, "mimeType": "image/png"])
        imageIndex[key] = index
        return ["index": index]
    }

    /// One unit-range copy per map, so instances still share an image.
    private func normalized(_ map: Texture2D) -> (Texture2D, Float) {
        if let known = scaled[ObjectIdentifier(map)] { return known }
        let result = map.unitRange()
        scaled[ObjectIdentifier(map)] = result
        return result
    }

    private func material(_ m: Material, name: String) -> Int {
        let c = m.color
        let blended = m.alphaCutoff == 0 && ((m.opacity ?? 1) < 1 || m.opacityMap != nil)
        let alpha: Float = blended ? (m.opacity ?? 1) : 1
        var pbr: Object = ["baseColorFactor": [saturate(c.x), saturate(c.y), saturate(c.z), alpha],
                           "metallicFactor": m.metallic, "roughnessFactor": m.roughness]
        var surface: Object = ["name": name, "doubleSided": true]
        if blended, let mask = m.opacityMap {
            let key: [ObjectIdentifier?] = [m.albedo.map(ObjectIdentifier.init), ObjectIdentifier(mask)]
            let packed = coverage[key] ?? ShaderPacking.alpha(m.albedo, mask)
            coverage[key] = packed
            pbr["baseColorTexture"] = image(packed, sRGB: true)
        } else if let map = m.albedo { pbr["baseColorTexture"] = image(map, sRGB: true) }
        if let map = m.normalMap { surface["normalTexture"] = image(map) }
        if let map = m.orm {
            let texture = image(map)
            surface["occlusionTexture"] = texture
            pbr["metallicRoughnessTexture"] = texture
        }
        if m.alphaCutoff > 0 {
            surface["alphaMode"] = "MASK"
            surface["alphaCutoff"] = m.alphaCutoff
        } else if blended {
            surface["alphaMode"] = "BLEND"
        }
        if let profile = ShadingModel.allCases.first(where: { $0.kind == m.kind }) {
            var extras: Object = ["meridianShading": profile.rawValue]
            if m.corneaRadius > 0 { extras["meridianIrisRadius"] = m.corneaRadius }
            surface["extras"] = extras
        }
        var strength = max(1, max(m.emission.x, max(m.emission.y, m.emission.z)))
        let e = m.emission / strength
        if let map = m.emissionMap, m.emission != .zero {
            // glTF images hold zero to one. Carry a brighter map's range in the strength.
            let (stored, peak) = normalized(map)
            strength *= peak
            surface["emissiveTexture"] = image(stored, sRGB: true)
        }
        surface["emissiveFactor"] = [e.x, e.y, e.z]
        var extensions: Object = [:]
        if strength > 1 {
            extensionsUsed.insert("KHR_materials_emissive_strength")
            extensions["KHR_materials_emissive_strength"] = ["emissiveStrength": strength]
        }
        if m.hasPrincipledLayers {
            if let ior = m.ior {
                extensionsUsed.insert("KHR_materials_ior")
                extensions["KHR_materials_ior"] = ["ior": ior]
            }
            if m.specular != nil || m.specularTint != nil {
                var spec: Object = [:]
                let s = m.specular ?? 1
                let t = m.specularTint ?? V3(repeating: 1)
                if s > 1 {
                    spec["specularFactor"] = Float(1)
                    spec["specularColorFactor"] = [t.x * s, t.y * s, t.z * s]
                } else {
                    if m.specular != nil { spec["specularFactor"] = s }
                    if m.specularTint != nil { spec["specularColorFactor"] = [t.x, t.y, t.z] }
                }
                extensionsUsed.insert("KHR_materials_specular")
                extensions["KHR_materials_specular"] = spec
            }
            if m.clearcoat != nil || m.clearcoatRoughness != nil {
                var coat: Object = [:]
                if let v = m.clearcoat { coat["clearcoatFactor"] = v }
                if let v = m.clearcoatRoughness { coat["clearcoatRoughnessFactor"] = v }
                extensionsUsed.insert("KHR_materials_clearcoat")
                extensions["KHR_materials_clearcoat"] = coat
            }
            if m.sheen != nil || m.sheenRoughness != nil || m.sheenTint != nil {
                var sheen: Object = [:]
                if m.sheen != nil || m.sheenTint != nil {
                    let sc = (m.sheenTint ?? V3(repeating: 1)) * (m.sheen ?? 0)
                    sheen["sheenColorFactor"] = [sc.x, sc.y, sc.z]
                }
                if let v = m.sheenRoughness { sheen["sheenRoughnessFactor"] = v }
                extensionsUsed.insert("KHR_materials_sheen")
                extensions["KHR_materials_sheen"] = sheen
            }
            if m.transmission != nil || m.transmissionMap != nil {
                extensionsUsed.insert("KHR_materials_transmission")
                var layer: Object = ["transmissionFactor": m.transmission ?? 1]
                if let map = m.transmissionMap { layer["transmissionTexture"] = image(map) }
                extensions["KHR_materials_transmission"] = layer
            }
            if m.attenuationColor != nil || m.attenuationDistance != nil || m.thinWalled != nil {
                var vol: Object = [:]
                if let thin = m.thinWalled {
                    vol["thicknessFactor"] = Float(thin ? 0 : 1)
                } else if m.attenuationColor != nil || m.attenuationDistance != nil {
                    vol["thicknessFactor"] = Float(1)
                }
                if let ac = m.attenuationColor { vol["attenuationColor"] = [ac.x, ac.y, ac.z] }
                if let ad = m.attenuationDistance { vol["attenuationDistance"] = ad }
                extensionsUsed.insert("KHR_materials_volume")
                extensions["KHR_materials_volume"] = vol
            }
        }
        if !extensions.isEmpty { surface["extensions"] = extensions }
        surface["pbrMetallicRoughness"] = pbr
        materials.append(surface)
        return materials.count - 1
    }

    func append(_ name: String, draws: [Draw]) throws {
        var parts: [Object] = []
        for (part, draw) in draws.enumerated() where !draw.mesh.indices.isEmpty {
            let size = draw.mesh.vertices.count
            let bounds: (V3, V3)
            if draw.offset == .zero && draw.yaw == 0 && draw.scale == V3(repeating: 1) {
                bounds = draw.mesh.bounds
            } else {
                var lo = V3(repeating: Float.infinity), hi = -lo
                for v in draw.mesh.vertices {
                    let p = draw.transform(v.position)
                    lo = pointwiseMin(lo, p)
                    hi = pointwiseMax(hi, p)
                }
                bounds = (lo, hi)
            }
            geometry.append((aligned, draw, name))
            let positions = attribute(count: size, components: 3, bounds: bounds)
            let normals = attribute(count: size, components: 3)
            let coords = attribute(count: size, components: 2)
            let triangles = view(draw.mesh.indices.count * 4, target: 34963)
            accessors.append(["bufferView": triangles, "componentType": 5125, "type": "SCALAR", "count": draw.mesh.indices.count])
            let indices = accessors.count - 1
            var attributes = ["POSITION": positions, "NORMAL": normals, "TEXCOORD_0": coords]
            if draw.material.forked {
                // Forked bark's second set, as the vertex keeps it. Other readers take TEXCOORD_0 alone.
                let fork = view(size * 8, target: 34962)
                accessors.append(["bufferView": fork, "componentType": 5122, "type": "VEC4", "count": size])
                attributes["_FORK"] = accessors.count - 1
            }
            var primitive: Object = ["attributes": attributes, "indices": indices,
                                     "material": material(draw.material, name: "\(name) \(part + 1)")]
            if let sides = draw.mesh.topology.polygonEdges, sides.count * 3 == draw.mesh.indices.count {
                // Meridian draws polygon outlines from this; other readers pass it over.
                primitive["extras"] = ["meridianPolygonEdges": Data(sides).base64EncodedString()]
            }
            parts.append(primitive)
        }
        guard !parts.isEmpty else { return }
        nodes.append(["name": name, "mesh": meshes.count])
        meshes.append(["name": name, "primitives": parts])
    }

    func finish() throws -> Data {
        guard !meshes.isEmpty else { throw ModelingError("No triangles to export") }
        var doc: Object = ["asset": ["version": "2.0", "generator": "Meridian"], "scene": 0,
                           "scenes": [["nodes": Array(nodes.indices)]], "nodes": nodes, "meshes": meshes,
                           "buffers": [["byteLength": bytes]], "bufferViews": views, "accessors": accessors,
                           "materials": materials]
        if !extensionsUsed.isEmpty { doc["extensionsUsed"] = extensionsUsed.sorted() }
        if !images.isEmpty {
            doc["images"] = images
            doc["textures"] = images.indices.map { ["source": $0] }
        }
        var json = try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys, .withoutEscapingSlashes])
        while !json.count.isMultiple(of: 4) { json.append(32) }
        let count = 28 + json.count + aligned
        guard count <= Int(UInt32.max) else { throw ModelingError("GLB exceeds 4 GiB") }
        var data = Data(capacity: count)
        func word(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        word(0x46546C67)
        word(2)
        word(UInt32(count))
        word(UInt32(json.count))
        word(0x4E4F534A)
        data.append(json)
        word(UInt32(aligned))
        word(0x004E4942)
        let base = data.count
        data.count = count
        try data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            for (offset, image) in bitmaps {
                let start = base + offset
                _ = image.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: raw[start..<(start + image.count)]))
            }
            for (offset, draw, name) in geometry {
                // The four consecutive views use aligned 32-bit words in
                // POSITION, NORMAL, TEXCOORD_0, then triangle index order,
                // and forked bark a fifth.
                let size = draw.mesh.vertices.count, forked = draw.material.forked
                let start = base + offset, lengthInBytes = 32 * size + 4 * draw.mesh.indices.count + (forked ? 8 * size : 0)
                let target = UnsafeMutableRawBufferPointer(rebasing: raw[start..<(start + lengthInBytes)])
                let words = target.bindMemory(to: UInt32.self)
                for (i, vertex) in draw.mesh.vertices.enumerated() {
                    let p = draw.transform(vertex.position), n = draw.transformNormal(vertex.normal)
                    guard dot(p, p).isFinite, length(n) > 0, vertex.uv.x.isFinite, vertex.uv.y.isFinite
                    else { throw ModelingError("Invalid vertex on \(name)") }
                    let normal = 3 * (size + i), uv = 6 * size + 2 * i
                    words[3 * i] = p.x.bitPattern.littleEndian
                    words[3 * i + 1] = p.y.bitPattern.littleEndian
                    words[3 * i + 2] = p.z.bitPattern.littleEndian
                    words[normal] = n.x.bitPattern.littleEndian
                    words[normal + 1] = n.y.bitPattern.littleEndian
                    words[normal + 2] = n.z.bitPattern.littleEndian
                    words[uv] = vertex.uv.x.bitPattern.littleEndian
                    words[uv + 1] = vertex.uv.y.bitPattern.littleEndian
                }
                for (i, index) in draw.mesh.indices.enumerated() {
                    words[8 * size + i] = index.littleEndian
                }
                if forked {
                    // Then the fork's four shorts after the indices.
                    let first = 8 * size + draw.mesh.indices.count
                    for (i, vertex) in draw.mesh.vertices.enumerated() {
                        let f = SIMD4<UInt32>(truncatingIfNeeded: SIMD4<UInt16>(truncatingIfNeeded: vertex.liquid))
                        words[first + 2 * i] = (f.x | f.y << 16).littleEndian
                        words[first + 2 * i + 1] = (f.z | f.w << 16).littleEndian
                    }
                }
            }
        }
        return data
    }
}
