import Foundation

/// An edit pose can be shared by two adjacent shutter windows.
struct EditPicture {
    let image: HDRFrame
    var layers: [EditPassLayer] = []
}

/// Movie footage has no geometry, but still covers the tracks below it.
struct EditPassLayer {
    let data: PassFrame?
    let weight: Float
    let track: EditVideoClip?

    init(_ data: PassFrame?, _ weight: Float, track: EditVideoClip? = nil) {
        self.data = data
        self.weight = weight
        self.track = track
    }
}

/// Trace the very same camera, pose and seed that produced each clip's beauty.
/// Clip grades, master masks and exported channels share the visibility trace.
struct EditPassSource {
    let settings: RenderSettings
    let needed: Set<RenderPass>
    let matteSamples: Int
    let samples: Int?
    let tracer: PassTracer
    /// Poses by timeline clip index, including the two sides of a dissolve.
    var previous = [Int: RenderScene]()
    var motionScale: Float = 1

    init(_ settings: RenderSettings, master: CompositeStack?, plan: RenderJobPlan? = nil,
         times: Int = 1, tracer: PassTracer) {
        self.settings = settings
        var needed = Set(plan?.passes ?? []).union(master?.requiredPasses ?? [])
        if !needed.isDisjoint(with: [.normal, .position, .uv, .motion]) { needed.insert(.depth) }
        self.needed = needed
        matteSamples = plan?.matteSamples ?? 3
        samples = plan?.passSamples.map { max(1, $0 / times) }
        self.tracer = tracer
    }

    func render(_ scene: RenderScene, game: Game, renderer: FrameRenderer, seed: UInt32,
                clip: Int, grade: CompositeStack?, split: Int? = nil) throws -> (HDRFrame, PassFrame?) {
        let all = needed.union(grade?.requiredPasses ?? [])
        let names = all.contains(.object) ? game.entities.keys.sorted() : []
        var traced = Set<RenderPass>()
        if split == nil, renderer.renderWithPasses != nil, settings.scale == 1 {
            // Geometry must be selected by the same primary hit as the depth test.
            traced = all.intersection(RenderPass.tracedAOVs).subtracting([.position, .uv])
            if !traced.isDisjoint(with: RenderPass.lightingAOVs), all.contains(.emission) { traced.insert(.emission) }
        }
        let image: HDRFrame
        var data: PassFrame?
        if !traced.isEmpty, let render = renderer.renderWithPasses {
            let pair = try render(scene, settings, seed, traced)
            image = pair.0
            data = pair.1
        } else if let split, let render = renderer.traced {
            image = try render(scene, settings, seed, split)
        } else {
            image = try renderer.render(scene, settings, seed)
        }
        let portablePasses = all.subtracting(traced)
        if !portablePasses.isEmpty {
            let w = settings.width, h = settings.height
            var frame: PassFrame
            if let samples {
                let sample = PassSamples(width: w, height: h, passes: portablePasses)
                sample.add(tracer, scene: scene, previous: previous[clip], samples: samples, seed: seed)
                frame = sample.frame(names: names)
            } else {
                frame = tracer.render(scene, previous: previous[clip], width: w, height: h,
                                      passes: portablePasses, matteSamples: matteSamples, names: names)
            }
            if !frame.motion.isEmpty, motionScale != 1 {
                for i in frame.motion.indices { frame.motion[i] *= motionScale }
            }
            if let data {
                var aovs = PassAOVExposure(width: w, height: h)
                aovs.add(data, weight: 1)
                frame = aovs.merge(into: frame, names: names) ?? frame
            }
            data = frame
        }
        return (image, data)
    }
}
