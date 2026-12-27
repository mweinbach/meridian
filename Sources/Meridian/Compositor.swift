import Foundation

/// Portable, deterministic scene-linear HDR compositor shared by offline jobs,
/// agent operations and Meridian Studio.
public enum Compositor {
    /// Summary luminance statistics for a graded frame.
    /// `min`, `mean`, `p99` and `max` measure scene-linear Rec.709 luminance.
    /// `clippedFraction` is the share of pixels where any channel of the display-encoded
    /// output reaches `>= 0.999` (or where linear luminance exceeds `1.0` for `.linear`).
    public struct LuminanceStats: Codable, Equatable, Sendable {
        public let min: Double
        public let mean: Double
        public let p99: Double
        public let max: Double
        public let clippedFraction: Double

        public init(frame: HDRFrame, transform: DisplayTransform, exposure: Float = 0) {
            let count = frame.pixels.count
            guard count > 0 else {
                min = 0; mean = 0; p99 = 0; max = 0; clippedFraction = 0
                return
            }
            var lumas = [Float]()
            lumas.reserveCapacity(count)
            var sum = 0.0
            var lo = Double.infinity
            var hi = -Double.infinity
            var clipped = 0
            let gain = exp2f(exposure)
            for c in frame.pixels {
                let l = Double(0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z)
                let lf = Float(l)
                lumas.append(lf.isFinite ? lf : 0)
                if l.isFinite {
                    sum += l
                    if l < lo { lo = l }
                    if l > hi { hi = l }
                }
                if transform == .linear {
                    if l > 1.0 { clipped += 1 }
                } else {
                    let enc = transform.encode(c * gain)
                    if enc.x >= 0.999 || enc.y >= 0.999 || enc.z >= 0.999 { clipped += 1 }
                }
            }
            lumas.sort()
            let p99Index = Swift.min(count - 1, Swift.max(0, Int((Double(count - 1) * 0.99).rounded(.toNearestOrAwayFromZero))))
            min = lo.isFinite ? lo : 0
            mean = sum / Double(count)
            p99 = Double(lumas[p99Index])
            max = hi.isFinite ? hi : 0
            clippedFraction = Double(clipped) / Double(count)
        }
    }

    /// Resolve the winning grade using strict precedence: job item > shot > scene environment.
    /// A winning grade with `enabled == false` disables grading rather than falling back.
    public static func activeGrade(item: CompositeStack?, shot: CompositeStack?,
                                   environment: CompositeStack?) -> CompositeStack? {
        guard let chosen = item ?? shot ?? environment, chosen.isEnabled else { return nil }
        return chosen
    }

    /// Resolve the winning per-clip grade inside an edit: job > clip > shot > scene environment.
    /// When a job-level `item` grade is set it replaces per-clip grades (applied once after blending).
    public static func activeClipGrade(item: CompositeStack?, clip: CompositeStack?,
                                       shot: CompositeStack?, environment: CompositeStack?) -> CompositeStack? {
        if item != nil { return nil }
        guard let chosen = clip ?? shot ?? environment, chosen.isEnabled else { return nil }
        return chosen
    }

    /// Resolve the winning master grade applied once after edit clip blending (`job > edit`).
    /// A disabled winning grade disables master grading rather than falling back.
    public static func activeEditGrade(item: CompositeStack?, edit: CompositeStack?) -> CompositeStack? {
        guard let chosen = item ?? edit, chosen.isEnabled else { return nil }
        return chosen
    }

    /// Apply `stack` to a scene-linear `HDRFrame`.
    ///
    /// - Returns `frame` untouched (bit-identical) when `stack.enabled == false` or when
    ///   no exposure offset and no enabled non-identity layers apply.
    /// - Output bytes are independent of thread count; `threads` may be passed to pin
    ///   the fixed row-block partition (for example `1` vs `4` in determinism tests).
    public static func apply(
        _ stack: CompositeStack,
        to frame: HDRFrame,
        passes: PassFrame? = nil,
        frameIndex: Int = 0,
        threads: Int? = nil,
        imageRoot: URL? = nil,
        resolveLUT: (String) throws -> CubeLUT = { path in
            throw CompositeError("lut3d.path \"\(path)\": no LUT resolver provided")
        }
    ) throws -> HDRFrame {
        try compose(stack, to: frame, passes: passes, editMasks: [:], frameIndex: frameIndex,
                    threads: threads, imageRoot: imageRoot, resolveLUT: resolveLUT)
    }

