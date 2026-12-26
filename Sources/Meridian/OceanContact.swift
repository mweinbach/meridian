import Foundation

typealias ShoreResponse = (breakage: Float, spread: Float, retention: Float)

extension PhysicalMaterial {
    /// Reduced surface model. Compare RMS relief with the same nominal
    /// 0.35 mm film used for wet modal loading. Roughness scatters the
    /// reflected sheet and pores retain water even after the crest recedes.
    func shoreResponse(density: Double) -> ShoreResponse {
        let pressure = sqrt(liquidTransfer(density: density).splash)
        let scatter = roughness / (roughness + 0.00035)
        let drainage = (1 - porosity) * (1 - scatter) / (1 + friction)
        return (Float(pressure + scatter * pressure * (1 - pressure)),
                Float(0.5 + scatter + 0.1 * friction), Float(1 - drainage))
    }
}

/// The closest actual wave/triangle crossing within the active fringe.
/// Distance and run-up are metres, closing speed is metres per second.
public struct OceanIntersection: Codable, Equatable, Sendable {
    /// Terrain has no scene entity. Its ID is empty and isTerrain is true.
    public let entity: String
    public let surface: FootstepSurface
    public let point: D3
    public let faceNormal: V3
    public let distance, closingSpeed, runUp, aeration, retention: Float
    public internal(set) var isTerrain: Bool?
}

/// The render mesh is the shoreline, even when the object's gameplay
/// collider is a much simpler box or it has no rigid body at all.
struct OceanObstacle: Sendable {
    let id: String
    let draw: Draw
    let surface: FootstepSurface
    let velocity, spin: V3
    let response: ShoreResponse
    let covers: [OceanCover]

    init(draw: Draw, surface: FootstepSurface, id: String = "", velocity: V3 = .zero, spin: V3 = .zero,
         response: ShoreResponse? = nil, covers: [OceanCover] = []) {
        self.id = id
        self.draw = draw
        self.surface = surface
        self.velocity = velocity
        self.spin = spin
        self.response = response ?? surface.waterResponse
        self.covers = covers
    }

    /// Cull the original index stream against an ocean-relative box.
    /// Keep the source triangle order, IDs and normals for exact contacts,
    /// including when the renderer selects a coarser visual mesh.
    func forEachShoreSpan(reach: Float, band: Float, _ visit: (RasterSpan) -> Void) {
        let mesh = draw.mesh
        guard let partition = mesh.rasterPartition else { return visit(RasterSpan(mesh)) }
        let scale = pointwiseMax(draw.scale,-draw.scale)
        let axis = draw.rotate(V3(1,0,0))
        let c = abs(axis.x), s = abs(axis.z)
        // Enlarge the box for cancellation on a mesh with a remote pivot.
        let margin = 0.000002*max(1,draw.radius,length(draw.offset))
        var spans = [RasterSpan]()
        partition.select(mesh,into:&spans) { bounds in
            let p = draw.transform((bounds.low+bounds.high)*0.5)
            let half = (bounds.high-bounds.low)*scale*0.5
            return abs(p.y) <= band+half.y+margin &&
                abs(p.x) <= reach+c*half.x+s*half.z+margin &&
                abs(p.z) <= reach+s*half.x+c*half.z+margin
        }
        for span in spans { visit(span) }
    }
}

extension FootstepSurface {
    /// Rough rock breaks an incoming crest into a broad aerated fringe.
    /// Timber holds a dark wet line, painted metal sheds the film quickly,
    /// and porous ground dissipates the incoming flow.
    var waterResponse: (breakage: Float, spread: Float, retention: Float) {
        switch self {
        case .stone: (1, 1.12, 0.87)
        case .wood: (0.71, 0.70, 1)
        case .metal: (0.86, 0.64, 0.45)
        case .rubber: (0.55, 0.56, 0.59)
        case .gravel: (0.81, 1.26, 0.94)
        case .sand: (0.32, 1.56, 0.96)
        case .grass, .snow: (0.24, 0.93, 0.82)
        case .water: (0, 0, 0)
        }
    }
}

extension Game {
    func shoreResponse(_ entity: Entity, surface: FootstepSurface) -> ShoreResponse {
        guard surface != .water, physicalMaterialName(of: entity) != nil else { return surface.waterResponse }
        return physicalMaterial(of: entity).shoreResponse(density: physics.waterDensity)
    }

