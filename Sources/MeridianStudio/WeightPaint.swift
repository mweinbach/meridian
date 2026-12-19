#if os(macOS)
import Foundation
import Meridian

/// Weight painting on a bound object: the brush, the joint it paints and the
/// vertices picked for numeric entry. Never part of the saved scene; every
/// change it makes goes through `Game.editWeights`.
struct WeightPaint: Equatable {
    enum Mode: String, CaseIterable {
        case add, subtract, replace, smooth, select

        var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    let entity: String
    let binding: String
    var joint: String
    var mode = Mode.add
    /// Brush radius in meters, measured in the shape's rest space.
    var radius: Float = 0.15
    /// Weight added or removed per dab, the target weight of Replace, or Smooth's blend.
    var strength: Float = 0.25
    var falloff = "smooth"
    /// Repeat each dab across any combination of `"x"`, `"y"`, `"z"` planes,
    /// swapping left/right joint counterparts via `WeightEdit.brushDab`.
    var mirrorAxes: [String] = []
    /// Backwards-compatible shorthand for mirroring across X.
    var mirror: Bool {
        get { mirrorAxes.contains("x") }
        set { mirrorAxes = ["x", "y", "z"].filter { $0 == "x" ? newValue : mirrorAxes.contains($0) } }
    }
    /// Symmetry representation matching `SculptMode` and `ModelingDisplay`.
    var symmetry: BrushSymmetry { BrushSymmetry(mirror: mirrorAxes) }
    /// Rebalance other joints to sum to 1 on every touched vertex.
    var autoNormalize = true
    /// Cage vertices picked for numeric entry, ascending.
    var selected: [Int] = []
    /// Pointer in view points, for the brush ring.
    var cursor: V2?
    /// Rest-space point of the stroke's last dab; nil between strokes.
    var last: V3?

    init(entity: String, binding: String, joint: String, mode: Mode = .add, radius: Float = 0.15,
         strength: Float = 0.25, falloff: String = "smooth", mirror: Bool = false,
         mirrorAxes: [String]? = nil, autoNormalize: Bool = true, selected: [Int] = [],
         cursor: V2? = nil, last: V3? = nil) {
        self.entity = entity
        self.binding = binding
        self.joint = joint
        self.mode = mode
        self.radius = radius
        self.strength = strength
        self.falloff = falloff
        if let mirrorAxes {
            self.mirrorAxes = ["x", "y", "z"].filter { mirrorAxes.contains($0) }
        } else {
            self.mirrorAxes = mirror ? ["x"] : []
        }
        self.autoNormalize = autoNormalize
        self.selected = selected
        self.cursor = cursor
        self.last = last
    }

    /// The edits one dab makes at a rest-space point, built by the engine's
    /// shared `WeightEdit.brushDab` helper.
    func dab(at point: V3, joints: [String]) -> [WeightEdit] {
        let kind: String
        let targetJoint: String?
        let count: Int?
        switch mode {
        case .add: (kind, targetJoint, count) = ("add", joint, nil)
        case .subtract: (kind, targetJoint, count) = ("subtract", joint, nil)
        case .replace: (kind, targetJoint, count) = ("set", joint, nil)
        case .smooth: (kind, targetJoint, count) = ("smooth", nil, 1)
        case .select: return []
        }
        return WeightEdit.brushDab(kind: kind, joint: targetJoint, amount: strength, count: count,
                                   point: point, radius: radius, falloff: falloff,
                                   mirrorAxes: mirrorAxes, joints: joints,
                                   autoNormalize: autoNormalize)
    }
}

/// The weight view: one joint's weights as heat on the displayed cage, and
/// the point of the cage under the pointer. Nothing here needs a window.
enum WeightOverlay {
    /// Where the pointer meets the cage: a triangle's vertices and their barycentric weights.
    struct Hit: Equatable {
        let vertices: SIMD3<Int32>
        let weights: V3

        /// The same point on another set of positions for the cage, such as its rest pose.
        func point(in positions: [V3]) -> V3 {
            positions[Int(vertices.x)] * weights.x + positions[Int(vertices.y)] * weights.y + positions[Int(vertices.z)] * weights.z
        }

        var nearest: Int {
            Int(weights.x >= weights.y && weights.x >= weights.z ? vertices.x : weights.y >= weights.z ? vertices.y : vertices.z)
        }
    }

    /// Blue at zero through green and yellow to red at one.
    static func heat(_ weight: Float) -> V3 {
        let stops = [V3(0.05, 0.1, 0.55), V3(0, 0.75, 0.9), V3(0.1, 0.8, 0.2), V3(1, 0.9, 0.1), V3(0.95, 0.12, 0.08)]
        let x = min(max(weight, 0), 1) * Float(stops.count - 1), i = min(Int(x), stops.count - 2)
        return stops[i] + (stops[i + 1] - stops[i]) * (x - Float(i))
    }

