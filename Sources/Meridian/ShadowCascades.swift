import Foundation

/// One orthographic directional shadow cascade in camera-relative world space,
/// before texel snapping.
struct ShadowCascade: Equatable, Sendable {
    /// Camera-relative center, or nil to center ahead of the camera along `forward`.
    let center: V3?
    let halfWidth: Float
    let halfDepth: Float

    /// Camera-relative center before snapping to the world texel grid.
    func focus(camera: Camera, explicitRadius: Float?) -> V3 {
        if let center { return center }
        if let explicitRadius, explicitRadius == halfWidth {
            return camera.forward * (camera.lens?.focusDistance ?? halfWidth * 0.57)
        }
        return camera.forward * (halfWidth * 0.57)
    }
}

/// Shared directional shadow cascade layout used by Software, classic Metal,
/// and Metal 4.1 rasterizers. `z` points toward the sun.
struct ShadowCascadeLayout: Equatable, Sendable {
    let x, y, z: V3
    let near: ShadowCascade
    let far: ShadowCascade?
}

/// Per-draw cache for `RenderScene.shadowCascades(aspect:cache:)`.
///
/// Reuses oriented bounds, light-space extents, clipped frustum bounds, and
/// deferred near-depth refinements for unchanged immutable draws so steady-state
/// frames with a few moving draws skip redundant work while returning the exact
/// same layout bits as a fresh computation. Unused entries are dropped every
/// call so replaced meshes release immediately.
final class ShadowCascadeCache {
    fileprivate struct SunKey: Equatable {
        let x, y, z: UInt32
        init(_ v: V3) { x = v.x.bitPattern; y = v.y.bitPattern; z = v.z.bitPattern }
    }

    fileprivate struct FrustumKey: Equatable {
        let fx, fy, fz, rx, ry, rz, ux, uy, uz: UInt32
        let fovY, near, far, aspect: UInt32
        let sun: SunKey

        init(camera: Camera, aspect: Float, sun: SunKey) {
            let f = camera.forward, r = camera.right, u = camera.up
            fx = f.x.bitPattern; fy = f.y.bitPattern; fz = f.z.bitPattern
            rx = r.x.bitPattern; ry = r.y.bitPattern; rz = r.z.bitPattern
            ux = u.x.bitPattern; uy = u.y.bitPattern; uz = u.z.bitPattern
            fovY = (camera.orthographicHeight.map { -$0 } ?? camera.fovY).bitPattern; near = camera.near.bitPattern
            far = camera.far.bitPattern; self.aspect = aspect.bitPattern
            self.sun = sun
        }
    }

    fileprivate struct ViewKey: Equatable {
        let frustum: FrustumKey
        let shadowRadius: UInt32?
        let cx, cy, cz: UInt32?
        let farRadius: UInt32?
        let focusDistance: UInt32?

        init(scene: RenderScene, frustum: FrustumKey) {
            self.frustum = frustum
            shadowRadius = scene.shadowRadius?.bitPattern
            cx = scene.shadowCenter?.x.bitPattern
            cy = scene.shadowCenter?.y.bitPattern
            cz = scene.shadowCenter?.z.bitPattern
            farRadius = scene.effects?.farShadowRadius?.bitPattern
            focusDistance = scene.camera.lens?.focusDistance?.bitPattern
        }
    }

    fileprivate struct Entry {
        var mesh: Mesh
        var ox, oy, oz, sx, sy, sz, yaw: UInt32
        var flags: UInt8
        var obb: DrawOBB
        var lx0, lx1, ly0, ly1, lz0, lz1: Float
        var lightGen: UInt64 = 0
        var fullGen: UInt64 = 0
        var fullRelation: ViewFrustum.Relation = .outside
        var fullContributed = false
        var eyeInside = false
        var estNear: Float = 0
        var fMin: Float = 0, fMax: Float = 0
        var fullBounds = ShadowBounds()
        var fullClippedZMin: Float = .infinity
        var fullZMax: Float = -.infinity
        var refinedGen: UInt64 = 0
        var refinedValue: Float = .infinity
        var refinedLimit: Float = -.infinity
        var nearGen: UInt64 = 0
        var nearBounds = ShadowBounds()
        var nearContributed = false
        var farGen: UInt64 = 0
        var farBounds = ShadowBounds()
        var farContributed = false

        static let bitCasts: UInt8 = 1 << 0
        static let bitReceiver: UInt8 = 1 << 1
        static let bitTerrain: UInt8 = 1 << 2
        static let bitSimpleBox: UInt8 = 1 << 3
        static let bitHasIndices: UInt8 = 1 << 4
        static let bitHasOBB: UInt8 = 1 << 5

        @inline(__always) var castsShadow: Bool { flags & Self.bitCasts != 0 }
        @inline(__always) var isReceiver: Bool { flags & Self.bitReceiver != 0 }
        @inline(__always) var isTerrain: Bool { flags & Self.bitTerrain != 0 }
        @inline(__always) var simpleBox: Bool { flags & Self.bitSimpleBox != 0 }
        @inline(__always) var hasIndices: Bool { flags & Self.bitHasIndices != 0 }
        @inline(__always) var hasOBB: Bool { flags & Self.bitHasOBB != 0 }

        @inline(__always)
        static func drawFlags(_ draw: Draw) -> UInt8 {
            let kind = draw.material.kind
            var f: UInt8 = 0
            if kind.castsShadow { f |= bitCasts }
            if kind != .rain && kind != .whitewater { f |= bitReceiver }
            if kind == .terrain { f |= bitTerrain }
            if draw.mesh.indexCount <= 36 { f |= bitSimpleBox }
            if draw.mesh.indexCount > 0 { f |= bitHasIndices }
            return f
        }

        @inline(__always)
        func matches(_ draw: Draw, baseFlags: UInt8) -> Bool {
            !draw.mesh.isLive
                && mesh === draw.mesh
                && (flags & ~Self.bitHasOBB) == baseFlags
                && ox == draw.offset.x.bitPattern
                && oy == draw.offset.y.bitPattern
                && oz == draw.offset.z.bitPattern
                && sx == draw.scale.x.bitPattern
                && sy == draw.scale.y.bitPattern
                && sz == draw.scale.z.bitPattern
                && yaw == draw.yaw.bitPattern
        }

        init(_ draw: Draw, baseFlags: UInt8) {
            mesh = draw.mesh
            ox = draw.offset.x.bitPattern
            oy = draw.offset.y.bitPattern
            oz = draw.offset.z.bitPattern
            sx = draw.scale.x.bitPattern
            sy = draw.scale.y.bitPattern
            sz = draw.scale.z.bitPattern
            yaw = draw.yaw.bitPattern
            if baseFlags & Self.bitHasIndices != 0, baseFlags & (Self.bitCasts | Self.bitReceiver) != 0,
               let computed = DrawOBB(draw) {
                flags = baseFlags | Self.bitHasOBB
                obb = computed
            } else {
                flags = baseFlags
                obb = .empty
            }
            lx0 = 0; lx1 = 0; ly0 = 0; ly1 = 0; lz0 = 0; lz1 = 0
        }
    }

