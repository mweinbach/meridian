import Foundation
#if canImport(Dispatch)
import Dispatch
#endif
#if canImport(MetalKit)
import Metal
#endif

/// Shared deterministic layout for up to 4 perspective local shadow maps packed
/// into a 2x2 atlas (`2048x2048`, four `1024x1024` tiles).
///
/// Only spot `PointLight`s (`cone != nil`) and directional `AreaLight`s
/// (`rectangle` and `disk`) with `castsShadow == true` receive raster shadow tiles.
/// Omnidirectional `point`, `sphere`, and `tube` local shadows are path-tracer-only.
enum LocalShadowAtlas {
    static let maximumSlots = 4
    static let tile = 1024
    static let size = tile * 2
    static let defaultPointBias: Float = 0.002

    struct View: Sendable {
        let slotIndex: Int
        let slot: LocalShadowSlot
        let casters: [Draw]
    }

    struct Plan: Sendable {
        let slots: [LocalShadowSlot]
        let views: [View]
        let areaSlotByIndex: [Int]
        let pointSlotByIndex: [Int]

        var isEmpty: Bool { slots.isEmpty }
        var totalCasters: Int { views.reduce(0) { $0 + $1.casters.count } }
    }

    private struct Candidate {
        let isArea: Bool
        let index: Int
        let score: Double
        let origin: V3
        let right: V3
        let up: V3
        let forward: V3
        let tanX: Float
        let tanY: Float
        let far: Float
        let bias: Float
    }

    private static func spotBasis(_ direction: V3) -> (right: V3, up: V3, forward: V3) {
        let fwd = normalized(direction)
        let helper = abs(fwd.y) < 0.99 ? V3(0, 1, 0) : V3(1, 0, 0)
        let right = normalized(cross(fwd, helper))
        let up = cross(right, fwd)
        return (right, up, fwd)
    }

    /// Select up to 4 shadow-casting local lights deterministically and cull their casters.
    static func plan(_ scene: RenderScene, shadows: Bool) -> Plan {
        let areaCount = min(scene.areaLights.count, AreaLight.maximumActive)
        let pointCount = min(scene.lights.count, 32)
        var areaSlots = [Int](repeating: -1, count: areaCount)
        var pointSlots = [Int](repeating: -1, count: pointCount)
        guard shadows, scene.hasLocalShadowCasters else {
            return Plan(slots: [], views: [], areaSlotByIndex: areaSlots, pointSlotByIndex: pointSlots)
        }
        let eye = scene.camera.position
        var candidates = [Candidate]()
        for i in 0..<areaCount {
            let item = scene.areaLights[i]
            let l = item.light
            guard l.castsRasterShadow, l.isEnabled, l.intensity > 0, l.color.max() > 0 else { continue }
            let far = max(0.05, l.effectiveRasterRange)
            let halfFov: Float
            if let s = l.spread, s < 150 * Float.pi / 180 {
                halfFov = min(s * 0.5 * 1.08, 75 * Float.pi / 180)
            } else {
                halfFov = 70 * Float.pi / 180
            }
            let t = tanf(max(0.01, halfFov))
            let dist = max(0, (item.position - eye).norm - Double(l.boundingRadius))
            let peak = Double(l.emittedRadiance.max()) * Double(max(0.01, l.surfaceArea))
            let score = peak / (1 + dist * dist)
            candidates.append(Candidate(
                isArea: true, index: i, score: score,
                origin: V3(item.position - eye),
                right: item.right, up: item.up, forward: item.forward,
                tanX: t, tanY: t, far: far, bias: l.resolvedShadowBias
            ))
        }
        for i in 0..<pointCount {
            let l = scene.lights[i]
            guard l.castsShadow == true, let cone = l.cone, l.intensity > 0, l.color.max() > 0 else { continue }
            let far = max(0.05, l.radius)
            let halfFov = min(cone.outer * 1.05, 80 * Float.pi / 180)
            let t = tanf(max(0.01, halfFov))
            let (right, up, fwd) = spotBasis(cone.direction)
            let dist = max(0, (l.position - eye).norm - Double(l.radius))
            let score = Double(l.intensity * l.color.max()) / (1 + dist * dist)
            candidates.append(Candidate(
                isArea: false, index: i, score: score,
                origin: V3(l.position - eye),
                right: right, up: up, forward: fwd,
                tanX: t, tanY: t, far: far, bias: defaultPointBias
            ))
        }
        guard !candidates.isEmpty else {
            return Plan(slots: [], views: [], areaSlotByIndex: areaSlots, pointSlotByIndex: pointSlots)
        }
        let chosen: [Candidate]
        if candidates.count <= maximumSlots {
            chosen = candidates
        } else {
            let ranked = candidates.enumerated().sorted { a, b in
                if a.element.score != b.element.score { return a.element.score > b.element.score }
                return a.offset < b.offset
            }.prefix(maximumSlots)
            chosen = ranked.sorted { $0.offset < $1.offset }.map(\.element)
        }
        var slots = [LocalShadowSlot]()
        slots.reserveCapacity(chosen.count)
        var views = [View]()
        views.reserveCapacity(chosen.count)
        let invTile = 2 / Float(tile)
        for c in chosen {
            let near = max(0.002, min(0.05, c.far * 0.01))
            let invSpan = 1 / max(1e-5, c.far - near)
            let slantX = (1 + c.tanX * c.tanX).squareRoot()
            let slantY = (1 + c.tanY * c.tanY).squareRoot()
            let step = max(c.tanX, c.tanY) * invTile
            var casters = [Draw]()
            for draw in scene.allDraws where draw.material.castsShadow && draw.strandColumns == 0 && draw.mesh.indexCount > 0 {
                let rel = draw.offset - c.origin
                let z = dot(rel, c.forward)
                let r = draw.radius
                guard z + r > near && z - r < c.far else { continue }
                guard abs(dot(rel, c.right)) - c.tanX * z <= r * slantX else { continue }
                guard abs(dot(rel, c.up)) - c.tanY * z <= r * slantY else { continue }
                casters.append(scene.shadowCaster(draw, texel: max(0.25, z - r) * step))
            }
            guard !casters.isEmpty else { continue }
            let slotIndex = slots.count
            let tileX: Float = (slotIndex & 1) == 0 ? 0.0 : 0.5
            let tileY: Float = (slotIndex >> 1) == 0 ? 0.0 : 0.5
            let slot = LocalShadowSlot(
                origin: V4(c.origin, near),
                right: V4(c.right, c.tanX),
                up: V4(c.up, c.tanY),
                forward: V4(c.forward, c.far),
                params: V4(tileX, tileY, c.bias, invSpan)
            )
            slots.append(slot)
            if c.isArea { areaSlots[c.index] = slotIndex } else { pointSlots[c.index] = slotIndex }
            views.append(View(slotIndex: slotIndex, slot: slot, casters: casters))
        }
        return Plan(slots: slots, views: views, areaSlotByIndex: areaSlots, pointSlotByIndex: pointSlots)
    }

