import Foundation

/// Per-sample coverage after the independent tracks above this one.
private struct EditPassMapping {
    let width, height: Int
    let track: EditVideoClip?
    let weight: Float
    let remaining: [Float]

    func forEachPixel(_ visit: (Int, Int, Float) -> Void) {
        if let track {
            track.forEachPixel(width: width, height: height) { dst, src in
                let share = remaining[dst] * weight
                if share > 0 { visit(dst, src, share) }
            }
        } else if remaining.isEmpty {
            for i in 0..<(width * height) { visit(i, i, weight) }
        } else {
            for i in remaining.indices where remaining[i] > 0 { visit(i, i, remaining[i] * weight) }
        }
    }

    func accumulate(_ src: [V3], into dst: inout [V3]) {
        if dst.isEmpty { dst = Array(repeating: .zero, count: src.count) }
        forEachPixel { i, j, share in dst[i] += src[j] * share }
    }

    func accumulate(_ src: [Float], into dst: inout [Float]) {
        if dst.isEmpty { dst = Array(repeating: 0, count: src.count) }
        forEachPixel { i, j, share in dst[i] += src[j] * share }
    }
}

/// Master masks belong to individual grade layers. Evaluate the whole predicate
/// against each source before adding coverage: an object in A cannot satisfy
/// the depth test in B. This also keeps the grade independent of EXR rank limits.
struct EditGradeMask {
    var coverage = [Float]()
    var mist = [Float]()

    fileprivate mutating func add(_ layer: CompositeLayer, data: PassFrame, mapping: EditPassMapping) {
        let count = data.width * data.height
        let mask = CompositeOps.buildMask(layer.mask, width: data.width, height: data.height,
                                          passes: data, threads: nil)
        if coverage.isEmpty { coverage = [Float](repeating: 0, count: count) }
        if case .mist(let grade) = layer.kind {
            if mist.isEmpty { mist = [Float](repeating: 0, count: count) }
            mapping.forEachPixel { dst, src, weight in
                let share = (mask?[src] ?? 1) * weight
                coverage[dst] += share
                mist[dst] += share * CompositeOps.mistFactor(grade, depth: data.depth[src])
            }
        } else if let mask {
            mapping.forEachPixel { dst, src, weight in coverage[dst] += mask[src] * weight }
        }
    }

    mutating func normalize(by total: Float) {
        for i in coverage.indices {
            if !mist.isEmpty, coverage[i] > 0 { mist[i] /= coverage[i] }
            coverage[i] = min(1, coverage[i] / total)
        }
    }
}

/// Integrate lighting and object coverage with the same transition and shutter
/// weights as beauty. Keep one complete surface sample for geometry.
struct EditPassExposure {
    let master: CompositeStack?
    let requested: [RenderPass]
    private let graphPasses: Set<RenderPass>
    private var total: Float = 0
    private var masks = [Int: EditGradeMask]()
    private var output = PassFrame(width: 0, height: 0)
    private var names = Set<String>()
    private var overflow = [Int: [UInt32: Float]]()

    init(master: CompositeStack?, requested: [RenderPass] = []) {
        self.master = master
        self.requested = requested
        graphPasses = master?.graph == nil ? [] : master?.requiredPasses ?? []
    }

    /// The shutter counts a pose once, including the unfilled part of a fade.
    mutating func add(_ layers: [EditPassLayer], weight: Float) {
        total += weight
        guard weight > 0, let frame = layers.lazy.compactMap(\.data).first else { return }
        let w = frame.width, h = frame.height
        // Independent tracks draw over the primary dissolve. Walk them front
        // to back, then apply the remaining share to both dissolve sources.
        var remaining = [Float]()
        for layer in layers.reversed() where layer.weight > 0 {
            guard let track = layer.track else { continue }
            if remaining.isEmpty { remaining = Array(repeating: 1, count: w * h) }
            if let data = layer.data {
                add(data, mapping: EditPassMapping(width: w, height: h, track: track,
                                                   weight: layer.weight * weight, remaining: remaining))
            }
            track.forEachPixel(width: w, height: h) { dst, _ in
                remaining[dst] *= 1 - layer.weight
            }
        }
        for layer in layers where layer.track == nil && layer.weight > 0 {
            guard let data = layer.data else { continue }
            add(data, mapping: EditPassMapping(width: w, height: h, track: nil,
                                               weight: layer.weight * weight, remaining: remaining))
        }
    }

    private mutating func add(_ data: PassFrame, mapping: EditPassMapping) {
        if let master, master.graph == nil {
            for (i, effect) in master.layers.enumerated() where !effect.requiredPasses.isEmpty {
                masks[i, default: EditGradeMask()].add(effect, data: data, mapping: mapping)
            }
        }
        if !requested.isEmpty || !graphPasses.isEmpty { merge(data, mapping: mapping) }
    }

    /// Finish one output frame. The master grade still runs only once, after
    /// the shutter closes. Internal grade and surface-selection passes stay private.
    mutating func finish() -> PassFrame? {
        guard total > 0 else { return nil }
        for i in Array(masks.keys) { masks[i]?.normalize(by: total) }
        guard output.width > 0 else { return nil }
        for i in output.depth.indices where output.depth[i] == .infinity {
            output.depth[i] = PassFrame.background
        }
        let scale = 1 / total
        if scale != 1 {
            for key in Self.colors { Self.scale(&output[keyPath: key], by: scale) }
            for key in Self.scalars { Self.scale(&output[keyPath: key], by: scale) }
        }
        if !output.matte.isEmpty {
            output.names = names.sorted()
            Self.rankObjects(&output.matte, scale: scale, overflow: overflow)
        }
        return output.keeping(requested)
    }

