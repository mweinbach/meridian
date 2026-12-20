import Foundation

/// Packed per-particle instance payload (48 bytes, 16-byte aligned).
/// Layout matches `ParticleInstance` in `MetalParticleShaders.swift`.
public struct ParticleInstance: Sendable, Equatable, BitwiseCopyable {
    /// Camera-relative world position `(x, y, z)` and uniform scalar size `w`.
    public var positionAndSize: V4
    /// World-space velocity `(x, y, z)` and spin angle `w` in radians.
    public var velocityAndRotation: V4
    /// Linear RGBA color (`rgb` may be HDR in `0...100`; `a` in `0...1`).
    public var color: V4

    public init(positionAndSize: V4, velocityAndRotation: V4, color: V4) {
        self.positionAndSize = positionAndSize
        self.velocityAndRotation = velocityAndRotation
        self.color = color
    }
}

/// Shared camera-facing and mesh-spin orientation math matching Metal, Software, and `mergedDraws`.
enum ParticleOrientation {
    /// Unit spin axis used for 3D mesh particle tumbling when `rotation != 0`.
    static let spinAxis: V3 = normalized(V3(0.3, 0.9, 0.3))

    /// Rotate vector `v` around `spinAxis` by `angle` radians (Rodrigues' formula).
    @inline(__always)
    static func rotateMesh(_ v: V3, angle: Float) -> V3 {
        guard angle != 0 else { return v }
        let c = cosf(angle)
        let s = sinf(angle)
        let k = spinAxis
        let kv = dot(k, v)
        let cx = cross(k, v)
        let t0 = v * c
        let t1 = cx * s
        let t2 = k * (kv * (1 - c))
        return t0 + t1 + t2
    }

    /// Compute billboard `(axisX, axisY)` half-extent vectors in camera-relative world space.
    @inline(__always)
    static func billboardAxes(
        size: Float,
        velocity: V3,
        rotation: Float,
        mode: ParticleRenderMode,
        cameraRight: V3,
        cameraUp: V3,
        cameraForward: V3
    ) -> (x: V3, y: V3) {
        let half = size * 0.5
        switch mode {
        case .billboard, .mesh:
            if rotation == 0 {
                return (cameraRight * half, cameraUp * half)
            }
            let c = cosf(rotation)
            let s = sinf(rotation)
            let rx = cameraRight * c + cameraUp * s
            let ry = cameraUp * c - cameraRight * s
            return (rx * half, ry * half)
        case .stretchedBillboard(let speedScale, let lengthScale):
            let speed = length(velocity)
            let alongFwd = dot(velocity, cameraForward)
            let proj = velocity - cameraForward * alongFwd
            let projLen = length(proj)
            let axisY: V3
            let axisX: V3
            if projLen > 1e-4 {
                axisY = proj / projLen
                axisX = normalized(cross(axisY, cameraForward))
            } else {
                axisY = cameraUp
                axisX = cameraRight
            }
            let halfLen = max(half, (size * lengthScale + speed * speedScale) * 0.5)
            return (axisX * half, axisY * halfLen)
        }
    }

    /// Smooth radial disc falloff matching `MetalParticleShaders.swift` (`uv` in `[0, 1]^2`).
    @inline(__always)
    static func radialFalloff(u: Float, v: Float) -> Float {
        let dx = u * 2 - 1
        let dy = v * 2 - 1
        let r = sqrtf(dx * dx + dy * dy)
        if r >= 1 { return 0 }
        if r <= 0.25 { return 1 }
        let t = (r - 0.25) / 0.75
        let smooth = t * t * (3 - 2 * t)
        let a = 1 - smooth
        return a * a
    }
}

