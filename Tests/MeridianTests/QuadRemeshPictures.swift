import XCTest
@testable import Meridian

/// A small orthographic drawing board for judging edge flow by eye: filled
/// faces with hidden lines removed, edges, and dots at marked vertices,
/// several views to a sheet. It draws what the tests measure, so a picture
/// and a number can be compared.
struct QuadSketch {
    /// One view of a sheet: where the camera stands and how much it sees.
    struct Look {
        var yaw: Float, pitch: Float
        /// Middle of the picture and the width it shows, or nil for the whole object.
        var target: V3?, span: Float?
        init(_ yaw: Float, _ pitch: Float = 0.15, target: V3? = nil, span: Float? = nil) {
            (self.yaw, self.pitch, self.target, self.span) = (yaw, pitch, target, span)
        }
    }

    static let red = V3(0.9, 0.1, 0.1), blue = V3(0.1, 0.25, 0.95), orange = V3(1, 0.55, 0), ink = V3(0.12, 0.12, 0.14)
    static let clay = V3(0.8, 0.8, 0.82), yellow = V3(1, 0.9, 0.2), green = V3(0.1, 0.7, 0.2), magenta = V3(0.9, 0.1, 0.9)

    /// Drawn at twice the size and averaged down.
    private let fine = 2
    let width: Int, height: Int
    private var rgb: [V3], depth: [Float]
    private var right = V3(1, 0, 0), up = V3(0, 1, 0), toward = V3(0, 0, 1), target = V3.zero, scale: Float = 1
    private var low = SIMD2<Int>(0, 0), high = SIMD2<Int>(0, 0), bias: Float = 0

    init(width: Int, height: Int) {
        (self.width, self.height) = (width, height)
        rgb = [V3](repeating: V3(0.97, 0.97, 0.97), count: width * height * fine * fine)
        depth = [Float](repeating: -.infinity, count: rgb.count)
    }

    /// Point the board at an object for the pictures that follow, in one rectangle of the sheet.
    mutating func aim(_ look: Look, at bounds: (low: V3, high: V3), x: Int, y: Int, width: Int, height: Int) {
        low = SIMD2(x * fine, y * fine)
        high = SIMD2((x + width) * fine, (y + height) * fine)
        toward = V3(sin(look.yaw) * cos(look.pitch), sin(look.pitch), cos(look.yaw) * cos(look.pitch))
        right = V3(cos(look.yaw), 0, -sin(look.yaw))
        up = cross(toward, right)
        target = look.target ?? (bounds.low + bounds.high) / 2
        let span = look.span ?? length(bounds.high - bounds.low) * 1.02
        scale = Float(min(width, height) * fine) / span
        bias = span * 0.004
        for py in low.y..<high.y { for px in low.x..<high.x { depth[py * self.width * fine + px] = -.infinity } }
    }

    private func place(_ p: V3) -> V3 {
        let d = p - target
        return V3(Float(low.x + high.x) / 2 + dot(d, right) * scale, Float(low.y + high.y) / 2 - dot(d, up) * scale, dot(d, toward))
    }