    static func pointPathShadowMask(_ scene: RenderScene) -> UInt32 {
        var mask: UInt32 = 0
        for (i, light) in scene.lights.prefix(32).enumerated() where light.castsShadow != false {
            mask |= 1 << UInt32(i)
        }
        return mask
    }
}

/// CPU reverse-Z perspective shadow atlas for the software renderer.
/// Allocated lazily only when at least one active spot or directional area light enables `castsShadow`.
struct SoftwareLocalShadowAtlas: Sendable {
    private let tileSize: Int
    private let slots: [LocalShadowSlot]
    private let buffers: [[Float]]
    private let areaSlots: [Int]
    private let pointSlots: [Int]

    init?(_ plan: LocalShadowAtlas.Plan) {
        guard !plan.isEmpty else { return nil }
        let side = LocalShadowAtlas.tile
        tileSize = side
        slots = plan.slots
        areaSlots = plan.areaSlotByIndex
        pointSlots = plan.pointSlotByIndex
        var built = [[Float]](repeating: [], count: plan.slots.count)
        let viewsBySlot = Dictionary(uniqueKeysWithValues: plan.views.map { ($0.slotIndex, $0) })
        let slotCount = plan.slots.count
        nonisolated(unsafe) let storage = UnsafeMutablePointer<[Float]>.allocate(capacity: slotCount)
        storage.initialize(repeating: [], count: slotCount)
        defer { storage.deallocate() }
        let rasterSlot: @Sendable (Int) -> Void = { idx in
            var depth = [Float](repeating: 0, count: side * side)
            if let view = viewsBySlot[idx] {
                Self.rasterize(view, size: side, into: &depth)
            }
            storage.advanced(by: idx).pointee = depth
        }
        #if canImport(Dispatch)
        if slotCount > 1 {
            DispatchQueue.concurrentPerform(iterations: slotCount, execute: rasterSlot)
        } else {
            rasterSlot(0)
        }
        #else
        for idx in 0..<slotCount { rasterSlot(idx) }
        #endif
        for idx in 0..<slotCount {
            built[idx] = storage.advanced(by: idx).pointee
        }
        storage.deinitialize(count: slotCount)
        buffers = built
    }