/// Immutable camera-relative render snapshot of one `ParticleSystem` for CPU and Metal renderers.
/// Alpha-blended non-opaque batches are deterministically sorted back-to-front by `(depth, id)`.
public struct ParticleBatch: Sendable, Equatable {
    public let id: String
    public let instances: [ParticleInstance]
    public let mode: ParticleRenderMode
    public let blend: ParticleBlend
    public let texture: Texture2D?
    public let mesh: Mesh?
    /// True when this is a `.mesh` batch with `.alpha` blend, an opaque (or absent) texture,
    /// and every instance has `alpha >= 0.999`.
    public let isOpaque: Bool
    public let revision: UInt64
    /// Resolved light-linking receiver mask matching the emitter entity (`0xffffffff` = all lights).
    public var lightMask: UInt32

    public init(
        id: String,
        instances: [ParticleInstance],
        mode: ParticleRenderMode,
        blend: ParticleBlend,
        texture: Texture2D? = nil,
        mesh: Mesh? = nil,
        isOpaque: Bool? = nil,
        revision: UInt64 = 0,
        lightMask: UInt32 = .max
    ) {
        self.id = id
        self.instances = instances
        self.mode = mode
        self.blend = blend
        self.texture = texture
        self.mesh = mesh
        if let isOpaque {
            self.isOpaque = isOpaque
        } else if mode.kind == .mesh && blend == .alpha {
            self.isOpaque = instances.allSatisfy { $0.color.w >= 0.999 } && (texture?.isOpaque ?? true)
        } else {
            self.isOpaque = false
        }
        self.revision = revision
        self.lightMask = lightMask
    }

    public static func == (lhs: ParticleBatch, rhs: ParticleBatch) -> Bool {
        lhs.id == rhs.id
            && lhs.revision == rhs.revision
            && lhs.mode == rhs.mode
            && lhs.blend == rhs.blend
            && lhs.isOpaque == rhs.isOpaque
            && lhs.lightMask == rhs.lightMask
            && lhs.texture === rhs.texture
            && lhs.mesh === rhs.mesh
            && lhs.instances == rhs.instances
    }

    /// Shift instance positions by `displacement` when constructing a mirrored planar reflection scene.
    func shifted(by displacement: V3) -> ParticleBatch {
        let shift = V4(displacement.x, displacement.y, displacement.z, 0)
        var moved: [ParticleInstance] = []
        moved.reserveCapacity(instances.count)
        for inst in instances {
            moved.append(ParticleInstance(
                positionAndSize: inst.positionAndSize + shift,
                velocityAndRotation: inst.velocityAndRotation,
                color: inst.color
            ))
        }
        return ParticleBatch(
            id: id, instances: moved, mode: mode, blend: blend,
            texture: texture, mesh: mesh, isOpaque: isOpaque, revision: revision, lightMask: lightMask
        )
    }

    /// Cached 64x64 linear radial disc texture used by `mergedDraws` when `texture == nil`.
    static let defaultDiscAlbedo: Texture2D = makeDefaultDisc(premultiplyRGB: false)
    static let defaultDiscEmission: Texture2D = makeDefaultDisc(premultiplyRGB: true)

    private static func makeDefaultDisc(premultiplyRGB: Bool) -> Texture2D {
        let size = 64
        var pixels = [V4](repeating: .zero, count: size * size)
        let inv = 1.0 / Float(size)
        for y in 0..<size {
            let v = (Float(y) + 0.5) * inv
            for x in 0..<size {
                let u = (Float(x) + 0.5) * inv
                let a = ParticleOrientation.radialFalloff(u: u, v: v)
                let rgb: Float = premultiplyRGB ? a : 1.0
                pixels[y * size + x] = V4(rgb, rgb, rgb, a)
            }
        }
        return (try? Texture2D(width: size, height: size, pixels: pixels))
            ?? (try! Texture2D(width: 1, height: 1, pixels: [V4(1, 1, 1, 1)]))
    }

