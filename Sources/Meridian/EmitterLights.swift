import Foundation

/// The lights the real-time renderers make of a scene's emitting surfaces.
///
/// Every draw that emits is fitted with a few simple shapes (`EmitterFit`),
/// from the same cells the path tracers sample, and each shape becomes a
/// light with the mean radiance of the surface under it. A scene with more
/// shapes than its budget keeps the ones that matter most to the eye and
/// folds the rest into a few spheres, so no light is dropped.
@_spi(MeridianShaders) public struct EmitterLights: Sendable {
    /// The most lights one frame evaluates, and the most emitting draws
    /// whose light is occluded by other geometry.
    public static let most = SceneEnvironment.emitterLimit, shadowed = 4
    /// Light is faded out where a white wall facing it would return this little.
    static let faint: Float = 0.002

    public typealias Report = EmitterReport

    /// Where one emitting draw's shadows are cast from.
    public struct Slot: Sendable, Equatable {
        /// Centre of the draw's light, in metres from the eye.
        public var origin: V3
        /// Casters further than this are left out.
        public var reach: Float
        /// The emitting draw in `RenderScene.allDraws`, which casts none of its own.
        public var draw: Int
    }

    private struct Source: Equatable {
        let offset, scale, emission: V3
        let yaw: Float
        let map: ObjectIdentifier?
        let box: BoxBlend?

        init(_ draw: Draw) {
            offset = draw.offset
            scale = draw.scale
            yaw = draw.yaw
            emission = draw.material.emission
            map = draw.material.emissionMap.map(ObjectIdentifier.init)
            box = draw.material.boxBlend
        }
    }

    public private(set) var lights = [SurfaceLight]()
    public private(set) var slots = [Slot]()
    public private(set) var report = Report()
    /// Where each light is bright, for the mapped rectangles that are far
    /// from even. Such a light carries a one in `range.w`.
    public private(set) var tiles = [EmitterTile?]()
    /// The draw each light was fitted to, or -1 for a merged light.
    private(set) var draws = [Int]()
    private var sources = [Source?]()

    public var isEmpty: Bool { lights.isEmpty }

    /// Whether a material's glow is turned into light. Lightning is drawn
    /// as an emitter and lights the scene through `flash` instead.
    static func casts(_ m: Material) -> Bool { m.emission != .zero && m.emissionLight && m.kind != .rain }

    /// `shadows` off leaves every light unoccluded, as a mirrored view has them.
    public init(_ scene: RenderScene, shadows: Bool = true) {
        self.init(scene.allDraws, budget: scene.emitterBudget, shadows: shadows)
    }

    /// The lights of `draws`, placed in metres from the eye as they are.
    init(_ all: [Draw], budget limit: Int, shadows: Bool = true) {
        let budget = min(Self.most, limit)
        guard budget > 0 else { return }
        var found = [(light: SurfaceLight, draw: Int, score: Float, tile: EmitterTile?)]()
        for (index, draw) in all.enumerated() {
            let m = draw.material
            guard Self.casts(m), draw.mesh.indexCount > 0 else { continue }
            if found.isEmpty { EmitterFitCache.shared.turn() }
            for shape in EmitterFitCache.shared.shapes(draw.mesh.settled, scale: draw.scale, map: m.emissionMap, box: m.boxBlend) {
                let color = m.emission * shape.tint
                let radiance = V3(max(0, color.x), max(0, color.y), max(0, color.z))
                let luminance = rayLuminance(radiance)
                guard luminance > 0, luminance.isFinite, shape.area > 0, shape.area.isFinite else { continue }
                let kind: Float
                let seen: Float
                switch shape.kind {
                case .rectangle:
                    kind = shape.twoSided ? SurfaceLight.sheet : SurfaceLight.rectangle
                    seen = 4 * shape.half.x * shape.half.y
                case .sphere:
                    kind = SurfaceLight.sphere
                    seen = .pi * shape.half.x * shape.half.x
                case .tube:
                    kind = SurfaceLight.tube
                    seen = 4 * shape.half.x * shape.half.y
                }
                let power = .pi * luminance * shape.area
                let reach = max(luminance * seen / (.pi * Self.faint), 16 * shape.extent * shape.extent)
                let center = draw.rotate(shape.center) + draw.offset
                let light = SurfaceLight(center: V4(center, kind), u: V4(draw.rotate(shape.u), shape.half.x),
                                         v: V4(draw.rotate(shape.v), shape.half.y), radiance: V4(radiance, -1),
                                         range: V4(1 / reach, 0, power, shape.tile == nil ? 0 : 1))
                let distance = max(0, length(center) - shape.extent)
                found.append((light, index, power / (1 + distance * distance), shape.tile))
            }
        }
        report.found = found.count
        guard !found.isEmpty else { return }
        var merged = [SurfaceLight]()
        if found.count > budget {
            let order = found.indices.sorted { found[$0].score != found[$1].score ? found[$0].score > found[$1].score : $0 < $1 }
            let groups = max(1, budget / 4), single = budget - groups
            let rest = Array(order[single...]), seeds = rest.prefix(groups).map { found[$0].light.position }
            var members = [[Int]](repeating: [], count: seeds.count)
            for i in rest {
                let p = found[i].light.position
                var best = 0, nearest = Float.infinity
                for (k, seed) in seeds.enumerated() {
                    let gap = dot(p - seed, p - seed)
                    if gap < nearest { nearest = gap; best = k }
                }
                members[best].append(i)
            }
            merged = members.compactMap { Self.merge($0.map { found[$0].light }) }
            report.merged = rest.count
            found = order[..<single].sorted().map { found[$0] }
        }
        lights = found.map(\.light) + merged
        tiles = found.map(\.tile) + [EmitterTile?](repeating: nil, count: merged.count)
        draws = found.map(\.draw) + [Int](repeating: -1, count: merged.count)
        sources = found.map { Source(all[$0.draw]) } + [Source?](repeating: nil, count: merged.count)
        report.kept = lights.count
        if shadows { castShadows(found.map { ($0.draw, $0.score) }) }
        report.shadowed = slots.count
    }