    func pointSlot(for index: Int) -> Int {
        index >= 0 && index < pointSlots.count ? pointSlots[index] : -1
    }

    func areaSlot(for index: Int) -> Int {
        index >= 0 && index < areaSlots.count ? areaSlots[index] : -1
    }

    func pointVisibility(_ index: Int, at p: V3, normal: V3) -> Float {
        let slot = pointSlot(for: index)
        guard slot >= 0 else { return 1 }
        return visibility(slotIndex: slot, at: p, normal: normal)
    }

    func visibility(slotIndex: Int, at p: V3, normal: V3) -> Float {
        guard slotIndex >= 0 && slotIndex < slots.count else { return 1 }
        let slot = slots[slotIndex]
        let origin = V3(slot.origin.x, slot.origin.y, slot.origin.z)
        let near = slot.origin.w
        let far = slot.forward.w
        let toLight = origin - p
        let dist2 = dot(toLight, toLight)
        guard dist2 > near * near && dist2 < far * far else { return 1 }
        let dist = dist2.squareRoot()
        let lDir = toLight / dist
        let nl = dot(normal, lDir)
        guard nl > 0 else { return 1 }
        let fwd = V3(slot.forward.x, slot.forward.y, slot.forward.z)
        let right = V3(slot.right.x, slot.right.y, slot.right.z)
        let up = V3(slot.up.x, slot.up.y, slot.up.z)
        let tanX = slot.right.w
        let tanY = slot.up.w
        let rawZ = dot(p - origin, fwd)
        let texelWorld = 2 * max(tanX, tanY) * max(near, rawZ) / Float(tileSize)
        let bias = slot.params.z
        let sinTheta = max(0, 1 - nl * nl).squareRoot()
        let normalOffset = max(bias, 1.8 * texelWorld) * sinTheta + bias * 0.5
        let shifted = p + normal * normalOffset + lDir * (bias * 0.5)
        let q = shifted - origin
        let qz = dot(q, fwd)
        guard qz > near && qz < far else { return 1 }
        let ndcX = dot(q, right) / (tanX * qz)
        let ndcY = dot(q, up) / (tanY * qz)
        let edge = max(abs(ndcX), abs(ndcY))
        guard edge < 1 else { return 1 }
        let uvX = ndcX * 0.5 + 0.5
        let uvY = -ndcY * 0.5 + 0.5
        let refZ = near * (far - qz) * slot.params.w / qz
        let sideF = Float(tileSize)
        let baseX = uvX * sideF - 0.5
        let baseY = uvY * sideF - 0.5
        let buf = buffers[slotIndex]
        let s0 = compareBilinear(buf, x: baseX + 0.72, y: baseY + 0.32, refZ: refZ)
        let s1 = compareBilinear(buf, x: baseX - 0.72, y: baseY - 0.32, refZ: refZ)
        let s2 = compareBilinear(buf, x: baseX - 0.32, y: baseY + 0.72, refZ: refZ)
        let s3 = compareBilinear(buf, x: baseX + 0.32, y: baseY - 0.72, refZ: refZ)
        let lit = 0.25 * (s0 + s1 + s2 + s3)
        let fade = softwareSmooth(0.90, 1.0, edge)
        return lit + (1 - lit) * fade
    }

    @inline(__always)
    private func compareBilinear(_ buf: [Float], x: Float, y: Float, refZ: Float) -> Float {
        let maxCoord = Float(tileSize - 1)
        let cx = max(0, min(maxCoord, x))
        let cy = max(0, min(maxCoord, y))
        let x0 = Int(cx.rounded(.down))
        let y0 = Int(cy.rounded(.down))
        let x1 = min(tileSize - 1, x0 + 1)
        let y1 = min(tileSize - 1, y0 + 1)
        let tx = cx - Float(x0)
        let ty = cy - Float(y0)
        let row0 = y0 * tileSize
        let row1 = y1 * tileSize
        let c00: Float = refZ >= buf[row0 + x0] ? 1 : 0
        let c10: Float = refZ >= buf[row0 + x1] ? 1 : 0
        let c01: Float = refZ >= buf[row1 + x0] ? 1 : 0
        let c11: Float = refZ >= buf[row1 + x1] ? 1 : 0
        let top = c00 + (c10 - c00) * tx
        let bot = c01 + (c11 - c01) * tx
        return top + (bot - top) * ty
    }