    func oceanObstacles(_ ocean: Ocean, eye: D3, clock: PoseClock, forward: V3? = nil,
                        candidates: [String]? = nil, projection: ShoreProjection? = nil,
                        bedFor breaker: Ocean.Breaker? = nil, nearProbe: Bool = false) -> [OceanObstacle] {
        guard ocean.hasCoastalSurface else { return [] }
        let origin = D3(eye.x, ocean.level, eye.z)
        let field = WaveField(ocean,anchor:SIMD2(eye.x,eye.z),seconds:Double(tick)*Game.timeStep)
        let bedLimit = breaker.map { $0.height + 0.58 } ?? 0
        // The solver runs in parallel with this broad phase. Allow for
        // the return volume in its footprint until the actual grid arrives.
        let returning: [V2] = breaker == nil ? (ocean.drivenBreakers ?? []).compactMap { source in
            let age = source.age(at:tick)
            guard age >= 0 && age <= source.duration+3.58 else { return nil }
            return V2(source.center-field.anchor)
        } : []
        func returnBand(_ q: V2, _ radius: Float) -> Float {
            var height: Float = 0
            for p in returning {
                let d = q-p
                if max(abs(d.x),abs(d.y)) < radius+BreakerWake.reach { height += BreakerWake.maximumRise }
            }
            return height
        }
        let extent = OceanContact.reach*1.5
        let band = max(bedLimit,field.reach(at:.zero,radius:extent)+returnBand(.zero,extent))
        var result = [OceanObstacle]()
        for id in candidates ?? orderedIDs {
            guard var e = entities[id], !e.isFluid, e.hair == nil,
                  e.cloth == nil, e.garment == nil,
                  e.body?.kind != .trigger, (appearance(of: e).alphaCutoff ?? 0) == 0 else { continue }
            if breaker != nil && !isFixedShore(e) { continue }
            if e.parent == nil { clock.place(&e) }
            else if let child = e.resolved(in: entities, models: assets.models, clock: clock) { e = child }
            else { continue }
            guard e.hidden != true else { continue }
            let tag = surfaceTag(of: e)
            guard tag != .water else { continue }
            func append(_ draw: Draw) {
                guard draw.material.kind == .standard, draw.material.alphaCutoff == 0,
                      abs(draw.offset.y) <= draw.radius + band,
                      max(abs(draw.offset.x), abs(draw.offset.z)) <= OceanContact.reach + draw.radius else { return }
                // Test the rendered bounds, not the mesh pivot. A merged
                // bridge may have its pivot at sea level and its deck well
                // above the highest possible wave.
                let bounds = draw.mesh.bounds
                let center = draw.transform((bounds.low+bounds.high)*0.5)
                let half = pointwiseMax(draw.scale,-draw.scale) * (bounds.high-bounds.low)*0.5
                let radius = sqrtf(half.x*half.x + half.z*half.z)
                let lift = returnBand(V2(center.x,center.z),radius)
                let localBand = max(bedLimit,field.reach(at:V2(center.x,center.z),radius:radius)+lift)
                guard abs(center.y) <= half.y + localBand else { return }
                guard max(abs(center.x),abs(center.z)) <= radius+OceanContact.reach else { return }
                if let projection, !projection.includes(draw, center:center, half:half) { return }
                if let forward {
                    // The reflection has the same horizontal heading. Keep a
                    // guard band for run-up and both cameras' vertical offsets.
                    let along = center.x*forward.x + center.z*forward.z
                    let vertical = abs(forward.y) * (abs(Float(eye.y-ocean.level)) + band)
                    if along < -radius - vertical - 1.7 { return }
                }
                // Unprojected callers include the bed builder, which must
                // retain surfaces that become wet later in the event.
                if projection != nil, !field.canReach(V2(center.x,center.z),radius:radius,
                                                      low:center.y-half.y-lift,high:center.y+half.y+lift) { return }
                let motion = oceanMotion(of: e, clock: clock)
                let surface = surfaceMaterial(of: e, part: draw.material)
                result.append(OceanObstacle(draw: draw, surface: surface, id: e.id,
                                            velocity: V3(motion.linear), spin: V3(motion.angular),
                                            response: shoreResponse(e, surface: surface),
                                            covers: breaker == nil ? waterlineCovers(e.id,relativeTo:origin) : []))
            }
            if let mesh = assets.meshes[e.mesh] {
                guard [nil, .standard].contains(appearance(of: e).shading) else { continue }
                let delta = V3(e.position - origin)
                let r = mesh.radius * e.visualScale.max()
                guard abs(delta.y) <= r + band, max(abs(delta.x),abs(delta.z)) <= OceanContact.reach + r else { continue }
                append(draw(e, mesh: mesh, material: Material(), part: 0, eye: origin))
            } else if assets.models[e.mesh] != nil && (tag != nil || e.collides || e.audio?.waterline == true ||
                        physicalMaterialName(of: e) != nil || e.vibration != nil || e.wallThickness != nil) {
                for part in draws(for: e, eye: origin, fovY: nil, liquidQuality: nil) { append(part) }
            }
        }
        // A scoped sound emitter should never include the surrounding coast.
        if candidates == nil, let terrain {
            terrain.appendShore(to:&result,origin:origin,band:band,bed:breaker != nil,
                                probe:nearProbe,projection:projection)
        }
        return result
    }
}

/// The water surface extends semicircular pressure fronts up to 1.35 m
/// from the struck face. Also allow for the chart's bilinear footprint
/// and detached particles. Offscreen acoustic probes never use this cull.
struct ShoreProjection: Sendable, Equatable {
    let planes: [V3]
    let eyeHeight: Float

    init?(camera: Camera, aspect: Float?, level: Double) {
        guard !camera.isOrthographic, let aspect, aspect > 0 && aspect.isFinite else { return nil }
        let up = camera.up, right = camera.right
        let y = camera.forward * tanf(camera.fovY*0.5), x = y*aspect
        planes = [normalized(x+right),normalized(x-right),normalized(y+up),normalized(y-up)]
        eyeHeight = Float(camera.position.y-level)
    }

    func includes(_ draw: Draw, center: V3, half: V3) -> Bool {
        let relative = center - V3(0,eyeHeight,0)
        for plane in planes {
            let local = draw.unrotate(plane)
            let radius = dot(half,pointwiseMax(local,-local))
            if dot(relative,plane)+radius < -1.65 { return false }
        }
        return true
    }
}

/// World-aligned, local chart shared by the water and the solid faces. RG
/// contain run-up in metres and entrained air. BA contain the waterline
/// height times the retained wet fraction, and the fraction itself.
struct OceanContact: Sendable {
    private static let workerCount = ProcessInfo.processInfo.activeProcessorCount
    static let side = 288
    static let density: Float = 8
    static let reach = Float(side) / (2 * density)
    // Include the 1.35 m return wave, its half-metre pressure bin and
    // the bilinear footprint even on a corner of two terrain tiles.
    static let terrainProbeReach: Float = 2.25
    let texture: Texture2D
    let offset: V2
    let spray: [HullSplash]
    private(set) var waterlineFoam: Draw?
    let intersection: OceanIntersection?
    let cuts: ContactCuts

    static func band(_ ocean: Ocean) -> Float { max(0.02, ocean.swellHeight * 1.36) }

    init?(field: WaveField, obstacles: [OceanObstacle], tick: Int = 0, wind: V3 = .zero, probe: V2? = nil,
          view: V3 = .zero, eyeHeight: Float = 0, concurrent: Bool = false) {
        guard !obstacles.isEmpty else { return nil }
        let p = field.anchor * Double(Self.density)
        let shift = V2(p - p.rounded(.down)) / Self.density
        var builder = Survey(field: field, shift: shift, tick: tick, wind: wind, probe: probe, view: view, eyeHeight: eyeHeight)
        // A storm can bring the tide within reach of much more geometry.
        // Divide only independent triangle queries. Accumulate the shoreline
        // in submission order to preserve camera and replay determinism.
        var jobs = [SceneGeometryTask<Survey>]()
        var first = 0
        if concurrent && obstacles.count >= 24 && Self.workerCount >= 12 {
            let cost = obstacles.map { 96 + $0.draw.mesh.indices.count / 3 }
            // Long faces split into more queries than a triangle count
            // suggests. Keep the submitted batches small on large hosts.
            let lanes = min(6,Self.workerCount/4)
            let batch = cost.reduce(0,+)/lanes
            var reached = 0
            for i in cost.indices {
                reached += cost[i]
                if reached < batch || i+1 == obstacles.count { continue }
                let group = obstacles[first...i]
                jobs.append(SceneGeometryTask { [builder] in
                    var local = builder
                    for i in group.indices where group[i].surface != .water { local.intersect(group[i],source:i) }
                    return local
                })
                first = i+1
                reached = 0
                if jobs.count == lanes-1 { break }
            }
        }
        var tail = builder
        for i in first..<obstacles.count where obstacles[i].surface != .water { tail.intersect(obstacles[i],source:i) }
        for job in jobs { builder.accumulate(job.finish()) }
        builder.accumulate(tail)
        builder.depositAll(concurrent:concurrent)
        guard builder.active || !builder.breakers.isEmpty else { return nil }
        // One representative per patch keeps highly tessellated fittings
        // from exhausting the budget before the waves reach the rocks.
        let ranked = builder.breakers.values.sorted { a,b in
            a.score == b.score ? a.splash.seed < b.splash.seed : a.score > b.score
        }
        spray = ranked.prefix(72).map(\.splash)
        intersection = builder.intersection
        cuts = builder.cuts
        offset = shift
        texture = Texture2D(singleLevel: .init(validatedWidth: Self.side, height: Self.side, pixels: builder.pixels))
        waterlineFoam = builder.waterlineFoam(self)
    }

