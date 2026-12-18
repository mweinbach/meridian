#if os(macOS)
import AppKit
import Meridian

/// Pointer routing and viewport overlays (live strand mesh, brush ring, symmetry planes) for groom mode.
extension Editor {
    func groomPointerDown(_ p: V2, view: ViewRays, pressure: Float, option: Bool) -> Bool {
        guard let mode = grooming, !option else { return false }
        if mode.adjust != nil {
            changeGroom { $0.adjust = nil }
            return true
        }
        guard let hit = groomHit(p, view: view) else { return true }
        beginGroomStroke(at: hit, view: view, pressure: pressure)
        invalidate()
        return true
    }

    func groomPointerDragged(_ p: V2, view: ViewRays, pressure: Float) -> Bool {
        guard grooming != nil else { return false }
        let hit = groomHit(p, view: view)
        changeGroom {
            $0.cursor = p
            $0.hover = hit
        }
        if let hit { continueGroomStroke(at: hit, pressure: pressure) }
        return true
    }

    func groomPointerUp() -> Bool {
        guard grooming != nil else { return false }
        endGroomStroke()
        return true
    }

    func groomPointerMoved(_ p: V2, view: ViewRays) -> Bool {
        guard var mode = grooming else { return false }
        mode.cursor = p
        if let adjust = mode.adjust {
            let dx = p.x - adjust.start.x
            switch adjust.kind {
            case .radius:
                mode.brush.radius = min(GroomBrush.radii.upperBound,
                                        max(GroomBrush.radii.lowerBound, adjust.value * exp2f(dx / 120)))
            case .strength:
                mode.brush.strength = min(1, max(0.01, adjust.value + dx / 300))
            }
        } else {
            mode.hover = groomHit(p, view: view)
        }
        groomMode = mode
        return true
    }

    /// Push the live stroke mesh override and brush ring into `shown` before each frame renders.
    func showGroom(in shown: Game) {
        let mode = grooming
        let bench = groomBench
        if let bench, let last = bench.ringed, last != (mode?.surfaceEntity ?? mode?.entity),
           var display = shown.modelingDisplay(for: last) {
            display.rings = []
            display.planes = []
            shown.display(display.view.isScene ? nil : display, for: last)
            bench.ringed = nil
        }
        guard let mode, let bench else { return }
        if let previewMesh = bench.previewMesh {
            shown.present(previewMesh, for: mode.entity)
            bench.presented = mode.entity
        } else if let presented = bench.presented {
            shown.present(nil, for: presented)
            bench.presented = nil
        }
        let ringTarget = mode.surfaceEntity ?? mode.entity
        guard shown.entities[ringTarget] != nil else { return }
        var display = shown.modelingDisplay(for: ringTarget) ?? ModelingDisplay(modelingView)
        display.rings = []
        display.planes = []
        let brush = mode.brush
        var local = ModelingDisplay()
        if let hit = mode.adjust?.hit ?? mode.hover {
            local.addRing(at: hit.point, normal: hit.normal, radius: brush.radius,
                          innerRadius: brush.radius * brush.hardness, symmetry: brush.symmetry, objectSpace: true)
        }
        if brush.symmetry != .none { local.addPlanes(of: brush.symmetry) }
        if ringTarget == mode.entity {
            display.rings = local.rings
            display.planes = local.planes
        } else if let groomPose = Pose.world(mode.entity, in: shown.entities),
                  let surfacePose = Pose.world(ringTarget, in: shown.entities) {
            let mapped = Self.mapGroomDisplay(local, from: groomPose, to: surfacePose)
            display.rings = mapped.rings
            display.planes = mapped.planes
        }
        shown.display(display, for: ringTarget)
        bench.ringed = ringTarget
    }

    /// Transform brush rings and symmetry planes authored in the groom entity's
    /// local space into the surface entity's local space so the overlay matches
    /// for any relative position, rotation and scale.
    static func mapGroomDisplay(_ local: ModelingDisplay, from groomPose: Pose, to surfacePose: Pose)
        -> (rings: [BrushRing], planes: [SymmetryPlane])
    {
        func safeInv(_ s: D3) -> D3 {
            D3(abs(s.x) > 1e-12 ? 1 / s.x : 0, abs(s.y) > 1e-12 ? 1 / s.y : 0, abs(s.z) > 1e-12 ? 1 / s.z : 0)
        }
        func isUniform(_ v: D3) -> Bool {
            let hi = max(v.x, v.y, v.z)
            return hi > 0 && abs(v.x - hi) <= hi * 1e-5 && abs(v.y - hi) <= hi * 1e-5 && abs(v.z - hi) <= hi * 1e-5
        }
        let gInv = safeInv(groomPose.scale)
        let sInv = safeInv(surfacePose.scale)
        let sRotT = surfacePose.rotation.transposed
        func mapPoint(_ p: V3) -> V3 {
            let world = groomPose.position + groomPose.rotation(D3(p) * groomPose.scale)
            return V3(sRotT(world - surfacePose.position) * sInv)
        }
        func mapNormal(_ n: V3) -> V3 {
            let world = groomPose.rotation(D3(n) * gInv)
            return normalized(V3(sRotT(world) * surfacePose.scale))
        }
        func mapAlong(_ v: V3) -> V3 {
            let world = groomPose.rotation(D3(v) * groomPose.scale)
            return normalized(V3(sRotT(world) * sInv))
        }

        let gs = D3(abs(groomPose.scale.x), abs(groomPose.scale.y), abs(groomPose.scale.z))
        let gUniform = isUniform(gs)
        let rel = sRotT * groomPose.rotation
        let aligned = abs(rel.x.x - 1) <= 1e-5 && abs(rel.y.y - 1) <= 1e-5 && abs(rel.z.z - 1) <= 1e-5
        let ratio = D3(gs.x * abs(sInv.x), gs.y * abs(sInv.y), gs.z * abs(sInv.z))
        let useObjectSpace = !gUniform && aligned && isUniform(ratio)
        let radiusScale: Float = useObjectSpace
            ? Float(max(ratio.x, ratio.y, ratio.z))
            : Float(gUniform ? max(gs.x, gs.y, gs.z) : (gs.x + gs.y + gs.z) / 3)
        let sign = V3(groomPose.scale.x * surfacePose.scale.x < 0 ? -1 : 1,
                      groomPose.scale.y * surfacePose.scale.y < 0 ? -1 : 1,
                      groomPose.scale.z * surfacePose.scale.z < 0 ? -1 : 1)

        let rings: [BrushRing] = local.rings.compactMap { ring in
            let n = useObjectSpace ? normalized(ring.normal * sign) : mapNormal(ring.normal)
            guard n != .zero else { return nil }
            return BrushRing(point: mapPoint(ring.point), normal: n,
                             radius: ring.radius * radiusScale,
                             innerRadius: ring.innerRadius * radiusScale,
                             objectSpace: useObjectSpace)
        }
        let planes: [SymmetryPlane] = local.planes.compactMap { plane in
            let n = mapNormal(plane.normal)
            guard n != .zero else { return nil }
            let side = plane.side == .zero ? .zero : mapAlong(plane.side)
            return SymmetryPlane(point: mapPoint(plane.point), normal: n, side: side)
        }
        return (rings, planes)
    }
}
#endif