    private struct ShadowVert {
        var x, y, z: Float
        var uv: V2
    }

    private static func rasterize(_ view: LocalShadowAtlas.View, size: Int, into depth: inout [Float]) {
        let slot = view.slot
        let origin = V3(slot.origin.x, slot.origin.y, slot.origin.z)
        let near = slot.origin.w
        let far = slot.forward.w
        let invSpan = slot.params.w
        let right = V3(slot.right.x, slot.right.y, slot.right.z)
        let up = V3(slot.up.x, slot.up.y, slot.up.z)
        let fwd = V3(slot.forward.x, slot.forward.y, slot.forward.z)
        let invTanX = 1 / max(1e-5, slot.right.w)
        let invTanY = 1 / max(1e-5, slot.up.w)
        let half = Float(size) * 0.5
        let maxIdx = size - 1
        var clipped = [ShadowVert]()
        clipped.reserveCapacity(4)
        for draw in view.casters {
            let mesh = draw.mesh
            let verts = mesh.vertices
            let indices = mesh.indices
            let cutoff = draw.material.alphaCutoff
            let albedo = cutoff > 0 ? draw.material.albedo : nil
            @inline(__always) func toView(_ idx: Int) -> ShadowVert {
                let v = verts[idx]
                let p = draw.transform(v.position) - origin
                return ShadowVert(
                    x: dot(p, right) * invTanX,
                    y: dot(p, up) * invTanY,
                    z: dot(p, fwd),
                    uv: v.uv
                )
            }
            @inline(__always) func outcode(_ v: ShadowVert) -> Int {
                var m = 0
                if v.z < near { m |= 1 }
                if v.z > far { m |= 2 }
                if v.x < -v.z { m |= 4 }
                if v.x > v.z { m |= 8 }
                if v.y < -v.z { m |= 16 }
                if v.y > v.z { m |= 32 }
                return m
            }
            @inline(__always) func drawTri(_ a: ShadowVert, _ b: ShadowVert, _ c: ShadowVert) {
                let invZa = 1 / a.z
                let invZb = 1 / b.z
                let invZc = 1 / c.z
                let ax = (a.x * invZa + 1) * half - 0.5
                let ay = (1 - a.y * invZa) * half - 0.5
                let bx = (b.x * invZb + 1) * half - 0.5
                let by = (1 - b.y * invZb) * half - 0.5
                let cx = (c.x * invZc + 1) * half - 0.5
                let cy = (1 - c.y * invZc) * half - 0.5
                let area = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
                guard abs(area) > 1e-6 else { return }
                let minX: Float = max(0, min(ax, min(bx, cx)).rounded(.down))
                let maxX: Float = min(Float(maxIdx), max(ax, max(bx, cx)).rounded(.up))
                let minY: Float = max(0, min(ay, min(by, cy)).rounded(.down))
                let maxY: Float = min(Float(maxIdx), max(ay, max(by, cy)).rounded(.up))
                guard minX.isFinite && maxX.isFinite && minY.isFinite && maxY.isFinite,
                      minX <= maxX && minY <= maxY else { return }
                let x0 = Int(minX)
                let x1 = Int(maxX)
                let y0 = Int(minY)
                let y1 = Int(maxY)
                let invArea = 1 / area
                let za = near * (far - a.z) * invSpan * invZa
                let zb = near * (far - b.z) * invSpan * invZb
                let zc = near * (far - c.z) * invSpan * invZc
                for py: Int in y0...y1 {
                    let fy = Float(py)
                    let row: Int = py * size
                    for px: Int in x0...x1 {
                        let fx = Float(px)
                        let w0 = ((bx - fx) * (cy - fy) - (by - fy) * (cx - fx)) * invArea
                        let w1 = ((cx - fx) * (ay - fy) - (cy - fy) * (ax - fx)) * invArea
                        let w2 = 1 - w0 - w1
                        guard w0 >= 0 && w1 >= 0 && w2 >= 0 else { continue }
                        let z = w0 * za + w1 * zb + w2 * zc
                        let idx: Int = row + px
                        guard z >= 0 && z <= 1 && z > depth[idx] else { continue }
                        if let albedo {
                            let invW = w0 * invZa + w1 * invZb + w2 * invZc
                            let uv = (a.uv * (w0 * invZa) + b.uv * (w1 * invZb) + c.uv * (w2 * invZc)) / max(1e-12, invW)
                            if albedo.sample(uv, lod: 0).w < cutoff { continue }
                        }
                        depth[idx] = z
                    }
                }
            }
            for i in stride(from: 0, to: indices.count, by: 3) {
                let a = toView(Int(indices[i]))
                let b = toView(Int(indices[i + 1]))
                let c = toView(Int(indices[i + 2]))
                let ma = outcode(a), mb = outcode(b), mc = outcode(c)
                if (ma & mb & mc) != 0 { continue }
                if ((ma | mb | mc) & 1) == 0 {
                    drawTri(a, b, c)
                    continue
                }
                clipped.removeAll(keepingCapacity: true)
                let poly = (a, b, c)
                var prev = poly.2
                var prevD = prev.z - near
                for curr in [poly.0, poly.1, poly.2] {
                    let currD = curr.z - near
                    if (prevD < 0 && currD > 0) || (currD < 0 && prevD > 0) {
                        let t = prevD / (prevD - currD)
                        clipped.append(ShadowVert(
                            x: prev.x + (curr.x - prev.x) * t,
                            y: prev.y + (curr.y - prev.y) * t,
                            z: near,
                            uv: prev.uv + (curr.uv - prev.uv) * t
                        ))
                    }
                    if currD >= 0 { clipped.append(curr) }
                    prev = curr
                    prevD = currD
                }
                if clipped.count >= 3 {
                    for k in 2..<clipped.count {
                        drawTri(clipped[0], clipped[k - 1], clipped[k])
                    }
                }
            }
        }
    }
}