    /// One sphere at the centre of several lights' power, giving off as much.
    private static func merge(_ lights: [SurfaceLight]) -> SurfaceLight? {
        var power: Float = 0, center = V3.zero, flux = V3.zero, area: Float = 0, far: Float = 0
        for light in lights {
            let luminance = max(1e-20, rayLuminance(light.color)), emitting = light.range.z / (.pi * luminance)
            power += light.range.z
            center += light.position * light.range.z
            flux += light.color * emitting
            area += emitting
            far = max(far, 1 / light.range.x)
        }
        guard power > 0 else { return nil }
        center /= power
        var spread: Float = 0
        for light in lights { spread += light.range.z * dot(light.position - center, light.position - center) }
        let radius = max((area / (4 * .pi)).squareRoot(), (spread / power).squareRoot())
        let surface = 4 * .pi * radius * radius
        let reach = max(far, power / (4 * .pi * .pi * Self.faint), 16 * radius * radius)
        return SurfaceLight(center: V4(center, SurfaceLight.sphere), u: V4(1, 0, 0, radius), v: V4(0, 1, 0, radius),
                            radiance: V4(flux / surface, -1), range: V4(1 / reach, 0, power, 0))
    }

    /// The few draws whose light matters most each get one place to cast
    /// shadows from: the centre of their light, softened for how far it spreads.
    private mutating func castShadows(_ kept: [(draw: Int, score: Float)]) {
        var totals = [Int: Float]()
        for item in kept { totals[item.draw, default: 0] += item.score }
        let chosen = totals.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(Self.shadowed).map(\.key).sorted()
        for draw in chosen {
            var power: Float = 0, origin = V3.zero, reach: Float = 0
            let own = lights.indices.filter { draws[$0] == draw }
            for i in own {
                power += lights[i].range.z
                origin += lights[i].position * lights[i].range.z
                reach = max(reach, 1 / lights[i].range.x)
            }
            origin /= power
            // A disc lit evenly lies, on average, half its squared radius from its centre.
            var spread: Float = 0
            for i in own {
                let light = lights[i], gap = light.position - origin
                let disc = light.center.w == SurfaceLight.sphere ? light.u.w * light.u.w : 4 * light.u.w * light.v.w / .pi
                spread += light.range.z * (dot(gap, gap) + 0.5 * disc)
            }
            for i in own {
                lights[i].radiance.w = Float(slots.count)
                lights[i].range.y = (2 * spread / power).squareRoot()
            }
            slots.append(Slot(origin: origin, reach: min(80, reach.squareRoot()), draw: draw))
        }
    }

    /// The lights that were fitted to this draw, which it takes no light from.
    public func own(_ draw: Draw) -> UInt32 {
        guard draw.material.emission != .zero, !lights.isEmpty else { return 0 }
        let source = Source(draw)
        var mask: UInt32 = 0
        for (i, other) in sources.enumerated() where other == source { mask |= 1 << UInt32(i) }
        return mask
    }

    /// One mask of lights per screen tile, as `LightGrid` keeps for local lights.
    public func tiles(_ camera: Camera, aspect: Float) -> [UInt32] {
        LightGrid(camera, aspect: aspect, lights: lights).masks
    }
}
