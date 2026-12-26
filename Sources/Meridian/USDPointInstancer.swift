import Foundation

extension USDLayer {
    /// Give each live point a frame in the stage. Keep prototype roots in the
    /// index for bindings, but never draw them as additional instances.
    mutating func expandInstancers() throws {
        let time = metadata["startTimeCode"]?.number ?? 0
        let instancers = index.values.filter { $0.type == "PointInstancer" }.sorted { $0.path < $1.path }
        for prim in instancers {
            let targets = prim.relationships["prototypes"] ?? []
            let models = targets.map { index[$0] }
            for (path, model) in zip(targets, models) {
                if model == nil { warnings.append("\(prim.path): missing prototype \(path)") }
                else { prototypes.insert(path) }
            }
            func items(_ key: String) -> [USDValue] {
                prim.attributes[key]?.interpolated(at: time)?.items ?? []
            }
            let indices = items("protoIndices"), positions = items("positions")
            let scales = items("scales"), ids = items("ids")
            let rotations = items(prim.attributes["orientationsf"] == nil ? "orientations" : "orientationsf")
            guard !models.isEmpty, !positions.isEmpty, positions.count == indices.count,
                  [scales, ids, rotations].allSatisfy({ $0.isEmpty || $0.count == positions.count }) else {
                warnings.append("\(prim.path): PointInstancer needs prototypes and matching per-point arrays")
                continue
            }
            if prim.attributes.values.contains(where: { $0.samples.count > 1 }) {
                warnings.append("\(prim.path): PointInstancer arrays sampled at \(time)")
            }
            var hidden = Set(items("invisibleIds").compactMap(\.number))
            hidden.formUnion(prim.metadata["inactiveIds"]?.numbers ?? [])
            var invalid = Set<Double>()
            for (i, item) in indices.enumerated() {
                let id = ids.isEmpty ? Double(i) : ids[i].number
                guard let id, !hidden.contains(id) else { continue }
                guard let number = item.number, let n = Int(exactly: number), models.indices.contains(n),
                      let model = models[n], model.metadata["active"]?.number != 0 else {
                    let number = item.number ?? -1
                    if invalid.insert(number).inserted {
                        warnings.append("\(prim.path): point \(i) has missing or invalid prototype \(number)")
                    }
                    continue
                }
                guard positions[i].v3 != nil, scales.isEmpty || scales[i].v3 != nil,
                      rotations.isEmpty || rotations[i].numbers.count == 4 && rotations[i].numbers.contains(where: { $0 != 0 }) else {
                    warnings.append("\(prim.path): invalid transform for point \(i)")
                    continue
                }
                var name = prim.name + "_" + String(i)
                while index[prim.path + "/" + name] != nil { name += "_" }
                let frame = USDPrim(specifier: "def", type: "Xform", name: name, path: prim.path + "/" + name)
                frame.parent = prim
                var order: [USDValue] = []
                func op(_ key: String, _ value: USDValue) {
                    frame.attributes[key] = USDAttribute(value: value)
                    order.append(.token(key))
                }
                op("xformOp:translate", positions[i])
                if !rotations.isEmpty { op("xformOp:orient", rotations[i]) }
                if !scales.isEmpty { op("xformOp:scale", scales[i]) }
                frame.attributes["xformOpOrder"] = USDAttribute(value: .list(order))
                // A prototype under a library scope can inherit its binding
                // from outside the subtree that gets copied.
                var ancestor = model.parent
                while let p = ancestor, p !== prim {
                    if let binding = p.relationships["material:binding"] {
                        frame.relationships["material:binding"] = binding
                        break
                    }
                    ancestor = p.parent
                }
                index[frame.path] = frame
                let target = frame.path + "/" + model.name
                try duplicate(model, under: frame, original: model.path, mounted: target)
                prim.children.append(frame)
            }
        }
    }

    private mutating func duplicate(_ p: USDPrim, under parent: USDPrim, original: String, mounted: String) throws {
        guard index.count < 1_000_000 else { throw USDError("\(parent.path): too many instanced prims") }
        guard p.type != "PointInstancer" else { throw USDError("\(p.path): nested PointInstancer prototypes are not supported") }
        func remap(_ path: String) -> String { USDPrim.remap(path, from: original, to: mounted) }
        let copy = USDPrim(specifier: p.specifier, type: p.type, name: p.name, path: remap(p.path))
        copy.parent = parent
        copy.metadata = p.metadata
        copy.relationships = p.relationships.mapValues { $0.map(remap) }
        copy.attributes = p.attributes.mapValues { attribute in
            var a = attribute
            a.connections = a.connections.map(remap)
            return a
        }
        index[copy.path] = copy
        parent.children.append(copy)
        for child in p.children { try duplicate(child, under: copy, original: original, mounted: mounted) }
    }
}