    mutating func fill(_ a: V3, _ b: V3, _ c: V3, color: V3) {
        let n = normalized(cross(b - a, c - a)), light = normalized(toward + up * 0.5 + right * 0.35)
        let shade = color * (0.45 + 0.55 * max(0, dot(n, light)))
        let p = place(a), q = place(b), r = place(c)
        let area = (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        guard abs(area) > 1e-9 else { return }
        let x0 = max(low.x, Int(min(p.x, q.x, r.x).rounded(.down))), x1 = min(high.x - 1, Int(max(p.x, q.x, r.x).rounded(.up)))
        let y0 = max(low.y, Int(min(p.y, q.y, r.y).rounded(.down))), y1 = min(high.y - 1, Int(max(p.y, q.y, r.y).rounded(.up)))
        guard x0 <= x1, y0 <= y1 else { return }
        for y in y0...y1 {
            for x in x0...x1 {
                let sx = Float(x) + 0.5, sy = Float(y) + 0.5
                let u = ((q.x - sx) * (r.y - sy) - (q.y - sy) * (r.x - sx)) / area
                let v = ((r.x - sx) * (p.y - sy) - (r.y - sy) * (p.x - sx)) / area
                let w = 1 - u - v
                guard u >= 0, v >= 0, w >= 0 else { continue }
                let z = u * p.z + v * q.z + w * r.z, i = y * width * fine + x
                if z > depth[i] {
                    depth[i] = z
                    rgb[i] = shade
                }
            }
        }
    }

    private mutating func stamp(_ x: Float, _ y: Float, _ z: Float, radius: Int, color: V3) {
        let cx = Int(x.rounded(.down)), cy = Int(y.rounded(.down))
        guard cx >= low.x, cx < high.x, cy >= low.y, cy < high.y, z + bias >= depth[cy * width * fine + cx] else { return }
        for dy in -radius...radius {
            for dx in -radius...radius where dx * dx + dy * dy <= radius * radius {
                let px = cx + dx, py = cy + dy
                if px >= low.x, px < high.x, py >= low.y, py < high.y { rgb[py * width * fine + px] = color }
            }
        }
    }

    mutating func line(_ a: V3, _ b: V3, color: V3, thick: Int = 1) {
        let p = place(a), q = place(b), steps = max(1, Int(max(abs(q.x - p.x), abs(q.y - p.y)).rounded(.up)))
        for s in 0...steps {
            let t = Float(s) / Float(steps)
            stamp(p.x + (q.x - p.x) * t, p.y + (q.y - p.y) * t, p.z + (q.z - p.z) * t, radius: thick - 1, color: color)
        }
    }

    mutating func mark(_ point: V3, color: V3, radius: Int = 5) {
        let p = place(point)
        stamp(p.x, p.y, p.z, radius: radius * fine / 2 + 1, color: color)
    }

    /// A polygon mesh: faces, their edges, sharp edges in orange, borders in green, triangles in yellow, and a dot
    /// where other than four faces meet: red for three, blue for five, magenta for anything else.
    mutating func draw(_ mesh: PolyMesh, edges: Bool = true) {
        for f in 0..<mesh.faceCount {
            let face = mesh.faceVertices(f).map { mesh.positions[$0] }
            for k in 1..<(face.count - 1) { fill(face[0], face[k], face[k + 1], color: face.count == 4 ? Self.clay : Self.yellow) }
        }
        guard edges else { return }
        for e in 0..<mesh.edgeCount {
            let (a, b) = mesh.edgeVertices(e)
            if mesh.sharp[e] { line(mesh.positions[a], mesh.positions[b], color: Self.orange, thick: 3) }
            else if mesh.isBoundary(edge: e) { line(mesh.positions[a], mesh.positions[b], color: Self.green, thick: 3) }
            else { line(mesh.positions[a], mesh.positions[b], color: Self.ink) }
        }
        for v in 0..<mesh.vertexCount where mesh.vertexCorners[v] >= 0 && !mesh.isBoundary(vertex: v) {
            let count = mesh.outgoing(v).count
            if count != 4 { mark(mesh.positions[v], color: count == 3 ? Self.red : count == 5 ? Self.blue : Self.magenta) }
        }
    }

    /// The working triangles of the remesher, their feature lines in orange and the field's singular vertices as dots.
    mutating func draw(_ work: QuadSurface, index: [Int8], center: D3 = .zero, scale: Double = 1) {
        func point(_ v: Int) -> V3 { V3(work.position[v] * scale + center) }
        for t in 0..<work.triangleCount {
            fill(point(Int(work.corner[3 * t])), point(Int(work.corner[3 * t + 1])), point(Int(work.corner[3 * t + 2])), color: Self.clay)
        }
        for h in work.corner.indices where work.twin[h] < 0 || h < Int(work.twin[h]) {
            let a = point(Int(work.corner[h])), b = point(work.target(h))
            if work.feature[h] { line(a, b, color: work.twin[h] < 0 ? Self.green : Self.orange, thick: 3) }
            else { line(a, b, color: V3(0.55, 0.55, 0.6)) }
        }
        for v in 0..<work.vertexCount where index[v] != 0 {
            mark(point(v), color: index[v] == 1 ? Self.red : index[v] == -1 ? Self.blue : Self.magenta)
        }
    }

    func png() -> Data {
        var bytes = [UInt8](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                var sum = V3.zero
                for dy in 0..<fine { for dx in 0..<fine { sum += rgb[(y * fine + dy) * width * fine + x * fine + dx] } }
                sum /= Float(fine * fine)
                for k in 0..<3 { bytes[(y * width + x) * 3 + k] = UInt8(max(0, min(255, (sum[k] * 255).rounded()))) }
            }
        }
        return HDRFrame.png(width: width, height: height, rgb: bytes, compress: true)
    }