    /// Quantize linear HDR RGBA to a deterministic integer bucket key so `mergedDraws`
    /// keeps draw counts bounded (at most 16 draws per batch) while preserving color and HDR ramps.
    private static func bucketKey(for color: V4) -> UInt32 {
        let r = max(0, color.x)
        let g = max(0, color.y)
        let b = max(0, color.z)
        let a = saturate(color.w)
        let lum = max(r, max(g, b))
        let qE: UInt32
        if lum <= 1e-4 {
            qE = 0
        } else {
            let e = Int((log2f(max(0.25, lum)) + 2.0).rounded())
            qE = UInt32(min(15, max(0, e)))
        }
        let invL: Float = lum > 1e-4 ? (1.0 / lum) : 0
        let qR = UInt32(min(7, max(0, Int((r * invL * 7.0).rounded()))))
        let qG = UInt32(min(7, max(0, Int((g * invL * 7.0).rounded()))))
        let qB = UInt32(min(7, max(0, Int((b * invL * 7.0).rounded()))))
        let qA = UInt32(min(7, max(0, Int((a * 7.0).rounded()))))
        return (qE << 12) | (qR << 9) | (qG << 6) | (qB << 3) | qA
    }

    /// Generate merged indexed `Draw` batches (camera-facing quads for billboards/stretched billboards,
    /// transformed merged triangles for `mesh` mode) for path tracers (`RayRenderer` and `MetalRayRenderer`).
    public func mergedDraws(camera: Camera) -> [Draw] {
        guard !instances.isEmpty else { return [] }
        if mode.kind == .mesh && mesh == nil { return [] }

        // Group visible instances by quantized color key, then merge to at most 16 deterministic buckets.
        var grouped: [UInt32: [Int]] = [:]
        for i in instances.indices {
            let inst = instances[i]
            if inst.positionAndSize.w <= 1e-6 || inst.color.w <= 1e-4 { continue }
            let key = Self.bucketKey(for: inst.color)
            grouped[key, default: []].append(i)
        }
        guard !grouped.isEmpty else { return [] }

        let sortedKeys = grouped.keys.sorted()
        let maxBuckets = 16
        var buckets: [[Int]]
        if sortedKeys.count <= maxBuckets {
            buckets = sortedKeys.map { grouped[$0]! }
        } else {
            buckets = Array(repeating: [], count: maxBuckets)
            for (idx, key) in sortedKeys.enumerated() {
                let slot = (idx * maxBuckets) / sortedKeys.count
                buckets[slot].append(contentsOf: grouped[key]!)
            }
        }

        let camRight = camera.right
        let camUp = camera.up
        let camForward = camera.forward
        let faceNormal = -camForward

        var draws: [Draw] = []
        draws.reserveCapacity(buckets.count)

        for indices in buckets where !indices.isEmpty {
            var sumR = 0.0, sumG = 0.0, sumB = 0.0, sumA = 0.0
            for idx in indices {
                let c = instances[idx].color
                sumR += Double(max(0, c.x))
                sumG += Double(max(0, c.y))
                sumB += Double(max(0, c.z))
                sumA += Double(saturate(c.w))
            }
            let inv = 1.0 / Double(indices.count)
            let meanRGB = V3(Float(sumR * inv), Float(sumG * inv), Float(sumB * inv))
            let meanAlpha = Float(sumA * inv)

            var verts: [Vertex] = []
            var tris: [UInt32] = []
            if case .mesh = mode, let source = mesh {
                let srcVerts = source.vertices
                let srcIndices = source.indices
                guard !srcVerts.isEmpty && !srcIndices.isEmpty else { continue }
                verts.reserveCapacity(indices.count * srcVerts.count)
                tris.reserveCapacity(indices.count * srcIndices.count)
                for idx in indices {
                    let inst = instances[idx]
                    let pos = V3(inst.positionAndSize.x, inst.positionAndSize.y, inst.positionAndSize.z)
                    let size = inst.positionAndSize.w
                    let angle = inst.velocityAndRotation.w
                    let base = UInt32(verts.count)
                    for v in srcVerts {
                        let rp = ParticleOrientation.rotateMesh(v.position, angle: angle) * size + pos
                        let rn = normalized(ParticleOrientation.rotateMesh(v.normal, angle: angle))
                        verts.append(Vertex(position: rp, normal: rn, uv: v.uv))
                    }
                    for ti in srcIndices {
                        tris.append(base + ti)
                    }
                }
            } else {
                verts.reserveCapacity(indices.count * 4)
                tris.reserveCapacity(indices.count * 6)
                let uv0 = V2(0, 0), uv1 = V2(1, 0), uv2 = V2(1, 1), uv3 = V2(0, 1)
                for idx in indices {
                    let inst = instances[idx]
                    let pos = V3(inst.positionAndSize.x, inst.positionAndSize.y, inst.positionAndSize.z)
                    let vel = V3(inst.velocityAndRotation.x, inst.velocityAndRotation.y, inst.velocityAndRotation.z)
                    let axes = ParticleOrientation.billboardAxes(
                        size: inst.positionAndSize.w, velocity: vel, rotation: inst.velocityAndRotation.w,
                        mode: mode, cameraRight: camRight, cameraUp: camUp, cameraForward: camForward
                    )
                    let base = UInt32(verts.count)
                    let c0 = pos - axes.x + axes.y
                    let c1 = pos + axes.x + axes.y
                    let c2 = pos + axes.x - axes.y
                    let c3 = pos - axes.x - axes.y
                    verts.append(Vertex(position: c0, normal: faceNormal, uv: uv0))
                    verts.append(Vertex(position: c1, normal: faceNormal, uv: uv1))
                    verts.append(Vertex(position: c2, normal: faceNormal, uv: uv2))
                    verts.append(Vertex(position: c3, normal: faceNormal, uv: uv3))
                    tris.append(base); tris.append(base + 1); tris.append(base + 2)
                    tris.append(base); tris.append(base + 2); tris.append(base + 3)
                }
            }

            guard !verts.isEmpty && !tris.isEmpty else { continue }
            let mergedMesh = Mesh(vertices: verts, indices: tris)
            let baseColor = V3(min(1, meanRGB.x), min(1, meanRGB.y), min(1, meanRGB.z))
            let hdrExcess = V3(max(0, meanRGB.x - 1), max(0, meanRGB.y - 1), max(0, meanRGB.z - 1))

            var material: Material
            if mode.kind == .mesh {
                let emit = blend == .additive ? (meanRGB * max(0.05, meanAlpha)) : hdrExcess
                let col = blend == .additive ? .zero : baseColor
                let op: Float? = (blend == .alpha && meanAlpha < 0.999) ? meanAlpha : nil
                material = Material(color: col, metallic: 0, roughness: 0.55, emission: emit, albedo: texture, opacity: op)
            } else if blend == .additive {
                let albedoTex = texture ?? Self.defaultDiscAlbedo
                let emitTex = texture ?? Self.defaultDiscEmission
                let emit = meanRGB * max(0.05, meanAlpha)
                let op: Float? = meanAlpha < 0.999 ? max(0.15, meanAlpha) : nil
                material = Material(
                    color: .zero, metallic: 0, roughness: 1.0, emission: emit,
                    albedo: albedoTex, alphaCutoff: 0.06, emissionMap: emitTex, opacity: op
                )
            } else {
                let albedoTex = texture ?? Self.defaultDiscAlbedo
                // Keep soft billboards visible against dark backgrounds in path tracers without over-brightening.
                let emit = hdrExcess + baseColor * 0.2
                let op: Float? = meanAlpha < 0.999 ? meanAlpha : nil
                material = Material(
                    color: baseColor, metallic: 0, roughness: 0.9, emission: emit,
                    albedo: albedoTex, alphaCutoff: 0.08, opacity: op
                )
            }
            material.emissionLight = false
            var draw = Draw(mesh: mergedMesh, material: material, offset: .zero, lightMask: lightMask)
            draw.object = ObjectMatte.id(id)
            draws.append(draw)
        }
        return draws
    }
}