    /// Start and motion are in metres relative to the ocean grid origin.
    func openFraction(from start: V2, motion: V2) -> Float {
        let p = (start+offset)*Self.density+(Float(Self.side)/2-0.5)
        return cuts.openFraction(p,p+motion*Self.density)
    }

    /// Reconstruct both height and tangent from the same bilinear patch
    /// sampled by the material shaders. No optical wave feeds back into lift.
    func displacement(at point: V2) -> (height: Float, slope: V2) {
        let p = (point + offset) * Self.density + (Float(Self.side)/2 - 0.5)
        guard p.min() >= 0, p.max() < Float(Self.side-1) else { return (0, .zero) }
        let x = Int(p.x), y = Int(p.y), i = y * Self.side + x
        let values = texture.levels[0].pixels
        let a = values[i].x, b = values[i+1].x, c = values[i+Self.side].x, d = values[i+Self.side+1].x
        let dx = p.x - Float(x), dy = p.y - Float(y)
        if a == 0 && b == 0 && c == 0 && d == 0 { return (0,.zero) }
        let allowed = cuts.coverage(p,x:x,y:y)
        if allowed != V4(repeating:1) {
            // Normalize the visible part of the bilinear filter. Differentiate
            // that same quotient so a blocked impulse cannot tilt a dry face.
            let w = V4(1-dx,dx,1-dx,dx)*V4(1-dy,1-dy,dy,dy)*allowed
            let sum = w.sum()
            if sum < 1e-6 { return (0,.zero) }
            let taps = V4(a,b,c,d)
            let h = (taps*w).sum()/sum
            let r = (taps-h)*allowed
            let gx = (r.y-r.x)*(1-dy)+(r.w-r.z)*dy
            let gy = (r.z-r.x)*(1-dx)+(r.w-r.y)*dx
            return (h,V2(gx,gy)*(Self.density/sum))
        }
        let top = a + dx * (b-a), bottom = c + dx * (d-c)
        let gradient = V2(b-a + dy * (a-b-c+d), bottom-top) * Self.density
        return (top + (bottom-top)*dy, gradient)
    }

    /// Reduce the same crossing segments used for the visual wash. Weight
    /// by length so subdividing a rock does not turn it into a louder source.
    private struct AcousticSum {
        var span: Float = 0
        var energy: Float = 0
        var moment = V3.zero

        mutating func add(_ x: V3, _ y: V3, power: Float) {
            let width = length(y-x), weight = width * power * power
            span += width
            energy += weight
            moment += (x+y) * (0.5 * weight)
        }
    }

    /// On the simulation thread only. No spray, return waves, texture,
    /// render-camera visibility or scene-wide intersection pass is needed.
    static func sound(_ walls: [OceanObstacle], field: WaveField) -> (point: D3, pressure: Float)? {
        guard !walls.isEmpty else { return nil }
        var survey = Survey(field: field, shift: .zero, tick: 0, wind: .zero, probe: nil,
                            view: .zero, eyeHeight: 0, pixels: [], sound: AcousticSum())
        for wall in walls { survey.intersect(wall) }
        guard let sum = survey.sound, sum.energy > 1e-8 else { return nil }
        let origin = D3(field.anchor.x,field.sea.level,field.anchor.y)
        return (origin + D3(sum.moment / sum.energy), sqrtf(sum.energy / max(0.35,sum.span)))
    }

    /// Use the same signed distances, face orientation and moving contact
    /// velocity as the visible fringe. Do not rasterize a camera's shore map.
    static func pressure(_ walls: [OceanObstacle], field: WaveField) -> OceanPressure {
        var survey = Survey(field: field, shift: .zero, tick: 0, wind: .zero, probe: nil,
                            view: .zero, eyeHeight: 0, pixels: [], pressure: OceanPressure())
        for wall in walls { survey.intersect(wall) }
        return survey.pressure!
    }

    private struct Survey {
        let field: WaveField
        let shift: V2
        let tick: Int
        let wind: V3
        let probe: V2?
        let view: V3
        let eyeHeight: Float
        var intersection: OceanIntersection?
        var candidates = [(V2,OceanIntersection)]()
        var rows = 0..<side
        var breakers = [SIMD3<Int>:(score: Float, splash: HullSplash)]()
        // Integrate the front by metres of struck edge. Subdividing a
        // triangle does not give it another full-strength reflection.
        struct Front: Equatable {
            var position = V2.zero, normal = V2.zero, motion = V2.zero
            var response: Float = 0, length: Float = 0
        }
        var fronts = [SIMD4<Int>: Front]()
        var cuts = ContactCuts()
        var source = 0
        var active = false
        struct Crossing {
            let source: Int
            let x, y, face, motion: V3
            let high, rise, air, radius, wet, response: Float
            let resolved: Bool
        }
        var pixels = [V4]()
        var strokes = [Crossing]()
        var sound: AcousticSum?
        var pressure: OceanPressure?
        var pressureAge: Float = 0
        var compact = false

        mutating func accumulate(_ part: Survey) {
            candidates.append(contentsOf:part.candidates)
            for (key,entry) in part.breakers {
                if let old = breakers[key], old.score > entry.score ||
                    (old.score == entry.score && old.splash.seed <= entry.splash.seed) { continue }
                breakers[key] = entry
            }
            strokes.append(contentsOf:part.strokes)
        }