    /// One sheet of views of a mesh, three to a row.
    static func sheet(_ mesh: PolyMesh, looks: [Look], tile: Int = 640, edges: Bool = true) -> Data {
        let columns = min(3, looks.count), rows = (looks.count + columns - 1) / columns
        var board = QuadSketch(width: columns * tile, height: rows * tile)
        for (i, look) in looks.enumerated() {
            board.aim(look, at: mesh.bounds, x: i % columns * tile, y: i / columns * tile, width: tile, height: tile)
            board.draw(mesh, edges: edges)
        }
        return board.png()
    }
}

/// What the eye checks first on a cage, as numbers.
struct QuadFlow {
    var quads = 0, triangles = 0, three = 0, five = 0, other = 0
    /// Longer over shorter side of each quad, sides taken as the means of opposite edges.
    var aspectMean: Float = 0, aspectWorst: Float = 0
    var irregular: Int { three + five + other }

    init(_ mesh: PolyMesh) {
        var sum: Float = 0
        for f in 0..<mesh.faceCount {
            let face = mesh.faceVertices(f).map { mesh.positions[$0] }
            guard face.count == 4 else {
                triangles += 1
                continue
            }
            quads += 1
            let a = length(face[1] - face[0]) + length(face[3] - face[2]), b = length(face[2] - face[1]) + length(face[0] - face[3])
            let aspect = max(a, b) / max(min(a, b), 1e-20)
            sum += aspect
            aspectWorst = max(aspectWorst, aspect)
        }
        aspectMean = sum / Float(max(quads, 1))
        for v in 0..<mesh.vertexCount where mesh.vertexCorners[v] >= 0 && !mesh.isBoundary(vertex: v) {
            switch mesh.outgoing(v).count {
            case 4: break
            case 3: three += 1
            case 5: five += 1
            default: other += 1
            }
        }
    }
}

/// The dense test forms of the quad retopology tests: sculpts and machined parts made the way an agent makes them.
extension QuadRemeshForms {
    /// A form recipe meshed and joined into one surface, parts kept.
    static func form(_ json: String) throws -> PolyMesh {
        let build = try JSONDecoder().decode(FormRecipe.self, from: Data(json.utf8)).build()
        return try PolyMesh.joining(parts: build.parts.map(\.mesh))
    }

