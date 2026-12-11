import Foundation

/// Offline edit of the indexed control surfaces of a self-contained GLB.
/// The skeleton, tracks, inverse bind matrices and unselected parts stay
/// byte-for-byte intact. Selection uses mesh/primitive order in the file.
public struct GLBRefinement {
    public struct ImageSlot: Encodable, Equatable, Sendable {
        public let index: Int
        public let name: String?
        public let width, height: Int?
        public let bindings: [String]
        public let replaceable: Bool
    }

    public struct Estimate: Encodable, Equatable, Sendable {
        public let originalTriangles, triangles, refinedParts, morphTargets: Int
        public let sourceImages: [ImageSlot]
    }

    private typealias Row = [String: Any]
    private let source: GLTFSource
    private let original: Data
    private let binary: Data
    private let primitives: [GLTFDocument.Primitive]
    private let layout: [GLTFDocument.View]
    private let owners: [Int: Int]
    private let uses: [Int: Int]
    private let fields: Row

    public init(data: Data) throws {
        let (text, bin) = try GLTFSource.chunks(data)
        let doc = try JSONDecoder().decode(GLTFDocument.self, from: text)
        guard let bin, data.count == 28 + text.count + bin.count,
              doc.buffers?.count == 1, doc.buffers?.first?.uri == nil,
              (doc.images ?? []).allSatisfy({ $0.uri == nil }),
              let views = doc.bufferViews, let meshes = doc.meshes,
              let root = try JSONSerialization.jsonObject(with: text) as? Row else {
            throw GLTFError("Refinement needs a self-contained binary GLB")
        }
        // This file contains no external buffers or images.
        original = data
        source = try GLTFSource(data, root: URL(fileURLWithPath: "/"))
        binary = bin
        fields = root
        layout = views
        let parts = meshes.flatMap(\.primitives)
        primitives = parts
        var use = [Int: Int](), owner = [Int: Int]()
        for p in parts {
            if let index = p.indices { use[index, default: 0] += 1 }
            for row in [p.attributes] + (p.targets ?? []) {
                for index in row.values { use[index, default: 0] += 1 }
            }
        }
        for skin in doc.skins ?? [] {
            if let index = skin.inverseBindMatrices { use[index, default: 0] += 1 }
        }
        for animation in doc.animations ?? [] {
            for sampler in animation.samplers {
                use[sampler.input, default: 0] += 1
                use[sampler.output, default: 0] += 1
            }
        }
        for a in doc.accessors ?? [] {
            for view in [a.bufferView, a.sparse?.indices.bufferView, a.sparse?.values.bufferView].compactMap({ $0 }) {
                owner[view, default: 0] += 1
            }
        }
        for image in doc.images ?? [] {
            if let view = image.bufferView { owner[view, default: 0] += 1 }
        }
        owners = owner
        uses = use
        var end = 0
        for v in views.sorted(by: { ($0.byteOffset ?? 0) < ($1.byteOffset ?? 0) }) {
            let start = v.byteOffset ?? 0
            guard v.buffer == 0, start >= end, v.byteLength > 0, start <= bin.count - v.byteLength else {
                throw GLTFError("Expected non-overlapping GLB buffer views")
            }
            end = start + v.byteLength
        }
    }

    public func image(at index: Int) throws -> Data {
        let image = try (source.document.images ?? []).gltf(index, "image")
        guard let view = image.bufferView, image.mimeType == "image/png" else { throw GLTFError("Expected embedded PNG") }
        let v = try layout.gltf(view, "image view")
        return binary.dropFirst(v.byteOffset ?? 0).prefix(v.byteLength)
    }

    /// Keep the glTF image index distinct from texture and material indices.
    /// A single image can feed several slots on different materials.
    private var sourceImages: [ImageSlot] {
        let textures = source.document.textures ?? []
        var bindings = [Int:[String]]()
        for (index, material) in (source.document.materials ?? []).enumerated() {
            func bind(_ map: GLTFDocument.TextureInfo?, _ slot: String) {
                guard let map, textures.indices.contains(map.index) else { return }
                let id = textures[map.index].source
                let name = material.name ?? "Material \(index)"
                bindings[id, default: []].append("\(name) / \(slot)")
            }
            bind(material.pbrMetallicRoughness?.baseColorTexture, "baseColor")
            bind(material.normalTexture, "normal")
            bind(material.occlusionTexture, "occlusion")
            bind(material.pbrMetallicRoughness?.metallicRoughnessTexture, "metallicRoughness")
            bind(material.emissiveTexture, "emissive")
        }
        let names = fields["images"] as? [Row]
        return (source.document.images ?? []).enumerated().map { i, item in
            var width: Int?, height: Int?
            if let data = try? image(at: i), data.count >= 24 {
                data.withUnsafeBytes { bytes in
                    let png = bytes.bindMemory(to: UInt8.self)
                    width = Int(png.pngUInt32(16))
                    height = Int(png.pngUInt32(20))
                }
            }
            return ImageSlot(index: i, name: names?[i]["name"] as? String, width: width, height: height,
                             bindings: bindings[i] ?? [], replaceable: width != nil && item.bufferView.flatMap { owners[$0] } == 1)
        }
    }