        mutating func depositAll(concurrent: Bool) {
            // A later batch can block a fan from the first batch.
            let survey = strokes
            strokes = []
            let lanes = concurrent && survey.count > 384 && workerCount >= 8 ? min(6,workerCount/4) : 1
            var cost = [Int](repeating:0,count:side)
            for s in survey {
                let a = (V2(s.x.x,s.x.z)+shift)*density+(Float(side)/2-0.5)
                let b = (V2(s.y.x,s.y.z)+shift)*density+(Float(side)/2-0.5)
                if abs(s.face.y) < 0.98 { cuts.add(a,b) }
                if lanes > 1 { cost[min(side-1,max(0,Int((a.y+b.y)*0.5)))] += 1 }
                gather(s)
            }
            if let probe {
                let target = (probe+shift)*density+(Float(side)/2-0.5)
                for (point,hit) in candidates where hit.distance < (intersection?.distance ?? .infinity) {
                    if !cuts.blocks((point+shift)*density+(Float(side)/2-0.5),target) { intersection = hit }
                }
            }
            // Coincident instances share one physical pressure front.
            var ordered = [Front]()
            for key in fronts.keys.sorted(by: { ($0.x,$0.y,$0.z,$0.w) < ($1.x,$1.y,$1.z,$1.w) }) {
                let front = fronts[key]!
                if ordered.last != front { ordered.append(front) }
            }
            guard lanes > 1 else { raster(survey,ordered); return }
            // Balance dense patches by crossing count. Rows never overlap,
            // so all contributions reach each texel in their original order.
            var tasks = [SceneGeometryTask<([V4],Bool)>]()
            var low = 0, seen = 0
            let base = self
            for j in 0..<side {
                seen += cost[j]
                if j+1 < side && (tasks.count+1 == lanes || seen*lanes < survey.count*(tasks.count+1)) { continue }
                let band = low..<(j+1)
                tasks.append(SceneGeometryTask { [ordered] in
                    var stripe = base
                    stripe.rows = band
                    stripe.raster(survey,ordered)
                    return (stripe.pixels,stripe.active)
                })
                low = j+1
            }
            pixels.reserveCapacity(side*side)
            for task in tasks {
                let (slice,hit) = task.finish()
                pixels.append(contentsOf:slice)
                active = active || hit
            }
        }

        private mutating func raster(_ survey: [Crossing], _ ordered: [Front]) {
            pixels = [V4](repeating:.zero,count:rows.count*side)
            for s in survey {
                stamp(V2(s.x.x,s.x.z),V2(s.y.x,s.y.z),y:s.high,rise:s.resolved ? 0:s.rise,air:s.air,radius:s.radius,wet:s.wet)
            }
            reflectWaves(ordered)
        }

        private mutating func gather(_ s: Crossing) {
            let x = s.x, y = s.y, face = s.face, motion = s.motion
            let middle = (x+y)*0.5
            if !s.resolved && face.y > -0.35 && face.y < 0.94 {
                let lane = abs(face.x) > abs(face.z) ? (face.x > 0 ? 0 : 1) : (face.z > 0 ? 2 : 3)
                let key = SIMD4(Int(floor((field.anchor.x + Double(middle.x))*2)),
                                Int(floor((field.anchor.y + Double(middle.z))*2)),lane,s.source)
                let span = V2(x.x-y.x,x.z-y.z)
                let segment = (span*span).sum().squareRoot()
                var front = fronts[key] ?? Front()
                front.position += V2(middle.x,middle.z)*segment
                front.normal += V2(face.x,face.z)*segment
                front.motion += V2(motion.x,motion.z)*segment
                front.response += s.response*segment
                front.length += segment
                fronts[key] = front
            }
            // Only the render survey retains a bounded set of nearby,
            // pressure-bearing crossings for three-dimensional froth.
            guard view != .zero, probe == nil, field.sea.foam > 0, strokes.count < 512,
                  s.response > 0.4, s.rise > 0.00045, s.air > 0.09, (-0.43...0.78).contains(face.y) else { return }
            let r = middle - V3(0,eyeHeight,0), range = length(r)
            if range < 6.5, dot(view,r) > 0.54*range-0.25, dot(face,r) < 0.15*range {
                strokes.append(s)
            }
        }

