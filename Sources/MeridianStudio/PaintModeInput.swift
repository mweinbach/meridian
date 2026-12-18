#if os(macOS)
import AppKit
import Meridian

/// The pointer in paint mode, and what the viewport shows: the document's
/// maps in place of the object's material, the brush ring with its mirrored
/// copies, and the planes of symmetry.
extension Editor {
    /// Pen pressure for a pointer event: a tablet's own, 1 for a mouse.
    static func pressure(_ event: NSEvent) -> Float {
        event.subtype == .tabletPoint || event.subtype == .tabletProximity ? Float(event.pressure) : 1
    }

    func paintPointerDown(_ p: V2, view: ViewRays, pressure: Float, command: Bool, option: Bool) -> Bool {
        guard var mode = painting, !option else { return false }
        if mode.adjust != nil {
            changePaint { $0.adjust = nil }
            return true
        }
        guard let hit = paintHit(p, view: view) else { return true }
        if mode.picking {
            pickPaint(at: hit)
        } else if command {
            mode.cloneSource = hit.point
            paintMode = mode
        } else {
            beginPaintStroke(at: hit, pressure: pressure)
        }
        invalidate()
        return true
    }

    func paintPointerDragged(_ p: V2, view: ViewRays, pressure: Float) -> Bool {
        guard painting != nil else { return false }
        let hit = paintHit(p, view: view)
        changePaint {
            $0.cursor = p
            $0.hover = hit
        }
        if let hit { continuePaintStroke(at: hit, pressure: pressure) }
        return true
    }

    func paintPointerUp() -> Bool {
        guard painting != nil else { return false }
        endPaintStroke()
        return true
    }

    /// Track the surface under the pointer for the ring, and drive a held-key adjustment.
    func paintPointerMoved(_ p: V2, view: ViewRays) -> Bool {
        guard var mode = painting else { return false }
        mode.cursor = p
        if let adjust = mode.adjust {
            let dx = p.x - adjust.start.x
            switch adjust.kind {
            case .radius:
                mode.brush.radius = min(PaintBrush.radii.upperBound, max(PaintBrush.radii.lowerBound, adjust.value * exp2f(dx / 120)))
            case .strength: mode.brush.strength = min(1, max(0.01, adjust.value + dx / 300))
            }
        } else {
            mode.hover = paintHit(p, view: view)
        }
        paintMode = mode
        return true
    }

    /// Show the open document on the object and the brush on its surface.
    /// Called for every frame the viewport draws.
    func showPaint(in shown: Game) {
        let mode = painting, open = openPaint
        for id in shown.paintedEntities where id != mode?.entity || open == nil {
            shown.removeLooks(from: id)
        }
        if let last = paintBook.ringed, last != mode?.entity, var display = shown.modelingDisplay(for: last) {
            display.rings = []
            display.planes = []
            shown.display(display.view.isScene ? nil : display, for: last)
            paintBook.ringed = nil
        }
        guard let mode, let open, let item = shown.entities[mode.entity] else { return }
        let look = open.display.look
        let parts = open.canvas.document.part.map { [$0] } ?? Array(0..<max(1, shown.model(item.mesh)?.parts.count ?? 1))
        for part in parts { shown.present(look: look, for: mode.entity, part: part) }
        var display = shown.modelingDisplay(for: mode.entity) ?? ModelingDisplay(modelingView)
        display.rings = []
        display.planes = []
        let brush = mode.brush
        if let hit = mode.adjust?.hit ?? mode.hover {
            display.addRing(at: hit.point, normal: hit.normal, radius: brush.radius, innerRadius: brush.radius * brush.hardness,
                            symmetry: brush.symmetry)
        }
        if brush.tool == .clone, let source = mode.cloneSource, let normal = mode.hover?.normal, display.rings.count < ModelingDisplay.mostRings {
            display.rings.append(BrushRing(point: source, normal: normal, radius: brush.radius * 0.25))
        }
        if brush.symmetry != .none { display.addPlanes(of: brush.symmetry) }
        shown.display(display, for: mode.entity)
        paintBook.ringed = mode.entity
    }
}
#endif
