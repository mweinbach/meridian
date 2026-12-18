import XCTest
@testable import Meridian

/// The head in `Tests/Fixtures/sculpt-head.json`: a cube subdivided six times
/// and worked with strokes written by hand, every one mirrored in X. Other
/// tests and tools start from it when they need a surface with real features.
struct SculptHead: Codable {
    struct Base: Codable {
        var positions: [V3]
        var faces: [[Int]]
        var subdivide: Int
    }

    /// What it is and how it is laid out, for a person reading the file.
    var about: String
    var base: Base
    var strokes: [SculptStroke]
    var vertices: Int
    /// Content key of the finished sculpt on the machine that wrote the file.
    var key: String

    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")
    static let url = folder.appendingPathComponent("sculpt-head.json")
    static let recipe = folder.appendingPathComponent("sculpt-head.recipe.json")

    static func load() throws -> SculptHead { try JSONDecoder().decode(SculptHead.self, from: Data(contentsOf: url)) }

    func start() throws -> Sculpt { try Sculpt(PolyMesh(positions: base.positions, faces: base.faces), subdivide: base.subdivide) }

    func sculpt() throws -> Sculpt {
        var sculpt = try start()
        try sculpt.apply(strokes)
        return sculpt
    }

    /// One stroke to a line, so that a change to one stroke is one line of a diff.
    func text() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func line(_ value: some Encodable) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
        return try """
        {
        "about": \(line(about)),
        "base": \(line(base)),
        "vertices": \(vertices),
        "key": \(line(key)),
        "strokes": [
        \(strokes.map(line).joined(separator: ",\n"))
        ]
        }

        """
    }
}

/// The strokes as they are written by hand: where each goes is given as
/// points seen from one side, and the surface as it is when the stroke begins
/// says where those points lie.
struct SculptHeadRecipe: Decodable {
    struct Step: Decodable {
        var note: String?
        var brush: SculptBrush
        /// `front` looks along -Z at points (x, y), `back` along +Z at (x, y), `right` along -X at (z, y),
        /// `top` along -Y at (x, z) and `bottom` along +Y at (x, z).
        var view: String?
        var path: [[Float]]?
        /// Points in space instead; each is put on the nearest surface.
        var near: [V3]?
        /// Offsets from the first point that the stroke then visits, for brushes that leave the surface.
        var drag: [V3]?
        var samples: Int?
        /// Press lightly at both ends.
        var taper: Bool?
        var radius: Float
        var strength: Float?
        var falloff: BrushFalloff?
        var hardness, spacing, pressureRadius: Float?
        var invert: Bool?
        var depth, pinch, volume, turn, autosmooth: Float?
        var group: Int32?
        var accumulate, frontOnly, connected, sameGroup: Bool?
    }

    var steps: [Step]
    /// Stop after this many steps, to look at the work so far.
    var stop: Int?

    static func round(_ v: V3, _ digits: Float) -> V3 { (v * digits).rounded(.toNearestOrEven) / digits }