        /// Foam collects in small patches along the wave/solid intersection.
        /// Use the displaced surface for the centres, including reflected
        /// waves, and let depth testing submerge the bottoms of the volumes.
        func waterlineFoam(_ contact: OceanContact) -> Draw? {
            guard !strokes.isEmpty else { return nil }
            func height(_ p: V2) -> Float { field.height(p) + contact.displacement(at: p).height }
            let eye = V3(0,eyeHeight,0)
            let origin = V2(Float(field.anchor.x.truncatingRemainder(dividingBy: 4096)),
                            Float(field.anchor.y.truncatingRemainder(dividingBy: 4096)))
            var mesh = MeshBuilder(vertices: 768, triangles: 1024)
            // The displacement grid is 12.5 cm across. Resolve the last
            // few centimetres of the climbing sheet at the actual cut,
            // following the face slope, before adding individual bubbles.
            for s in strokes where s.rise > 0.003 {
                let edge = s.y-s.x
                let count = min(32,Int(ceilf(92*length(edge))))
                if mesh.vertices.count + 3*(count+1) > 2048 { break }
                let range = length((s.x+s.y)*0.5-eye)
                let drive = field.sea.foam * softwareSmooth(0.003,0.044,s.rise)
                    * (1-softwareSmooth(2.9,5.6,range))
                guard drive > 0.02, count > 0 else { continue }
                let horizontal = V3(s.face.x,0,s.face.z)
                let n = normalized(horizontal), slope = -s.face.y / length(horizontal)
                let up = V3(0,1,0), outer = normalized(n + 0.64*up)
                for i in 0...count {
                    let p = s.x + edge * (Float(i)/Float(count))
                    let q = V2(p.x,p.z)
                    let phase = origin + q + V2(0.37,0.61)*p.y
                    let fold = softwareNoise(phase*16,mask:65535)
                    let bubble = softwareNoise(phase*64,mask:65535)
                    let tuft = softwareSmooth(0.25,0.75,0.56*fold+0.44*bubble)
                    let wet = height(q)
                    let head = s.rise * (0.68+0.38*tuft)
                    let lift = max(wet-p.y,head) + min(0.013,0.21*head)*tuft
                    let base = p + n * min(0.065,max(-0.065,slope*lift))
                    let width = min(0.043,0.008+0.37*head)*(0.48+0.52*tuft)
                    let top = base + up*lift + n*(0.002+width*0.22)
                    var foot = base + n*width
                    foot.y = height(V2(foot.x,foot.z))-0.004
                    let rim = max(0,top.y-foot.y)
                    let k = UInt32(mesh.vertices.count)
                    let air = 0.59+0.34*tuft, coverage = drive*(0.14+0.79*tuft)
                    let middle = mix(foot,top,0.69) + n*(0.19*width) + up*(0.08*rim)
                    mesh.vertices.append(Vertex(position:foot,normal:up,uv:V2(0,air)))
                    mesh.vertices.append(Vertex(position:middle,normal:outer,uv:V2(coverage,air)))
                    mesh.vertices.append(Vertex(position:top,normal:n,uv:V2(coverage*0.14,air)))
                    if i > 0 {
                        mesh.quad(k-3,k-2,k+1,k)
                        mesh.quad(k-2,k-1,k+2,k+1)
                    }
                }
            }
            edges: for s in strokes {
                let range = length((s.x+s.y)*0.5-eye)
                let impact = softwareSmooth(0.075,0.38,s.air) * softwareSmooth(0.00035,0.004,s.rise)
                let strength = field.sea.foam * impact * (1-softwareSmooth(3.7,6.5,range))
                guard strength > 0.035 else { continue }
                // A world-space lattice keeps spacing independent of triangle
                // density. Adjacent edges share an endpoint only once.
                let edge = s.y-s.x
                let axis = abs(edge.x) > abs(edge.z) ? 0 : 2
                let start = (origin[axis/2]+s.x[axis])*112
                let end = start + edge[axis]*112
                let first = Int(ceilf(min(start,end))), last = Int(ceilf(max(start,end)))
                guard first < last else { continue }
                let front = V2(s.face.x,s.face.z), norm = sqrtf((front*front).sum())
                let n = front/norm, slope = -s.face.y/norm
                let sweep = normalized(edge) * sqrtf(2*field.sea.gravity*s.rise)
                for i in stride(from: first, to: last, by: (last-first+63)/64) {
                    if mesh.vertices.count+BreakerSpray.beadVertexCount > 4096 { break edges }
                    let p = s.x + edge * ((Float(i)-start)/(end-start))
                    let q = V2(p.x,p.z)
                    let phase = origin + q + V2(0.37,0.61)*p.y
                    let fold = softwareNoise(phase*16,mask:65535)
                    let grit = softwareNoise(phase*64,mask:65535)
                    let scatter = softwareNoise(phase*128,mask:65535)
                    let bubbles = softwareSmooth(0.28,0.74,0.47*fold+0.35*grit+0.18*scatter)
                    let coverage = strength * (0.018+0.325*bubbles)
                    guard coverage > 0.027 else { continue }
                    let size = 0.0025+0.0085*sqrtf(impact)*(0.23+0.84*grit)
                    // Rising water moves the contact up an inclined rock face.
                    let shift = min(0.065,max(-0.065,slope*(height(q)-p.y)))
                    let base = q + n * (shift + size*(0.16+1.62*scatter))
                    let center = V3(base.x,height(base)+size*(bubbles-0.43),base.y)
                    BreakerSpray.bead(center,sweep,size,coverage,&mesh,above:-.infinity)
                }
            }
            guard !mesh.indices.isEmpty else { return nil }
            let foam = Material(color: V3(0.73,0.83,0.86),roughness: 0.24,kind: .whitewater)
            return Draw(mesh: mesh.build(),material: foam,offset: -eye)
        }

        private struct Point {
            let position: V3
            let gap: Float
            func crossing(_ other: Point) -> V3 {
                position + (other.position - position) * (gap / (gap - other.gap))
            }
        }

        private func point(_ p: V3, history: Float = 0) -> Point {
            Point(position: p, gap: p.y - field.height(V2(p.x,p.z),history:history+pressureAge))
        }

        /// Bound very large imported faces before taking squared lengths,
        /// computing phases or converting a projected coordinate to Int.
        private func clipped(_ triangle: [V3], height: Float) -> [V3] {
            var polygon = triangle.map { D3($0) }
            for axis in 0..<3 {
                let bound = Double(axis == 1 ? height+0.5 : reach+2)
                for sign: Double in [-1,1] {
                    guard var a = polygon.last else { return [] }
                    var next = [D3]()
                    for b in polygon {
                        let first = sign*a[axis] <= bound, second = sign*b[axis] <= bound
                        if first != second {
                            let t = (sign*bound-a[axis])/(b[axis]-a[axis])
                            var p = a+(b-a)*t
                            p[axis] = sign*bound
                            next.append(p)
                        }
                        if second { next.append(b) }
                        a = b
                    }
                    polygon = next
                }
            }
            return polygon.map { V3($0) }
        }