extension RenderScene {
    /// Return a copy whose `particles` batches are expanded into merged `draws` (with `particles` cleared).
    /// Used when forwarding a raster `RenderScene` directly into `RayRenderer` or `MetalRayRenderer`.
    public func expandingParticles() -> RenderScene {
        guard !particles.isEmpty else { return self }
        var extra: [Draw] = []
        for batch in particles {
            extra.append(contentsOf: batch.mergedDraws(camera: camera))
        }
        guard !extra.isEmpty else {
            var copy = self
            copy.particles = []
            return copy
        }
        var copy = RenderScene(
            camera: camera, draws: allDraws + extra,
            sunDirection: sunDirection, sunColor: sunColor, fogDensity: fogDensity,
            time: time, lights: lights, waterLevel: waterLevel, weather: weather, cloudOffset: cloudOffset
        )
        copy.geometryError = geometryError
        copy.residentTextures = residentTextures
        copy.upcomingCamera = upcomingCamera
        copy.returnCamera = returnCamera
        copy.textureBudgetMiB = textureBudgetMiB
        copy.imageLighting = imageLighting
        copy.emitterBudget = emitterBudget
        copy.shadowRadius = shadowRadius
        copy.shadowCenter = shadowCenter
        copy.effects = effects
        copy.cloudCover = cloudCover
        copy.flash = flash
        copy.ocean = ocean
        copy.terrainWaterRate = terrainWaterRate
        copy.shoreline = shoreline
        copy.oceanContact = oceanContact
        copy.basinFilm = basinFilm
        copy.skin = skin
        copy.volumes = volumes
        copy.shelters = shelters
        copy.areaLights = areaLights
        copy.pointLightLinkBits = pointLightLinkBits
        copy.areaLightLinkBits = areaLightLinkBits
        return copy
    }
}