    static func compose(_ stack: CompositeStack, to frame: HDRFrame, passes: PassFrame?,
                        editMasks: [Int: EditGradeMask], frameIndex: Int, threads: Int?, imageRoot: URL?,
                        resolveLUT: (String) throws -> CubeLUT) throws -> HDRFrame {
        try stack.validate()
        guard stack.isEnabled else { return frame }
        let space = stack.workingSpace ?? .rec709
        if let graph = stack.graph {
            return try graph.evaluate(stack: stack, beauty: frame, passes: passes, frameIndex: frameIndex,
                                      threads: threads, imageRoot: imageRoot, resolveLUT: resolveLUT)
        }
        guard (stack.exposure ?? 0) != 0 || stack.layers.contains(where: { $0.isEnabled && $0.effectiveOpacity > 0 }) else {
            return frame
        }
        let working = frame.decoded(from: .linearRec709, into: space)
        let graded = try gradeLinear(stack, to: working, passes: passes, editMasks: editMasks, frameIndex: frameIndex,
                                     threads: threads, space: space, resolveLUT: resolveLUT)
        return graded.inRendererSpace(from: space)
    }

    /// Both graph branches and the legacy stack already have pixels in the working gamut.
    static func gradeLinear(_ stack: CompositeStack, to frame: HDRFrame, passes: PassFrame?,
                            editMasks: [Int: EditGradeMask], frameIndex: Int, threads: Int?, space: SceneColorSpace,
                            resolveLUT: (String) throws -> CubeLUT) throws -> HDRFrame {
        let width = frame.width
        let height = frame.height

        // Validate pass availability up front with the first layer naming the missing pass.
        for (i, layer) in stack.layers.enumerated() where layer.isEnabled && layer.effectiveOpacity > 0 {
            if editMasks[i] != nil { continue }
            let needed = layer.requiredPasses
            if needed.contains(.object) {
                guard let passes, passes.matte.count == width * height * PassFrame.matteRanks,
                      passes.width == width, passes.height == height else {
                    throw CompositeError("layer \(layer.label(index: i)) requires the object (Cryptomatte) pass at \(width)x\(height), which is absent")
                }
            }
            if needed.contains(.depth) {
                guard let passes, passes.depth.count == width * height, passes.width == width, passes.height == height else {
                    throw CompositeError("layer \(layer.label(index: i)) requires the depth (Z) pass at \(width)x\(height), which is absent")
                }
            }
        }

        // Load each referenced LUT once per apply call so identical paths share one parse.
        var luts = [String: CubeLUT]()
        for path in stack.lutPaths(includeDisabled: false) {
            luts[path] = try resolveLUT(path)
        }

        var pixels = frame.pixels
        var modified = false

        if let ev = stack.exposure, ev != 0 {
            let gain = exp2f(ev)
            pixels.withUnsafeMutableBufferPointer { buf in
                nonisolated(unsafe) let dst = buf
                CompositeOps.parallelRows(height: height, threads: threads) { rows in
                    for y in rows {
                        let row = y * width
                        for x in 0..<width {
                            dst[row + x] *= gain
                        }
                    }
                }
            }
            modified = true
        }

        for (index, layer) in stack.layers.enumerated() {
            guard layer.isEnabled else { continue }
            let opacity = layer.effectiveOpacity
            guard opacity > 0 else { continue }
            let mode = layer.effectiveBlend
            let edit = editMasks[index]
            let mask = edit?.coverage ?? CompositeOps.buildMask(layer.mask, width: width, height: height, passes: passes, threads: threads)
            let before = pixels
            switch layer.kind {
            case .exposure(let g):
                pixels = CompositeOps.applyExposure(g, src: before, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads, weights: space.luma)
            case .cdl(let g):
                pixels = CompositeOps.applyCDL(g, src: before, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads, weights: space.luma)
            case .contrast(let g):
                pixels = CompositeOps.applyContrast(g, src: before, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads, weights: space.luma)
            case .hueSaturation(let g):
                pixels = CompositeOps.applyHueSaturation(g, src: before, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads)
            case .curves(let g):
                pixels = try CompositeOps.applyCurves(g, src: before, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads)
            case .lut3d(let g):
                guard let lut = luts[g.path] else { continue }
                pixels = CompositeOps.applyLUT(lut, intensity: g.intensity ?? 1, src: before, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads)
            case .glare(let g):
                pixels = CompositeOps.applyGlare(g, src: before, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads)
            case .mist(let g):
                pixels = CompositeOps.applyMist(g, src: before, depth: passes?.depth ?? [], width: width, height: height,
                                                blend: mode, opacity: opacity, mask: mask, threads: threads, factors: edit?.mist)
            case .lens(let g):
                pixels = CompositeOps.applyLens(g, src: before, width: width, height: height, frameIndex: frameIndex, blend: mode, opacity: opacity, mask: mask, threads: threads, weights: space.luma)
            }
            modified = true
        }

        return modified ? HDRFrame(width: width, height: height, pixels: pixels) : frame
    }