    /// The stroke a step makes on the surface as it is.
    static func stroke(_ step: Step, on sculpt: Sculpt) throws -> SculptStroke {
        var marks: [(position: V3, normal: V3)] = []
        if let near = step.near {
            marks = near.compactMap { p in sculpt.closest(to: p).map { ($0.position, $0.normal) } }
        } else if let path = step.path {
            let points = path.map { V2($0[0], $0[1]) }
            var lengths: [Float] = [0]
            for i in points.indices.dropFirst() { lengths.append(lengths[i - 1] + ((points[i] - points[i - 1]) * (points[i] - points[i - 1])).sum().squareRoot()) }
            let total = lengths.last ?? 0
            let count = total == 0 ? 1 : step.samples ?? max(2, Int((total / (step.radius * 0.5)).rounded(.up)) + 1)
            for k in 0..<count {
                let along = count == 1 ? 0 : total * Float(k) / Float(count - 1)
                let i = min(points.count - 2, max(0, (lengths.firstIndex { $0 > along } ?? points.count - 1) - 1))
                let q = total == 0 ? points[0] : points[i] + (points[i + 1] - points[i]) * ((along - lengths[i]) / max(lengths[i + 1] - lengths[i], 1e-9))
                let ray: (origin: V3, direction: V3)
                switch step.view ?? "front" {
                case "front": ray = (V3(q.x, q.y, 5), V3(0, 0, -1))
                case "back": ray = (V3(q.x, q.y, -5), V3(0, 0, 1))
                case "right": ray = (V3(5, q.y, q.x), V3(-1, 0, 0))
                case "top": ray = (V3(q.x, 5, q.y), V3(0, -1, 0))
                case "bottom": ray = (V3(q.x, -5, q.y), V3(0, 1, 0))
                default: throw ModelingError("No view named \(step.view ?? "")")
                }
                if let hit = sculpt.raycast(from: ray.origin, direction: ray.direction, frontOnly: true) { marks.append((hit.position, hit.normal)) }
            }
        }
        guard let first = marks.first else { throw ModelingError("The step \(step.note ?? step.brush.rawValue) misses the surface") }
        var samples = marks.enumerated().map { i, mark in
            let t = marks.count == 1 ? 0.5 : Float(i) / Float(marks.count - 1)
            let pressure = step.taper == true ? 0.3 + 0.7 * sinf(.pi * t) : 1
            return BrushSample(round(mark.position, 1e5), normal: round(mark.normal, 1e4), pressure: (pressure * 100).rounded() / 100)
        }
        if let drag = step.drag {
            samples = [samples[0]] + drag.map { BrushSample(round(first.position + $0, 1e5)) }
        }
        var result = SculptStroke(step.brush, BrushStroke(samples: samples, radius: step.radius, strength: step.strength ?? 0.5,
                                                          falloff: step.falloff ?? .smooth, hardness: step.hardness ?? 0,
                                                          spacing: step.spacing ?? 0.2, pressureRadius: step.pressureRadius ?? 0,
                                                          symmetry: BrushSymmetry(mirror: ["x"])),
                                  invert: step.invert ?? false, depth: step.depth, pinch: step.pinch, autosmooth: step.autosmooth ?? 0,
                                  accumulate: step.accumulate, frontOnly: step.frontOnly ?? false, connected: step.connected ?? false,
                                  group: step.group)
        result.volume = step.volume
        result.turn = step.turn
        result.sameGroup = step.sameGroup ?? false
        return result
    }
}

final class SculptHeadTests: XCTestCase {
    /// The three sides the head is judged from, the back, and the face from close by.
    static func draw(_ sculpt: Sculpt, _ name: String, size: Int = 600) throws {
        let portrait = V3(-0.5, 0.45, 0.75)
        try SculptFixtures.show(sculpt, "\(name)-front", yaw: 0, pitch: -0.03, size: size, key: portrait, plain: true)
        try SculptFixtures.show(sculpt, "\(name)-three-quarter", yaw: 0.7, pitch: -0.12, size: size, key: portrait, plain: true)
        try SculptFixtures.show(sculpt, "\(name)-side", yaw: .pi / 2, pitch: -0.03, size: size, key: portrait, plain: true)
        try SculptFixtures.show(sculpt, "\(name)-back", yaw: 2.6, pitch: -0.1, size: size, key: portrait, plain: true)
        let (low, high) = sculpt.bounds, face = V3(0, low.y + (high.y - low.y) * 0.55, high.z * 0.6)
        try SculptFixtures.show(sculpt, "\(name)-face", yaw: -0.35, pitch: -0.05, zoom: 2, target: face, size: size, raking: true, plain: true)
        if let folder = SculptFixtures.pictures {
            try SculptFixtures.relief(sculpt, direction: V3(0, 0, -1), center: V3(0, face.y - 0.03, 0), span: 0.16, size: 500)
                .write(to: folder.appendingPathComponent("\(name)-relief-face.png"))
            try SculptFixtures.relief(sculpt, direction: V3(-1, 0, 0), center: V3(0, face.y - 0.02, -0.01), span: 0.1, size: 500)
                .write(to: folder.appendingPathComponent("\(name)-relief-ear.png"))
        }
        try SculptFixtures.show(sculpt, "\(name)-ear", yaw: 1.9, pitch: -0.05, zoom: 2, target: V3(high.x * 0.8, face.y, 0), size: size, key: V3(-0.6, 0.4, 0.5), plain: true)
    }

