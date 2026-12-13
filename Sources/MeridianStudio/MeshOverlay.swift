#if os(macOS)
import CoreGraphics
import Foundation
import Meridian

/// The edit-mode overlay for one projection, drawn on the CPU into premultiplied RGBA: face
/// tint, wire edges, sharp and crease edges, vertex and face points. Every pixel is tested
/// against the projection's depth buffer, so hidden elements stay hidden unless `xray` shows
/// them dimmed. Hover and tool guides are drawn over it as vectors.
enum MeshOverlay {
    struct Paint: Equatable {
        /// Premultiplied, 0...255.
        var r, g, b, a: UInt32

        init(_ red: Float, _ green: Float, _ blue: Float, _ alpha: Float) {
            a = UInt32((alpha * 255).rounded())
            r = UInt32((red * alpha * 255).rounded())
            g = UInt32((green * alpha * 255).rounded())
            b = UInt32((blue * alpha * 255).rounded())
        }

        func faded(_ k: Float) -> Paint {
            var copy = self
            copy.r = UInt32(Float(r) * k); copy.g = UInt32(Float(g) * k); copy.b = UInt32(Float(b) * k); copy.a = UInt32(Float(a) * k)
            return copy
        }

        @inline(__always) func over(_ pixel: UInt32) -> UInt32 {
            let keep = 255 - a
            let pr = pixel & 0xff, pg = (pixel >> 8) & 0xff, pb = (pixel >> 16) & 0xff, pa = pixel >> 24
            return min(255, r + pr * keep / 255) | min(255, g + pg * keep / 255) << 8
                | min(255, b + pb * keep / 255) << 16 | min(255, a + pa * keep / 255) << 24
        }
    }

    static let wire = Paint(0.88, 0.92, 0.97, 0.66)
    static let shade = Paint(0, 0, 0, 0.34)
    static let chosen = Paint(1, 0.74, 0.36, 1)
    static let lead = Paint(1, 1, 1, 1)
    static let sharp = Paint(0.36, 0.82, 1, 0.95)
    static let crease = Paint(1, 0.45, 0.8, 0.95)
    static let tint = Paint(1, 0.74, 0.36, 0.3)
    static let ghost = Paint(0.3, 0.42, 0.58, 0.5)
    static let point = Paint(0.9, 0.94, 0.98, 0.95)
    /// How much of a hidden element's colour x-ray lets through.
    static let hidden: Float = 0.32
    /// Edges shorter than this many points on screen start to thin out.
    static let clear: Float = 7

    /// What decides the picture besides the projection.
    struct Look: Equatable {
        var element: PolyElement
        var xray = false
        /// Fill the mesh's silhouette: a rolled-back or previewed mesh differs from the shaded one.
        var ghost = false
    }

    /// Edges to highlight for a selection: its edges, the edges between selected vertices,
    /// or the outlines of selected faces.
    static func edges(of selection: PolySelection, in mesh: PolyMesh) -> [Bool] {
        switch selection.element {
        case .edge: return selection.mask
        case .vertex:
            return (0..<mesh.edgeCount).map { let (a, b) = mesh.edgeVertices($0); return selection.mask[a] && selection.mask[b] }
        case .face:
            var mask = [Bool](repeating: false, count: mesh.edgeCount)
            for f in 0..<mesh.faceCount where selection.mask[f] { for h in mesh.face(f) { mask[mesh.edges[h]] = true } }
            return mask
        }
    }