    public func estimate(parts: Set<Int>, triangleBudget: Int = 2_000_000) throws -> Estimate {
        guard !parts.isEmpty, parts.allSatisfy(primitives.indices.contains), (1...8_388_608).contains(triangleBudget) else {
            throw GLTFError("Select valid GLB primitive indices and a triangle budget of 1...8388608")
        }
        var before = 0, after = 0, morphs = 0
        let allowed: Set<String> = ["POSITION","NORMAL","TEXCOORD_0","JOINTS_0","WEIGHTS_0"]
        for (i,p) in primitives.enumerated() {
            guard (p.mode ?? 4) == 4, let pos = p.attributes["POSITION"] else { throw GLTFError("Expected triangle lists") }
            let indices = try source.accessor(p.indices ?? pos).count
            guard indices > 0, indices <= 25_165_824, indices.isMultiple(of: 3) else { throw GLTFError("Invalid triangle count") }
            before += indices / 3
            after += indices / 3 * (parts.contains(i) ? 4 : 1)
            guard after <= triangleBudget else { throw GLTFError("Refined model exceeds triangleBudget") }
            guard parts.contains(i) else { continue }
            guard let index = p.indices, p.attributes["NORMAL"] != nil, Set(p.attributes.keys).isSubset(of: allowed),
                  (p.attributes["JOINTS_0"] == nil) == (p.attributes["WEIGHTS_0"] == nil),
                  (p.targets ?? []).allSatisfy({ Set($0.keys).isSubset(of: ["POSITION","NORMAL"]) }) else {
                throw GLTFError("Select indexed surfaces with normals, one UV set and at most four skin influences")
            }
            let attributes = [index] + Array(p.attributes.values) + (p.targets ?? []).flatMap { $0.values }
            for id in attributes {
                let a = try source.accessor(id)
                guard let v = a.bufferView, uses[id] == 1, owners[v] == 1, layout.indices.contains(v),
                      layout[v].byteStride == nil, (a.byteOffset ?? 0) == 0, a.sparse == nil else {
                    throw GLTFError("Selected attributes require dedicated, dense buffer views")
                }
            }
            morphs += p.targets?.count ?? 0
        }
        return Estimate(originalTriangles: before, triangles: after, refinedParts: parts.count,
                        morphTargets: morphs, sourceImages: sourceImages)
    }

