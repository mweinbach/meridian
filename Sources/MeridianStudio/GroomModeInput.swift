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
        if let hit = mode.adjust?.hit ?? mode.hover {
            display.addRing(at: hit.point, normal: hit.normal, radius: brush.radius,
                            innerRadius: brush.radius * brush.hardness, symmetry: brush.symmetry)
        }
        if brush.symmetry != .none { display.addPlanes(of: brush.symmetry) }
        shown.display(display, for: ringTarget)
        bench.ringed = ringTarget
    }
}
#endif