    fileprivate var sunKey: SunKey?
    fileprivate var frustumKey: FrustumKey?
    fileprivate var viewKey: ViewKey?
    fileprivate var sunGen: UInt64 = 0
    fileprivate var fullGen: UInt64 = 0
    fileprivate var nearGen: UInt64 = 0
    fileprivate var farGen: UInt64 = 0
    fileprivate var nearZNear: UInt32 = 0, nearZFar: UInt32 = 0
    fileprivate var farZNear: UInt32 = 0, farZFar: UInt32 = 0
    fileprivate var lastLayout: ShadowCascadeLayout?
    fileprivate var entries: [Entry] = []
    fileprivate var pending: [(index: Int, estNear: Float)] = []
    fileprivate var entriesValidForDraws = false

    func clear() {
        entries.removeAll(keepingCapacity: false)
        pending.removeAll(keepingCapacity: false)
        lastLayout = nil
        viewKey = nil
        frustumKey = nil
        sunKey = nil
        entriesValidForDraws = false
    }

    @inline(__always)
    func obb(at index: Int) -> DrawOBB? {
        guard entriesValidForDraws, index < entries.count, entries[index].hasOBB else { return nil }
        return entries[index].obb
    }
}

extension RenderScene {
    /// Decide the near and optional far sun shadow cascades for this view.
    /// Explicit `shadowRadius` and `effects.farShadowRadius` values are kept as
    /// authored. When `shadowRadius` is nil, cascades are computed from pure
    /// dimensionless ratios so the same scene produces the same layout at any scale.
    func shadowCascades(aspect: Float) -> ShadowCascadeLayout {
        shadowCascades(aspect: aspect, cache: nil)
    }