        mutating func intersect(_ obstacle: OceanObstacle, source: Int = 0) {
            self.source = source
            let draw = obstacle.draw
            let limit = probe == .zero ? terrainProbeReach : reach
            let vertices = draw.mesh.vertices, indices = draw.mesh.indices
            let band = field.reach(at:V2(draw.offset.x,draw.offset.z),radius:draw.radius)
            // One distant breaker may have enlarged the mesh-level bound.
            // Reject individual deck faces outside its swept crest before
            // recursively splitting their long edges.
            let swell = max(field.sea.field3D?.report.highestSurface ?? 0,field.waves.reduce(Float(0)) { $0 + $1.amplitude*(1+$1.sharpness) }) + 0.0002
                + field.runoffBound(at:V2(draw.offset.x,draw.offset.z),radius:draw.radius)
            let solidSeed = obstacle.id.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
            compact = false
            if tick > 0, field.sea.field3D?.participating.contains(obstacle.id) != true,
               (field.sea.spray ?? 0) > 0, field.sea.gravity > 0,
               obstacle.velocity == .zero, obstacle.spin == .zero {
                let bounds = draw.mesh.bounds
                let span = (bounds.high-bounds.low)*pointwiseMax(draw.scale,-draw.scale)
                // A curved member within one sheet width has one incident
                // front. Its little facets must not launch separate jets.
                compact = max(span.x,span.z) <= 0.48 && span.y > max(span.x,span.z)
                if compact {
                    let p = draw.transform((bounds.low+bounds.high)*0.5)
                    sprayFromMember(obstacle, center:p, seed:solidSeed)
                }
            }
            let waves = field
            let history = pressureAge
            obstacle.forEachShoreSpan(reach:limit,band:band) { span in
                let base = span.vertices.lowerBound
                let positions = vertices[span.vertices].map { draw.transform($0.position) }
                // A shared vertex needs only one cached signed distance.
                // Its transformed position already lives in the same span.
                var gaps = [Float](repeating:.nan,count:positions.count)
                func vertex(_ i: Int) -> Point {
                    let p = positions[i]
                    if gaps[i].isNaN { gaps[i] = p.y-waves.height(V2(p.x,p.z),history:history) }
                    return Point(position:p,gap:gaps[i])
                }
                for i in stride(from: span.indices.lowerBound, to: span.indices.upperBound, by: 3) {
                    let a = Int(indices[i])-base, b = Int(indices[i+1])-base, c = Int(indices[i+2])-base
                    let u = positions[a], v = positions[b], w = positions[c]
                    if min(u.y,v.y,w.y) > band || max(u.y,v.y,w.y) < -band { continue }
                    if min(u.x,v.x,w.x) > limit || max(u.x,v.x,w.x) < -limit ||
                       min(u.z,v.z,w.z) > limit || max(u.z,v.z,w.z) < -limit { continue }
                    let seed = solidSeed ^ (UInt32(truncatingIfNeeded: i) &* 0x9e3779b9)
                    if max(dot(u,u),dot(v,v),dot(w,w)) > 16384 {
                        let faces = clipped([u,v,w],height:band)
                        guard faces.count >= 3 else { continue }
                        let normal = draw.transformNormal(vertices[base+a].normal)
                        for k in 2..<faces.count {
                            let n = cross(faces[k-1]-faces[0],faces[k]-faces[0])
                            guard dot(n,n) > 1e-15 else { continue }
                            let outward = normalized(dot(n,normal) < 0 ? -n : n)
                            cut(point(faces[0]),point(faces[k-1]),point(faces[k]),face:outward,solid:obstacle,seed:seed)
                        }
                        continue
                    }
                    let low = min(u.y,v.y,w.y)
                    if low > swell {
                        var high = swell
                        for wave in field.breakers { high += wave.crestBound(u,v,w) }
                        if low > high { continue }
                    }
                    let n = cross(v-u,w-u)
                    guard dot(n,n) > 1e-15 else { continue }
                    let outward = dot(n,draw.transformNormal(vertices[base+a].normal)) < 0 ? -n : n
                    cut(vertex(a), vertex(b), vertex(c), face: normalized(outward), solid: obstacle, seed: seed)
                }
            }
        }

        /// Split large faces along their longest horizontal edge. The long
        /// side of a quay can cross several crests even if both ends are dry.
        private mutating func cut(_ a: Point, _ b: Point, _ c: Point, face: V3, solid: OceanObstacle,
                                  seed: UInt32, depth: Int = 0) {
            func squared(_ u: Point, _ v: Point) -> Float {
                let d = u.position - v.position
                return d.x*d.x + d.z*d.z
            }
            let ab = squared(a,b), bc = squared(b,c), ca = squared(c,a)
            let longest = max(ab,bc,ca)
            if depth < 8 && longest > 0.28 {
                // A wake can only lift the part of the deck over its own
                // chart. Recheck raised subfaces before splitting them.
                if !field.runoff.isEmpty, depth.isMultiple(of: 2), min(a.position.y,b.position.y,c.position.y) > 0.5*field.sea.height {
                    let low = pointwiseMin(a.position,pointwiseMin(b.position,c.position))
                    let high = pointwiseMax(a.position,pointwiseMax(b.position,c.position))
                    let mid = (low+high)*0.5, half = (high-low)*0.5
                    var lift: Float = 0
                    for patch in field.runoff {
                        let d = V2(mid.x,mid.z)-patch.center
                        if abs(d.x) < BreakerWake.reach+half.x && abs(d.y) < BreakerWake.reach+half.z {
                            lift += BreakerWake.maximumRise
                        }
                    }
                    let radius = sqrtf(half.x*half.x+half.z*half.z)
                    if !field.canReach(V2(mid.x,mid.z),radius:radius,low:low.y-lift,high:high.y) { return }
                }
                let (u,v,w) = ab == longest ? (a,b,c) : (bc == longest ? (b,c,a) : (c,a,b))
                let mid = point((u.position+v.position)*0.5)
                cut(u,mid,w,face: face,solid: solid,seed: seed &* 1664525 &+ 1013904223,depth: depth+1)
                cut(mid,v,w,face: face,solid: solid,seed: seed &* 22695477 &+ 1,depth: depth+1)
                return
            }
            if longest > 0.012, tick > 0, !compact, (field.sea.spray ?? 0) > 0, face.y > -0.34,
               field.sea.field3D?.participating.contains(solid.id) != true,
               solid.velocity == .zero, solid.spin == .zero {
                sprayFromFace(a,b,c,face:face,solid:solid,seed:seed)
            }
            let pa = a.gap < 0, pb = b.gap < 0, pc = c.gap < 0
            guard pa != pb || pa != pc else { return }
            let (u,v,w) = pb == pc ? (a,b,c) : (pa == pc ? (b,c,a) : (c,a,b))
            let x = u.crossing(v), y = u.crossing(w)
            if solid.covers.isEmpty {
                exposed(x,y,face:face,solid:solid)
                return
            }
            var masked = [Range<Float>]()
            for cover in solid.covers { cover.occluded(x,y,normal:face,into:&masked) }
            var start: Float = 0
            for gap in masked.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if start < gap.lowerBound {
                    exposed(mix(x,y,start),mix(x,y,gap.lowerBound),face:face,solid:solid)
                }
                start = max(start,gap.upperBound)
            }
            if start < 1 { exposed(mix(x,y,start),y,face:face,solid:solid) }
        }

