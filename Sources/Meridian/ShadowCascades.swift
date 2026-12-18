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

extension RenderScene {
    /// Decide the near and optional far sun shadow cascades for this view.
    /// Explicit `shadowRadius` and `effects.farShadowRadius` values are kept as
    /// authored. When `shadowRadius` is nil, cascades are computed from pure
    /// dimensionless ratios so the same scene produces the same layout at any scale.
    func shadowCascades(aspect: Float) -> ShadowCascadeLayout {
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
            let near = ShadowCascade(center: shadowCenter, halfWidth: explicit, halfDepth: max(explicit * 3, 2))
            return ShadowCascadeLayout(x: x, y: y, z: sun, near: near, far: explicitFarCascade(nearHalfWidth: explicit))
        }

        let all = fittedCasterBounds(x: x, y: y, z: sun)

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
            return ShadowCascadeLayout(x: x, y: y, z: sun, near: near, far: explicitFarCascade(nearHalfWidth: explicit))
        }

        guard let all else {
            let near = ShadowCascade(center: shadowCenter, halfWidth: 60, halfDepth: 180)
            return ShadowCascadeLayout(x: x, y: y, z: sun, near: near, far: explicitFarCascade(nearHalfWidth: near.halfWidth))
        }

        if let shadowCenter {
            let near = ShadowCascade(center: shadowCenter, halfWidth: all.halfWidth, halfDepth: all.halfDepth)
            return ShadowCascadeLayout(x: x, y: y, z: sun, near: near, far: explicitFarCascade(nearHalfWidth: near.halfWidth))
        }

        let allCascade = ShadowCascade(center: all.center, halfWidth: all.halfWidth, halfDepth: all.halfDepth)
        var poly: [V3] = []
        var scratch: [V3] = []
        poly.reserveCapacity(12)
        scratch.reserveCapacity(12)

        let full = visibleReceiverBounds(aspect: safeAspect, zNear: camera.near, zFar: camera.far,
                                         x: x, y: y, z: sun, refineInside: true, poly: &poly, scratch: &scratch)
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
        if zMax <= zMin * 16 && all.halfWidth <= visHalfWidth * 2.5 {
            return ShadowCascadeLayout(x: x, y: y, z: sun, near: allCascade, far: explicitFarCascade(nearHalfWidth: all.halfWidth))
        }

        let tanY = tanf(camera.fovY * 0.5)
        let nearRatio = min(Float(20), max(Float(4), 24 * tanY))
        let zSplit = min(zMax, zMin * nearRatio)

        let nearBounds: ShadowBounds
        if zSplit >= zMax * 0.999 {
            nearBounds = full.bounds
        } else {
            let slice = visibleReceiverBounds(aspect: safeAspect, zNear: zMin, zFar: zSplit,
                                              x: x, y: y, z: sun, refineInside: false, poly: &poly, scratch: &scratch)
            nearBounds = slice.bounds.isEmpty ? full.bounds : slice.bounds
        }

        guard let near = fitCascade(to: nearBounds, x: x, y: y, z: sun, poly: &poly, scratch: &scratch) else {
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
                : visibleReceiverBounds(aspect: safeAspect, zNear: zMin, zFar: zFar,
                                        x: x, y: y, z: sun, refineInside: false, poly: &poly, scratch: &scratch).bounds
            if !farSlice.isEmpty,
               let candidate = fitCascade(to: farSlice, x: x, y: y, z: sun, poly: &poly, scratch: &scratch),
               candidate.halfWidth > near.halfWidth * 1.15 {
                far = candidate
            }
        }

        return ShadowCascadeLayout(x: x, y: y, z: sun, near: near, far: far)
    }

    /// Near-cascade layout for a caller-supplied light basis. Preserved for
    /// unit tests that query the near volume directly without an aspect ratio.
    func nearShadow(defaultRadius: Float, x: V3, y: V3, z: V3) -> (center: V3?, halfWidth: Float, halfDepth: Float) {
        let layout = shadowCascades(aspect: 1)
        return (layout.near.center, layout.near.halfWidth, layout.near.halfDepth)
    }

    private func fittedCasterBounds(x: V3, y: V3, z: V3) -> (center: V3, halfWidth: Float, halfDepth: Float)? {
        var bounds = ShadowBounds()
        for draw in allDraws where draw.material.kind.castsShadow && draw.mesh.indexCount > 0 {
            guard let obb = DrawOBB(draw) else { continue }
            bounds.include(obb: obb, x: x, y: y, z: z)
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

    private func visibleReceiverBounds(
        aspect: Float, zNear: Float, zFar: Float, x: V3, y: V3, z: V3,
        refineInside: Bool, poly: inout [V3], scratch: inout [V3]
    ) -> (bounds: ShadowBounds, zMin: Float, zMax: Float) {
        let frustum = ViewFrustum(camera: camera, aspect: aspect, zNear: zNear, zFar: zFar)
        let forward = camera.forward
        var bounds = ShadowBounds()
        var zMin = Float.infinity
        var zMax = -Float.infinity
        var pending: [(index: Int, estNear: Float)] = []

        for (drawIndex, draw) in allDraws.enumerated() where draw.mesh.indexCount > 0
            && draw.material.kind != .rain && draw.material.kind != .whitewater {
            guard let obb = DrawOBB(draw) else { continue }
            let relation = frustum.classify(obb)
            if relation == .outside { continue }
            if relation == .inside {
                bounds.include(obb: obb, x: x, y: y, z: z)
                let (dMin, dMax) = obb.range(along: forward)
                zMin = min(zMin, max(zNear, dMin))
                zMax = max(zMax, min(zFar, dMax))
                continue
            }

            let eyeInside = obb.contains(.zero)
            let (rawMin, rawMax) = obb.range(along: forward)
            let estNear = max(zNear, rawMin)
            // For a thick or wide draw spanning much further than its nearest point
            // (such as a 400 m floor slab viewed from a few cm), clip only its
            // camera-facing box faces so the buried underside does not stretch the slice.
            let frontOnly = !eyeInside && (draw.material.kind == .terrain || obb.half.max() > estNear * 4 || rawMax > estNear * 6)
            // Merged or non-box meshes (such as a 48 m scenery tile wrapping a clearing
            // of trees around the camera) have empty OBB space near the eye; defer their
            // minimum-depth refinement until all simple/contained draws tighten zMin.
            let simpleBox = draw.mesh.indexCount <= 36 && !eyeInside
            let refineDraw = refineInside && (eyeInside || (!simpleBox && estNear < zMin))
            var contributed = false

            obb.forEachFace(frontOnly: frontOnly) { quad in
                poly.removeAll(keepingCapacity: true)
                poly.append(quad.0); poly.append(quad.1); poly.append(quad.2); poly.append(quad.3)
                frustum.clip(&poly, scratch: &scratch)
                guard !poly.isEmpty else { return }
                contributed = true
                for p in poly {
                    bounds.include(p, x: x, y: y, z: z)
                    let d = dot(p, forward)
                    if !refineDraw {
                        zMin = min(zMin, max(zNear, d))
                    }
                    zMax = max(zMax, min(zFar, d))
                }
            }

            if !frontOnly || eyeInside {
                frustum.forEachCorner { corner in
                    guard obb.contains(corner) else { return }
                    bounds.include(corner, x: x, y: y, z: z)
                    let d = dot(corner, forward)
                    if !refineDraw {
                        zMin = min(zMin, max(zNear, d))
                    }
                    zMax = max(zMax, min(zFar, d))
                    contributed = true
                }
            }

            if refineDraw && contributed && estNear < zMin {
                pending.append((drawIndex, estNear))
            }
        }

        if !pending.isEmpty {
            pending.sort { a, b in a.estNear != b.estNear ? a.estNear < b.estNear : a.index < b.index }
            for entry in pending {
                if entry.estNear >= zMin { break }
                let draw = allDraws[entry.index]
                let refined: Float?
                if draw.mesh.indexCount <= 2048 {
                    refined = closestTriangleDepth(draw: draw, frustum: frustum, forward: forward,
                                                   zNear: zNear, zLimit: zMin, poly: &poly, scratch: &scratch)
                } else {
                    refined = closestVertexDepth(draw: draw, frustum: frustum, forward: forward,
                                                 zNear: zNear, zLimit: zMin)
                }
                if let refined {
                    zMin = min(zMin, max(zNear, refined))
                }
            }
        }

        if zMin.isInfinite && !bounds.isEmpty { zMin = zNear }
        return (bounds, zMin, zMax)
    }

    private func closestTriangleDepth(
        draw: Draw, frustum: ViewFrustum, forward: V3, zNear: Float, zLimit: Float,
        poly: inout [V3], scratch: inout [V3]
    ) -> Float? {
        let vertices = draw.mesh.vertices
        let indices = draw.mesh.indices
        var best = zLimit
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = draw.transform(vertices[Int(indices[i])].position)
            let b = draw.transform(vertices[Int(indices[i + 1])].position)
            let c = draw.transform(vertices[Int(indices[i + 2])].position)
            let da = dot(a, forward), db = dot(b, forward), dc = dot(c, forward)
            if min(da, db, dc) >= best || max(da, db, dc) < zNear { continue }
            poly.removeAll(keepingCapacity: true)
            poly.append(a); poly.append(b); poly.append(c)
            frustum.clip(&poly, scratch: &scratch)
            for p in poly {
                let d = dot(p, forward)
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
        to bounds: ShadowBounds, x: V3, y: V3, z: V3, poly: inout [V3], scratch: inout [V3]
    ) -> ShadowCascade? {
        let rawHalf = max(bounds.maxX - bounds.minX, bounds.maxY - bounds.minY) * 0.5
        // Leave a 30% margin for Metal's 0.82 fade boundary, then round up to a
        // quarter-octave step so texel size stays constant during small camera moves.
        let halfWidth = quantizedHalfWidth(max(1e-6, rawHalf * 1.3))
        let cx = (bounds.minX + bounds.maxX) * 0.5
        let cy = (bounds.minY + bounds.maxY) * 0.5

        let planes = (
            V4(x, halfWidth - cx),
            V4(-x, halfWidth + cx),
            V4(y, halfWidth - cy),
            V4(-y, halfWidth + cy)
        )

        var casterMaxZ = bounds.maxZ
        for draw in allDraws where draw.material.kind.castsShadow && draw.mesh.indexCount > 0 {
            guard let obb = DrawOBB(draw) else { continue }
            let (oxMin, oxMax) = obb.range(along: x)
            if oxMax < cx - halfWidth || oxMin > cx + halfWidth { continue }
            let (oyMin, oyMax) = obb.range(along: y)
            if oyMax < cy - halfWidth || oyMin > cy + halfWidth { continue }
            let (_, ozMax) = obb.range(along: z)
            if ozMax <= casterMaxZ { continue }

            if oxMin >= cx - halfWidth && oxMax <= cx + halfWidth && oyMin >= cy - halfWidth && oyMax <= cy + halfWidth {
                casterMaxZ = max(casterMaxZ, ozMax)
                continue
            }

            // Clip partially overlapping casters (such as a huge slab under a tiny
            // object) to the cascade XY column so their distant ends do not bloat
            // the depth range and erode depth precision.
            obb.forEachFace(frontOnly: false) { quad in
                poly.removeAll(keepingCapacity: true)
                poly.append(quad.0); poly.append(quad.1); poly.append(quad.2); poly.append(quad.3)
                clipPolygon(&poly, scratch: &scratch, against: planes.0)
                if !poly.isEmpty { clipPolygon(&poly, scratch: &scratch, against: planes.1) }
                if !poly.isEmpty { clipPolygon(&poly, scratch: &scratch, against: planes.2) }
                if !poly.isEmpty { clipPolygon(&poly, scratch: &scratch, against: planes.3) }
                for p in poly {
                    let pz = dot(p, z)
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

    mutating func include(_ p: V3, x: V3, y: V3, z: V3) {
        let px = dot(p, x), py = dot(p, y), pz = dot(p, z)
        minX = min(minX, px); maxX = max(maxX, px)
        minY = min(minY, py); maxY = max(maxY, py)
        minZ = min(minZ, pz); maxZ = max(maxZ, pz)
    }

    mutating func include(obb: DrawOBB, x: V3, y: V3, z: V3) {
        let (x0, x1) = obb.range(along: x)
        let (y0, y1) = obb.range(along: y)
        let (z0, z1) = obb.range(along: z)
        minX = min(minX, x0); maxX = max(maxX, x1)
        minY = min(minY, y0); maxY = max(maxY, y1)
        minZ = min(minZ, z0); maxZ = max(maxZ, z1)
    }
}

private struct DrawOBB {
    let center, half: V3
    let axisX, axisZ: V3
    let cosine, sine: Float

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
    private let zNear, zFar: Float

    init(camera: Camera, aspect: Float, zNear: Float, zFar: Float) {
        let f = camera.forward, r = camera.right, u = camera.up
        let tanY = tanf(camera.fovY * 0.5), tanX = tanY * aspect
        planes = (
            V4(f, -zNear),
            V4(-f, zFar),
            V4(f * tanX + r, 0),
            V4(f * tanX - r, 0),
            V4(f * tanY + u, 0),
            V4(f * tanY - u, 0)
        )
        forward = f
        rx = r * tanX
        uy = u * tanY
        self.zNear = zNear
        self.zFar = zFar
    }

    @inline(__always)
    func forEachCorner(_ body: (V3) -> Void) {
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

    func clip(_ poly: inout [V3], scratch: inout [V3]) {
        clipPolygon(&poly, scratch: &scratch, against: planes.0)
        if !poly.isEmpty { clipPolygon(&poly, scratch: &scratch, against: planes.1) }
        if !poly.isEmpty { clipPolygon(&poly, scratch: &scratch, against: planes.2) }
        if !poly.isEmpty { clipPolygon(&poly, scratch: &scratch, against: planes.3) }
        if !poly.isEmpty { clipPolygon(&poly, scratch: &scratch, against: planes.4) }
        if !poly.isEmpty { clipPolygon(&poly, scratch: &scratch, against: planes.5) }
    }
}

private func clipPolygon(_ poly: inout [V3], scratch: inout [V3], against plane: V4) {
    guard var previous = poly.last else { return }
    let n = V3(plane.x, plane.y, plane.z)
    var prevDist = dot(previous, n) + plane.w
    scratch.removeAll(keepingCapacity: true)
    for current in poly {
        let currDist = dot(current, n) + plane.w
        if (prevDist < 0 && currDist > 0) || (currDist < 0 && prevDist > 0) {
            let first = abs(prevDist) < abs(currDist) || (abs(prevDist) == abs(currDist) && prevDist < 0)
            let a = first ? previous : current
            let b = first ? current : previous
            let t = first ? prevDist / (prevDist - currDist) : currDist / (currDist - prevDist)
            scratch.append(mix(a, b, t))
        }
        if currDist >= 0 { scratch.append(current) }
        previous = current
        prevDist = currDist
    }
    swap(&poly, &scratch)
}