    func shadowCascades(aspect: Float, cache: ShadowCascadeCache?) -> ShadowCascadeLayout {
        let sun = normalized(sunDirection)
        let x = normalized(cross(abs(sun.y) < 0.99 ? V3(0, 1, 0) : V3(0, 0, 1), sun))
        let y = cross(sun, x)
        let safeAspect = aspect.isFinite && aspect > 0 ? aspect : 1
        let explicitFar = effects?.farShadowRadius

        func explicitFarCascade(nearHalfWidth: Float) -> ShadowCascade? {
            guard let distance = explicitFar, distance > nearHalfWidth else { return nil }
            return ShadowCascade(center: nil, halfWidth: distance, halfDepth: max(24, distance * 3))
        }

        if let explicit = shadowRadius, let shadowCenter {
            cache?.clear()
            let near = ShadowCascade(center: shadowCenter, halfWidth: explicit, halfDepth: max(explicit * 3, 2))
            return ShadowCascadeLayout(x: x, y: y, z: sun, near: near, far: explicitFarCascade(nearHalfWidth: explicit))
        }

        let state = cache ?? ShadowCascadeCache()
        let draws = allDraws
        let count = draws.count
        let sunKey = ShadowCascadeCache.SunKey(sunDirection)
        let frustumKey = ShadowCascadeCache.FrustumKey(camera: camera, aspect: safeAspect, sun: sunKey)
        let viewKey = ShadowCascadeCache.ViewKey(scene: self, frustum: frustumKey)
        let sameView = state.viewKey == viewKey
        let sameFrustum = state.frustumKey == frustumKey
        let sameSun = state.sunKey == sunKey

        if !sameSun {
            state.sunGen &+= 1
            if state.sunGen == 0 { state.sunGen = 1 }
            state.sunKey = sunKey
        }
        if !sameFrustum {
            state.fullGen &+= 1
            if state.fullGen == 0 { state.fullGen = 1 }
            state.nearGen &+= 1
            if state.nearGen == 0 { state.nearGen = 1 }
            state.farGen &+= 1
            if state.farGen == 0 { state.farGen = 1 }
            state.nearZNear = 0; state.nearZFar = 0
            state.farZNear = 0; state.farZFar = 0
            state.frustumKey = frustumKey
        }

        let existingCount = state.entries.count
        var allMatched = sameView && state.lastLayout != nil && existingCount == count
        if existingCount < count {
            state.entries.reserveCapacity(count)
        }

        let sunGen = state.sunGen
        for i in 0..<count {
            let draw = draws[i]
            let baseFlags = ShadowCascadeCache.Entry.drawFlags(draw)
            if i < existingCount {
                if state.entries[i].matches(draw, baseFlags: baseFlags) {
                    if !sameSun && state.entries[i].hasOBB {
                        let obb = state.entries[i].obb
                        let (x0, x1) = obb.range(along: x)
                        let (y0, y1) = obb.range(along: y)
                        let (z0, z1) = obb.range(along: sun)
                        state.entries[i].lx0 = x0; state.entries[i].lx1 = x1
                        state.entries[i].ly0 = y0; state.entries[i].ly1 = y1
                        state.entries[i].lz0 = z0; state.entries[i].lz1 = z1
                        state.entries[i].lightGen = sunGen
                    }
                    continue
                }
                allMatched = false
                var entry = ShadowCascadeCache.Entry(draw, baseFlags: baseFlags)
                if entry.hasOBB {
                    let (x0, x1) = entry.obb.range(along: x)
                    let (y0, y1) = entry.obb.range(along: y)
                    let (z0, z1) = entry.obb.range(along: sun)
                    entry.lx0 = x0; entry.lx1 = x1
                    entry.ly0 = y0; entry.ly1 = y1
                    entry.lz0 = z0; entry.lz1 = z1
                    entry.lightGen = sunGen
                }
                state.entries[i] = entry
            } else {
                allMatched = false
                var entry = ShadowCascadeCache.Entry(draw, baseFlags: baseFlags)
                if entry.hasOBB {
                    let (x0, x1) = entry.obb.range(along: x)
                    let (y0, y1) = entry.obb.range(along: y)
                    let (z0, z1) = entry.obb.range(along: sun)
                    entry.lx0 = x0; entry.lx1 = x1
                    entry.ly0 = y0; entry.ly1 = y1
                    entry.lz0 = z0; entry.lz1 = z1
                    entry.lightGen = sunGen
                }
                state.entries.append(entry)
            }
        }
        if existingCount > count {
            // Drop trailing entries immediately so replaced meshes are not retained.
            state.entries.removeLast(existingCount - count)
            allMatched = false
        }
        state.entriesValidForDraws = true
        state.viewKey = viewKey

        if allMatched, let cached = state.lastLayout {
            return cached
        }

        let layout: ShadowCascadeLayout
        let all = fittedCasterBounds(entries: state.entries, x: x, y: y, z: sun)

        if let explicit = shadowRadius {
            let halfDepth = max(24, explicit * 3)
            var center = shadowCenter
            if center == nil, let all, all.halfWidth <= explicit, camera.lens?.focusDistance == nil {
                let ahead = camera.forward * (explicit * 0.57)
                let raw = all.halfWidth / 1.3
                let outside = abs(dot(all.center - ahead, x)) + raw > explicit * 0.85
                    || abs(dot(all.center - ahead, y)) + raw > explicit * 0.85
                if outside { center = all.center }
            }
            let near = ShadowCascade(center: center, halfWidth: explicit, halfDepth: halfDepth)
            layout = ShadowCascadeLayout(x: x, y: y, z: sun, near: near, far: explicitFarCascade(nearHalfWidth: explicit))
        } else if let all {
            if let shadowCenter {
                let near = ShadowCascade(center: shadowCenter, halfWidth: all.halfWidth, halfDepth: all.halfDepth)
                layout = ShadowCascadeLayout(x: x, y: y, z: sun, near: near, far: explicitFarCascade(nearHalfWidth: near.halfWidth))
            } else {
                let allCascade = ShadowCascade(center: all.center, halfWidth: all.halfWidth, halfDepth: all.halfDepth)
                layout = withUnsafeTemporaryAllocation(of: V3.self, capacity: 32) { storage in
                    var poly = PolyScratch(a: storage.baseAddress!, b: storage.baseAddress! + 16, capacity: 16)
                    let full = fullReceiverBounds(state: state, aspect: safeAspect, x: x, y: y, z: sun, poly: &poly)
                    guard !full.bounds.isEmpty, full.zMin.isFinite, full.zMax.isFinite, full.zMax > 0 else {
                        return ShadowCascadeLayout(x: x, y: y, z: sun, near: allCascade, far: explicitFarCascade(nearHalfWidth: all.halfWidth))
                    }

                    let zMin = max(camera.near, full.zMin)
                    let zMax = max(zMin, full.zMax)
                    let visRawHalf = max(full.bounds.maxX - full.bounds.minX, full.bounds.maxY - full.bounds.minY) * 0.5
                    let visHalfWidth = max(1e-6, visRawHalf * 1.3)

                    // When the whole bounded scene fits cleanly within the camera's visible
                    // depth range, anchor a single cascade to the scene bounds so camera
                    // translation and rotation never change the shadow texel size.
                    if camera.isOrthographic || (zMax <= zMin * 16 && all.halfWidth <= visHalfWidth * 2.5) {
                        return ShadowCascadeLayout(x: x, y: y, z: sun, near: allCascade, far: explicitFarCascade(nearHalfWidth: all.halfWidth))
                    }

                    let tanY = tanf(camera.fovY * 0.5)
                    let nearRatio = min(Float(20), max(Float(4), 24 * tanY))
                    let zSplit = min(zMax, zMin * nearRatio)

                    let nearBounds: ShadowBounds
                    if zSplit >= zMax * 0.999 {
                        nearBounds = full.bounds
                    } else {
                        let slice = sliceReceiverBounds(state: state, isFar: false, aspect: safeAspect,
                                                        zNear: zMin, zFar: zSplit, x: x, y: y, z: sun, poly: &poly)
                        nearBounds = slice.isEmpty ? full.bounds : slice
                    }

                    guard let near = fitCascade(to: nearBounds, entries: state.entries, x: x, y: y, z: sun, poly: &poly) else {
                        return ShadowCascadeLayout(x: x, y: y, z: sun, near: allCascade, far: explicitFarCascade(nearHalfWidth: all.halfWidth))
                    }

                    if explicitFar != nil {
                        return ShadowCascadeLayout(x: x, y: y, z: sun, near: near, far: explicitFarCascade(nearHalfWidth: near.halfWidth))
                    }

                    var far: ShadowCascade?
                    if zMax > zSplit * 1.05 {
                        let zFar = min(zMax, zSplit * 12)
                        let farSlice = zFar >= zMax * 0.999
                            ? full.bounds
                            : sliceReceiverBounds(state: state, isFar: true, aspect: safeAspect,
                                                  zNear: zMin, zFar: zFar, x: x, y: y, z: sun, poly: &poly)
                        if !farSlice.isEmpty,
                           let candidate = fitCascade(to: farSlice, entries: state.entries, x: x, y: y, z: sun, poly: &poly),
                           candidate.halfWidth > near.halfWidth * 1.15 {
                            far = candidate
                        }
                    }

                    return ShadowCascadeLayout(x: x, y: y, z: sun, near: near, far: far)
                }
            }
        } else {
            let near = ShadowCascade(center: shadowCenter, halfWidth: 60, halfDepth: 180)
            layout = ShadowCascadeLayout(x: x, y: y, z: sun, near: near, far: explicitFarCascade(nearHalfWidth: near.halfWidth))
        }

        state.lastLayout = layout
        return layout
    }