    /// The bust of `Examples/Models/Bust.jsonl`: eye sockets with set-in eyeballs, a mouth line, horns and surface noise.
    static func bust(triangles: Int = 700_000) throws -> PolyMesh {
        try form(#"{"triangleBudget":\#(triangles),"minimumShell":64,"form":{"kind":"intersect","children":[{"kind":"union","children":[{"part":"skin","color":[0.1,0.3,0.26],"roughness":0.55,"kind":"displace","noise":"fbm","amplitude":0.004,"frequency":26,"octaves":3,"children":[{"kind":"subtract","blend":0.025,"children":[{"kind":"union","blend":0.1,"children":[{"kind":"ellipsoid","radii":[0.48,0.52,0.5],"position":[0,1.1,0]},{"kind":"ellipsoid","radii":[0.27,0.2,0.3],"position":[0,0.93,0.4]},{"kind":"capsule","from":[0,0.25,-0.05],"to":[0,0.75,-0.02],"radius":0.3,"radius2":0.24},{"kind":"ellipsoid","radii":[0.78,0.3,0.42],"position":[0,0.12,-0.05]},{"kind":"mirror","axis":"x","blend":0.1,"children":[{"kind":"union","blend":0.1,"children":[{"kind":"cone","from":[0.3,1.38,-0.05],"to":[0.62,1.95,-0.2],"radius":0.17,"radius2":0.015},{"kind":"ellipsoid","radii":[0.13,0.07,0.1],"position":[0.2,1.24,0.36],"roll":-0.25},{"kind":"ellipsoid","radii":[0.2,0.17,0.18],"position":[0.27,0.88,0.22]}]}]}]},{"kind":"ellipsoid","radii":[0.21,0.022,0.2],"position":[0,0.86,0.52],"pitch":0.12},{"kind":"mirror","axis":"x","children":[{"kind":"sphere","radius":0.032,"position":[0.07,0.98,0.69]}]},{"kind":"mirror","axis":"x","children":[{"kind":"sphere","radius":0.105,"position":[0.2,1.15,0.47]}]}]}]},{"kind":"mirror","axis":"x","part":"eyes","color":[0.03,0.03,0.035],"roughness":0.08,"children":[{"kind":"sphere","radius":0.092,"position":[0.2,1.15,0.42]}]}]},{"kind":"plane","normal":[0,-1,0],"offset":0}]}}"#)
    }

    /// The gear of `Examples/Models/Gear.jsonl`: 24 teeth, a keyed bore, six lightening bores and two grooves.
    static func gear(triangles: Int = 900_000) throws -> PolyMesh {
        try form(#"{"triangleBudget":\#(triangles),"form":{"kind":"subtract","blend":0.0006,"children":[{"kind":"union","children":[{"kind":"cylinder","radius":0.085,"height":0.02,"round":0.001},{"kind":"radial","count":24,"children":[{"kind":"extrude","outline":[[0.082,-0.0078],[0.1,-0.0036],[0.1,0.0036],[0.082,0.0078]],"height":0.02}]},{"kind":"cylinder","radius":0.03,"height":0.034,"round":0.002}]},{"kind":"cylinder","radius":0.012,"height":0.2},{"kind":"box","size":[0.0065,0.2,0.008],"position":[0,0,0.0135]},{"kind":"radial","count":6,"children":[{"kind":"cylinder","radius":0.0125,"height":0.2,"position":[0.056,0,0]}]},{"kind":"shell","thickness":0.012,"children":[{"kind":"torus","radius":0.056,"tubeRadius":0.0001,"position":[0,0.014,0]}]},{"kind":"shell","thickness":0.012,"children":[{"kind":"torus","radius":0.056,"tubeRadius":0.0001,"position":[0,-0.014,0]}]}],"part":"steel","color":[0.62,0.62,0.64],"metallic":1,"roughness":0.34}}"#)
    }
}

/// Writes the pictures the quad retopology work is judged by. Run with
/// `MERIDIAN_QUAD_PICTURES=<folder> swift test -c release --filter QuadRemeshPictures`.
final class QuadRemeshPictures: XCTestCase {
    private var folder: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["MERIDIAN_QUAD_PICTURES"] ?? "", isDirectory: true) }

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_QUAD_PICTURES"] != nil, "Set MERIDIAN_QUAD_PICTURES to a folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func timed<T>(_ body: () throws -> T) rethrows -> (T, Double) {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try body()
        return (value, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
    }

    @discardableResult
    private func picture(_ name: String, _ source: PolyMesh, _ options: QuadRemeshOptions, looks: [QuadSketch.Look]) throws -> PolyMesh {
        var taps: [(QuadSurface, [Int8])] = []
        QuadRemesher.tap = { taps.append(($0, $1)) }
        defer { QuadRemesher.tap = nil }
        let ((mesh, report), seconds) = try timed { try source.quadRemeshedReporting(options) }
        // The working surface of every try, in the remesher's own centered and scaled coordinates.
        var middle = (D3(source.bounds.low) + D3(source.bounds.high)) / 2, reach = 0.0
        if let axis = options.symmetry.map({ ["x", "y", "z"].firstIndex(of: $0)! }) { middle[axis] = 0 }
        for p in source.positions { reach = max(reach, QuadMath.length(D3(p) - middle)) }
        for (k, tapped) in taps.enumerated() {
            let columns = min(3, looks.count), rows = (looks.count + columns - 1) / columns, tile = 640
            var board = QuadSketch(width: columns * tile, height: rows * tile)
            for (i, look) in looks.enumerated() {
                board.aim(look, at: source.bounds, x: i % columns * tile, y: i / columns * tile, width: tile, height: tile)
                board.draw(tapped.0, index: tapped.1, center: middle, scale: reach)
            }
            try board.png().write(to: folder.appendingPathComponent("\(name)-work\(k).png"))
        }
        let flow = QuadFlow(mesh)
        print(String(format: "PICTURE %@: %d triangles to %d quads + %d triangles in %.2f s; irregular %d (%d three, %d five, %d other); "
            + "repaired %d, flipped %d; angle %.1f° / %.1f°; aspect %.2f mean, %.2f worst; distance %.4f, edge %.4f",
            name, source.triangleCount, report.quads, report.triangles, seconds, flow.irregular, flow.three, flow.five, flow.other,
            report.repairedFaces, report.flippedFaces, report.angleErrorMean, report.angleError95, flow.aspectMean, flow.aspectWorst,
            report.distance, report.edgeLengthMean))
        try QuadSketch.sheet(mesh, looks: looks).write(to: folder.appendingPathComponent("\(name).png"))
        return mesh
    }

    func testBust() throws {
        let bust = try QuadRemeshForms.bust()
        let looks = [QuadSketch.Look(0), .init(0.7), .init(1.6), .init(0, 0.05, target: V3(0, 1.05, 0.5), span: 1.0),
                     .init(0.25, 0.05, target: V3(0.2, 1.15, 0.45), span: 0.5), .init(0, -0.1, target: V3(0, 0.88, 0.6), span: 0.6)]
        try picture("bust", bust, QuadRemeshOptions(quads: 4000), looks: looks)
        if ProcessInfo.processInfo.environment["QUAD_ONLY"] == nil { try picture("bust-symmetric", bust, QuadRemeshOptions(quads: 4000, symmetry: "x"), looks: looks) }
    }

    func testGear() throws {
        let gear = try QuadRemeshForms.gear()
        let looks = [QuadSketch.Look(0, 1.2), .init(0.5, 0.5), .init(0, 1.5, target: V3(0.07, 0, 0.05), span: 0.09),
                     .init(0.6, 0.35, target: V3(0.08, 0, 0.05), span: 0.07), .init(0, -1.2), .init(0.3, 0.7, target: V3(0, 0.01, 0), span: 0.09)]
        try picture("gear", gear, QuadRemeshOptions(quads: 5000), looks: looks)
    }
}

// LAB: writes the triangles the remesher starts from, for the side package; removed before the lane ends.
final class QuadRemeshDumps: XCTestCase {
    private typealias Forms = QuadRemeshForms