    func grade(_ image: HDRFrame, settings: RenderSettings, frameIndex: Int, assetRoot: URL?) throws -> HDRFrame {
        guard let master else { return image }
        return try Compositor.compose(master, to: image.resampled(to: settings), passes: graphPasses.isEmpty ? nil : output,
                                      editMasks: masks, frameIndex: frameIndex, threads: nil, imageRoot: assetRoot) { path in
            guard let assetRoot else { throw CompositeError("lut3d.path \"\(path)\": no LUT resolver provided") }
            return try Compositor.loadLUT(path, root: assetRoot)
        }
    }

    func gradeForJob(_ image: HDRFrame, settings: RenderSettings, frameIndex: Int, assetRoot: URL) throws -> HDRFrame {
        do { return try grade(image, settings: settings, frameIndex: frameIndex, assetRoot: assetRoot) }
        catch let error as CompositeError { throw RenderJobError("grade: \(error.message)") }
    }

    private static var colors: [WritableKeyPath<PassFrame, [V3]>] { [
        \.albedo, \.emission, \.diffuse, \.specular, \.indirect
    ] }
    private static var scalars: [WritableKeyPath<PassFrame, [Float]>] { [\.ao, \.mist, \.shadow] }

    private static func scale(_ values: inout [V3], by factor: Float) {
        for i in values.indices { values[i] *= factor }
    }

    private static func scale(_ values: inout [Float], by factor: Float) {
        for i in values.indices { values[i] *= factor }
    }

    private mutating func merge(_ sample: PassFrame, mapping: EditPassMapping) {
        if output.width == 0 {
            output = PassFrame(width: sample.width, height: sample.height)
            if requested.contains(.object) || graphPasses.contains(.object) {
                output.matte = Array(repeating: (0, 0), count: sample.matte.count)
            }
        }
        for key in Self.colors where !sample[keyPath: key].isEmpty {
            mapping.accumulate(sample[keyPath: key], into: &output[keyPath: key])
        }
        for key in Self.scalars where !sample[keyPath: key].isEmpty {
            mapping.accumulate(sample[keyPath: key], into: &output[keyPath: key])
        }
        if !sample.depth.isEmpty {
            // Depth is also requested internally whenever a normal, position,
            // UV or motion vector is needed. Ties keep the earlier sample.
            if output.depth.isEmpty {
                // A sky sample at background depth can still carry camera motion.
                // Infinity distinguishes it from a pixel covered entirely by footage.
                output.depth = Array(repeating: .infinity, count: sample.depth.count)
                let keep = graphPasses.union(requested)
                if keep.contains(.normal) { output.normal = Array(repeating: .zero, count: sample.normal.count) }
                if keep.contains(.position) { output.position = Array(repeating: .zero, count: sample.position.count) }
                if keep.contains(.uv) { output.uv = Array(repeating: .zero, count: sample.uv.count) }
                if keep.contains(.motion) { output.motion = Array(repeating: .zero, count: sample.motion.count) }
            }
            let scale = mapping.track?.scale ?? 1
            mapping.forEachPixel { dst, src, _ in
                guard sample.depth[src] < output.depth[dst] else { return }
                output.depth[dst] = sample.depth[src]
                if !output.normal.isEmpty { output.normal[dst] = sample.normal[src] }
                if !output.position.isEmpty { output.position[dst] = sample.position[src] }
                if !output.uv.isEmpty { output.uv[dst] = sample.uv[src] }
                if !output.motion.isEmpty { output.motion[dst] = sample.motion[src] * scale }
            }
        }
        if !output.matte.isEmpty {
            names.formUnion(sample.names)
            mergeObjects(sample.matte, mapping: mapping)
        }
    }

    /// Use the four EXR slots for the common case. A fifth ID can still win
    /// over many samples, so only truncate after all the contributions arrive.
    private mutating func mergeObjects(_ values: [(id: UInt32, coverage: Float)], mapping: EditPassMapping) {
        let ranks = PassFrame.matteRanks
        mapping.forEachPixel { dst, src, weight in
            let start = dst * ranks
            for i in (src * ranks)..<((src + 1) * ranks) where values[i].coverage > 0 {
                let entry = values[i], amount = entry.coverage * weight
                if let k = (start..<(start + ranks)).first(where: { output.matte[$0].coverage == 0 || output.matte[$0].id == entry.id }) {
                    output.matte[k].id = entry.id
                    output.matte[k].coverage += amount
                } else {
                    overflow[dst, default: [:]][entry.id, default: 0] += amount
                }
            }
        }
    }

    private static func rankObjects(_ matte: inout [(id: UInt32, coverage: Float)], scale: Float, overflow: [Int: [UInt32: Float]]) {
        let ranks = PassFrame.matteRanks
        var ranked = [(id: UInt32, coverage: Float)]()
        for start in stride(from: 0, to: matte.count, by: ranks) {
            if matte[start + 1].coverage == 0 {
                matte[start].coverage *= scale
                continue
            }
            ranked.removeAll(keepingCapacity: true)
            ranked.append(contentsOf: matte[start..<(start + ranks)])
            if let more = overflow[start / ranks] {
                for (id, value) in more { ranked.append((id, value)) }
            }
            ranked.sort { $0.coverage != $1.coverage ? $0.coverage > $1.coverage : $0.id < $1.id }
            for r in 0..<ranks { matte[start + r] = (ranked[r].id, ranked[r].coverage * scale) }
        }
    }
}
