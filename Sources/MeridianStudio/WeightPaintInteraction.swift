#if os(macOS)
import AppKit
import Meridian

/// The displayed cage projected for one view, and the picture drawn from it.
private struct WeightPicture {
    struct Key: Equatable {
        var positions: [V3]
        var pose: Pose
        var camera: Camera
        var size: V2
        var scale: Float
    }

    let key: Key
    let geometry: MeshGeometry
    let projection: MeshProjection
    var painted: (weights: [Float], selected: [Int], image: CGImage)?
}

/// One picture is kept: pointer moves and redraws between changes reuse it.
/// The key compares every input exactly, so a stale picture is never shown.
@MainActor private var keptWeightPicture: WeightPicture?

extension Editor {
    private func weightPicture(view: ViewRays, scale: Float) -> WeightPicture? {
        guard let mode = weightPainting, let cage = presented.game.presentedCage(of: mode.entity),
              let item = presented.game.worldEntity(mode.entity) else { return nil }
        let key = WeightPicture.Key(positions: cage.positions, pose: Pose(item), camera: view.camera, size: view.size, scale: scale)
        if let kept = keptWeightPicture, kept.key == key { return kept }
        let geometry = MeshGeometry(cage)
        let picture = WeightPicture(key: key, geometry: geometry,
                                    projection: MeshProjection(geometry, pose: key.pose, camera: view.camera, size: view.size, scale: scale))
        keptWeightPicture = picture
        return picture
    }

    /// The cage point under the pointer: in the shape's rest space, with the nearest cage vertex and its view depth.
    func weightHit(_ p: V2, view: ViewRays) -> (point: V3, vertex: Int, depth: Float)? {
        guard let mode = weightPainting, let picture = weightPicture(view: view, scale: 1),
              let hit = WeightOverlay.hit(at: p, geometry: picture.geometry, projection: picture.projection),
              let rest = try? game.bindingCage(mode.binding) else { return nil }
        return (hit.point(in: rest.positions), hit.nearest, hit.point(in: picture.projection.view).z)
    }

    func weightPointerDown(_ p: V2, view: ViewRays, shift: Bool, option: Bool) -> Bool {
        guard let mode = weightPainting, !option else { return false }
        guard let hit = weightHit(p, view: view) else { return true }
        if mode.mode == .select { pickWeightVertex(hit.vertex, extend: shift) } else { beginWeightStroke(at: hit.point) }
        return true
    }

    func weightPointerDragged(_ p: V2, view: ViewRays) -> Bool {
        guard var mode = weightPainting, mode.last != nil else { return false }
        mode.cursor = p
        weightPaint = mode
        if let hit = weightHit(p, view: view) { continueWeightStroke(to: hit.point) }
        return true
    }

    func weightPointerUp() -> Bool {
        guard weightPainting != nil else { return false }
        endWeightStroke()
        return true
    }

    func weightPointerMoved(_ p: V2) -> Bool {
        guard var mode = weightPainting else { return false }
        mode.cursor = p
        weightPaint = mode
        return true
    }

    /// Draw the weight view into the viewport's flipped guide layer. Returns
    /// false when the mode is off, so the caller draws its object markers.
    func drawWeights(view: ViewRays, in bounds: CGRect) -> Bool {
        guard let mode = weightPainting, let context = NSGraphicsContext.current?.cgContext else { return false }
        guard var picture = weightPicture(view: view, scale: 1),
              let weights = try? game.jointWeights(of: mode.binding, joint: mode.joint),
              weights.count == picture.geometry.mesh.vertexCount else { return true }
        if picture.painted?.weights != weights || picture.painted?.selected != mode.selected {
            let pixels = WeightOverlay.pixels(picture.geometry, picture.projection, weights: weights, selected: mode.selected)
            guard let image = MeshOverlay.image(pixels, width: picture.projection.width, height: picture.projection.height) else { return true }
            picture.painted = (weights, mode.selected, image)
            keptWeightPicture = picture
        }
        if let image = picture.painted?.image {
            // The picture's first row is the top of the view; this layer's y runs downward.
            context.saveGState()
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: bounds.size))
            context.restoreGState()
        }
        func stroke(_ path: NSBezierPath, _ color: NSColor, _ width: CGFloat) {
            path.lineWidth = width + 1.6
            NSColor.black.withAlphaComponent(0.45).setStroke()
            path.stroke()
            path.lineWidth = width
            color.setStroke()
            path.stroke()
        }
        // Bones as sticks, the painted joint in white.
        if let joints = try? presented.game.joints(of: mode.entity) {
            let heads = Dictionary(uniqueKeysWithValues: joints.map { ($0.name, BoneMath.point($0.world.translation)) })
            for joint in joints {
                guard let head = view.project(heads[joint.name]!) else { continue }
                let active = joint.name == mode.joint, tint: NSColor = active ? .white : NSColor(white: 0.8, alpha: 0.7)
                if let parent = joint.parent.flatMap({ heads[$0] }).flatMap(view.project) {
                    let stick = NSBezierPath()
                    stick.move(to: CGPoint(x: CGFloat(parent.x), y: CGFloat(parent.y)))
                    stick.line(to: CGPoint(x: CGFloat(head.x), y: CGFloat(head.y)))
                    stroke(stick, joint.parent == mode.joint ? .white : NSColor(white: 0.8, alpha: 0.7), joint.parent == mode.joint ? 2 : 1)
                }
                let r: CGFloat = active ? 4.5 : 2.5
                stroke(NSBezierPath(ovalIn: CGRect(x: CGFloat(head.x) - r, y: CGFloat(head.y) - r, width: r * 2, height: r * 2)), tint, 1.4)
            }
        }
        // The brush ring is as wide on screen as the brush is on the surface under it.
        if let cursor = mode.cursor, mode.mode != .select {
            var r: CGFloat = 8
            if let hit = weightHit(cursor, view: view), hit.depth > view.camera.near {
                let focal = 0.5 * view.size.y / tanf(view.camera.fovY * 0.5)
                r = CGFloat(mode.radius * Float(picture.key.pose.scale.x) * focal / hit.depth)
            }
            stroke(NSBezierPath(ovalIn: CGRect(x: CGFloat(cursor.x) - r, y: CGFloat(cursor.y) - r, width: r * 2, height: r * 2)), .white, 1.2)
        }
        return true
    }
}
#endif