    static func pixels(_ geometry: MeshGeometry, _ projection: MeshProjection, selection: PolySelection, active: Int?, look: Look) -> [UInt32] {
        let mesh = geometry.mesh, w = projection.width, h = projection.height, scale = projection.scale
        var out = [UInt32](repeating: 0, count: w * h)
        guard selection.mask.count == mesh.count(of: selection.element) else { return out }
        let highlighted = edges(of: selection, in: mesh)
        let bias = 1 + MeshProjection.bias * 2
        out.withUnsafeMutableBufferPointer { out in
            projection.inverse.withUnsafeBufferPointer { depth in
                projection.faces.withUnsafeBufferPointer { ids in
                    /// Whether a point at buffer pixel (x, y) with reciprocal depth `zi` is in front
                    /// of everything there. The farthest surface within a pixel's reach decides.
                    @inline(__always) func shows(_ x: Int, _ y: Int, _ zi: Float) -> Bool {
                        let limit = zi * bias, i = y * w + x
                        if depth[i] <= limit { return true }
                        if x > 0, depth[i - 1] <= limit { return true }
                        if x < w - 1, depth[i + 1] <= limit { return true }
                        if y > 0, depth[i - w] <= limit { return true }
                        if y < h - 1, depth[i + w] <= limit { return true }
                        return false
                    }
                    @inline(__always) func put(_ x: Int, _ y: Int, _ zi: Float, _ paint: Paint, _ dim: Paint?) {
                        guard x >= 0, y >= 0, x < w, y < h else { return }
                        if shows(x, y, zi) { out[y * w + x] = paint.over(out[y * w + x]) }
                        else if let dim { out[y * w + x] = dim.over(out[y * w + x]) }
                    }
                    func line(_ a: V3, _ b: V3, _ paint: Paint, thickness: Int) {
                        let p = projection.project(a), q = projection.project(b)
                        let d = q - p, steep = abs(d.y) > abs(d.x), span = steep ? abs(d.y) : abs(d.x)
                        guard span.isFinite, span < 1e6 else { return }
                        let dim = look.xray ? paint.faded(hidden) : nil
                        // Walk the major axis, clipped to the buffer.
                        let from = steep ? p.y : p.x, to = steep ? q.y : q.x, limit = Float(steep ? h : w)
                        let low = max(0, min(from, to)), high = min(limit - 1, max(from, to))
                        guard low <= high else { return }
                        let za = 1 / a.z, zb = 1 / b.z, half = thickness / 2
                        var c = Int(low.rounded(.down))
                        let last = Int(high.rounded(.down))
                        while c <= last {
                            let t = span > 0 ? min(1, max(0, (Float(c) + 0.5 - from) / (to - from))) : 0
                            let cross = Int(((steep ? p.x + d.x * t : p.y + d.y * t)).rounded(.down)), zi = za + (zb - za) * t
                            for k in -half...(thickness - 1 - half) {
                                if steep { put(cross + k, c, zi, paint, dim) } else { put(c, cross + k, zi, paint, dim) }
                            }
                            c += 1
                        }
                    }
                    func dot(_ v: V3, radius: Float, _ paint: Paint) {
                        guard v.z > projection.near else { return }
                        let p = projection.project(v), r = Int((radius * scale).rounded(.up)), zi = 1 / v.z
                        let x = Int(p.x.rounded(.down)), y = Int(p.y.rounded(.down))
                        guard x >= -r, y >= -r, x < w + r, y < h + r else { return }
                        let seen = x >= 0 && y >= 0 && x < w && y < h && shows(x, y, zi)
                        guard seen || look.xray else { return }
                        let ink = seen ? paint : paint.faded(hidden)
                        for dy in -r...r where y + dy >= 0 && y + dy < h {
                            for dx in -r...r where x + dx >= 0 && x + dx < w && dx * dx + dy * dy <= r * r + 1 {
                                out[(y + dy) * w + x + dx] = ink.over(out[(y + dy) * w + x + dx])
                            }
                        }
                    }
                    if look.ghost || selection.element == .face {
                        let faces = selection.element == .face ? selection.mask : []
                        for i in 0..<(w * h) where ids[i] >= 0 {
                            if look.ghost { out[i] = ghost.over(out[i]) }
                            if !faces.isEmpty, faces[Int(ids[i])] { out[i] = (Int(ids[i]) == active ? tint.faded(1.5) : tint).over(out[i]) }
                        }
                    }
                    let width = max(1, Int(scale.rounded()))
                    // Where edges crowd closer than a few points the plain wire and the unselected
                    // points thin out, so a dense mesh shows its surface and its selection, not a
                    // white sheet. `reach` is the longest edge at each vertex, on screen.
                    let open = clear * scale
                    var reach = [Float](repeating: 0, count: mesh.vertexCount)
                    for ends in geometry.ends {
                        guard let (a, b) = projection.segment(ends) else { continue }
                        let d = projection.project(b) - projection.project(a), span = (d * d).sum().squareRoot()
                        reach[Int(ends.x)] = max(reach[Int(ends.x)], span)
                        reach[Int(ends.y)] = max(reach[Int(ends.y)], span)
                    }
                    func thin(_ paint: Paint, _ span: Float) -> Paint? {
                        if span >= open { return paint }
                        let k = (span / open) * (span / open)
                        return k < 0.03 ? nil : paint.faded(k)
                    }
                    // A dark underlay keeps the light wire readable on a bright surface.
                    for pass in 0..<3 {
                        for e in geometry.ends.indices {
                            let special = mesh.sharp[e] || mesh.creases[e] > 0, ends = geometry.ends[e]
                            guard pass == 2 ? highlighted[e] : pass == 1 ? !highlighted[e] : true,
                                  let (a, b) = projection.segment(ends) else { continue }
                            let span = special || highlighted[e] ? open : min(reach[Int(ends.x)], reach[Int(ends.y)])
                            switch pass {
                            case 0: if let ink = thin(shade, span) { line(a, b, ink, thickness: width + 2) }
                            case 1:
                                if let ink = thin(mesh.creases[e] > 0 ? crease : mesh.sharp[e] ? sharp : wire, span) {
                                    line(a, b, ink, thickness: special ? width + 1 : width)
                                }
                            default: line(a, b, chosen, thickness: width + 1)
                            }
                        }
                    }
                    switch selection.element {
                    case .vertex:
                        for v in 0..<mesh.vertexCount where !selection.mask[v] {
                            if let ink = thin(point, reach[v]) { dot(projection.view[v], radius: 1.5, ink) }
                        }
                        for v in 0..<mesh.vertexCount where selection.mask[v] {
                            dot(projection.view[v], radius: reach[v] < open ? 1.5 : 2.5, v == active ? lead : chosen)
                        }
                    case .face:
                        for f in 0..<mesh.faceCount {
                            let span = reach[mesh.corners[mesh.face(f).lowerBound]]
                            if selection.mask[f] { dot(projection.center(f, of: mesh), radius: span < open ? 1.25 : 2, f == active ? lead : chosen) }
                            else if let ink = thin(point, span) { dot(projection.center(f, of: mesh), radius: 1.25, ink) }
                        }
                    case .edge:
                        if let active, active < mesh.edgeCount, let (a, b) = projection.segment(geometry.ends[active]) {
                            line(a, b, lead, thickness: width + 1)
                        }
                    }
                }
            }
        }
        return out
    }

    /// The pixels as an image whose first row is the top of the view.
    static func image(_ pixels: [UInt32], width: Int, height: Int) -> CGImage? {
        guard pixels.count == width * height, let provider = CGDataProvider(data: pixels.withUnsafeBufferPointer { Data(buffer: $0) } as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
#endif
