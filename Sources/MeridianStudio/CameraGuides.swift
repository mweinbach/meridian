#if os(macOS)
import Foundation
import Meridian

/// Camera frames, overlays and gizmos as plain geometry: the viewport draws
/// them, tests check them. View points have y growing downwards.
enum CameraGuides {
    /// Sensor gates by vertical size in millimetres.
    static let gates: [(name: String, heightMM: Float)] = [
        ("Full frame 36 × 24", 24), ("Super 35 · 24.9 × 18.7", 18.66), ("APS-C 23.6 × 15.6", 15.6),
        ("Micro Four Thirds 17.3 × 13", 13), ("Super 16 · 12.5 × 7.4", 7.41), ("65 mm · 52.5 × 23", 23.01), ("IMAX 70 × 48.5", 48.5),
    ]
    static let aspects: [(name: String, value: Double)] = [
        ("16:9", 16.0 / 9), ("1.85:1", 1.85), ("2.39:1", 2.39), ("4:3", 4.0 / 3), ("1:1", 1), ("9:16", 9.0 / 16),
    ]
    /// Action and title safe as shares of the frame, after SMPTE RP 2046-1.
    static let actionSafe = 0.93, titleSafe = 0.9

    /// The output frame fitted inside the view with a passepartout margin on its tighter side.
    static func frame(in size: CGSize, aspect: Double, margin: Double = 0.05) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return .zero }
        let usable = CGSize(width: size.width * (1 - 2 * margin), height: size.height * (1 - 2 * margin))
        let width = min(usable.width, usable.height * aspect), height = width / aspect
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    /// The view's vertical field of view that shows the camera's field in `frame`.
    static func viewFOV(_ fovY: Float, frame: CGRect, in size: CGSize) -> Float {
        guard frame.height > 0 else { return fovY }
        return min(3.1, 2 * atanf(tanf(fovY / 2) * Float(size.height / frame.height)))
    }

    static func inset(_ frame: CGRect, keeping share: Double) -> CGRect {
        frame.insetBy(dx: frame.width * (1 - share) / 2, dy: frame.height * (1 - share) / 2)
    }

    /// Two vertical and two horizontal thirds lines.
    static func thirds(_ frame: CGRect) -> [(CGPoint, CGPoint)] {
        [1.0 / 3, 2.0 / 3].flatMap { t -> [(CGPoint, CGPoint)] in
            let x = frame.minX + frame.width * t, y = frame.minY + frame.height * t
            return [(CGPoint(x: x, y: frame.minY), CGPoint(x: x, y: frame.maxY)), (CGPoint(x: frame.minX, y: y), CGPoint(x: frame.maxX, y: y))]
        }
    }

    /// Frame corners at a distance along the view: top left, top right, bottom right, bottom left.
    static func frustum(_ eye: Camera, aspect: Double, distance: Double) -> [D3] {
        let h = tan(Double(eye.fovY) / 2) * distance, w = h * aspect
        let f = D3(eye.forward) * distance, r = D3(eye.right), u = D3(eye.up)
        return [(-w, h), (w, h), (w, -h), (-w, -h)].map { eye.position + f + r * $0.0 + u * $0.1 }
    }

    /// A world point seen through `eye` in a view of `size`, or nil behind the near plane.
    static func project(_ point: D3, eye: Camera, size: CGSize) -> CGPoint? {
        let d = point - eye.position, z = (d * D3(eye.forward)).sum()
        guard z >= Double(eye.near), size.height > 0 else { return nil }
        let focal = 0.5 * Double(size.height) / tan(Double(eye.fovY) / 2)
        return CGPoint(x: size.width / 2 + (d * D3(eye.right)).sum() * focal / z, y: size.height / 2 - (d * D3(eye.up)).sum() * focal / z)
    }

    /// How far the gizmo's frame sits in front of a camera: about 1.5 m, scaled with the entity.
    static func gizmoDistance(_ scale: V3) -> Double { 1.5 * Double(max(0.05, min(50, scale.max()))) }

    /// Ray-free hit test for camera gizmos: the projected apex or frame edge nearest the point.
    static func nearest(_ point: CGPoint, outlines: [(id: String, points: [CGPoint])], within radius: Double = 7) -> String? {
        var best: (String, Double)?
        for outline in outlines {
            let p = outline.points
            for i in p.indices {
                let a = p[i], b = p[(i + 1) % p.count]
                let d = distance(point, toSegment: a, b)
                if d <= radius && d < (best?.1 ?? .infinity) { best = (outline.id, d) }
            }
        }
        return best?.0
    }

    static func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> Double {
        let dx = Double(b.x - a.x), dy = Double(b.y - a.y), length = dx * dx + dy * dy
        let t = length > 0 ? max(0, min(1, (Double(p.x - a.x) * dx + Double(p.y - a.y) * dy) / length)) : 0
        return hypot(Double(p.x - a.x) - t * dx, Double(p.y - a.y) - t * dy)
    }

    /// Yaw and pitch that look from `eye` toward a point, keeping roll.
    static func aiming(_ eye: Camera, at point: D3) -> Camera {
        var result = eye
        let d = point - eye.position, flat = hypot(d.x, d.z)
        if flat > 1e-9 { result.yaw = Float(atan2(d.x, -d.z)) }
        if flat > 1e-9 || abs(d.y) > 1e-9 { result.pitch = min(.pi / 2, max(-.pi / 2, Float(atan2(d.y, flat)))) }
        return result
    }
}
#endif
