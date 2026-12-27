@preconcurrency import CUFBX
import Foundation

/// Normalize once, on import. Saved projects contain a self-contained model
/// with the same skin, attachment and clip semantics as other Meridian rigs.
enum FBXImport {
    static func convert(_ data: Data) throws -> (Data, [String]) {
        var options = ufbx_load_opts(), error = ufbx_error()
        options.file_format = UFBX_FILE_FORMAT_FBX
        options.target_axes = ufbx_axes_right_handed_y_up
        options.target_unit_meters = 1
        options.geometry_transform_handling = UFBX_GEOMETRY_TRANSFORM_HANDLING_HELPER_NODES
        options.inherit_mode_handling = UFBX_INHERIT_MODE_HANDLING_HELPER_NODES
        options.generate_missing_normals = true
        options.index_error_handling = UFBX_INDEX_ERROR_HANDLING_ABORT_LOADING
        options.node_depth_limit = 256
        options.temp_allocator.memory_limit = 256 << 20
        options.result_allocator.memory_limit = 512 << 20
        // No file callbacks or external resources. Embedded images are copied
        // into the generated model, so reload never needs the source folder.
        guard let scene = data.withUnsafeBytes({ ufbx_load_memory($0.baseAddress, $0.count, &options, &error) }) else {
            throw failure(&error)
        }
        defer { ufbx_free_scene(scene) }
        let builder = FBXModel()
        let bytes = try builder.encode(scene)
        return (bytes, builder.warnings.sorted())
    }

