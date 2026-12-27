import Foundation

extension USDImportPlan {
    static let lensAttributes = ["focalLength", "verticalAperture", "fStop", "focusDistance"]
    static let areaLightAttributes = [
        "inputs:color", "inputs:intensity", "inputs:exposure",
        "inputs:width", "inputs:height", "inputs:radius", "inputs:length",
        "inputs:shaping:cone:angle", "meridian:enabled"
    ]

    /// Time samples on an entity's transform, visibility and lens become
    /// property tracks of a new sequence, at 60 ticks a second from the
    /// stage's start time code. Every sample is a linear key, with more keys
    /// inside a turn too long for two.
    mutating func animate(game: Game) throws {
        guard let name = options.sequence else { return }
        let opening = source.layer.metadata["startTimeCode"]?.number
        var times: [String: [Double]] = [:], early = false
        var budget = 1_000_000
        for e in entities {
            guard let path = frames[e.id], let prim = source.layer.index[path] else { continue }
            var set = Set<Double>(), moves = true
            for p in prims(of: e) {
                set.formUnion(p.attributes["visibility"]?.sampleTimes ?? [])
                if p.path == folded[e.id] || !moves { continue }
                moves = !source.resets(p)
                for (attribute, value) in p.attributes where attribute.hasPrefix("xformOp:") { set.formUnion(value.sampleTimes) }
            }
            if e.camera?.focalLength != nil || e.camera?.orthographicHeight != nil {
                for attribute in Self.lensAttributes { set.formUnion(prim.attributes[attribute]?.sampleTimes ?? []) }
            }
            if e.areaLight != nil, let areaPrim = areaLightPrims[e.id].flatMap({ source.layer.index[$0] }) {
                for attribute in Self.areaLightAttributes { set.formUnion(areaPrim.attributes[attribute]?.sampleTimes ?? []) }
            }
            guard !set.isEmpty else { continue }
            guard set.count <= options.maxSamples else {
                throw USDError("\(path) has \(set.count) time samples; maxSamples is \(options.maxSamples)")
            }
            var list = set.sorted()
            if let opening, list[0] < opening {
                // The start falls after the first sample, so the pose there comes from the samples around it.
                early = true
                list = [opening] + list.filter { $0 > opening }
            }
            list = split(list, for: e)
            guard list.count <= Curve.maximumKeys else {
                throw USDError("\(path): \(list.count) keys exceed the track limit of \(Curve.maximumKeys)")
            }
            budget -= list.count
            guard budget >= 0 else { throw USDError("\(path): more than one million entity poses after expansion") }
            times[e.id] = list
        }
        guard !times.isEmpty else {
            report.warnings.append("No time-sampled transforms, visibility or lenses; sequence \(name) not created")
            return
        }
        let rate = source.layer.metadata["timeCodesPerSecond"]?.number ?? source.layer.metadata["framesPerSecond"]?.number ?? 24
        guard rate.isFinite, (1...1000).contains(rate) else { throw USDError("timeCodesPerSecond must be 1...1000") }
        let start = opening ?? times.values.compactMap(\.first).min()!
        func tick(_ t: Double) -> Double { (t - start) * 60 / rate }
        // The stage plays through its end time code, which lasts one code like any other.
        let last = times.values.compactMap(\.last).max()!
        // The last point sample may create an instance or switch its prototype.
        // Keep that discrete frame reachable when no explicit end was authored.
        let lastPoint = source.layer.index.values.lazy.filter { $0.type == "PointInstancer" }
            .flatMap { $0.attributes.values }.compactMap { $0.sampleTimes.last }.max()
        let inferredEnd = max(tick(last), lastPoint.map { tick($0) + 1 } ?? 0)
        let end = source.layer.metadata["endTimeCode"]?.number.map { tick($0 + 1) } ?? inferredEnd
        guard tick(last) <= 216_000, end <= 216_000 else { throw USDError("The animation runs past 216000 ticks (one hour)") }
        let duration = max(1, Int(max(end, tick(last)).rounded(.up)))
        // Parents are visited before children, so a parent's pose at t is placed first.
        // Sparse point births and deaths can have disjoint key times. Only
        // evaluate an entity at its own and its descendants' requested times.
        var needed = times.mapValues { Set($0) }
        for e in entities.reversed() {
            guard let parent = e.parent, frames[parent] != nil, let requests = needed[e.id] else { continue }
            let before = needed[parent]?.count ?? 0
            needed[parent, default: []].formUnion(requests)
            budget -= (needed[parent]?.count ?? 0) - before
            guard budget >= 0 else { throw USDError("\(parent): more than one million entity poses after expansion") }
        }
        var schedule: [Double: [(index: Int, record: Bool)]] = [:]
        for (index, e) in entities.enumerated() {
            guard let requests = needed[e.id] else { continue }
            let own = Set(times[e.id] ?? [])
            for t in requests { schedule[t, default: []].append((index, own.contains(t))) }
        }
        var keys: [String: [(Double, Entity, CameraRig?, AreaLight?)]] = [:]
        let saved = placed
        defer { placed = saved }
        let all = schedule.keys.sorted()
        guard all.count <= options.maxSamples else {
            throw USDError("The stage has \(all.count) distinct time samples; maxSamples is \(options.maxSamples)")
        }
        if early { report.warnings.append("Samples before startTimeCode are dropped") }
        var invalid = Set<String>(), changingBake = Set<String>()
        for t in all {
            for (index, record) in schedule[t] ?? [] {
                let e = entities[index]
                guard let prim = frames[e.id].flatMap({ source.layer.index[$0] }), let world = try world(of: prim, at: t),
                      let (position, basis, raw) = world.decomposed(), position.inWorld else {
                    if invalid.insert(e.id).inserted {
                        report.warnings.append("\(frames[e.id] ?? e.id): invalid animated placement at \(t), sample skipped")
                    }
                    continue
                }
                var posed = e
                if record, prim.prototypePath != nil, !changingBake.contains(e.id),
                   let rest = worlds[prim.path], let base = residual(of: rest), let live = residual(of: world),
                   zip(base, live).contains(where: { abs($0 - $1) > 1e-6 }) {
                    changingBake.insert(e.id)
                    report.warnings.append("\(prim.path): animated shear or reflection changes at \(t), retaining the opening mesh bake")
                }
                place(&posed, position: position, basis: basis, scale: raw / source.metersPerUnit)
                posed.hidden = hides(e, at: t)
                if record {
                    let areaSample: AreaLight?
                    if let baseArea = e.areaLight, let areaPrim = areaLightPrims[e.id].flatMap({ source.layer.index[$0] }) {
                        areaSample = areaLightSample(areaPrim, shape: baseArea.shape, base: baseArea, at: t)
                    } else {
                        areaSample = nil
                    }
                    keys[e.id, default: []].append((tick(t), posed, e.camera != nil ? rig(prim, at: t) : nil, areaSample))
                }
            }
        }
        var tracks: [PropertyTrack] = []
        for e in entities {
            guard let samples = keys[e.id] else { continue }
            // Samples that never change still need a track if they differ from the imported entity.
            func add(_ path: String, rest: [Double]?, _ values: [[Double]]) {
                // Float noise in a static channel, such as cos 90°, is not motion.
                guard let still = rest ?? values.first, rest == nil || values.contains(where: { v in
                    zip(v, still).contains { abs($0 - $1) > 1e-6 * max(1, abs($1)) }
                }) else { return }
                tracks.append(PropertyTrack(target: .entity(e.id), path: path, keys: zip(samples, values).map { ($0.0, $1) }, interpolation: .linear))
            }
            func turn(_ e: Entity) -> [Double] { [Double(e.yaw), Double(e.pitch ?? 0), Double(e.roll ?? 0)] }
            func stretch(_ e: Entity) -> [Double] { [Double(e.scale.x), Double(e.scale.y), Double(e.scale.z)] }
            add("position", rest: e.position.channels, samples.map { $0.1.position.channels })
            add("rotation", rest: turn(e), samples.map { turn($0.1) })
            add("scale", rest: stretch(e), samples.map { stretch($0.1) })
            if samples.contains(where: { $0.1.hidden != (e.hidden == true) }) {
                tracks.append(PropertyTrack(target: .entity(e.id), path: "hidden",
                                            keys: samples.map { ($0.0, [$0.1.hidden == true ? 1 : 0]) }, interpolation: .constant))
            }
            let rigs = samples.compactMap(\.2)
            if let lens = e.camera, rigs.count == samples.count, rigs.allSatisfy({ $0.problem == nil }) {
                if let height = lens.orthographicHeight, rigs.allSatisfy({ $0.orthographicHeight != nil }) {
                    add("camera.orthographicHeight", rest: [Double(height)], rigs.map { [Double($0.orthographicHeight!)] })
                } else if rigs.allSatisfy({ $0.focalLength != nil }) {
                    add("camera.focalLength", rest: lens.focalLength.map { [Double($0)] }, rigs.map { [Double($0.focalLength!)] })
                    add("camera.sensorHeightMM", rest: [Double(lens.gate)], rigs.map { [Double($0.gate)] })
                    if rigs.allSatisfy({ $0.fStop != nil }) {
                        add("camera.fStop", rest: lens.fStop.map { [Double($0)] }, rigs.map { [Double($0.fStop!)] })
                    }
                    if lens.focusTarget == nil, rigs.allSatisfy({ $0.focusDistance != nil }) {
                        add("camera.focusDistance", rest: lens.focusDistance.map { [Double($0)] }, rigs.map { [Double($0.focusDistance!)] })
                    }
                }
            } else if !rigs.isEmpty {
                report.warnings.append("\(e.id): lens samples outside Meridian's camera range are not animated")
            }
            let areas = samples.compactMap(\.3)
            if let baseArea = e.areaLight, areas.count == samples.count {
                add("areaLight.intensity", rest: [Double(baseArea.intensity)], areas.map { [Double($0.intensity)] })
                add("areaLight.color",
                    rest: [Double(baseArea.color.x), Double(baseArea.color.y), Double(baseArea.color.z)],
                    areas.map { [Double($0.color.x), Double($0.color.y), Double($0.color.z)] })
                switch baseArea.shape {
                case .rectangle:
                    add("areaLight.width", rest: [Double(baseArea.width)], areas.map { [Double($0.width)] })
                    add("areaLight.height", rest: [Double(baseArea.height)], areas.map { [Double($0.height)] })
                case .disk, .sphere:
                    add("areaLight.radius", rest: [Double(baseArea.radius)], areas.map { [Double($0.radius)] })
                case .tube:
                    add("areaLight.width", rest: [Double(baseArea.width)], areas.map { [Double($0.width)] })
                    add("areaLight.radius", rest: [Double(baseArea.radius)], areas.map { [Double($0.radius)] })
                }
                if baseArea.shape == .rectangle || baseArea.shape == .disk {
                    add("areaLight.spread", rest: [Double(baseArea.resolvedSpread)], areas.map { [Double($0.resolvedSpread)] })
                }
                if areas.contains(where: { $0.isEnabled != baseArea.isEnabled }) {
                    tracks.append(PropertyTrack(target: .entity(e.id), path: "areaLight.enabled",
                                                keys: zip(samples, areas).map { ($0.0, [$1.isEnabled ? 1 : 0]) },
                                                interpolation: .constant))
                }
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
        // A camera key has no roll of its own.
        if let roll = eye.roll { tracks.append(PropertyTrack(target: .camera, path: "roll", keys: [(0, [Double(roll)])], interpolation: .linear)) }
        var cut = Cutscene(duration: duration, cameras: [CameraKey(tick: 0, position: eye.position, yaw: eye.yaw, pitch: eye.pitch,
                                                                    fovY: eye.fovY, lens: eye.lens, orthographicHeight: eye.orthographicHeight)], tracks: tracks)
        if let lead = cameraIDs.first { cut.shots = [Shot(name: lead, start: 0, end: duration, camera: lead)] }
        sequence = cut
    }

    /// Times inside long turns, added to an entity's sample times. Keys turn the
    /// short way round and move in straight lines, so a turn past 90° needs keys
    /// along the way, and one that swings the entity about a pivot needs one every 15°.
    private mutating func split(_ times: [Double], for e: Entity) -> [Double] {
        var turns: [(op: USDAttribute, swings: Bool)] = [], offset = false
        // Points pass through the innermost prim first, and through its last op first.
        for p in prims(of: e) where p.path != folded[e.id] {
            for raw in (source.value(p, "xformOpOrder")?.items ?? []).compactMap(\.text).reversed() {
                let name = raw.hasPrefix("!invert!") ? String(raw.dropFirst(8)) : raw
                guard let op = p.attributes[name] else { continue }
                if name.hasPrefix("xformOp:rotate") || name.hasPrefix("xformOp:orient"), op.samples.count > 1 { turns.append((op, offset)) }
                offset = offset || (op.samples.map(\.value) + [op.value].compactMap { $0 }).contains {
                    (try? USDSource.operation(name, $0, path: p.path))?.t ?? .zero != .zero
                }
            }
            if source.resets(p) { break }
        }
        guard !turns.isEmpty, times.count > 1 else { return times }
        /// Degrees an op turns from one time to another.
        func turned(_ op: USDAttribute, _ a: Double, _ b: Double) -> Double {
            guard let from = op.interpolated(at: a), let to = op.interpolated(at: b) else { return 0 }
            if let p = USDAttribute.quaternion(from), let q = USDAttribute.quaternion(to) {
                let turn = (q * p.conjugate).rotationVector
                return (turn * turn).sum().squareRoot() * 180 / .pi
            }
            if let p = from.number, let q = to.number { return abs(q - p) }
            return zip(from.numbers, to.numbers).reduce(0) { $0 + abs($1.1 - $1.0) }
        }
        for arc in [15.0, 90] {
            let parts = zip(times, times.dropFirst()).map { a, b in
                let total = turns.reduce(0.0) { $0 + turned($1.op, a, b) / ($1.swings ? arc : 90) }
                return max(1, (total - 1e-9).rounded(.up))
            }
            if parts.allSatisfy({ $0 == 1 }) { return times }
            guard parts.reduce(0, +) < Double(min(Curve.maximumKeys, options.maxSamples)) else { continue }
            var list = [times[0]]
            for (n, b) in zip(parts, times.dropFirst()) {
                let a = list.last!
                for k in 1..<max(2, Int(n)) where n > 1 {
                    let t = a + (b - a) * Double(k) / n
                    if t > list.last!, t < b { list.append(t) }
                }
                list.append(b)
            }
            return list
        }
        report.warnings.append("\(e.id) turns too far for a track's \(Curve.maximumKeys) keys; it turns the short way between samples")
        return times
    }

    /// The part of a point pose left in the mesh after decomposing its frame.
    /// An entity can animate positive stretch, translation and rotation only.
    private func residual(of world: USDAffine) -> [Double]? {
        guard let (_, basis, scale) = world.decomposed() else { return nil }
        let linear = USDAffine(x: basis.x * scale.x, y: basis.y * scale.y, z: basis.z * scale.z, t: .zero)
        guard let inverse = linear.inverse else { return nil }
        return Array(world.then(inverse).values.prefix(9))
    }

    /// World transform at a time code, honouring `!resetXformStack!`.
    private func world(of prim: USDPrim, at time: Double) throws -> USDAffine? {
        var path: [USDPrim] = [], node: USDPrim? = prim
        while let p = node { path.append(p); node = p.parent }
        var world = source.stage
        for p in path.reversed() {
            world = try source.local(p, at: time).then(source.resets(p) ? source.stage : world)
        }
        return world
    }

}
