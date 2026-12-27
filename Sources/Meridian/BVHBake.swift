import Foundation

public struct BVHImportReport: Encodable, Sendable {
    public let name: String
    public let mapping: BVHPreview
    public let contacts: [BVHContact]
    public let warnings: [String]
    public let joints, keys: Int
}

public struct BVHTake: Sendable {
    public let clip: PoseClip
    public let report: BVHImportReport

    /// Scrub the stored curves without adding a temporary asset to the document.
    package func skeleton(on model: Model, at tick: Double) throws -> [(V3, V3)] {
        guard let scene = model.scene, let rig = scene.rig else { throw TrackError("Preview needs a skin") }
        var local = scene.poses
        try AuthoredClip(clip, scene: scene).apply(at: tick, cycles: 0, to: &local)
        let frames = PoseFrames(rig, local: local).frames
        return rig.links.indices.compactMap { i in
            let parent = rig.links[i].parent
            return parent < 0 ? nil : (frames[parent].t, frames[i].t)
        }
    }
}

extension BVHMotion {
    /// Bake without changing the library. The clip is also suitable for a
    /// non-destructive Studio preview or inspection before accepting an import.
    public func bake(on target: Model, model: String, name: String, options: BVHOptions = BVHOptions()) throws -> BVHTake {
        let binding = try BVHBinding(self, target, options)
        if let reason = binding.preview.problem { throw TrackError(reason) }
        var rig = try ClipRig(binding.target)
        let legs = try binding.legs(options, rig: rig)
        let joints = Set(binding.mapped).union(legs.flatMap(\.joints)).sorted()
        var samples = try binding.sample(self, options, joints: joints)
        let plants = try binding.contacts(options, legs: legs, rig: &rig, joints: joints, samples: samples)
        binding.clean(plants, rig: &rig, joints: joints, samples: &samples)

        var clip = PoseClip(model: model, duration: Double(ticks), loop: options.root == .accumulate)
        // Protect the locked endpoints during reduction. Let the normal pose
        // editor and rotation spline own interpolation and subsequent edits.
        let error = plants.isEmpty ? PoseTolerance(rotation: 0.0005, translation: 0.0002)
            : PoseTolerance(rotation: 0.00004, translation: 0.00002)
        for (n, i) in joints.enumerated() {
            let joint = rig.links[i].name!
            let (r, translation, _) = try samples[n].curves(error, start: 0)
            var t = translation
            if i == binding.root, options.root != .travel {
                // An entirely stationary take still needs valid editable root curves.
                if t == nil {
                    t = (0..<3).map { _ in Curve(keys: [CurveKey(tick: 0, value: 0)]) }
                }
                clip.rootMotion = PoseRootMotion(joint: joint, mode: options.root == .inPlace ? .inPlace : .accumulate)
            }
            if r != nil || t != nil { clip.joints.append(JointCurves(joint: joint, rotation: r, translation: t)) }
        }
        try clip.validate(name: name, model: target)
        let contacts = try binding.measure(plants, clip: clip)
        var warnings = binding.preview.warnings
        if clip.joints.isEmpty { warnings.append("The mapped motion stays at rest within key reduction tolerance.") }
        if options.detectContacts && contacts.isEmpty { warnings.append("No low, slow contacts detected. Enter locks by hand.") }
        for contact in contacts where contact.after > 0.001 {
            let p = contact.interval
            warnings.append("\(p.foot) \(p.from)…\(p.through) still slides \(String(format: "%.2f", contact.after * 1000)) mm. Check leg reach or shorten the lock.")
        }
        let keys = clip.joints.reduce(0) { $0 + $1.keyTicks.count }
        let report = BVHImportReport(name: name, mapping: binding.preview, contacts: contacts, warnings: warnings,
                                     joints: clip.joints.count, keys: keys)
        return BVHTake(clip: clip, report: report)
    }
}

extension Game {
    /// A capture never overwrites another take. Only the single validated
    /// library insertion below changes the document.
    @discardableResult
    public func importBVH(_ motion: BVHMotion, model key: String, as name: String,
                          options: BVHOptions = BVHOptions()) throws -> BVHImportReport {
        guard let target = model(key) else { throw TrackError("Unknown target model '\(key)'") }
        guard poseClips[name] == nil else { throw TrackError("A pose clip named '\(name)' already exists") }
        let take = try motion.bake(on: target, model: key, name: name, options: options)
        try setPoseClip(take.clip, named: name)
        return take.report
    }
}
