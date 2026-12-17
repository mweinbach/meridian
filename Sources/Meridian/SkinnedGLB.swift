import Foundation

/// A bound shape as a binary glTF: one mesh node carrying the skin and the
/// shape keys as morph targets, and a node per joint. The engine loads these
/// bytes through its own glTF importer, so a bound shape is the same `Model`
/// an imported skin is, and exporters repack the bytes like a source file.
enum SkinnedGLB {
    typealias Object = [String: Any]

    static func data(_ surface: SkinnedSurface, skeleton: Skeleton, name: String, skinning: SkinBinding.Skinning) throws -> Data {
        var bin = Data(), views: [Object] = [], accessors: [Object] = []
        func accessor<T>(_ values: [T], type: String, component: Int, count: Int, bounds: (low: V3, high: V3)? = nil,
                         target: Int? = nil) -> Int {
            while bin.count % 4 != 0 { bin.append(0) }
            var view: Object = ["buffer": 0, "byteOffset": bin.count, "byteLength": values.count * MemoryLayout<T>.stride]
            if let target { view["target"] = target }
            values.withUnsafeBufferPointer { bin.append(Data(buffer: $0)) }
            views.append(view)
            var entry: Object = ["bufferView": views.count - 1, "componentType": component, "count": count, "type": type]
            if let (low, high) = bounds {
                entry["min"] = [Double(low.x), Double(low.y), Double(low.z)]
                entry["max"] = [Double(high.x), Double(high.y), Double(high.z)]
            }
            accessors.append(entry)
            return accessors.count - 1
        }
        func vectors(_ values: [V3], bounds: Bool = false) -> Int {
            let low = values.reduce(V3(repeating: .infinity)) { pointwiseMin($0, $1) }
            let high = values.reduce(V3(repeating: -.infinity)) { pointwiseMax($0, $1) }
            return accessor(values.flatMap { [$0.x, $0.y, $0.z] }, type: "VEC3", component: 5126, count: values.count,
                            bounds: bounds ? (low, high) : nil, target: 34962)
        }
        func floats(_ v: V3) -> [Double] { [Double(v.x), Double(v.y), Double(v.z)] }

        let vertices = surface.mesh.vertices, count = vertices.count
        var attributes: [String: Int] = ["POSITION": vectors(vertices.map(\.position), bounds: true),
                                         "NORMAL": vectors(vertices.map(\.normal))]
        attributes["TEXCOORD_0"] = accessor(vertices.flatMap { [$0.uv.x, $0.uv.y] }, type: "VEC2", component: 5126,
                                            count: count, target: 34962)
        attributes["JOINTS_0"] = accessor(surface.joints.flatMap { [$0.x, $0.y, $0.z, $0.w] }, type: "VEC4", component: 5123,
                                          count: count, target: 34962)
        attributes["WEIGHTS_0"] = accessor(surface.weights.flatMap { [$0.x, $0.y, $0.z, $0.w] }, type: "VEC4", component: 5126,
                                           count: count, target: 34962)
        var primitive: Object = ["attributes": attributes, "mode": 4,
                                 "indices": accessor(surface.mesh.indices, type: "SCALAR", component: 5125,
                                                     count: surface.mesh.indices.count, target: 34963)]
        var mesh: Object = [:]
        if !surface.keys.isEmpty {
            primitive["targets"] = surface.keys.map { ["POSITION": vectors($0.positions, bounds: true), "NORMAL": vectors($0.normals)] }
            mesh["weights"] = surface.keys.map { Double($0.value) }
            mesh["extras"] = ["targetNames": surface.keys.map(\.name)]
        }
        mesh["primitives"] = [primitive]

        // Node 0 is the mesh, so a morph curve finds it by name before any joint.
        let world = skeleton.restWorld, parents = skeleton.parents
        var nodes: [Object] = [["name": name, "mesh": 0, "skin": 0]]
        for (i, joint) in skeleton.joints.enumerated() {
            let q = joint.rotation ?? .identity
            var node: Object = ["name": joint.name, "translation": floats(joint.position), "rotation": [q.x, q.y, q.z, q.w],
                                "scale": floats(joint.scale ?? V3(repeating: 1))]
            let children = skeleton.joints.indices.filter { parents[$0] == i }.map { $0 + 1 }
            if !children.isEmpty { node["children"] = children }
            var extras: Object = [:]
            if let limit = joint.limit { extras["meridianLimit"] = ["min": limit.min, "max": limit.max] }
            if let tail = joint.tail { extras["meridianTail"] = floats(tail) }
            if !extras.isEmpty { node["extras"] = extras }
            nodes.append(node)
        }
        let inverse = try world.flatMap { frame -> [Float] in
            let m = try frame.inverted()
            return [m.x.x, m.x.y, m.x.z, 0, m.y.x, m.y.y, m.y.z, 0, m.z.x, m.z.y, m.z.z, 0, m.t.x, m.t.y, m.t.z, 1]
        }
        var skin: Object = ["joints": Array(1...skeleton.joints.count),
                            "inverseBindMatrices": accessor(inverse, type: "MAT4", component: 5126, count: world.count)]
        if skinning == .dualQuaternion { skin["extras"] = ["meridianSkinning": "dualQuaternion"] }
        while bin.count % 4 != 0 { bin.append(0) }
        let json: Object = [
            "asset": ["version": "2.0", "generator": "Meridian"], "scene": 0,
            "scenes": [["nodes": [0] + skeleton.joints.indices.filter { parents[$0] < 0 }.map { $0 + 1 }]],
            "nodes": nodes, "meshes": [mesh], "skins": [skin], "accessors": accessors, "bufferViews": views,
            "buffers": [["byteLength": bin.count]]
        ]
        return AnimatedGLB.container(try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]), bin)
    }
}