    /// Convenience entry point resolving `.cube` LUT paths safely inside `assetRoot`.
    public static func apply(
        _ stack: CompositeStack,
        to frame: HDRFrame,
        passes: PassFrame? = nil,
        frameIndex: Int = 0,
        threads: Int? = nil,
        assetRoot: URL
    ) throws -> HDRFrame {
        try apply(stack, to: frame, passes: passes, frameIndex: frameIndex, threads: threads, imageRoot: assetRoot) { path in
            try loadLUT(path, root: assetRoot)
        }
    }

    /// Resolve and parse a `.cube` LUT relative to `root` without leaving it or crossing symlinks.
    public static func loadLUT(_ path: String, root: URL) throws -> CubeLUT {
        let url: URL
        do {
            url = try SceneAsset.resolve(path, root: root)
        } catch {
            throw CompositeError("lut3d.path \"\(path)\": invalid or escapes workspace")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw CompositeError("lut3d.path \"\(path)\": could not read file (\(error.localizedDescription))")
        }
        do {
            return try CubeLUT(data: data)
        } catch let error as CompositeError {
            throw CompositeError("lut3d.path \"\(path)\": \(error.message)")
        }
    }

    /// Apply `grade` inside a render job pipeline, resampling the beauty frame to
    /// `settings` when needed and translating `CompositeError` into `RenderJobError`.
    static func applyForJob(_ stack: CompositeStack?, to image: HDRFrame, settings: RenderSettings,
                            passes: PassFrame?, frameIndex: Int, assetRoot: URL) throws -> HDRFrame {
        guard let stack, stack.isEnabled else { return image }
        let target = image.resampled(to: settings)
        do {
            return try apply(stack, to: target, passes: passes, frameIndex: frameIndex, assetRoot: assetRoot)
        } catch let error as CompositeError {
            throw RenderJobError("grade: \(error.message)")
        }
    }

    /// Apply `stack` if non-nil and enabled, resampling to `settings` when needed and
    /// resolving `.cube` LUTs against `assetRoot` when provided.
    static func applyIfActive(_ stack: CompositeStack?, to image: HDRFrame, settings: RenderSettings,
                              passes: PassFrame?, frameIndex: Int, assetRoot: URL?) throws -> HDRFrame {
        guard let stack, stack.isEnabled else { return image }
        let target = image.resampled(to: settings)
        if let assetRoot {
            return try apply(stack, to: target, passes: passes, frameIndex: frameIndex, assetRoot: assetRoot)
        }
        return try apply(stack, to: target, passes: passes, frameIndex: frameIndex)
    }

