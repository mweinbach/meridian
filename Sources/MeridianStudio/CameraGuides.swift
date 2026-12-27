#if os(macOS)
import Foundation
import Meridian

/// Session-only camera safe frame and composition guide settings.
struct CameraCompositionGuides: Equatable, Sendable {
    static let phi: Double = 1.6180339887
    static let defaultPassepartoutOpacity: Double = 0.62

    var actionSafe: Bool = false
    var titleSafe: Bool = false
    var thirds: Bool = false
    var goldenRatio: Bool = false
    var centerCross: Bool = false
    var diagonal: Bool = false
    var portraitCrop: Bool = false
    var passepartoutOpacity: Double = defaultPassepartoutOpacity

    var clampedPassepartoutOpacity: Double {
        guard passepartoutOpacity.isFinite else { return Self.defaultPassepartoutOpacity }
        return min(1, max(0, passepartoutOpacity))
    }

    var hasAnyGuide: Bool {
        actionSafe || titleSafe || thirds || goldenRatio || centerCross || diagonal || portraitCrop
    }
}

/// Camera frames, overlays and gizmos as plain geometry: the viewport draws
/// them, tests check them. View points have y growing downwards.
enum CameraGuides {
    /// The centred 9:16 extraction within the actual delivery frame.
    static func portraitCrop(_ frame: CGRect) -> CGRect {
        let w = min(frame.width, frame.height * 9 / 16)
        let h = w * 16 / 9
        return CGRect(x: frame.midX - w / 2, y: frame.midY - h / 2, width: w, height: h)
    }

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
        guard frame.width > 0, frame.height > 0 else { return [] }
        return [1.0 / 3, 2.0 / 3].flatMap { t -> [(CGPoint, CGPoint)] in
            let x = frame.minX + frame.width * t, y = frame.minY + frame.height * t
            return [(CGPoint(x: x, y: frame.minY), CGPoint(x: x, y: frame.maxY)), (CGPoint(x: frame.minX, y: y), CGPoint(x: frame.maxX, y: y))]
        }
    }

    /// Golden ratio phi-grid lines at `1 - 1/phi` and `1/phi` (2 vertical, 2 horizontal).
    static func goldenRatio(_ frame: CGRect) -> [(CGPoint, CGPoint)] {
        guard frame.width > 0, frame.height > 0 else { return [] }
        let invPhi = 1.0 / CameraCompositionGuides.phi
        return [1.0 - invPhi, invPhi].flatMap { t -> [(CGPoint, CGPoint)] in
            let x = frame.minX + frame.width * t, y = frame.minY + frame.height * t
            return [(CGPoint(x: x, y: frame.minY), CGPoint(x: x, y: frame.maxY)),
                    (CGPoint(x: frame.minX, y: y), CGPoint(x: frame.maxX, y: y))]
        }
    }

    /// Horizontal and vertical center crosshair segments sized relative to the shorter frame side.
    static func centerCross(_ frame: CGRect, armFraction: Double = 0.04) -> [(CGPoint, CGPoint)] {
        guard frame.width > 0, frame.height > 0, armFraction > 0 else { return [] }
        let arm = min(frame.width, frame.height) * armFraction
        return [
            (CGPoint(x: frame.midX - arm, y: frame.midY), CGPoint(x: frame.midX + arm, y: frame.midY)),
            (CGPoint(x: frame.midX, y: frame.midY - arm), CGPoint(x: frame.midX, y: frame.midY + arm)),
        ]
    }

    /// Two corner-to-corner diagonals (baroque and sinister) followed by four
    /// perpendicular reciprocal diagonals anchored at the four frame corners.
    static func diagonals(_ frame: CGRect) -> [(CGPoint, CGPoint)] {
        let w = frame.width, h = frame.height
        guard w > 0, h > 0 else { return [] }
        let topLeft = CGPoint(x: frame.minX, y: frame.minY)
        let topRight = CGPoint(x: frame.maxX, y: frame.minY)
        let bottomLeft = CGPoint(x: frame.minX, y: frame.maxY)
        let bottomRight = CGPoint(x: frame.maxX, y: frame.maxY)
        if w >= h {
            let inset = (h * h) / w
            return [
                (topLeft, bottomRight),
                (bottomLeft, topRight),
                (topRight, CGPoint(x: frame.maxX - inset, y: frame.maxY)),
                (bottomLeft, CGPoint(x: frame.minX + inset, y: frame.minY)),
                (topLeft, CGPoint(x: frame.minX + inset, y: frame.maxY)),
                (bottomRight, CGPoint(x: frame.maxX - inset, y: frame.minY)),
            ]
        } else {
            let inset = (w * w) / h
            return [
                (topLeft, bottomRight),
                (bottomLeft, topRight),
                (topRight, CGPoint(x: frame.minX, y: frame.minY + inset)),
                (bottomLeft, CGPoint(x: frame.maxX, y: frame.maxY - inset)),
                (topLeft, CGPoint(x: frame.maxX, y: frame.minY + inset)),
                (bottomRight, CGPoint(x: frame.minX, y: frame.maxY - inset)),
            ]
        }
    }

    /// Frame corners at a distance along the view: top left, top right, bottom right, bottom left.
    static func frustum(_ eye: Camera, aspect: Double, distance: Double) -> [D3] {
        let h = eye.orthographicHeight.map { Double($0) / 2 } ?? (tan(Double(eye.fovY) / 2) * distance), w = h * aspect
        let f = D3(eye.forward) * distance, r = D3(eye.right), u = D3(eye.up)
        return [(-w, h), (w, h), (w, -h), (-w, -h)].map { eye.position + f + r * $0.0 + u * $0.1 }
    }

    /// A point in view coordinates, or nil outside the depth interval.
    static func project(_ point: D3, eye: Camera, size: CGSize) -> CGPoint? {
        guard size.height > 0, size.width > 0,
              let p = eye.project(point, aspect: Float(size.width / size.height)) else { return nil }
        return CGPoint(x: size.width * CGFloat(p.uv.x), y: size.height * CGFloat(p.uv.y))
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