extension Game {
    /// Build immutable camera-relative `ParticleBatch` snapshots in sorted entity ID order.
    func buildParticleBatches(
        eye: D3,
        forward: V3,
        collectionFilter: CollectionVisibilityFilter? = nil
    ) -> [ParticleBatch] {
        guard particleSystemCount > 0 else { return [] }
        let ids = orderedParticleSystems
        guard !ids.isEmpty else { return [] }
        var batches: [ParticleBatch] = []
        batches.reserveCapacity(ids.count)

        for id in ids {
            guard collectionFilter?.isHidden(id) != true,
                  let world = presentedEntity(id) ?? worldEntity(id),
                  let settings = world.particles, settings.enabled,
                  let state = particleStates[id], state.count > 0 else { continue }

            let resolvedMesh: Mesh?
            if case .mesh(let shape) = settings.renderMode {
                resolvedMesh = resolveParticleMesh(named: shape)
                if resolvedMesh == nil { continue }
            } else {
                resolvedMesh = nil
            }
            let resolvedTexture = settings.texture.flatMap { assets.textures[$0] }
            let sizeStops = settings.sortedSizeRamp()
            let colorStops = settings.sortedColorRamp()
            let n = state.count
            let isWorld = settings.space == .world
            let basis = Basis(world)
            let bx = V3(Float(basis.x.x), Float(basis.x.y), Float(basis.x.z))
            let by = V3(Float(basis.y.x), Float(basis.y.y), Float(basis.y.z))
            let bz = V3(Float(basis.z.x), Float(basis.z.y), Float(basis.z.z))
            let originRel = V3((isWorld ? state.origin : world.position) - eye)

            var rawInstances: [ParticleInstance] = []
            rawInstances.reserveCapacity(n)
            var allOpaque = true

            for i in 0..<n {
                let life = max(1e-5, state.lifetime[i])
                let u = saturate(state.age[i] / life)
                let size = ParticleSystem.sampleScalar(u, stops: sizeStops)
                let color = ParticleSystem.sampleColor(u, stops: colorStops)
                if color.w < 0.999 { allOpaque = false }
                let relPos: V3
                let worldVel: V3
                if isWorld {
                    relPos = V3(originRel.x + state.px[i], originRel.y + state.py[i], originRel.z + state.pz[i])
                    worldVel = V3(state.vx[i], state.vy[i], state.vz[i])
                } else {
                    let rx = bx * state.px[i] + by * state.py[i] + bz * state.pz[i]
                    relPos = originRel + rx
                    worldVel = bx * state.vx[i] + by * state.vy[i] + bz * state.vz[i]
                }
                rawInstances.append(ParticleInstance(
                    positionAndSize: V4(relPos.x, relPos.y, relPos.z, size),
                    velocityAndRotation: V4(worldVel.x, worldVel.y, worldVel.z, state.rotation[i]),
                    color: color
                ))
            }

            let isOpaque = settings.renderMode.kind == .mesh
                && settings.blend == .alpha
                && allOpaque
                && (resolvedTexture?.isOpaque ?? true)
            let instances: [ParticleInstance]
            if settings.blend == .alpha && !isOpaque && n > 1 {
                struct SortKey {
                    let depth: Float
                    let id: UInt32
                    let index: Int
                }
                var keys: [SortKey] = []
                keys.reserveCapacity(n)
                for i in 0..<n {
                    let p = rawInstances[i].positionAndSize
                    let d = p.x * forward.x + p.y * forward.y + p.z * forward.z
                    keys.append(SortKey(depth: d, id: state.id[i], index: i))
                }
                keys.sort { a, b in
                    if a.depth != b.depth { return a.depth > b.depth }
                    return a.id < b.id
                }
                var sorted: [ParticleInstance] = []
                sorted.reserveCapacity(n)
                for k in keys { sorted.append(rawInstances[k.index]) }
                instances = sorted
            } else {
                instances = rawInstances
            }

            batches.append(ParticleBatch(
                id: id,
                instances: instances,
                mode: settings.renderMode,
                blend: settings.blend,
                texture: resolvedTexture,
                mesh: resolvedMesh,
                isOpaque: isOpaque,
                revision: state.revision
            ))
        }
        return batches
    }
}

