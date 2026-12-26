import Foundation

/// Master masks belong to individual grade layers. Evaluate the whole predicate
/// against each source before adding coverage: an object in A cannot satisfy
/// the depth test in B. This also keeps the grade independent of EXR rank limits.
struct EditGradeMask {
    var coverage = [Float]()
    var mist = [Float]()

    mutating func add(_ layer: CompositeLayer, data: PassFrame, weight: Float) {
        let count = data.width * data.height
        let mask = CompositeOps.buildMask(layer.mask, width: data.width, height: data.height,
                                          passes: data, threads: nil)
        if coverage.isEmpty { coverage = [Float](repeating: 0, count: count) }
        if case .mist(let grade) = layer.kind {
            if mist.isEmpty { mist = [Float](repeating: 0, count: count) }
            for i in coverage.indices {
                let share = (mask?[i] ?? 1) * weight
                coverage[i] += share
                mist[i] += share * CompositeOps.mistFactor(grade, depth: data.depth[i])
            }
        } else if let mask {
            for i in coverage.indices { coverage[i] += mask[i] * weight }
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
    mutating func add(_ layers: [(data: PassFrame, weight: Float)], weight: Float) {
        total += weight
        for layer in layers {
            let share = layer.weight * weight
            if let master, master.graph == nil {
                for (i, effect) in master.layers.enumerated() where !effect.requiredPasses.isEmpty {
                    masks[i, default: EditGradeMask()].add(effect, data: layer.data, weight: share)
                }
            }
            if !requested.isEmpty || !graphPasses.isEmpty { merge(layer.data, weight: share) }
        }
    }

    /// Finish one output frame. The master grade still runs only once, after
    /// the shutter closes. Internal grade and surface-selection passes stay private.
    mutating func finish() -> PassFrame? {
        guard total > 0 else { return nil }
        for i in Array(masks.keys) { masks[i]?.normalize(by: total) }
        guard output.width > 0 else { return nil }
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

    private static func accumulate(_ src: [V3], into dst: inout [V3], weight: Float) {
        if dst.isEmpty { dst = src.map { $0 * weight } }
        else { for i in src.indices { dst[i] += src[i] * weight } }
    }

    private static func accumulate(_ src: [Float], into dst: inout [Float], weight: Float) {
        if dst.isEmpty { dst = src.map { $0 * weight } }
        else { for i in src.indices { dst[i] += src[i] * weight } }
    }

    private mutating func merge(_ sample: PassFrame, weight: Float) {
        if output.width == 0 {
            output = PassFrame(width: sample.width, height: sample.height)
            if requested.contains(.object) || graphPasses.contains(.object) {
                output.matte = Array(repeating: (0, 0), count: sample.matte.count)
            }
        }
        for key in Self.colors where !sample[keyPath: key].isEmpty {
            Self.accumulate(sample[keyPath: key], into: &output[keyPath: key], weight: weight)
        }
        for key in Self.scalars where !sample[keyPath: key].isEmpty {
            Self.accumulate(sample[keyPath: key], into: &output[keyPath: key], weight: weight)
        }
        if !sample.depth.isEmpty {
            // Depth is also requested internally whenever a normal, position,
            // UV or motion vector is needed. Ties keep the earlier sample.
            if output.depth.isEmpty {
                output.depth = sample.depth
                output.normal = sample.normal
                output.position = sample.position
                output.uv = sample.uv
                output.motion = sample.motion
            } else {
                for i in sample.depth.indices where sample.depth[i] < output.depth[i] {
                    output.depth[i] = sample.depth[i]
                    if !sample.normal.isEmpty { output.normal[i] = sample.normal[i] }
                    if !sample.position.isEmpty { output.position[i] = sample.position[i] }
                    if !sample.uv.isEmpty { output.uv[i] = sample.uv[i] }
                    if !sample.motion.isEmpty { output.motion[i] = sample.motion[i] }
                }
            }
        }
        if !output.matte.isEmpty {
            names.formUnion(sample.names)
            mergeObjects(sample.matte, weight: weight)
        }
    }

    /// Use the four EXR slots for the common case. A fifth ID can still win
    /// over many samples, so only truncate after all the contributions arrive.
    private mutating func mergeObjects(_ values: [(id: UInt32, coverage: Float)], weight: Float) {
        let ranks = PassFrame.matteRanks
        for i in values.indices where values[i].coverage > 0 {
            let p = i / ranks, entry = values[i], amount = entry.coverage * weight
            let start = p * ranks
            if let k = (start..<(start + ranks)).first(where: { output.matte[$0].coverage == 0 || output.matte[$0].id == entry.id }) {
                output.matte[k].id = entry.id
                output.matte[k].coverage += amount
            } else {
                overflow[p, default: [:]][entry.id, default: 0] += amount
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