    /// Near-cascade layout for a caller-supplied light basis. Preserved for
    /// unit tests that query the near volume directly without an aspect ratio.
    func nearShadow(defaultRadius: Float, x: V3, y: V3, z: V3) -> (center: V3?, halfWidth: Float, halfDepth: Float) {
        let layout = shadowCascades(aspect: 1)
        return (layout.near.center, layout.near.halfWidth, layout.near.halfDepth)
    }

    private func fittedCasterBounds(entries: [ShadowCascadeCache.Entry], x: V3, y: V3, z: V3) -> (center: V3, halfWidth: Float, halfDepth: Float)? {
        var bounds = ShadowBounds()
        for entry in entries where entry.castsShadow && entry.hasOBB {
            bounds.minX = min(bounds.minX, entry.lx0); bounds.maxX = max(bounds.maxX, entry.lx1)
            bounds.minY = min(bounds.minY, entry.ly0); bounds.maxY = max(bounds.maxY, entry.ly1)
            bounds.minZ = min(bounds.minZ, entry.lz0); bounds.maxZ = max(bounds.maxZ, entry.lz1)
        }
        guard !bounds.isEmpty else { return nil }
        let rawHalf = max(bounds.maxX - bounds.minX, bounds.maxY - bounds.minY) * 0.5
        // Leave a 30% margin so casters stay inside Metal's 0.82 fade boundary.
        let halfWidth = max(1e-6, rawHalf * 1.3)
        let halfDepth = max(halfWidth * 3, (bounds.maxZ - bounds.minZ) * 0.65)
        guard halfWidth.isFinite, halfDepth.isFinite else { return nil }
        let center = x * ((bounds.minX + bounds.maxX) * 0.5)
            + y * ((bounds.minY + bounds.maxY) * 0.5)
            + z * ((bounds.minZ + bounds.maxZ) * 0.5)
        return (center, halfWidth, halfDepth)
    }