    static func failure(_ error: inout ufbx_error) -> ModelingError {
        var message = [CChar](repeating: 0, count: 1024)
        _ = ufbx_format_error(&message, 1024, &error)
        return ModelingError("FBX: " + String(decoding: message.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }
}

private extension ufbx_string {
    var text: String { String(decoding: UnsafeRawBufferPointer(start: data, count: length), as: UTF8.self) }
}

private extension ufbx_vec3 {
    var floats: [Float] { [Float(x), Float(y), Float(z)] }
}

private extension ufbx_quat {
    var floats: [Float] { [Float(x), Float(y), Float(z), Float(w)] }
}

private final class FBXModel {
    typealias Row = [String: Any]
    var warnings = Set<String>()
    private var bin = Data(), views: [Row] = [], accessors: [Row] = []
    private var materials: [Row] = [], images: [Row] = [], skins: [Row] = []
    private var materialIDs: [UInt32: Int] = [:]
    private var remainingCorners = 8_388_608
    private var remainingDeltas = 8_388_608
    private var remainingWeights = 8_388_608
    private var remainingInfluences = 8_388_608
    private var morphs: [(node: UInt32, channels: [Blend])] = []

    /// One glTF target for each FBX in-between. glTF only needs a single
    /// weights sampler per mesh, even when several channels drive it.
    private struct Blend {
        let channel: UnsafeMutablePointer<ufbx_blend_channel>
        let keys: [ufbx_blend_keyframe]

        func weights(at value: Double) -> [Float] {
            if keys.count == 1 { return [Float(value / keys[0].target_weight)] }
            var result = [Float](repeating: 0, count: keys.count)
            let side = keys.indices.filter { value > 0 ? keys[$0].target_weight > 0 : keys[$0].target_weight < 0 }
            var previous: Int?, next: Int?
            for i in value > 0 ? side : Array(side.reversed()) {
                previous = next
                next = i
                if abs(keys[i].target_weight) > abs(value) { break }
            }
            if let next {
                let low = previous.map { keys[$0].target_weight } ?? 0
                let t = Float((value - low) / (keys[next].target_weight - low))
                result[next] = t
                if let previous { result[previous] = 1 - t }
            }
            return result
        }
    }

    private func blends(_ mesh: ufbx_mesh) throws -> [Blend] {
        var result: [Blend] = []
        guard mesh.num_triangles > 0, mesh.num_triangles <= remainingCorners / 3 else {
            throw ModelingError("FBX needs a mesh within the 8M corner budget")
        }
        for i in 0..<mesh.blend_deformers.count {
            let channels = mesh.blend_deformers.data[i]!.pointee.channels
            for j in 0..<channels.count {
                let ptr = channels.data[j]!, keys = ptr.pointee.keyframes
                guard keys.count > 0 else { warnings.insert("Empty FBX blend channels were omitted."); continue }
                guard keys.count <= remainingDeltas / (mesh.num_triangles * 3) else {
                    throw ModelingError("FBX exceeds 8M morph corner offsets. Split the mesh or remove unused shapes.")
                }
                remainingDeltas -= keys.count * mesh.num_triangles * 3
                let frames = Array(UnsafeBufferPointer(start: keys.data, count: keys.count))
                guard frames.allSatisfy({ $0.target_weight.isFinite && $0.target_weight != 0 }),
                      zip(frames, frames.dropFirst()).allSatisfy({ $0.target_weight < $1.target_weight }) else {
                    throw ModelingError("FBX blend channel \(ptr.pointee.name.text) needs distinct nonzero target weights")
                }
                if frames.count > 1 { warnings.insert("Progressive FBX shapes were split into targets and sampled at 60 Hz.") }
                result.append(Blend(channel: ptr, keys: frames))
            }
        }
        return result
    }

    private func view(_ data: Data) -> Int {
        while bin.count % 4 != 0 { bin.append(0) }
        views.append(["buffer": 0, "byteOffset": bin.count, "byteLength": data.count])
        bin.append(data)
        return views.count - 1
    }

    private func accessor<T: BitwiseCopyable>(_ values: [T], _ type: String, _ width: Int, bounds: Bool = false) -> Int {
        let index = values.withUnsafeBufferPointer { view(Data(buffer: $0)) }
        var row: Row = ["bufferView": index, "componentType": T.self == UInt16.self ? 5123 : 5126,
                        "type": type, "count": values.count / width]
        if bounds, let floats = values as? [Float] {
            var lo = Array(floats.prefix(width)), hi = lo
            for i in floats.indices {
                lo[i % width] = min(lo[i % width], floats[i])
                hi[i % width] = max(hi[i % width], floats[i])
            }
            row["min"] = lo
            row["max"] = hi
        }
        accessors.append(row)
        return accessors.count - 1
    }

    func encode(_ scene: UnsafeMutablePointer<ufbx_scene>) throws -> Data {
        let source = scene.pointee
        guard source.nodes.count <= 100_000, source.anim_stacks.count <= 256 else {
            throw ModelingError("FBX exceeds 100000 scene nodes or 256 animation takes")
        }
        guard source.meshes.count > 0 else { throw ModelingError("FBX contains no polygon meshes") }
        guard source.cache_deformers.count == 0 else {
            throw ModelingError("FBX vertex caches are unsupported. Bake them to Alembic.")
        }
        if source.lights.count + source.cameras.count > 0 { warnings.insert("FBX lights and cameras are omitted.") }
        if source.constraints.count > 0 {
            warnings.insert("Imported evaluated FBX tracks. Rig controls and constraint relationships are omitted.")
        }
        var nodes: [Row] = [], meshes: [Row] = []
        for i in 0..<source.nodes.count {
            try Task.checkCancellation()
            let node = source.nodes.data[i]!.pointee
            let local = node.local_transform
            var row: Row = ["name": node.name.text, "translation": local.translation.floats,
                            "rotation": local.rotation.floats, "scale": local.scale.floats]
            if node.children.count > 0 {
                row["children"] = (0..<node.children.count).map { Int(node.children.data[$0]!.pointee.typed_id) }
            }
            if let mesh = node.mesh {
                let blends = try blends(mesh.pointee)
                let parts = try primitives(mesh, node: node, blends: blends)
                row["mesh"] = meshes.count
                var geometry: Row = ["name": node.name.text, "primitives": parts]
                if !blends.isEmpty {
                    var names: [String] = []
                    for blend in blends {
                        let name = blend.channel.pointee.name.text
                        for key in blend.keys {
                            guard let geometry = key.shape else { throw ModelingError("FBX shape is missing on \(node.name.text)") }
                            let target = geometry.pointee.name.text
                            let label = blend.keys.count == 1 && !name.isEmpty ? name : target
                            names.append(label.isEmpty ? "Shape \(names.count + 1)" : label)
                        }
                    }
                    geometry["extras"] = ["targetNames": names]
                    geometry["weights"] = blends.flatMap { $0.keys.map { Float($0.effective_weight) } }
                    morphs.append((node.typed_id, blends))
                }
                meshes.append(geometry)
                if mesh.pointee.skin_deformers.count > 0 {
                    row["skin"] = try addSkin(mesh.pointee.skin_deformers.data[0]!.pointee)
                }
            }
            nodes.append(row)
        }
        guard !meshes.isEmpty else { throw ModelingError("FBX has no mesh instances") }
        let animations = try clips(scene)
        var root: Row = ["asset": ["version": "2.0", "generator": "Meridian FBX"],
                         "scene": 0, "scenes": [["nodes": [Int(source.root_node.pointee.typed_id)]]],
                         "nodes": nodes, "meshes": meshes, "accessors": accessors, "bufferViews": views,
                         "buffers": [["byteLength": bin.count]]]
        if !materials.isEmpty { root["materials"] = materials }
        if !images.isEmpty { root["images"] = images; root["textures"] = images.indices.map { ["source": $0] } }
        if !skins.isEmpty { root["skins"] = skins }
        if !animations.isEmpty { root["animations"] = animations }
        guard JSONSerialization.isValidJSONObject(root) else { throw ModelingError("FBX contains non-finite model data") }
        return AnimatedGLB.container(try JSONSerialization.data(withJSONObject: root, options: .sortedKeys), bin)
    }

    private func material(_ source: ufbx_material?) -> Int {
        if let source, let id = materialIDs[source.typed_id] { return id }
        func factor(_ map: ufbx_material_map?, _ fallback: Double) -> Double {
            guard let map, map.has_value else { return fallback }
            return min(1, max(0, map.value_real))
        }
        let pbr = source?.pbr
        let tint = pbr?.base_color
        let rgb = tint.flatMap { $0.has_value ? $0.value_vec3.floats : nil } ?? [1, 1, 1]
        let color = rgb.map { min(1, max(0, $0 * Float(factor(pbr?.base_factor, 1)))) }
        let alpha = factor(pbr?.opacity, 1)
        var look: Row = ["baseColorFactor": color + [Float(alpha)], "metallicFactor": factor(pbr?.metalness, 0),
                         "roughnessFactor": factor(pbr?.roughness, 0.7)]
        if let map = tint?.texture?.pointee {
            let blob = map.content
            if let bytes = blob.data, blob.size > 0 {
                let data = Data(bytes: bytes, count: blob.size)
                let png = data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
                if png || data.starts(with: [255, 216]) {
                    look["baseColorTexture"] = ["index": images.count]
                    images.append(["bufferView": view(data), "mimeType": png ? "image/png" : "image/jpeg"])
                } else { warnings.insert("Only PNG and JPEG embedded base color maps are supported.") }
            } else {
                let file = map.relative_filename.text.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last
                let reference = file.map { " (\($0.prefix(100)))" } ?? ""
                warnings.insert("External FBX base color map\(reference) omitted. Embed a PNG or JPEG for a portable model.")
            }
        }
        if (source?.textures.count ?? 0) > (tint?.texture == nil ? 0 : 1) {
            warnings.insert("Only the embedded base color texture is mapped.")
        }
        var row: Row = ["name": source?.name.text ?? "Default", "pbrMetallicRoughness": look, "doubleSided": true]
        if alpha < 1 { row["alphaMode"] = "BLEND" }
        let index = materials.count
        if let source { materialIDs[source.typed_id] = index }
        materials.append(row)
        return index
    }

    private func addSkin(_ skin: ufbx_skin_deformer) throws -> Int {
        guard skin.skinning_method == UFBX_SKINNING_METHOD_LINEAR || skin.skinning_method == UFBX_SKINNING_METHOD_RIGID,
              (1...65536).contains(skin.clusters.count) else { throw ModelingError("FBX needs a linear or rigid skin with 1…65536 joints") }
        var matrices: [Float] = [], bones: [UInt32] = []
        for i in 0..<skin.clusters.count {
            let cluster = skin.clusters.data[i]!.pointee
            guard let bone = cluster.bone_node else { throw ModelingError("FBX skin has a missing bone") }
            bones.append(bone.pointee.typed_id)
            let m = cluster.geometry_to_bone
            matrices += [Float(m.m00), Float(m.m10), Float(m.m20), 0, Float(m.m01), Float(m.m11), Float(m.m21), 0,
                         Float(m.m02), Float(m.m12), Float(m.m22), 0, Float(m.m03), Float(m.m13), Float(m.m23), 1]
        }
        skins.append(["joints": bones, "inverseBindMatrices": accessor(matrices, "MAT4", 16)])
        return skins.count - 1
    }

    private func primitives(_ ptr: UnsafeMutablePointer<ufbx_mesh>, node: ufbx_node, blends: [Blend]) throws -> [Row] {
        var mesh = ptr.pointee
        guard mesh.num_triangles > 0, mesh.num_triangles <= remainingCorners / 3,
              mesh.vertex_position.exists, mesh.vertex_normal.exists else {
            throw ModelingError("FBX mesh \(node.name.text) needs triangles within the 8M corner budget")
        }
        remainingCorners -= mesh.num_triangles * 3
        guard mesh.skin_deformers.count <= 1 else { throw ModelingError("Multiple skin deformers on one FBX mesh") }
        let skin = mesh.skin_deformers.count > 0 ? mesh.skin_deformers.data[0]?.pointee : nil
        let sets = ((skin?.max_weights_per_vertex ?? 0) + 3) / 4
        guard sets <= remainingInfluences / (mesh.num_triangles * 3) else { throw ModelingError("Oversized FBX influence palette") }
        remainingInfluences -= sets * mesh.num_triangles * 3
        var result: [Row] = []
        var triangles = [UInt32](repeating: 0, count: mesh.max_face_triangles * 3)
        for i in 0..<mesh.material_parts.count {
            let group = mesh.material_parts.data[i]
            guard group.num_triangles != 0 else { continue }
            var positions: [Float] = [], normals: [Float] = [], uv: [Float] = [], vertices: [Int] = []
            var joints = [[UInt16]](repeating: [], count: sets), weights = [[Float]](repeating: [], count: sets)
            for f in 0..<group.num_faces {
                if f.isMultiple(of: 4096) { try Task.checkCancellation() }
                let face = mesh.faces.data[Int(group.face_indices.data[f])]
                guard face.num_indices >= 3 else { continue }
                let count = triangles.withUnsafeMutableBufferPointer {
                    ufbx_triangulate_face($0.baseAddress, $0.count, ptr, face)
                }
                for corner in triangles.prefix(Int(count) * 3) {
                    let c = Int(corner)
                    positions += ufbx_get_vertex_vec3(&mesh.vertex_position, c).floats
                    normals += ufbx_get_vertex_vec3(&mesh.vertex_normal, c).floats
                    if mesh.vertex_uv.exists {
                        let tex = ufbx_get_vertex_vec2(&mesh.vertex_uv, c)
                        uv += [Float(tex.x), Float(1 - tex.y)]
                    }
                    let vertex = Int(mesh.vertex_indices.data[c])
                    if !blends.isEmpty { vertices.append(vertex) }
                    if let skin {
                        guard vertex < skin.vertices.count, skin.clusters.count <= 65536 else { throw ModelingError("Invalid FBX skin") }
                        let span = skin.vertices.data[vertex]
                        guard span.num_weights > 0 else { throw ModelingError("FBX skin has unweighted vertices") }
                        for set in 0..<sets {
                            var ids = SIMD4<UInt16>.zero, w = V4.zero
                            for j in 0..<4 where set * 4 + j < Int(span.num_weights) {
                                let item = skin.weights.data[Int(span.weight_begin) + set * 4 + j]
                                guard Int(item.cluster_index) < skin.clusters.count else { throw ModelingError("Invalid FBX joint index") }
                                ids[j] = UInt16(item.cluster_index)
                                w[j] = Float(item.weight)
                            }
                            joints[set] += [ids.x, ids.y, ids.z, ids.w]
                            weights[set] += [w.x, w.y, w.z, w.w]
                        }
                    }
                }
            }
            guard !positions.isEmpty else { throw ModelingError("FBX triangulation produced no faces") }
            var attributes = ["POSITION": accessor(positions, "VEC3", 3, bounds: true), "NORMAL": accessor(normals, "VEC3", 3)]
            if !uv.isEmpty { attributes["TEXCOORD_0"] = accessor(uv, "VEC2", 2) }
            for set in joints.indices {
                attributes["JOINTS_\(set)"] = accessor(joints[set], "VEC4", 4)
                attributes["WEIGHTS_\(set)"] = accessor(weights[set], "VEC4", 4)
            }
            let slot = Int(group.index)
            let surface = slot < node.materials.count ? node.materials.data[slot]?.pointee : nil
            var primitive: Row = ["attributes": attributes, "material": material(surface)]
            if !blends.isEmpty {
                var targets: [[String: Int]] = []
                for key in blends.flatMap(\.keys) {
                    try Task.checkCancellation()
                    guard let shape = key.shape else { throw ModelingError("Missing FBX shape on \(node.name.text)") }
                    var offsets: [Float] = [], deltas: [Float] = []
                    for point in vertices {
                        let index = Int(ufbx_get_blend_shape_offset_index(shape, point))
                        let src = shape.pointee
                        offsets += index < src.position_offsets.count ? src.position_offsets.data[index].floats : [0, 0, 0]
                        if src.normal_offsets.count > 0 {
                            deltas += index < src.normal_offsets.count ? src.normal_offsets.data[index].floats : [0, 0, 0]
                        }
                    }
                    var target = ["POSITION": accessor(offsets, "VEC3", 3, bounds: true)]
                    if !deltas.isEmpty { target["NORMAL"] = accessor(deltas, "VEC3", 3) }
                    targets.append(target)
                }
                primitive["targets"] = targets
            }
            result.append(primitive)
        }
        return result
    }

    /// Bake pivots, layered Euler curves, pre/post rotations and scale
    /// inheritance into local TRS keys. Keep each take's clock independent.
    private func clips(_ scene: UnsafeMutablePointer<ufbx_scene>) throws -> [Row] {
        var animations: [Row] = []
        let stacks = scene.pointee.anim_stacks
        for i in 0..<stacks.count {
            let stack = stacks.data[i]!.pointee
            try Task.checkCancellation()
            var options = ufbx_bake_opts(), error = ufbx_error()
            options.resample_rate = 60
            options.temp_allocator.memory_limit = 128 << 20
            options.result_allocator.memory_limit = 128 << 20
            guard let bake = ufbx_bake_anim(scene, stack.anim, &options, &error) else { throw FBXImport.failure(&error) }
            defer { ufbx_free_baked_anim(bake) }
            let take = bake.pointee
            var channels: [Row] = [], samplers: [Row] = []
            let origin = take.playback_duration > 0 ? take.playback_time_begin : take.key_time_min
            func channel(_ node: UInt32, _ path: String, _ times: [Double], _ values: [Float], morphCount: Int = 0) {
                guard !times.isEmpty else { return }
                var t: [Float] = [], v: [Float] = []
                let width = morphCount > 0 ? morphCount : (path == "rotation" ? 4 : 3)
                for (j, seconds) in times.enumerated() {
                    let time = Float(max(0, seconds - origin))
                    if t.last == time { t.removeLast(); v.removeLast(width) }
                    t.append(time)
                    v += values[(j * width)..<((j + 1) * width)]
                }
                // A take can hold its final pose beyond the last authored
                // key. Keep that pause when the engine derives clip duration.
                let end = Float(take.playback_duration)
                if end.isFinite, end > (t.last ?? 0), !t.isEmpty {
                    t.append(end)
                    let last = Array(v.suffix(width))
                    v += last
                }
                let output = morphCount > 0 ? accessor(v, "SCALAR", 1) : accessor(v, "VEC\(width)", width)
                samplers.append(["input": accessor(t, "SCALAR", 1, bounds: true), "output": output])
                channels.append(["sampler": samplers.count - 1, "target": ["node": node, "path": path]])
            }
            for j in 0..<take.nodes.count {
                let n = take.nodes.data[j], id = n.typed_id
                let p = UnsafeBufferPointer(start: n.translation_keys.data, count: n.translation_keys.count)
                let q = UnsafeBufferPointer(start: n.rotation_keys.data, count: n.rotation_keys.count)
                let s = UnsafeBufferPointer(start: n.scale_keys.data, count: n.scale_keys.count)
                channel(id, "translation", p.map(\.time), p.flatMap { $0.value.floats })
                channel(id, "rotation", q.map(\.time), q.flatMap { $0.value.floats })
                channel(id, "scale", s.map(\.time), s.flatMap { $0.value.floats })
            }
            for morph in morphs {
                var times = Set<Double>()
                let width = morph.channels.reduce(0) { $0 + $1.keys.count }
                for blend in morph.channels {
                    guard let element = ufbx_find_baked_element_by_element_id(bake, blend.channel.pointee.element_id) else { continue }
                    let props = element.pointee.props
                    for j in 0..<props.count where props.data[j].name.text == "DeformPercent" {
                        let keys = props.data[j].keys
                        for k in 0..<keys.count { times.insert(keys.data[k].time) }
                    }
                }
                guard !times.isEmpty else { continue }
                let duration = take.playback_duration > 0 ? take.playback_duration : take.key_time_max - origin
                guard duration.isFinite, duration >= 0, duration <= 86_400,
                      duration * 60 <= Double(remainingWeights / width) else {
                    throw ModelingError("Shorten the FBX take. Morph animation exceeds 24 hours or 8M sampled weights.")
                }
                for tick in 0..<Int(ceil(duration * 60)) { times.insert(origin + Double(tick) / 60) }
                times.insert(origin + duration)
                guard times.count <= remainingWeights / width else { throw ModelingError("FBX exceeds 8M sampled morph weights") }
                remainingWeights -= times.count * width
                let samples = times.sorted()
                var values: [Float] = []
                for (index, time) in samples.enumerated() {
                    if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                    for blend in morph.channels {
                        let value = ufbx_evaluate_blend_weight(stack.anim, blend.channel, time)
                        values += blend.weights(at: value)
                    }
                }
                channel(morph.node, "weights", samples, values, morphCount: width)
            }
            if !channels.isEmpty { animations.append(["name": stack.name.text, "channels": channels, "samplers": samplers]) }
        }
        return animations
    }
}