    static func write(_ mesh: PolyMesh, axis: Int?, to url: URL) throws {
        let (low, high) = mesh.bounds
        var middle = (D3(low) + D3(high)) / 2
        if let axis { middle[axis] = 0 }
        var reach = 0.0
        for p in mesh.positions { reach = max(reach, QuadMath.length(D3(p) - middle)) }
        let triangles = mesh.triangleCorners()
        var marked = [UInt8](repeating: 0, count: triangles.count)
        for i in triangles.indices {
            let h = triangles[i]
            guard mesh.next(h) == triangles[i % 3 == 2 ? i - 2 : i + 1] else { continue }
            let other = mesh.twins[h]
            let mark = mesh.sharp[mesh.edges[h]] || (other >= 0 && mesh.parts[mesh.cornerFaces[h]] != mesh.parts[mesh.cornerFaces[other]])
            marked[i] = mark ? 1 : 0
        }
        var data = Data()
        func put<T>(_ values: [T]) { values.withUnsafeBytes { data.append(contentsOf: $0) } }
        put([Int64(mesh.vertexCount), Int64(triangles.count), Int64(axis ?? -1)])
        put([middle.x, middle.y, middle.z, reach])
        put(mesh.positions.map { (D3($0) - middle) / reach }.flatMap { [$0.x, $0.y, $0.z] })
        put(triangles.map { Int32(mesh.corners[$0]) })
        put(marked)
        try data.write(to: url)
    }