    private func fullReceiverBounds(
        state: ShadowCascadeCache, aspect: Float, x: V3, y: V3, z: V3, poly: inout PolyScratch
    ) -> (bounds: ShadowBounds, zMin: Float, zMax: Float) {
        let zNear = camera.near, zFar = camera.far
        let frustum = ViewFrustum(camera: camera, aspect: aspect, zNear: zNear, zFar: zFar)
        let forward = camera.forward
        let fullGen = state.fullGen
        var bounds = ShadowBounds()
        var zMin = Float.infinity
        var zMax = -Float.infinity
        state.pending.removeAll(keepingCapacity: true)

        let count = state.entries.count
        for i in 0..<count {
            guard state.entries[i].isReceiver && state.entries[i].hasOBB else { continue }
            if state.entries[i].fullGen != fullGen {
                let obb = state.entries[i].obb
                let relation = frustum.classify(obb)
                state.entries[i].fullGen = fullGen
                state.entries[i].fullRelation = relation
                state.entries[i].refinedGen = 0
                if relation == .outside {
                    state.entries[i].fullContributed = false
                } else if relation == .inside {
                    let (dMin, dMax) = obb.range(along: forward)
                    state.entries[i].fMin = dMin
                    state.entries[i].fMax = dMax
                    state.entries[i].fullContributed = true
                } else {
                    let eyeInside = obb.contains(.zero)
                    let (rawMin, rawMax) = obb.range(along: forward)
                    let estNear = max(zNear, rawMin)
                    // For a thick or wide draw spanning much further than its nearest point
                    // (such as a 400 m floor slab viewed from a few cm), clip only its
                    // camera-facing box faces so the buried underside does not stretch the slice.
                    let frontOnly = !eyeInside && (state.entries[i].isTerrain || obb.half.max() > estNear * 4 || rawMax > estNear * 6)
                    var localBounds = ShadowBounds()
                    var localZMin = Float.infinity
                    var localZMax = -Float.infinity
                    var contributed = false

                    obb.forEachFace(frontOnly: frontOnly) { quad in
                        poly.set(quad.0, quad.1, quad.2, quad.3)
                        frustum.clip(&poly)
                        guard poly.count > 0 else { return }
                        contributed = true
                        for k in 0..<poly.count {
                            let p = poly.a[k]
                            localBounds.include(p, x: x, y: y, z: z)
                            let d = dot(p, forward)
                            localZMin = min(localZMin, max(zNear, d))
                            localZMax = max(localZMax, min(zFar, d))
                        }
                    }

                    if !frontOnly || eyeInside {
                        frustum.forEachCorner { corner in
                            guard obb.contains(corner) else { return }
                            localBounds.include(corner, x: x, y: y, z: z)
                            let d = dot(corner, forward)
                            localZMin = min(localZMin, max(zNear, d))
                            localZMax = max(localZMax, min(zFar, d))
                            contributed = true
                        }
                    }

                    state.entries[i].eyeInside = eyeInside
                    state.entries[i].fMin = rawMin
                    state.entries[i].fMax = rawMax
                    state.entries[i].estNear = estNear
                    state.entries[i].fullBounds = localBounds
                    state.entries[i].fullClippedZMin = localZMin
                    state.entries[i].fullZMax = localZMax
                    state.entries[i].fullContributed = contributed
                }
            }

            let relation = state.entries[i].fullRelation
            if relation == .outside { continue }
            if relation == .inside {
                bounds.minX = min(bounds.minX, state.entries[i].lx0); bounds.maxX = max(bounds.maxX, state.entries[i].lx1)
                bounds.minY = min(bounds.minY, state.entries[i].ly0); bounds.maxY = max(bounds.maxY, state.entries[i].ly1)
                bounds.minZ = min(bounds.minZ, state.entries[i].lz0); bounds.maxZ = max(bounds.maxZ, state.entries[i].lz1)
                zMin = min(zMin, max(zNear, state.entries[i].fMin))
                zMax = max(zMax, min(zFar, state.entries[i].fMax))
                continue
            }

            let estNear = state.entries[i].estNear
            let eyeInside = state.entries[i].eyeInside
            let simpleBox = state.entries[i].simpleBox && !eyeInside
            // Merged or non-box meshes (such as a 48 m scenery tile wrapping a clearing
            // of trees around the camera) have empty OBB space near the eye; defer their
            // minimum-depth refinement until all simple/contained draws tighten zMin.
            let refineDraw = eyeInside || (!simpleBox && estNear < zMin)
            if state.entries[i].fullContributed {
                bounds.include(state.entries[i].fullBounds)
                if !refineDraw {
                    zMin = min(zMin, state.entries[i].fullClippedZMin)
                }
                zMax = max(zMax, state.entries[i].fullZMax)
                if refineDraw && estNear < zMin {
                    state.pending.append((i, estNear))
                }
            }
        }

        if !state.pending.isEmpty {
            state.pending.sort { a, b in a.estNear != b.estNear ? a.estNear < b.estNear : a.index < b.index }
            for item in state.pending {
                if item.estNear >= zMin { break }
                let idx = item.index
                let refined: Float?
                if state.entries[idx].refinedGen == fullGen,
                   state.entries[idx].refinedValue < zMin || state.entries[idx].refinedLimit >= zMin {
                    let cached = state.entries[idx].refinedValue
                    refined = cached < zMin ? cached : nil
                } else {
                    let draw = allDraws[idx]
                    if draw.mesh.indexCount <= 2048 {
                        refined = closestTriangleDepth(draw: draw, frustum: frustum, forward: forward,
                                                       zNear: zNear, zLimit: zMin, poly: &poly)
                    } else {
                        refined = closestVertexDepth(draw: draw, frustum: frustum, forward: forward,
                                                     zNear: zNear, zLimit: zMin)
                    }
                    state.entries[idx].refinedGen = fullGen
                    state.entries[idx].refinedValue = refined ?? .infinity
                    state.entries[idx].refinedLimit = zMin
                }
                if let refined {
                    zMin = min(zMin, max(zNear, refined))
                }
            }
        }

        if zMin.isInfinite && !bounds.isEmpty { zMin = zNear }
        return (bounds, zMin, zMax)
    }