        private mutating func exposed(_ x: V3, _ y: V3, face: V3, solid: OceanObstacle) {
            let middle = (x+y)*0.5
            let flow = field.sample(V2(middle.x,middle.z),history:pressureAge)
            let motion = solid.velocity + cross(solid.spin, middle-solid.draw.offset)
            let relative = flow.velocity - motion
            let response = solid.response
            let approach = max(0, -dot(relative,face))
            if pressure != nil {
                pressure?.intercept(from: x, to: y, face: face, approach: approach, sea: field.sea)
                return
            }
            let breaking = max(0,relative.y) * (0.39 + 0.37 * abs(face.y))
            let speed = min(3.6, approach + breaking)
            let runUp = field.sea.runUp(speed:speed,limit:0.146) * response.breakage
            let power = response.breakage * saturate(0.055 * softwareSmooth(0,0.2,speed) + 0.56*speed + 0.29*flow.crest)
            if sound != nil {
                sound?.add(x,y,power: power)
                return
            }
            let width = response.spread * (0.178 + 0.225*power + 0.35*runUp)
            // On withdrawal, leave a film up the face. Sample the actual
            // preceding crests. This works on the first frame after a cut.
            var high = middle.y
            if relative.y < 0, solid.velocity == .zero {
                let p = V2(middle.x,middle.z)
                let drainage = (0.033 + (1 - response.retention) * 0.47) * field.sea.waveRate
                let recent = field.height(p,history:0.19) - 0.19*drainage
                let earlier = field.height(p,history:0.51) - 0.51*drainage
                high += max(0,max(recent,earlier)-high) * softwareSmooth(0,0.3,-relative.y)
            }
            if let probe {
                let start = V2(x.x,x.z), delta = V2(y.x,y.z) - start
                let t = saturate(((probe-start)*delta).sum() / max(1e-10,(delta*delta).sum()))
                let gap = start+t*delta-probe
                let distance = (gap*gap).sum().squareRoot()
                if distance <= width {
                    let p = x+(y-x)*t
                    let world = D3(field.anchor.x+Double(p.x),field.sea.level+Double(p.y),field.anchor.y+Double(p.z))
                    let hit = OceanIntersection(entity: solid.id, surface: solid.surface, point: world,
                                                     faceNormal: face, distance: distance, closingSpeed: approach,
                                                     runUp: runUp, aeration: power, retention: response.retention,
                                                     isTerrain: solid.draw.material.kind == .terrain ? true : nil)
                    candidates.append((V2(p.x,p.z),hit))
                }
            }
            strokes.append(Crossing(source:source,x:x,y:y,face:face,motion:motion,high:high,rise:runUp,air:power,
                                    radius:width,wet:response.retention,response:response.breakage,
                                    resolved:field.sea.field3D?.participating.contains(solid.id)==true))
        }

        /// A hard face sends part of the incident flow back out to sea.
        /// Reconstruct the pressure at four earlier wave phases, then delay
        /// it by travel distance. No history buffer depends on render order.
        mutating func reflectWaves(_ ordered: [Front]) {
            guard field.sea.waveRate > 0 else { return }
            // A pressure fan travels at sqrt(g h). Do not read back
            // farther than the finite source history when g approaches 0.
            let sampleInterval = min(1.2, 0.23/field.sea.waveRate)
            let range: Float = 1.35
            let endWidth: Float = 0.31+0.26*range
            // Stable accumulation order also keeps a seek bit-reproducible.
            for front in ordered {
                let norm = (front.normal*front.normal).sum().squareRoot()
                guard front.length > 0.025, norm > 0.01 else { continue }
                let position = front.position/front.length
                let start = (position+shift)*density+(Float(side)/2-0.5)
                let n = front.normal/norm, motion = front.motion/front.length
                // The return lies in a widening fan. Its extrema along
                // each axis occur at either the near or far cross-section.
                let extent = V2(abs(n.y),abs(n.x))
                let lo = start + pointwiseMin(extent * -0.31,n*range-extent*endWidth)*density
                let hi = start + pointwiseMax(extent * 0.31,n*range+extent*endWidth)*density
                let x0 = max(2,Int(floorf(lo.x))), x1 = min(side-3,Int(ceilf(hi.x)))
                let y0 = max(2,rows.lowerBound,Int(floorf(lo.y))), y1 = min(side-3,rows.upperBound-1,Int(ceilf(hi.y)))
                guard x1 >= x0, y1 >= y0 else { continue }
                let gain = min(1,2*front.length)*front.response/front.length
                var history = V4.zero
                var froth = V4.zero
                for phase in 0..<4 {
                    let flow = field.sample(position,history: Float(phase)*sampleInterval).velocity
                    let incoming = ((motion - V2(flow.x,flow.z))*n).sum()
                    history[phase] = min(0.055,max(-0.043,0.046*incoming))*gain
                    let impulse = max(0,incoming) + 0.38*max(0,flow.y)
                    froth[phase] = gain*softwareSmooth(0.08,1.48,impulse)
                }
                for j in y0...y1 {
                    for i in x0...x1 {
                        let q = (V2(Float(i),Float(j))-start)/density
                        let forward = (q*n).sum()
                        if forward < 0.02 { continue }
                        let lateral = abs(q.x*n.y-q.y*n.x)
                        let spread = 0.31+0.26*forward
                        if lateral > spread { continue }
                        let r2 = (q*q).sum()
                        if r2 >= range*range { continue }
                        if cuts.blocks(start,V2(Float(i),Float(j))) { continue }
                        let distance = r2.squareRoot()
                        let phase = distance*(3/range)
                        let k = min(2,Int(phase))
                        let head = history[k]+(history[k+1]-history[k])*(phase-Float(k))
                        let envelope = softwareSmooth(0.02,0.29,forward)*(1-softwareSmooth(0.32,range,distance))
                        let weight = (1-softwareSmooth(0,spread,lateral)) * (0.29/spread)
                        let index = (j-rows.lowerBound)*side+i
                        var v = pixels[index]
                        let fade = softwareSmooth(1,12,Float(min(i,j,side-1-i,side-1-j)))
                        let change = head*envelope*weight*fade
                        let h = min(0.146,max(-0.078,v.x+change))
                        // Bubbles ride the outward pressure fan even as
                        // the water at the solid face is already receding.
                        let carried = froth[k]+(froth[k+1]-froth[k])*(phase-Float(k))
                        v.y = max(v.y,0.63*carried*weight*envelope*fade)
                        v.z += v.w*(h-v.x)
                        v.x = h
                        pixels[index] = v
                    }
                }
            }
        }

