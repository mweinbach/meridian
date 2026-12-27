import Foundation

extension USDLayer {
    /// Resolve point arrays once in their authored namespace. Mount the
    /// resulting frames only at live sites, never inside the library itself.
    mutating func expandInstancers(animated: Bool, maxSamples: Int, maxPrims: Int = 100_000) throws {
        let instancers = index.values.filter { $0.type == "PointInstancer" }.sorted { $0.path < $1.path }
        guard !instancers.isEmpty else { return }
        var expansion = USDPointExpansion(limit: maxPrims)
        for prim in instancers {
            let targets = prim.relationships["prototypes"] ?? []
            let models = targets.map { index[$0] }
            for (path, model) in zip(targets, models) {
                if model == nil { warnings.append("\(prim.path): missing prototype \(path)") }
                else if !prim.path.hasPrefix(path + "/"), prim.path != path { prototypes.insert(path) }
            }
            let frames = try USDPointAnimation.frames(
                prim, models: models, opening: metadata["startTimeCode"]?.number,
                animated: animated, maxSamples: maxSamples, maxPrims: maxPrims,
                budget: &expansion.pointSamples, warnings: &warnings)
            expansion.plans[prim.path] = frames
        }
        for prim in instancers {
            var ancestor: USDPrim? = prim
            while let p = ancestor, !prototypes.contains(p.path) { ancestor = p.parent }
            if ancestor == nil { try expansion.mount(prim, on: prim, layer: &self, active: [], depth: 0) }
        }
        // A closed loop of prototype roots has no scene occurrence to visit.
        for prim in instancers where !expansion.visited.contains(prim.path) && prototypes.contains(prim.path) {
            warnings.append("\(prim.path): unreachable PointInstancer prototype (unused or in a cycle)")
        }
    }
}

/// A frame is a small, synthetic Xform. Its sample buffers are shared by
/// every occurrence of the same nested instancer.
struct USDPointFrame {
    let model: USDPrim
    let attributes: [String: USDAttribute]
}

private struct USDPointExpansion {
    var plans: [String: [USDPointFrame]] = [:]
    var visited = Set<String>()
    var pointSamples = 1_000_000
    let limit: Int
    var count = 0
    var mountedSamples = 1_000_000

    mutating func mount(_ source: USDPrim, on prim: USDPrim, layer: inout USDLayer,
                        active: Set<String>, depth: Int) throws {
        guard let frames = plans[source.path] else { return }
        guard !active.contains(source.path) else {
            layer.warnings.append("\(prim.path): prototype cycle through \(source.path) skipped")
            return
        }
        visited.insert(source.path)
        let chain = active.union([source.path])
        for (i, point) in frames.enumerated() {
            let model = point.model
            guard !chain.contains(model.path), !source.path.hasPrefix(model.path + "/") else {
                layer.warnings.append("\(prim.path): prototype cycle through \(model.path) skipped")
                continue
            }
            var name = source.name + "_" + String(i)
            while layer.index[prim.path + "/" + name] != nil { name += "_" }
            let frame = try insert("Xform", name: name, under: prim, layer: &layer, depth: depth)
            mountedSamples -= point.attributes.values.reduce(0) { max($0, $1.samples.count) }
            guard mountedSamples >= 0 else { throw USDError("\(prim.path): nested instances exceed one million mounted samples") }
            frame.attributes = point.attributes
            // A library scope outside the mounted subtree can supply its look.
            var ancestor = model.parent
            while let p = ancestor, p !== source {
                if let binding = p.relationships["material:binding"] {
                    frame.relationships["material:binding"] = binding
                    break
                }
                ancestor = p.parent
            }
            try copy(model, under: frame, original: model.path, mounted: frame.path + "/" + model.name,
                     layer: &layer, active: chain, depth: depth + 1)
        }
    }

    private mutating func insert(_ type: String, name: String, under parent: USDPrim,
                                 layer: inout USDLayer, depth: Int) throws -> USDPrim {
        guard depth < 128 else { throw USDError("\(parent.path): instanced hierarchy deeper than 128 levels") }
        guard count < limit else { throw USDError("\(parent.path): PointInstancer expansion exceeds \(limit) prims") }
        count += 1
        let child = USDPrim(specifier: "def", type: type, name: name, path: parent.path + "/" + name)
        child.parent = parent
        layer.index[child.path] = child
        parent.children.append(child)
        return child
    }

    private mutating func copy(_ p: USDPrim, under parent: USDPrim, original: String, mounted: String,
                               layer: inout USDLayer, active: Set<String>, depth: Int) throws {
        guard p.specifier == "def" else { return }
        func remap(_ path: String) -> String { USDPrim.remap(path, from: original, to: mounted) }
        let copy = try insert(p.type, name: p.name, under: parent, layer: &layer, depth: depth)
        copy.metadata = p.metadata
        copy.relationships = p.relationships.mapValues { $0.map(remap) }
        copy.attributes = p.attributes.mapValues { attribute in
            guard !attribute.connections.isEmpty else { return attribute }
            var a = attribute
            a.connections = a.connections.map(remap)
            return a
        }
        copy.prototypePath = p.path
        for child in p.children where !layer.prototypes.contains(child.path) {
            try self.copy(child, under: copy, original: original, mounted: mounted,
                          layer: &layer, active: active, depth: depth + 1)
        }
        try mount(p, on: copy, layer: &layer, active: active, depth: depth)
    }
}