    private func sliceReceiverBounds(
        state: ShadowCascadeCache, isFar: Bool, aspect: Float, zNear: Float, zFar: Float,
        x: V3, y: V3, z: V3, poly: inout PolyScratch
    ) -> ShadowBounds {
        let nearBits = zNear.bitPattern, farBits = zFar.bitPattern
        let targetGen: UInt64
        if isFar {
            if state.farZNear != nearBits || state.farZFar != farBits {
                state.farGen &+= 1
                if state.farGen == 0 { state.farGen = 1 }
                state.farZNear = nearBits
                state.farZFar = farBits
            }
            targetGen = state.farGen
        } else {
            if state.nearZNear != nearBits || state.nearZFar != farBits {
                state.nearGen &+= 1
                if state.nearGen == 0 { state.nearGen = 1 }
                state.nearZNear = nearBits
                state.nearZFar = farBits
            }
            targetGen = state.nearGen
        }

        let frustum = ViewFrustum(camera: camera, aspect: aspect, zNear: zNear, zFar: zFar)
        var bounds = ShadowBounds()
        let count = state.entries.count
        for i in 0..<count {
            guard state.entries[i].isReceiver && state.entries[i].hasOBB else { continue }
            // The slice interval lies inside [camera.near, camera.far], so anything
            // outside the full frustum is outside the slice as well.
            if state.entries[i].fullRelation == .outside { continue }

            let cachedGen = isFar ? state.entries[i].farGen : state.entries[i].nearGen
            if cachedGen != targetGen {
                let obb = state.entries[i].obb
                let relation = frustum.classify(obb)
                var localBounds = ShadowBounds()
                var contributed = false
                if relation == .inside {
                    localBounds.minX = state.entries[i].lx0; localBounds.maxX = state.entries[i].lx1
                    localBounds.minY = state.entries[i].ly0; localBounds.maxY = state.entries[i].ly1
                    localBounds.minZ = state.entries[i].lz0; localBounds.maxZ = state.entries[i].lz1
                    contributed = true
                } else if relation == .intersecting {
                    let eyeInside = obb.contains(.zero)
                    let rawMin = state.entries[i].fMin
                    let rawMax = state.entries[i].fMax
                    let estNear = max(zNear, rawMin)
                    let frontOnly = !eyeInside && (state.entries[i].isTerrain || obb.half.max() > estNear * 4 || rawMax > estNear * 6)
                    obb.forEachFace(frontOnly: frontOnly) { quad in
                        poly.set(quad.0, quad.1, quad.2, quad.3)
                        frustum.clip(&poly)
                        guard poly.count > 0 else { return }
                        contributed = true
                        for k in 0..<poly.count {
                            localBounds.include(poly.a[k], x: x, y: y, z: z)
                        }
                    }
                    if !frontOnly || eyeInside {
                        frustum.forEachCorner { corner in
                            guard obb.contains(corner) else { return }
                            localBounds.include(corner, x: x, y: y, z: z)
                            contributed = true
                        }
                    }
                }
                if isFar {
                    state.entries[i].farGen = targetGen
                    state.entries[i].farBounds = localBounds
                    state.entries[i].farContributed = contributed
                } else {
                    state.entries[i].nearGen = targetGen
                    state.entries[i].nearBounds = localBounds
                    state.entries[i].nearContributed = contributed
                }
            }

            if isFar {
                if state.entries[i].farContributed { bounds.include(state.entries[i].farBounds) }
            } else {
                if state.entries[i].nearContributed { bounds.include(state.entries[i].nearBounds) }
            }
        }
        return bounds
    }

    private func closestTriangleDepth(
        draw: Draw, frustum: ViewFrustum, forward: V3, zNear: Float, zLimit: Float,
        poly: inout PolyScratch
    ) -> Float? {
        let vertices = draw.mesh.vertices
        let indices = draw.mesh.indices
        let n2 = V3(frustum.planes.2.x, frustum.planes.2.y, frustum.planes.2.z)
        let n3 = V3(frustum.planes.3.x, frustum.planes.3.y, frustum.planes.3.z)
        let n4 = V3(frustum.planes.4.x, frustum.planes.4.y, frustum.planes.4.z)
        let n5 = V3(frustum.planes.5.x, frustum.planes.5.y, frustum.planes.5.z)
        var best = zLimit
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = draw.transform(vertices[Int(indices[i])].position)
            let b = draw.transform(vertices[Int(indices[i + 1])].position)
            let c = draw.transform(vertices[Int(indices[i + 2])].position)
            let da = dot(a, forward), db = dot(b, forward), dc = dot(c, forward)
            if min(da, db, dc) >= best || max(da, db, dc) < zNear { continue }
            if dot(a, n2) < 0 && dot(b, n2) < 0 && dot(c, n2) < 0 { continue }
            if dot(a, n3) < 0 && dot(b, n3) < 0 && dot(c, n3) < 0 { continue }
            if dot(a, n4) < 0 && dot(b, n4) < 0 && dot(c, n4) < 0 { continue }
            if dot(a, n5) < 0 && dot(b, n5) < 0 && dot(c, n5) < 0 { continue }
            poly.set(a, b, c)
            frustum.clip(&poly)
            for k in 0..<poly.count {
                let d = dot(poly.a[k], forward)
                if d < best { best = d }
            }
        }
        return best < zLimit ? best : nil
    }

    private func closestVertexDepth(
        draw: Draw, frustum: ViewFrustum, forward: V3, zNear: Float, zLimit: Float
    ) -> Float? {
        let vertices = draw.mesh.vertices
        guard !vertices.isEmpty else { return nil }
        let step = max(1, vertices.count / 256)
        var best = zLimit
        for i in stride(from: 0, to: vertices.count, by: step) {
            let p = draw.transform(vertices[i].position)
            let d = dot(p, forward)
            guard d >= zNear, d < best, frustum.contains(p) else { continue }
            best = d
        }
        return best < zLimit ? best : nil
    }

    private func fitCascade(
        to bounds: ShadowBounds, entries: [ShadowCascadeCache.Entry], x: V3, y: V3, z: V3,
        poly: inout PolyScratch
    ) -> ShadowCascade? {
        let rawHalf = max(bounds.maxX - bounds.minX, bounds.maxY - bounds.minY) * 0.5
        // Leave a 30% margin for Metal's 0.82 fade boundary, then round up to a
        // quarter-octave step so texel size stays constant during small camera moves.
        let halfWidth = quantizedHalfWidth(max(1e-6, rawHalf * 1.3))
        let cx = (bounds.minX + bounds.maxX) * 0.5
        let cy = (bounds.minY + bounds.maxY) * 0.5
        let xLo = cx - halfWidth, xHi = cx + halfWidth
        let yLo = cy - halfWidth, yHi = cy + halfWidth

        let planes = (
            V4(x, halfWidth - cx),
            V4(-x, halfWidth + cx),
            V4(y, halfWidth - cy),
            V4(-y, halfWidth + cy)
        )

        var casterMaxZ = bounds.maxZ
        for entry in entries where entry.castsShadow && entry.hasOBB {
            if entry.lx1 < xLo || entry.lx0 > xHi { continue }
            if entry.ly1 < yLo || entry.ly0 > yHi { continue }
            if entry.lz1 <= casterMaxZ { continue }

            if entry.lx0 >= xLo && entry.lx1 <= xHi && entry.ly0 >= yLo && entry.ly1 <= yHi {
                casterMaxZ = max(casterMaxZ, entry.lz1)
                continue
            }

            // Clip partially overlapping casters (such as a huge slab under a tiny
            // object) to the cascade XY column so their distant ends do not bloat
            // the depth range and erode depth precision.
            entry.obb.forEachFace(frontOnly: false) { quad in
                poly.set(quad.0, quad.1, quad.2, quad.3)
                poly.clip(against: planes.0)
                if poly.count > 0 { poly.clip(against: planes.1) }
                if poly.count > 0 { poly.clip(against: planes.2) }
                if poly.count > 0 { poly.clip(against: planes.3) }
                for k in 0..<poly.count {
                    let pz = dot(poly.a[k], z)
                    if pz > casterMaxZ { casterMaxZ = pz }
                }
            }
        }

        // Keep depth precision well below a shadow texel; casters closer to the
        // sun than the cap are retained by depth clamping in Metal and unbounded
        // depth in Software.
        let receiverSpan = max(0, bounds.maxZ - bounds.minZ)
        let cappedMaxZ = min(casterMaxZ, bounds.maxZ + max(receiverSpan, halfWidth * 64))
        let zHi = max(bounds.maxZ, cappedMaxZ)
        let span = max(zHi - bounds.minZ, halfWidth * 6)
        // 15% padding on each side keeps every receiver inside Metal's 0.82 Z fade.
        let zLo = bounds.minZ - span * 0.15
        let zTop = zHi + span * 0.15
        let cz = (zLo + zTop) * 0.5
        let halfDepth = max(halfWidth * 3, (zTop - zLo) * 0.5)
        guard halfWidth.isFinite, halfDepth.isFinite else { return nil }
        return ShadowCascade(center: x * cx + y * cy + z * cz, halfWidth: halfWidth, halfDepth: halfDepth)
    }
}