/// Shared deterministic draw plan for Software and Metal particle rasterizers.
/// Opaque batches run first in input order. Non-opaque batches run after them:
/// single-batch and all-additive scenes keep zero-copy order; disjoint multi-batch
/// scenes sort whole batches back-to-front without copying; overlapping alpha-blended
/// scenes merge-sort instances across emitters back-to-front and coalesce adjacent runs.
struct ParticleDrawPlan {
    struct Run: Equatable {
        let sourceIndex: Int
        let start: Int
        let count: Int
        /// When true, `start..<(start + count)` slices `interleaved`; otherwise `sources[sourceIndex].instances`.
        let fromInterleaved: Bool
    }

    let sources: [ParticleBatch]
    let interleaved: [ParticleInstance]
    let runs: [Run]
    let usesSourceDirectly: [Bool]

    var isEmpty: Bool { runs.isEmpty }

    init(batches: [ParticleBatch], forward: V3) {
        var sources: [ParticleBatch] = []
        sources.reserveCapacity(batches.count)
        for batch in batches where !batch.instances.isEmpty {
            if batch.mode.kind == .mesh, batch.mesh.map({ $0.indexCount == 0 }) ?? true { continue }
            sources.append(batch)
        }
        guard !sources.isEmpty else {
            self.sources = []
            self.interleaved = []
            self.runs = []
            self.usesSourceDirectly = []
            return
        }

        var opaque: [Int] = []
        var blended: [Int] = []
        opaque.reserveCapacity(sources.count)
        blended.reserveCapacity(sources.count)
        for i in sources.indices {
            if sources[i].isOpaque { opaque.append(i) } else { blended.append(i) }
        }

        var usesDirect = [Bool](repeating: false, count: sources.count)
        var runs: [Run] = []
        runs.reserveCapacity(sources.count)
        for i in opaque {
            usesDirect[i] = true
            runs.append(Run(sourceIndex: i, start: 0, count: sources[i].instances.count, fromInterleaved: false))
        }

        var interleaved: [ParticleInstance] = []
        if blended.count == 1 || blended.allSatisfy({ sources[$0].blend == .additive }) {
            for i in blended {
                usesDirect[i] = true
                runs.append(Run(sourceIndex: i, start: 0, count: sources[i].instances.count, fromInterleaved: false))
            }
        } else if blended.count > 1 {
            @inline(__always)
            func depth(of instance: ParticleInstance) -> Float {
                let p = instance.positionAndSize
                let d = p.x * forward.x + p.y * forward.y + p.z * forward.z
                return d.isFinite ? d : 0
            }

            struct Span {
                let sourceIndex: Int
                let minDepth: Float
                let maxDepth: Float
                let sortedDescending: Bool
            }

            var spans: [Span] = []
            spans.reserveCapacity(blended.count)
            var totalBlended = 0
            for i in blended {
                let list = sources[i].instances
                totalBlended += list.count
                var lo = Float.infinity
                var hi = -Float.infinity
                var prev = Float.infinity
                var descending = true
                for inst in list {
                    let d = depth(of: inst)
                    if d < lo { lo = d }
                    if d > hi { hi = d }
                    if d > prev { descending = false }
                    prev = d
                }
                spans.append(Span(sourceIndex: i, minDepth: lo, maxDepth: hi, sortedDescending: descending))
            }
            spans.sort { a, b in
                if a.minDepth != b.minDepth { return a.minDepth > b.minDepth }
                if a.maxDepth != b.maxDepth { return a.maxDepth > b.maxDepth }
                return a.sourceIndex < b.sourceIndex
            }

            var canUseWholeBatches = true
            for k in spans.indices {
                if sources[spans[k].sourceIndex].blend == .alpha && !spans[k].sortedDescending {
                    canUseWholeBatches = false
                    break
                }
                if k + 1 < spans.count && spans[k].minDepth <= spans[k + 1].maxDepth {
                    canUseWholeBatches = false
                    break
                }
            }

            if canUseWholeBatches {
                for span in spans {
                    let i = span.sourceIndex
                    usesDirect[i] = true
                    runs.append(Run(sourceIndex: i, start: 0, count: sources[i].instances.count, fromInterleaved: false))
                }
            } else {
                struct Entry {
                    let depth: Float
                    let sourceIndex: Int
                    let instanceIndex: Int
                }
                var entries: [Entry] = []
                entries.reserveCapacity(totalBlended)
                for i in blended {
                    let list = sources[i].instances
                    for j in list.indices {
                        entries.append(Entry(depth: depth(of: list[j]), sourceIndex: i, instanceIndex: j))
                    }
                }
                entries.sort { a, b in
                    if a.depth != b.depth { return a.depth > b.depth }
                    if a.sourceIndex != b.sourceIndex { return a.sourceIndex < b.sourceIndex }
                    return a.instanceIndex < b.instanceIndex
                }

                interleaved.reserveCapacity(entries.count)
                var runSource = entries[0].sourceIndex
                var runStart = 0
                for (outIndex, entry) in entries.enumerated() {
                    interleaved.append(sources[entry.sourceIndex].instances[entry.instanceIndex])
                    if entry.sourceIndex != runSource {
                        runs.append(Run(sourceIndex: runSource, start: runStart, count: outIndex - runStart, fromInterleaved: true))
                        runSource = entry.sourceIndex
                        runStart = outIndex
                    }
                }
                runs.append(Run(sourceIndex: runSource, start: runStart, count: entries.count - runStart, fromInterleaved: true))
            }
        }

        self.sources = sources
        self.interleaved = interleaved
        self.runs = runs
        self.usesSourceDirectly = usesDirect
    }
}