        /// Sample the last half-second of intercepted flux on a narrow
        /// stationary solid. Reuse the pressure integral, including the
        /// actual wet lengths at launch. Seeking doesn't need a frame cache.
        private mutating func sprayFromMember(_ obstacle: OceanObstacle, center: V3, seed: UInt32) {
            let range = length(V3(center.x,0,center.z))
            guard range < 9, obstacle.response.breakage > 0 else { return }
            let strideTicks = 6
            let phase = (tick+Int(seed)) % strideTicks
            for age in stride(from: phase, through: min(tick,HullSplash.lifetime-1), by: strideTicks) where age > 0 {
                let history = Float(Double(age)*Game.timeStep)
                var sample = Survey(field:field, shift:.zero, tick:0, wind:.zero, probe:nil, view:.zero,
                                    eyeHeight:0, pressure:OceanPressure(), pressureAge:history)
                sample.intersect(obstacle)
                guard let load = sample.pressure, load.impulse > 0 else { continue }
                let approach = Float(2*load.flow.energy/load.impulse)
                let span = Float(load.flow.volume/Game.timeStep) / (approach * Float(2*load.head))
                let p = load.flow.center, face = load.normal
                let wave = field.sample(V2(p.x,p.z),history:history)
                let speed = min(3, (approach+0.72*max(0,wave.velocity.y))*obstacle.response.breakage)
                guard speed > 0.65, span > 0.01, abs(face.y) < 0.94 else { continue }
                let direction = p - V3(0,eyeHeight,0)
                eject(at:p, wave:wave, face:face, speed:speed, span:span, age:age, seed:seed,
                      depth:dot(direction,view), range:length(direction), slot:(tick-age)/strideTicks % 5 + 1)
            }
        }

        /// Assign the launch clock to the triangle itself. Reconstruct its
        /// intersection at launch, not where the water happens to be now.
        /// Moving hulls already supply their exact historical transforms.
        private mutating func sprayFromFace(_ a: Point, _ b: Point, _ c: Point, face: V3, solid: OceanObstacle, seed: UInt32) {
            let period = 44 + Int(seed & 63)
            let age = (tick + Int(seed >> 8)) % period
            guard age > 0, age <= tick, age < HullSplash.lifetime, solid.response.breakage >= 0.6 else { return }
            let direction = a.position - V3(0,eyeHeight,0)
            let depth = dot(direction,view)
            let range = length(direction)
            if view != .zero && (depth + 1.4 < 0.55*range || dot(direction,face) > 0.4*range+0.4) { return }
            let history = Float(Double(age)*Game.timeStep)
            let u = point(a.position,history:history), v = point(b.position,history:history), w = point(c.position,history:history)
            let pa = u.gap < 0, pb = v.gap < 0, pc = w.gap < 0
            guard pa != pb || pa != pc else { return }
            let (p,q,r) = pb == pc ? (u,v,w) : (pa == pc ? (v,w,u) : (w,u,v))
            let from = p.crossing(q), to = p.crossing(r)
            let span = length(to-from)
            guard span > 0.065 else { return }
            let center = (from+to)*0.5
            let wave = field.sample(V2(center.x,center.z),history:history)
            let approach = max(0,-dot(wave.velocity,face))
            let speed = min(3, (approach+0.72*max(0,wave.velocity.y))*solid.response.breakage)
            let horizontal = V3(face.x,0,face.z)
            guard speed > 0.65, length(horizontal) > 0.12 else { return }
            eject(at:center, wave:wave, face:face, speed:speed, span:span, age:age, seed:seed,
                  depth:depth, range:range, slot:0)
        }

        private mutating func eject(at center: V3, wave: OceanSample, face: V3, speed: Float, span: Float,
                                    age: Int, seed: UInt32, depth: Float, range: Float, slot: Int) {
            let history = Float(Double(age)*Game.timeStep)
            let outward = normalized(V3(face.x,0,face.z))
            let impulse = field.sea.runUp(speed:speed,limit:0.13)
            let launch = D3(field.anchor.x+Double(center.x),wave.elevation+Double(impulse),field.anchor.y+Double(center.z))
            var drift = wave.velocity - face * min(0,dot(wave.velocity,face))
            drift.y = max(0,drift.y)*0.67
            let key = SIMD3(Int(floor(launch.x*3)),Int(floor(launch.z*3)),slot)
            let central = view == .zero ? 1 : 0.25 + 0.75*softwareSmooth(0.59,0.94,depth/max(0.01,range))
            let energy = speed*speed * min(0.38,span) * (1 - softwareSmooth(0.28,0.5,history))
            let score = central * energy / (1 + 0.015*range*range)
            let id = seed ^ UInt32(truncatingIfNeeded: tick-age)
            if let old = breakers[key], old.score > score || (old.score == score && old.splash.seed <= id) { return }
            let splash = HullSplash(tick: tick-age, seed: id, point: launch, outward: outward, drift: drift,
                                    wind: wind, speed: speed, width: min(0.2,span*0.57))
            breakers[key] = (score,splash)
        }

        private mutating func stamp(_ p: V2, _ q: V2, y: Float, rise: Float, air: Float, radius: Float, wet: Float) {
            let a = (p+shift) * density + (Float(side)/2 - 0.5)
            let b = (q+shift) * density + (Float(side)/2 - 0.5)
            let edge = b-a
            let inv = 1 / max(1e-8,(edge*edge).sum())
            let r = max(1.65, radius*density)
            // Texel centres outside the segment's bounding box plus radius are always dry.
            let x0 = max(0, Int(ceilf(min(a.x,b.x)-r))), x1 = min(side-1, Int(floorf(max(a.x,b.x)+r)))
            let y0 = max(rows.lowerBound, Int(ceilf(min(a.y,b.y)-r))), y1 = min(rows.upperBound-1, Int(floorf(max(a.y,b.y)+r)))
            guard x0 <= x1 && y0 <= y1 else { return }
            for j in y0...y1 {
                for i in x0...x1 {
                    let v = V2(Float(i),Float(j))-a
                    let d = v - edge*saturate((v*edge).sum()*inv)
                    let d2 = (d*d).sum()
                    if d2 >= r*r { continue }
                    let distance = sqrtf(d2)/r
                    let border = Float(min(i,j,side-1-i,side-1-j))
                    let fade = softwareSmooth(1, 12, border)
                    let shape = (1-softwareSmooth(0.06,1,distance))*fade
                    let head = rise * (1-softwareSmooth(0.0,0.84,distance)) * fade
                    let index = (j-rows.lowerBound)*side+i
                    var value = pixels[index]
                    let coverage = wet*shape
                    if value.x >= head && value.y >= air*shape && value.w >= coverage { continue }
                    let dest = V2(Float(i),Float(j))
                    if cuts.blocks(dest-d,dest) { continue }
                    value.x = max(value.x,head)
                    value.y = max(value.y,air*shape)
                    if coverage > value.w {
                        value.z = coverage*(y+head)
                        value.w = coverage
                    }
                    pixels[index] = value
                    active = true
                }
            }
        }
    }
}