    /// Replacement maps use glTF image indices. Leave the bindings, sampling
    /// transforms and material channels alone when refining the geometry.
    public func generate(parts: Set<Int>, triangleBudget: Int = 2_000_000, images: [Int: Data] = [:]) throws -> Data {
        _ = try estimate(parts: parts, triangleBudget: triangleBudget)
        guard var accessors = fields["accessors"] as? [Row], var views = fields["bufferViews"] as? [Row],
              var buffers = fields["buffers"] as? [Row] else { throw GLTFError("Missing binary storage") }
        var replacements = [Int: Data]()
        for (i, data) in images {
            let item = try (source.document.images ?? []).gltf(i, "image")
            guard let view = item.bufferView, layout.indices.contains(view), owners[view] == 1,
                  item.mimeType == "image/png", data.starts(with: [137,80,78,71,13,10,26,10]) else {
                throw GLTFError("Replacement needs a dedicated PNG view")
            }
            replacements[view] = data
        }
        let reader = try GLTFSource(original, root: source.root)
        func replace(_ id: Int, _ count: Int, _ component: Int, _ data: Data) {
            let view = source.document.accessors![id].bufferView!
            replacements[view] = data
            accessors[id]["count"] = count
            accessors[id]["componentType"] = component
            accessors[id]["normalized"] = nil
            accessors[id]["min"] = nil
            accessors[id]["max"] = nil
        }
        func saveVectors(_ id: Int, _ vectors: [V3], bounds: Bool = false) throws {
            var low = V3(repeating: .infinity), high = -low
            var words = [Float]()
            words.reserveCapacity(vectors.count * 3)
            for p in vectors {
                guard dot(p,p).isFinite else { throw GLTFError("Non-finite refined attribute") }
                low = pointwiseMin(low, p)
                high = pointwiseMax(high, p)
                words.append(p.x); words.append(p.y); words.append(p.z)
            }
            replace(id, vectors.count, 5126, words.withUnsafeBytes { Data($0) })
            if bounds {
                accessors[id]["min"] = [low.x, low.y, low.z]
                accessors[id]["max"] = [high.x, high.y, high.z]
            }
        }
        for i in parts.sorted() {
            let p = primitives[i], a = p.attributes
            let position = a["POSITION"]!, normal = a["NORMAL"]!, index = p.indices!
            let count = try reader.accessor(position).count
            guard (1...8_388_608).contains(count), [5121,5123,5125].contains(try reader.accessor(index).componentType) else {
                throw GLTFError("Invalid index or vertex format")
            }
            let input = try reader.values(index, "SCALAR", zero: UInt32(0)) { $0.unsigned() }
            let split = try RigRefinement(input, vertices: count)
            guard split.count <= 8_388_608 else { throw GLTFError("Refined primitive exceeds vertex limit") }
            replace(index, split.triangles.count, 5125, split.triangles.withUnsafeBytes { Data($0) })
            func vectors(_ id: Int) throws -> [V3] {
                try reader.values(id, "VEC3", count: count, zero: V3.zero) { try $0.vector() }
            }
            let pos = try vectors(position), n = try vectors(normal)
            let refined = pos + split.midpoints(pos, n)
            let normals = split.normals(n)
            try saveVectors(position, refined, bounds: true)
            try saveVectors(normal, normals)
            if let id = a["TEXCOORD_0"] {
                let uv = try reader.values(id, "VEC2", count: count, zero: V2.zero) { try V2($0.scalar(), $0.scalar(1)) }
                let mapped = uv + split.edges.map { (uv[$0.a] + uv[$0.b]) * 0.5 }
                replace(id, mapped.count, 5126, mapped.withUnsafeBytes { Data($0) })
            }
            if let j = a["JOINTS_0"], let w = a["WEIGHTS_0"] {
                guard [5121,5123].contains(try reader.accessor(j).componentType) else { throw GLTFError("Invalid joint format") }
                var joints = try reader.values(j, "VEC4", count: count, zero: SIMD4<UInt16>.zero) { e in
                    SIMD4(UInt16(e.unsigned()), UInt16(e.unsigned(1)), UInt16(e.unsigned(2)), UInt16(e.unsigned(3)))
                }
                var weights = try reader.values(w, "VEC4", count: count, zero: V4.zero) { try $0.vector4() }
                try split.transfer(joints: &joints, weights: &weights)
                replace(j, split.count, 5123, joints.withUnsafeBytes { Data($0) })
                replace(w, split.count, 5126, weights.withUnsafeBytes { Data($0) })
            }
            for target in p.targets ?? [] {
                let dn = try target["NORMAL"].map(vectors)
                let alt = dn.map { delta in n.indices.map { normalized(n[$0] + delta[$0]) } } ?? n
                if let id = target["NORMAL"], let dn {
                    let next = split.normals(alt)
                    try saveVectors(id, dn + (count..<split.count).map { next[$0] - normals[$0] })
                }
                if let id = target["POSITION"] {
                    let dp = try vectors(id)
                    let moved = pos.indices.map { pos[$0] + dp[$0] }
                    let extra = split.midpoints(moved, alt).enumerated().map { k, point in point - refined[count + k] }
                    try saveVectors(id, dp + extra, bounds: true)
                }
            }
        }
        var payload = Data()
        for i in layout.indices {
            let original = layout[i]
            let value = replacements[i] ?? binary.dropFirst(original.byteOffset ?? 0).prefix(original.byteLength)
            while !payload.count.isMultiple(of: 4) { payload.append(0) }
            views[i]["byteOffset"] = payload.count
            views[i]["byteLength"] = value.count
            payload.append(value)
        }
        var json = fields
        // Standard viewers see the dense mesh. Meridian reconstructs the
        // control cage from its prefix without storing a second skeleton.
        guard var meshes = fields["meshes"] as? [Row] else { throw GLTFError("Missing meshes") }
        var part = 0
        for m in meshes.indices {
            guard var rows = meshes[m]["primitives"] as? [Row] else { throw GLTFError("Missing primitives") }
            for j in rows.indices {
                defer { part += 1 }
                guard parts.contains(part) else { continue }
                var extras = rows[j]["extras"] as? Row ?? [:]
                extras["meridianControlVertices"] = try source.accessor(primitives[part].attributes["POSITION"]!).count
                rows[j]["extras"] = extras
            }
            meshes[m]["primitives"] = rows
        }
        json["meshes"] = meshes
        buffers[0]["byteLength"] = payload.count
        json["buffers"] = buffers
        json["bufferViews"] = views
        json["accessors"] = accessors
        let text = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])
        return try SurfaceCook.container(json: text, bin: payload)
    }
}