    /// The fixture replays to the surface it was written from, and that surface has a head's features where a
    /// head has them.
    func testTheHeadReplaysAndIsAHead() throws {
        let head = try SculptHead.load()
        XCTAssertGreaterThanOrEqual(head.strokes.count, 60)
        for stroke in head.strokes { XCTAssertEqual(stroke.stroke.symmetry, BrushSymmetry(mirror: ["x"]), "\(stroke.brush) is not mirrored in X") }
        // Every brush but `restore` and `simplify`, which have nothing to change on a fresh fixed-topology surface.
        XCTAssertEqual(Set(head.strokes.map(\.brush)), Set(SculptBrush.allCases).subtracting([.restore, .simplify]))
        let start = try head.start(), sculpt = try head.sculpt()
        XCTAssertEqual(sculpt.vertexCount, head.vertices)
        XCTAssertGreaterThan(sculpt.vertexCount, 300_000)
        XCTAssertEqual(sculpt.key, head.key, "replaying the strokes gives another surface than the one the file was written from")
        SculptFixtures.assertSound(sculpt, "head")

        // Every vertex has a twin across X. The base, once subdivided, is its own mirror image to within
        // rounding and not to the bit, so the twins are found by where they are and compared the same way.
        let pairs = SculptFixtures.mirrorPairs(start, within: 1e-6)
        var apart: Float = 0, alone = 0, masked = 0
        for (v, w) in pairs.enumerated() {
            guard w >= 0 else { alone += 1; continue }
            let q = sculpt.position(w)
            apart = max(apart, length(sculpt.position(v) - V3(-q.x, q.y, q.z)))
            if abs(sculpt.mask(v) - sculpt.mask(w)) > 1e-5 { masked += 1 }
        }
        XCTAssertEqual(alone, 0, "vertices without a twin across X")
        XCTAssertLessThan(apart, 2e-6, "vertices are not mirror images of each other")
        XCTAssertEqual(masked, 0, "masks are not mirror images of each other")
        XCTAssertEqual(sculpt.masks.max(), 0)
        XCTAssertTrue(Set(sculpt.faceGroups).isSuperset(of: [2, 3]), "the ears and the lips are face groups")

        // Features, read off the surface the way a person looks at it: from the front, how far forward it reaches.
        func front(_ x: Float, _ y: Float) throws -> Float {
            try XCTUnwrap(sculpt.raycast(from: V3(x, y, 5), direction: V3(0, 0, -1)), "nothing at \(x), \(y) from the front").position.z
        }
        func side(_ z: Float, _ y: Float) throws -> Float {
            try XCTUnwrap(sculpt.raycast(from: V3(5, y, z), direction: V3(-1, 0, 0)), "nothing at \(z), \(y) from the side").position.x
        }
        let nose = try front(0, -0.046), cheek = try front(0.035, -0.046), forehead = try front(0, 0.06)
        XCTAssertGreaterThan(nose, cheek + 0.015, "the nose stands out from the cheeks")
        XCTAssertGreaterThan(nose, forehead + 0.008, "the tip of the nose is the foremost point of the face")
        XCTAssertEqual((0..<sculpt.vertexCount).map { sculpt.position($0).z }.max()!, nose, accuracy: 0.004)
        let socket = try front(0.035, -0.009), brow = try front(0.035, 0.022), cheekbone = try front(0.05, -0.03)
        XCTAssertLessThan(socket, brow - 0.004, "the eye sits under the brow")
        XCTAssertLessThan(socket, try front(0, -0.004) - 0.004, "the eye sits behind the bridge of the nose")
        XCTAssertGreaterThan(cheekbone, try front(0.05, -0.065), "the cheekbone stands over the hollow of the cheek")
        let parting = try front(0, -0.0835), upper = try front(0, -0.076), lower = try front(0, -0.091)
        XCTAssertLessThan(parting, upper - 0.001, "the mouth parts the lips")
        XCTAssertLessThan(parting, lower - 0.001, "the mouth parts the lips")
        XCTAssertGreaterThan(try front(0, -0.114), try front(0, -0.106) + 0.001, "the chin stands out under the lip")
        // Ears stand out from the side of the head, the same on both sides.
        let ear = try side(-0.016, -0.01), ahead = try side(0.02, -0.01), behind = try side(-0.045, -0.01)
        XCTAssertGreaterThan(ear, ahead + 0.004, "the ear stands out from the cheek")
        XCTAssertGreaterThan(ear, behind + 0.004, "the ear stands out from the skull behind it")
        XCTAssertEqual(try XCTUnwrap(sculpt.raycast(from: V3(-5, -0.01, -0.016), direction: V3(1, 0, 0))).position.x, -ear, accuracy: 1e-6)
        // A neck, much narrower than the skull, carries the head.
        let (low, high) = sculpt.bounds
        XCTAssertLessThan(low.y, -0.19)
        XCTAssertGreaterThan(high.y, 0.1)
        XCTAssertLessThan(try side(-0.02, -0.19), 0.6 * (try side(-0.02, 0.03)), "the neck is narrower than the skull")
    }

