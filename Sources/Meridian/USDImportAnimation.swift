import Foundation

extension USDImportPlan {
    static let lensAttributes = ["focalLength", "verticalAperture", "fStop", "focusDistance"]

    /// Time samples on an entity's transform, visibility and lens become
    /// property tracks of a new sequence, at 60 ticks a second from the
    /// stage's start time code. Every sample is a linear key.
    mutating func animate(game: Game) throws {
        guard let name = options.sequence else { return }
        var times: [String: [Double]] = [:]
        for e in entities {
            guard let path = frames[e.id], let prim = source.layer.index[path] else { continue }
            var set = Set<Double>()
            for p in chain(prim, below: e.parent.flatMap { frames[$0] }) {
                for (attribute, value) in p.attributes where attribute.hasPrefix("xformOp:") { set.formUnion(value.sampleTimes) }
            }
            set.formUnion(prim.attributes["visibility"]?.sampleTimes ?? [])
            if e.camera?.focalLength != nil {
                for attribute in Self.lensAttributes { set.formUnion(prim.attributes[attribute]?.sampleTimes ?? []) }
            }
            for child in prim.children where child.type == "Mesh" && e.camera == nil
                && child.attributes.contains(where: { $0.key.hasPrefix("xformOp:") && !$0.value.samples.isEmpty }) {
                report.warnings.append("\(child.path): animated mesh transform under \(path) is baked at the start time")
            }
            guard set.count > 1 else { continue }
            guard set.count <= options.maxSamples else {
                throw USDError("\(path) has \(set.count) time samples; maxSamples is \(options.maxSamples)")
            }
            times[e.id] = set.sorted()
        }
        guard !times.isEmpty else {
            report.warnings.append("No time-sampled transforms, visibility or lenses; sequence \(name) not created")
            return
        }
        let rate = source.layer.metadata["timeCodesPerSecond"]?.number ?? source.layer.metadata["framesPerSecond"]?.number ?? 24
        guard rate.isFinite, (1...1000).contains(rate) else { throw USDError("timeCodesPerSecond must be 1...1000") }
        let start = source.layer.metadata["startTimeCode"]?.number ?? times.values.compactMap(\.first).min()!
        func tick(_ t: Double) -> Double { (t - start) * 60 / rate }
        // The stage plays through its end time code, which lasts one code like any other.
        let last = times.values.compactMap(\.last).max()!
        let end = source.layer.metadata["endTimeCode"]?.number.map { tick($0 + 1) } ?? tick(last)
        guard tick(last) <= 216_000, end <= 216_000 else { throw USDError("The animation runs past 216000 ticks (one hour)") }
        let duration = max(1, Int(max(end, tick(last)).rounded(.up)))
        // Parents are visited before children, so a parent's pose at t is placed first.
        let moving = Set(times.keys)
        let needed = entities.filter { e in moving.contains(e.id) || entities.contains { moving.contains($0.id) && isAncestor(e.id, of: $0) } }
        var keys: [String: [(Double, Entity, CameraRig?)]] = [:]
        let saved = placed
        defer { placed = saved }
        let all = Set(times.values.joined()).sorted()
        guard all.count <= options.maxSamples else {
            throw USDError("The stage has \(all.count) distinct time samples; maxSamples is \(options.maxSamples)")
        }
        if all.contains(where: { tick($0) < 0 }) { report.warnings.append("Samples before startTimeCode are dropped") }
        for t in all where tick(t) >= 0 {
            for e in needed {
                guard let prim = frames[e.id].flatMap({ source.layer.index[$0] }), let world = try world(of: prim, at: t),
                      let (position, basis, raw) = world.decomposed() else { continue }
                var posed = e
                place(&posed, position: position, basis: basis, scale: raw / source.metersPerUnit)
                if source.value(prim, "visibility", at: t)?.text == "invisible" { posed.hidden = true } else { posed.hidden = e.hidden }
                if times[e.id]?.contains(t) == true { keys[e.id, default: []].append((tick(t), posed, e.camera?.focalLength != nil ? rig(prim, at: t) : nil)) }
            }
        }
        var tracks: [PropertyTrack] = []
        for e in entities {
            guard let samples = keys[e.id], samples.count > 1 else { continue }
            let prim = frames[e.id].flatMap { source.layer.index[$0] }
            func add(_ path: String, _ values: [[Double]], _ interpolation: CurveInterpolation = .linear) {
                // Float noise in a static channel, such as cos 90°, is not motion.
                guard let first = values.first, values.contains(where: { v in
                    zip(v, first).contains { abs($0 - $1) > 1e-6 * max(1, abs($1)) }
                }) else { return }
                tracks.append(PropertyTrack(target: .entity(e.id), path: path, keys: zip(samples, values).map { ($0.0, $1) }, interpolation: interpolation))
            }
            add("position", samples.map { $0.1.position.channels })
            add("rotation", samples.map { [Double($0.1.yaw), Double($0.1.pitch ?? 0), Double($0.1.roll ?? 0)] })
            add("scale", samples.map { [Double($0.1.scale.x), Double($0.1.scale.y), Double($0.1.scale.z)] })
            if prim?.attributes["visibility"]?.samples.isEmpty == false {
                add("hidden", samples.map { [$0.1.hidden == true ? 1 : 0] }, .constant)
            }
            let rigs = samples.compactMap(\.2)
            if rigs.count == samples.count, rigs.allSatisfy({ $0.problem == nil }) {
                add("camera.focalLength", rigs.map { [Double($0.focalLength!)] })
                add("camera.sensorHeightMM", rigs.map { [Double($0.gate)] })
                if rigs.allSatisfy({ $0.fStop != nil }) { add("camera.fStop", rigs.map { [Double($0.fStop!)] }) }
                if e.camera?.focusTarget == nil, rigs.allSatisfy({ $0.focusDistance != nil }) {
                    add("camera.focusDistance", rigs.map { [Double($0.focusDistance!)] })
                }
            } else if !rigs.isEmpty {
                report.warnings.append("\(e.id): lens samples outside Meridian's camera range are not animated")
            }
        }
        guard !tracks.isEmpty else {
            report.warnings.append("Time samples change nothing Meridian animates; sequence \(name) not created")
            return
        }
        guard tracks.count <= PropertyTrack.maximumPerTimeline else {
            throw USDError("The stage animates \(tracks.count) properties; a sequence holds \(PropertyTrack.maximumPerTimeline)")
        }
        let eye = camera ?? game.camera
        var cut = Cutscene(duration: duration, cameras: [CameraKey(tick: 0, position: eye.position, yaw: eye.yaw, pitch: eye.pitch,
                                                                    fovY: eye.fovY, lens: eye.lens)], tracks: tracks)
        if let lead = cameraIDs.first { cut.shots = [Shot(name: lead, start: 0, end: duration, camera: lead)] }
        sequence = cut
    }

    /// The prim and its ancestors whose transforms move it relative to `frame`, the parent entity's prim.
    private func chain(_ prim: USDPrim, below frame: String?) -> [USDPrim] {
        var list: [USDPrim] = [], node: USDPrim? = prim
        while let p = node, p.path != frame {
            list.append(p)
            node = p.parent
        }
        return list
    }

    /// World transform at a time code, honouring `!resetXformStack!`.
    private func world(of prim: USDPrim, at time: Double) throws -> USDAffine? {
        var path: [USDPrim] = [], node: USDPrim? = prim
        while let p = node { path.append(p); node = p.parent }
        var world = source.stage
        for p in path.reversed() {
            let reset = source.value(p, "xformOpOrder")?.items.first?.text == "!resetXformStack!"
            world = try source.local(p, at: time).then(reset ? source.stage : world)
        }
        return world
    }

    private func isAncestor(_ id: String, of e: Entity) -> Bool {
        var next = e.parent
        var steps = 0
        while let p = next, steps < 4096 {
            if p == id { return true }
            next = entities.first { $0.id == p }?.parent
            steps += 1
        }
        return false
    }
}