#if canImport(MetalKit)
/// Per-view Metal packaging for analytic area lights and the optional 2x2 local shadow atlas.
struct MetalAreaLights {
    let uniforms: AreaLightUniforms
    let views: [LocalShadowAtlas.View]
    let hasAreaLights: Bool
    var castsShadows: Bool { !views.isEmpty }
    /// `true` when neither area lights, local shadows, nor light linking are active, allowing the legacy shader path.
    var isEmpty: Bool { !hasAreaLights && !castsShadows }

    init(_ scene: RenderScene, shadows: Bool) {
        let activeAreas = !scene.areaLights.isEmpty
        let hasShadows = shadows && scene.hasLocalShadowCasters
        let hasLinks = scene.hasLightLinking
        if !activeAreas && !hasShadows && !hasLinks {
            uniforms = .empty
            views = []
            hasAreaLights = false
            return
        }
        let plan = LocalShadowAtlas.plan(scene, shadows: shadows)
        let eye = scene.camera.position
        let packed = scene.areaLights.prefix(AreaLight.maximumActive).enumerated().map { i, item in
            PackedAreaLight(item, eye: eye, shadowSlot: i < plan.areaSlotByIndex.count ? plan.areaSlotByIndex[i] : -1,
                            forRaster: true)
        }
        uniforms = AreaLightUniforms(
            areaLights: packed,
            shadowSlots: plan.slots,
            pointShadowSlots: plan.pointSlotByIndex,
            pointPathShadowMask: LocalShadowAtlas.pointPathShadowMask(scene),
            pointLinkBits: scene.pointLightLinkBits,
            areaLinkBits: scene.areaLightLinkBits
        )
        views = plan.views
        hasAreaLights = !packed.isEmpty || !plan.slots.isEmpty || hasLinks
    }

    static func atlas(device: any MTLDevice) throws -> any MTLTexture {
        try metalTarget(.depth32Float, width: LocalShadowAtlas.size, height: LocalShadowAtlas.size,
                        device: device, usage: .shaderRead)
    }

    static func viewport(_ view: LocalShadowAtlas.View) -> MTLViewport {
        let tile = LocalShadowAtlas.tile
        let ox = (view.slotIndex & 1) * tile
        let oy = (view.slotIndex >> 1) * tile
        return MTLViewport(originX: Double(ox), originY: Double(oy),
                           width: Double(tile), height: Double(tile), znear: 0, zfar: 1)
    }

    static func scissor(_ view: LocalShadowAtlas.View) -> MTLScissorRect {
        let tile = LocalShadowAtlas.tile
        let ox = (view.slotIndex & 1) * tile
        let oy = (view.slotIndex >> 1) * tile
        return MTLScissorRect(x: ox, y: oy, width: tile, height: tile)
    }
}
#endif