    /// Pictures of the fixture from three sides and close by, for a person to look at.
    func testPicturesOfTheHead() throws {
        try XCTSkipIf(SculptFixtures.pictures == nil, "Set MERIDIAN_SCULPT_PICTURES to a folder for pictures of the head")
        try Self.draw(try SculptHead.load().sculpt(), "head")
    }

    /// Turns the recipe into the fixture. Run it after changing the recipe:
    /// `MERIDIAN_SCULPT_HEAD=write MERIDIAN_SCULPT_PICTURES=<folder> swift test -c release --filter SculptHeadTests/testWriteTheHead`.
    /// `MERIDIAN_SCULPT_HEAD` may also name another recipe file, and then the fixture is left alone.
    func testWriteTheHead() throws {
        let wish = ProcessInfo.processInfo.environment["MERIDIAN_SCULPT_HEAD"]
        try XCTSkipIf(wish == nil, "Set MERIDIAN_SCULPT_HEAD=write to rebuild the head from its recipe")
        let source = wish == "write" ? SculptHead.recipe : URL(fileURLWithPath: wish!)
        let recipe = try JSONDecoder().decode(SculptHeadRecipe.self, from: Data(contentsOf: source))
        // One level here and six when the sculpt is built: seven in all, which is one more than a sculpt takes at once.
        let cube = try SculptFixtures.ball(2, radius: 0.1, round: false).subdivided(levels: 1)
        var head = SculptHead(about: "A head sculpted by hand from a cube of 0.2 m subdivided seven times: once in the base listed here, "
                                + "six more when it is built. Y is up, the face looks along +Z, meters. Build the base, then apply the "
                                + "strokes in order. Written from sculpt-head.recipe.json by SculptHeadTests.testWriteTheHead.",
                              base: .init(positions: cube.positions, faces: (0..<cube.faceCount).map(cube.faceVertices), subdivide: 6),
                              strokes: [], vertices: 0, key: "")
        var sculpt = try head.start()
        for (i, step) in recipe.steps.prefix(recipe.stop ?? .max).enumerated() {
            let stroke = try SculptHeadRecipe.stroke(step, on: sculpt)
            let before = sculpt
            try sculpt.apply(stroke)
            head.strokes.append(stroke)
            let moved = SculptFixtures.largestMove(before, sculpt) * 1000
            print(String(format: "%3d %@ %d samples, moved up to %.2f mm  %@", i + 1, step.brush.rawValue as NSString, stroke.stroke.samples.count, moved,
                         (step.note ?? "") as NSString))
        }
        SculptFixtures.assertSound(sculpt, "head")
        head.vertices = sculpt.vertexCount
        head.key = sculpt.key
        let text = try head.text()
        let again = try JSONDecoder().decode(SculptHead.self, from: Data(text.utf8))
        XCTAssertEqual(again.strokes, head.strokes, "the file does not hold the strokes exactly")
        XCTAssertEqual(try again.sculpt().key, head.key, "replaying the file gives another surface")
        if wish == "write" { try Data(text.utf8).write(to: SculptHead.url, options: .atomic) }
        try Self.draw(sculpt, "head")
    }
}