    /// Studio renders a live document or private queue snapshot. Keep that
    /// override local to the worker task, separate from output and cache URLs.
    @TaskLocal package static var queuedAssetRoot: URL?

    /// Project scenes (including nested levels) share the manifest's root.
    /// Standalone scenes and unpacked builds keep media beside the scene.
    public static func jobAssetRoot(scene: String?, base: URL) -> URL {
        if let queuedAssetRoot { return queuedAssetRoot }
        guard let scene else { return base }
        let url = URL(fileURLWithPath: scene, relativeTo: base).standardizedFileURL
        guard let located = try? GameProject.locate(url) else { return base }
        return located.project?.root ?? located.scene.deletingLastPathComponent()
    }
}

extension ImageLayers {
    func compositeBeauty() throws -> HDRFrame {
        guard let r = channels["R"], let g = channels["G"], let b = channels["B"] else {
            throw CompositeError("EXR input is missing required R, G, B beauty channels")
        }
        let count = width * height
        var pixels = [V3](repeating: .zero, count: count)
        for i in 0..<count { pixels[i] = V3(r[i], g[i], b[i]) }
        return HDRFrame(width: width, height: height, pixels: pixels)
    }

    /// Extract beauty and every complete auxiliary pass, retaining raw HDR values.
    public func extractCompositeInputs() throws -> (frame: HDRFrame, passes: PassFrame) {
        let frame = try compositeBeauty()
        let count = width * height
        var passFrame = PassFrame(width: width, height: height)
        if let z = channels["Z"] { passFrame.depth = z }
        func rgb(_ pass: RenderPass) -> [V3] {
            let keys = pass.channels
            guard let x = channels[keys[0]], let y = channels[keys[1]], let z = channels[keys[2]] else { return [] }
            return (0..<count).map { V3(x[$0], y[$0], z[$0]) }
        }
        func pair(_ pass: RenderPass) -> [V2] {
            guard let x = channels[pass.channels[0]], let y = channels[pass.channels[1]] else { return [] }
            return (0..<count).map { V2(x[$0], y[$0]) }
        }
        passFrame.normal = rgb(.normal)
        passFrame.albedo = rgb(.albedo)
        passFrame.emission = rgb(.emission)
        passFrame.diffuse = rgb(.diffuse)
        passFrame.specular = rgb(.specular)
        passFrame.indirect = rgb(.indirect)
        passFrame.position = rgb(.position)
        passFrame.motion = pair(.motion)
        passFrame.uv = pair(.uv)
        passFrame.ao = channels["ao"] ?? []
        passFrame.mist = channels["mist"] ?? []
        passFrame.shadow = channels["shadow"] ?? []
        let layerNames = ["R", "G", "B", "A"]
        var cryptoPlanes = [[Float]?]()
        for layer in 0..<(PassFrame.matteRanks / 2) {
            for name in layerNames {
                cryptoPlanes.append(channels["\(ObjectMatte.layer)0\(layer).\(name)"])
            }
        }
        if cryptoPlanes[0] != nil && cryptoPlanes[1] != nil {
            let ranks = PassFrame.matteRanks
            var matte = [(id: UInt32, coverage: Float)](repeating: (0, 0), count: count * ranks)
            for p in 0..<count {
                for rank in 0..<ranks {
                    if let idPlane = cryptoPlanes[rank * 2], let covPlane = cryptoPlanes[rank * 2 + 1] {
                        matte[p * ranks + rank] = (idPlane[p].bitPattern, covPlane[p])
                    }
                }
            }
            passFrame.matte = matte
        }
        return (frame, passFrame)
    }
}

extension PassFrame {
    /// Return a copy keeping only the passes listed in `allowed`, or `nil` when none are allowed.
    func keeping(_ allowed: [RenderPass]) -> PassFrame? {
        guard !allowed.isEmpty else { return nil }
        let keep = Set(allowed)
        var copy = self
        for pass in RenderPass.allCases where !keep.contains(pass) { copy.clear(pass) }
        return copy
    }
}