    func testDump() throws {
        guard let path = ProcessInfo.processInfo.environment["MERIDIAN_QUAD_DUMP"] else { throw XCTSkip("Set MERIDIAN_QUAD_DUMP to a folder") }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let only = ProcessInfo.processInfo.environment["QUAD_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        func dump(_ name: String, axis: Int? = nil, _ make: () throws -> PolyMesh) throws {
            if let only, !only.contains(name) { return }
            let mesh = try make()
            try Self.write(mesh, axis: axis, to: folder.appendingPathComponent("\(name).bin"))
            print("DUMP \(name): \(mesh.vertexCount) vertices, \(mesh.triangleCount) triangles, area \(mesh.area), closed \(mesh.isClosed)")
        }
        try dump("bust") { try Forms.bust() }
        try dump("bust-x", axis: 0) { try Forms.bust() }
        try dump("gear") { try Forms.gear() }
        try dump("head") { try Forms.head() }
        try dump("head-x", axis: 0) { try Forms.head() }
        try dump("plate") { try Forms.plate() }
        try dump("tunnel") { try Forms.tunnel() }
        try dump("sphere") { try Forms.shape("sphere") }
        try dump("torus") { try Forms.shape("torus", thickness: 0.35) }
        try dump("capsule") { try Forms.shape("capsule", radius: 0.5, height: 3) }
        try dump("roundedbox") { try Forms.shape("roundedBox", radius: 1, height: 1.4, thickness: 0.3) }
        try dump("figure") { try Forms.figure() }
        try dump("figure-x", axis: 0) { try Forms.figure(lean: 1) }
        try dump("figure-z", axis: 2) { try Forms.figure(lean: 1) }
        try dump("bracket") { try Forms.bracket() }
        try dump("cylinder") { try Forms.shape("cylinder", radius: 0.5, height: 3, segments: 64) }
        try dump("opentube") {
            let tube = try Forms.shape("cylinder", radius: 0.5, height: 2, segments: 48)
            return try PolyMesh(positions: tube.positions,
                                faces: (0..<tube.faceCount).filter { abs(tube.faceNormal($0).y) < 0.5 }.map { tube.faceVertices($0) })
        }
        try dump("sheet") { try Forms.shape("plane", radius: 1, height: 3, segments: 20) }
        try dump("tube") { try Forms.lathe([V2(0.1, -1), V2(0.5, -1), V2(0.5, 1), V2(0.1, 1)], segments: 96) }
        try dump("grooved") {
            try Forms.lathe([V2(0, -1), V2(0.5, -1), V2(0.5, -0.03), V2(0.3, 0), V2(0.5, 0.03), V2(0.5, 1), V2(0, 1)], segments: 96)
        }
        try dump("rod") { try Forms.shape("capsule", radius: 0.05, height: 3, segments: 24) }
        try dump("thinplate") { try Forms.shape("box", radius: 1, height: 0.04) }
        try dump("halves") {
            let sphere = try Forms.shape("sphere")
            return try PolyMesh(positions: sphere.positions, faces: (0..<sphere.faceCount).map { sphere.faceVertices($0) },
                                parts: (0..<sphere.faceCount).map { sphere.faceCenter($0).y > 0 ? 3 : 7 })
        }
        try dump("lens") { try Forms.moved(try Forms.shape("sphere", segments: 96)) { _, p in V3(p.x, 0.3 * p.y, p.z) } }
        try dump("mug") { try Forms.mug() }
    }
}

extension QuadRemeshForms {
    /// A sculpted head: brow, nose, lips with a mouth line, eye sockets, and ears with a hollow.
    static func head(triangles: Int = 400_000) throws -> PolyMesh {
        try form(#"{"triangleBudget":\#(triangles),"minimumShell":64,"form":{"kind":"intersect","children":[{"kind":"displace","noise":"fbm","amplitude":0.003,"frequency":22,"octaves":3,"children":[{"kind":"subtract","blend":0.03,"children":[{"kind":"union","blend":0.08,"children":[{"kind":"ellipsoid","radii":[0.47,0.55,0.56],"position":[0,1.2,-0.04]},{"kind":"ellipsoid","radii":[0.36,0.34,0.38],"position":[0,0.9,0.14]},{"kind":"ellipsoid","radii":[0.17,0.13,0.15],"position":[0,0.66,0.38]},{"kind":"capsule","from":[0,0.1,-0.12],"to":[0,0.75,-0.06],"radius":0.25,"radius2":0.23},{"kind":"ellipsoid","radii":[0.07,0.16,0.13],"position":[0,1.02,0.52],"pitch":-0.35},{"kind":"ellipsoid","radii":[0.34,0.07,0.1],"position":[0,1.27,0.44]},{"kind":"ellipsoid","radii":[0.15,0.045,0.07],"position":[0,0.8,0.47]},{"kind":"mirror","axis":"x","blend":0.05,"children":[{"kind":"union","blend":0.05,"children":[{"kind":"ellipsoid","radii":[0.17,0.15,0.15],"position":[0.23,0.96,0.32]},{"kind":"subtract","blend":0.02,"children":[{"kind":"ellipsoid","radii":[0.045,0.17,0.12],"position":[0.5,1.1,-0.06],"yaw":-0.45,"roll":-0.12},{"kind":"ellipsoid","radii":[0.035,0.1,0.065],"position":[0.535,1.1,-0.02],"yaw":-0.45,"roll":-0.12}]}]}]}]},{"kind":"ellipsoid","radii":[0.13,0.012,0.1],"position":[0,0.8,0.55]},{"kind":"mirror","axis":"x","children":[{"kind":"ellipsoid","radii":[0.1,0.06,0.08],"position":[0.2,1.16,0.5]}]}]}]},{"kind":"plane","normal":[0,-1,0],"offset":-0.25}]}}"#)
    }

    /// A machined angle plate: a base and an upright joined by a fillet, rounded outer edges,
    /// two bolt holes and a slot in the base, and a bore through the upright.
    static func plate(triangles: Int = 500_000) throws -> PolyMesh {
        try form(#"{"triangleBudget":\#(triangles),"form":{"kind":"subtract","children":[{"kind":"union","blend":0.012,"children":[{"kind":"box","size":[0.12,0.014,0.07],"position":[0,0.007,0],"round":0.002},{"kind":"box","size":[0.014,0.08,0.07],"position":[-0.053,0.04,0],"round":0.002}]},{"kind":"cylinder","radius":0.007,"height":0.1,"position":[0.035,0,0.018]},{"kind":"cylinder","radius":0.007,"height":0.1,"position":[0.035,0,-0.018]},{"kind":"box","size":[0.03,0.1,0.01],"position":[-0.005,0,0],"round":0.0049},{"kind":"cylinder","radius":0.011,"from":[-0.1,0.052,0],"to":[0,0.052,0]}]}}"#)
    }

    /// A block with a bore much thinner than a quad at the counts the tests use.
    static func tunnel(triangles: Int = 200_000) throws -> PolyMesh {
        try form(#"{"triangleBudget":\#(triangles),"form":{"kind":"subtract","children":[{"kind":"box","size":[0.2,0.1,0.1],"round":0.01},{"kind":"cylinder","radius":0.004,"from":[-0.2,0,0],"to":[0.2,0,0]}]}}"#)
    }

    /// The mug of the modeling reference: a hollow cup with a handle.
    static func mug(triangles: Int = 200_000) throws -> PolyMesh {
        try form(#"{"triangleBudget":\#(triangles),"sharpAngle":50,"form":{"kind":"union","blend":0.004,"children":[{"kind":"revolve","profile":[[0,0],[0.04,0],[0.042,0.002],[0.042,0.095],[0.0375,0.095],[0.0375,0.008],[0,0.008]]},{"kind":"intersect","children":[{"kind":"torus","radius":0.027,"tubeRadius":0.006,"pitch":1.5707963,"position":[0.054,0.05,0]},{"kind":"plane","normal":[-1,0,0],"offset":-0.04}]}]}}"#)
    }
}