private func quantizedHalfWidth(_ value: Float) -> Float {
    guard value > 0, value.isFinite else { return value }
    let steps: Float = 4
    return exp2f(ceilf(log2f(value) * steps) / steps)
}

private struct ShadowBounds {
    var minX = Float.infinity, maxX = -Float.infinity
    var minY = Float.infinity, maxY = -Float.infinity
    var minZ = Float.infinity, maxZ = -Float.infinity

    var isEmpty: Bool { !(minX <= maxX && minY <= maxY && minZ <= maxZ) }

    @inline(__always)
    mutating func include(_ p: V3, x: V3, y: V3, z: V3) {
        let px = dot(p, x), py = dot(p, y), pz = dot(p, z)
        minX = min(minX, px); maxX = max(maxX, px)
        minY = min(minY, py); maxY = max(maxY, py)
        minZ = min(minZ, pz); maxZ = max(maxZ, pz)
    }

    @inline(__always)
    mutating func include(_ other: ShadowBounds) {
        minX = min(minX, other.minX); maxX = max(maxX, other.maxX)
        minY = min(minY, other.minY); maxY = max(maxY, other.maxY)
        minZ = min(minZ, other.minZ); maxZ = max(maxZ, other.maxZ)
    }
}

struct DrawOBB {
    let center, half: V3
    let axisX, axisZ: V3
    let cosine, sine: Float

    static let empty = DrawOBB(center: .zero, half: .zero, axisX: .zero, axisZ: .zero, cosine: 1, sine: 0)

    private init(center: V3, half: V3, axisX: V3, axisZ: V3, cosine: Float, sine: Float) {
        self.center = center; self.half = half
        self.axisX = axisX; self.axisZ = axisZ
        self.cosine = cosine; self.sine = sine
    }

    init?(_ draw: Draw) {
        let b = draw.mesh.bounds
        guard b.low.x.isFinite, b.low.y.isFinite, b.low.z.isFinite,
              b.high.x.isFinite, b.high.y.isFinite, b.high.z.isFinite else { return nil }
        center = draw.transform((b.low + b.high) * 0.5)
        half = pointwiseMax(draw.scale, -draw.scale) * (b.high - b.low) * 0.5
        cosine = draw.cosine
        sine = draw.sine
        axisX = V3(cosine, 0, sine)
        axisZ = V3(-sine, 0, cosine)
    }

    @inline(__always)
    func unrotate(_ p: V3) -> V3 {
        V3(p.x * cosine + p.z * sine, p.y, p.z * cosine - p.x * sine)
    }

    @inline(__always)
    func range(along axis: V3) -> (Float, Float) {
        let local = unrotate(axis)
        let r = dot(half, pointwiseMax(local, -local))
        let m = dot(center, axis)
        return (m - r, m + r)
    }

    @inline(__always)
    func contains(_ p: V3) -> Bool {
        let q = unrotate(p - center)
        let eps = 1e-5 * max(half.max(), length(center), 1e-12)
        return abs(q.x) <= half.x + eps && abs(q.y) <= half.y + eps && abs(q.z) <= half.z + eps
    }