    /// First triangle of each face, with one entry past the last face.
    private static func starts(_ geometry: MeshGeometry) -> [Int] {
        var first = [Int](repeating: 0, count: geometry.mesh.faceCount + 1)
        for face in geometry.triangles.faces { first[Int(face) + 1] += 1 }
        for f in 0..<geometry.mesh.faceCount { first[f + 1] += first[f] }
        return first
    }

    /// Perspective-correct barycentric weights of buffer pixel `p` in the
    /// face's triangle that holds it best. Nil when the face crosses the near plane.
    private static func locate(_ p: V2, face: Int, starts: [Int], _ geometry: MeshGeometry, _ projection: MeshProjection)
        -> (triangle: Int, weights: V3)? {
        var best: (triangle: Int, weights: V3)?, margin = -Float.infinity
        for t in starts[face]..<starts[face + 1] {
            let i = (0..<3).map { Int(geometry.triangles.vertices[3 * t + $0]) }
            let z = V3(projection.view[i[0]].z, projection.view[i[1]].z, projection.view[i[2]].z)
            guard z.min() > projection.near else { continue }
            let a = projection.pixels[i[0]], b = projection.pixels[i[1]], c = projection.pixels[i[2]]
            let area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            guard abs(area) > 1e-9 else { continue }
            let u = ((b.x - p.x) * (c.y - p.y) - (b.y - p.y) * (c.x - p.x)) / area
            let v = ((c.x - p.x) * (a.y - p.y) - (c.y - p.y) * (a.x - p.x)) / area
            let flat = V3(u, v, 1 - u - v)
            guard flat.min() > margin else { continue }
            margin = flat.min()
            let clamped = pointwiseMax(flat, .zero) / z
            best = (t, clamped / clamped.sum())
        }
        return best
    }

    static func hit(at point: V2, geometry: MeshGeometry, projection: MeshProjection) -> Hit? {
        guard let face = projection.face(at: point),
              let found = locate(point * projection.scale, face: face, starts: starts(geometry), geometry, projection) else { return nil }
        let t = found.triangle, index = geometry.triangles.vertices
        return Hit(vertices: SIMD3(Int32(index[3 * t]), Int32(index[3 * t + 1]), Int32(index[3 * t + 2])), weights: found.weights)
    }

    /// Premultiplied RGBA for one projection: the weights shaded smoothly
    /// across the visible surface, a dot on each visible vertex and a larger
    /// one on each picked vertex.
    static func pixels(_ geometry: MeshGeometry, _ projection: MeshProjection, weights: [Float], selected: [Int] = [],
                       opacity: Float = 0.8) -> [UInt32] {
        let width = projection.width, height = projection.height, first = starts(geometry)
        var out = [UInt32](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                guard let face = projection.face(at: (V2(Float(x), Float(y)) + 0.5) / projection.scale) else { continue }
                let weight: Float
                if let found = locate(V2(Float(x), Float(y)) + 0.5, face: face, starts: first, geometry, projection) {
                    let t = found.triangle, index = geometry.triangles.vertices
                    weight = weights[Int(index[3 * t])] * found.weights.x + weights[Int(index[3 * t + 1])] * found.weights.y
                        + weights[Int(index[3 * t + 2])] * found.weights.z
                } else {
                    let corners = geometry.mesh.face(face).map { weights[geometry.mesh.corners[$0]] }
                    weight = corners.reduce(0, +) / Float(max(1, corners.count))
                }
                let c = heat(weight)
                out[y * width + x] = MeshOverlay.Paint(c.x, c.y, c.z, opacity).over(0)
            }
        }
        func dot(_ v: Int, _ radius: Int, _ paint: MeshOverlay.Paint) {
            guard projection.vertexVisible(v) else { return }
            let p = projection.pixels[v], cx = Int(p.x), cy = Int(p.y)
            for y in max(0, cy - radius)...min(height - 1, max(0, cy + radius)) where y >= 0 {
                for x in max(0, cx - radius)...min(width - 1, max(0, cx + radius)) where x >= 0 {
                    out[y * width + x] = paint.over(out[y * width + x])
                }
            }
        }
        let small = max(0, Int(projection.scale) - 1)
        for v in 0..<geometry.mesh.vertexCount { dot(v, small, MeshOverlay.point) }
        for v in selected where v < geometry.mesh.vertexCount { dot(v, small + 2, MeshOverlay.lead) }
        return out
    }
}
#endif