    func forEachFace(frontOnly: Bool, _ body: ((V3, V3, V3, V3)) -> Void) {
        let axisY = V3(0, 1, 0)
        func emit(_ axis: V3, _ extent: Float, _ u: V3, _ v: V3) {
            let flat = extent <= 0
            for sign: Float in [-1, 1] {
                if flat && sign < 0 { continue }
                let normal = axis * sign
                let faceCenter = center + normal * extent
                if frontOnly && !flat && dot(normal, faceCenter) >= 0 { continue }
                body((faceCenter - u - v, faceCenter + u - v, faceCenter + u + v, faceCenter - u + v))
            }
        }
        let ex = axisX * half.x, ey = axisY * half.y, ez = axisZ * half.z
        emit(axisX, half.x, ey, ez)
        emit(axisY, half.y, ex, ez)
        emit(axisZ, half.z, ex, ey)
    }
}

private struct ViewFrustum {
    enum Relation { case outside, intersecting, inside }

    let planes: (V4, V4, V4, V4, V4, V4)
    private let forward, rx, uy: V3
    private let orthographic: Bool
    private let zNear, zFar: Float

    init(camera: Camera, aspect: Float, zNear: Float, zFar: Float) {
        let f = camera.forward, r = camera.right, u = camera.up
        let tanY = camera.verticalExtent, tanX = tanY * aspect
        orthographic = camera.isOrthographic
        let axis = orthographic ? V3.zero : f
        planes = (
            V4(f, -zNear),
            V4(-f, zFar),
            V4(axis * tanX + r, orthographic ? tanX : 0),
            V4(axis * tanX - r, orthographic ? tanX : 0),
            V4(axis * tanY + u, orthographic ? tanY : 0),
            V4(axis * tanY - u, orthographic ? tanY : 0)
        )
        forward = f
        rx = r * tanX
        uy = u * tanY
        self.zNear = zNear
        self.zFar = zFar
    }

    @inline(__always)
    func forEachCorner(_ body: (V3) -> Void) {
        if orthographic {
            for depth in [zNear, zFar] {
                let center = forward * depth
                body(center - rx - uy); body(center + rx - uy); body(center + rx + uy); body(center - rx + uy)
            }
            return
        }
        let d0 = forward - rx - uy, d1 = forward + rx - uy, d2 = forward + rx + uy, d3 = forward - rx + uy
        body(d0 * zNear); body(d1 * zNear); body(d2 * zNear); body(d3 * zNear)
        body(d0 * zFar); body(d1 * zFar); body(d2 * zFar); body(d3 * zFar)
    }

    @inline(__always)
    func classify(_ obb: DrawOBB) -> Relation {
        var allInside = true
        func check(_ plane: V4) -> Bool {
            let n = V3(plane.x, plane.y, plane.z)
            let local = obb.unrotate(n)
            let r = dot(obb.half, pointwiseMax(local, -local))
            let d = dot(obb.center, n) + plane.w
            if d < -r { return false }
            if d < r { allInside = false }
            return true
        }
        guard check(planes.0), check(planes.1), check(planes.2),
              check(planes.3), check(planes.4), check(planes.5) else { return .outside }
        return allInside ? .inside : .intersecting
    }

    func contains(_ p: V3) -> Bool {
        dot(p, V3(planes.2.x, planes.2.y, planes.2.z)) >= 0
            && dot(p, V3(planes.3.x, planes.3.y, planes.3.z)) >= 0
            && dot(p, V3(planes.4.x, planes.4.y, planes.4.z)) >= 0
            && dot(p, V3(planes.5.x, planes.5.y, planes.5.z)) >= 0
    }

    @inline(__always)
    func clip(_ poly: inout PolyScratch) {
        poly.clip(against: planes.0)
        if poly.count > 0 { poly.clip(against: planes.1) }
        if poly.count > 0 { poly.clip(against: planes.2) }
        if poly.count > 0 { poly.clip(against: planes.3) }
        if poly.count > 0 { poly.clip(against: planes.4) }
        if poly.count > 0 { poly.clip(against: planes.5) }
    }
}

private struct PolyScratch {
    var a: UnsafeMutablePointer<V3>
    var b: UnsafeMutablePointer<V3>
    let capacity: Int
    var count = 0

    @inline(__always)
    mutating func set(_ v0: V3, _ v1: V3, _ v2: V3) {
        a[0] = v0; a[1] = v1; a[2] = v2; count = 3
    }

    @inline(__always)
    mutating func set(_ v0: V3, _ v1: V3, _ v2: V3, _ v3: V3) {
        a[0] = v0; a[1] = v1; a[2] = v2; a[3] = v3; count = 4
    }

    @inline(__always)
    mutating func clip(against plane: V4) {
        let nCount = count
        guard nCount > 0 else { return }
        let n = V3(plane.x, plane.y, plane.z)
        var previous = a[nCount - 1]
        var prevDist = dot(previous, n) + plane.w
        var out = 0
        for i in 0..<nCount {
            let current = a[i]
            let currDist = dot(current, n) + plane.w
            if (prevDist < 0 && currDist > 0) || (currDist < 0 && prevDist > 0) {
                let first = abs(prevDist) < abs(currDist) || (abs(prevDist) == abs(currDist) && prevDist < 0)
                let p0 = first ? previous : current
                let p1 = first ? current : previous
                let t = first ? prevDist / (prevDist - currDist) : currDist / (currDist - prevDist)
                if out < capacity { b[out] = mix(p0, p1, t); out += 1 }
            }
            if currDist >= 0 {
                if out < capacity { b[out] = current; out += 1 }
            }
            previous = current
            prevDist = currDist
        }
        swap(&a, &b)
        count = out
    }
}
