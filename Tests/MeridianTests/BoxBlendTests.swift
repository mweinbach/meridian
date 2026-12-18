#if canImport(Metal)
import Metal
#endif
import XCTest
@_spi(MeridianShaders) @testable import Meridian

/// Every renderer, path tracers included, by name.
private enum Renderers {
    static func all(samples: Int = 32, bounces: Int = 2) throws -> [(name: String, render: Rasterisers.Render)] {
        var list = try Rasterisers.all()
        let cpu = RayRenderer()
        list.append(("path", { try cpu.render($0, settings: $1, samples: samples, bounces: bounces) }))
        #if os(macOS)
        if let device = MTLCreateSystemDefaultDevice(), device.supportsRaytracing,
           device.argumentBuffersSupport == .tier2, device.readWriteTextureSupport == .tier2 {
            let metal = try MetalRayRenderer()
            list.append(("metal path", { try metal.render($0, settings: $1, samples: samples, bounces: bounces) }))
        }
        #endif
        return list
    }
}

/// Box projections that fade from one direction to the next.
final class BoxBlendTests: XCTestCase {
    private static let side = 64

    /// A map that repeats without a seam and looks different in every direction.
    private static func map(_ pixel: (Float, Float) -> V4) throws -> Texture2D {
        try Texture2D(width: side, height: side, pixels: (0..<(side * side)).map { i in
            pixel((Float(i % side) + 0.5) / Float(side), (Float(i / side) + 0.5) / Float(side))
        })
    }

    private static func waves(_ u: Float, _ v: Float) -> (Float, Float, Float) {
        (0.5 + 0.4 * sinf(2 * .pi * u), 0.5 + 0.4 * sinf(2 * .pi * (2 * v + 0.2)), 0.5 + 0.4 * sinf(2 * .pi * (u + v)))
    }

    private func material() throws -> Material {
        let color = try Self.map { u, v in let w = Self.waves(u, v); return V4(w.0, w.1, w.2, 1) }
        let normal = try Self.map { u, v in
            let n = normalized(V3(0.6 * sinf(2 * .pi * u), 0.35 * cosf(2 * .pi * v), 1)) * 0.5 + V3(repeating: 0.5)
            return V4(n, 1)
        }
        let orm = try Self.map { u, v in let w = Self.waves(v, u); return V4(1, 0.4 + 0.6 * w.0, w.1 * 0.5, 1) }
        return Material(color: V3(repeating: 0.9), metallic: 1, roughness: 0.9, albedo: color, normalMap: normal, orm: orm)
    }

    /// An entity drawn as the game draws it, `mapping` and all.
    private func draws(_ mesh: String = "cube", material: Material, mapping: UVMapping, scale: V3 = V3(1.4, 1, 0.8),
                       yaw: Float = 0.5, pitch: Float = 0.4, roll: Float = 0.3) throws -> Draw {
        let game = Game(terrain: false)
        var entity = Entity(id: "rock", mesh: mesh, position: D3(0, 0, -4), scale: scale, yaw: yaw, pitch: pitch, roll: roll)
        entity.uv = mapping
        return game.draw(entity, mesh: try XCTUnwrap(game.mesh(mesh)), material: material, part: 0, eye: .zero)
    }

    private func scene(_ draws: [Draw]) -> RenderScene {
        RenderScene(camera: Camera(fovY: 0.6), draws: draws, sunDirection: normalized(V3(0.5, 0.7, 0.8)),
                    sunColor: V3(2, 2, 2), fogDensity: 0)
    }

    private func difference(_ a: HDRFrame, _ b: HDRFrame) -> Float {
        zip(a.pixels, b.pixels).reduce(Float(0)) { $0 + abs($1.0 - $1.1).sum() / 3 } / Float(a.pixels.count)
    }

    func testMappingsWithoutABlendAreWrittenAndReadAsBefore() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let plain = UVMapping(projection: .box, scale: V2(2, 3), offset: V2(0.5, 0), rotation: 1)
        let saved = #"{"offset":[0.5,0],"projection":"box","rotation":1,"scale":[2,3]}"#
        XCTAssertEqual(String(decoding: try encoder.encode(plain), as: UTF8.self), saved)
        XCTAssertEqual(try JSONDecoder().decode(UVMapping.self, from: Data(saved.utf8)), plain)
        var blended = plain
        blended.blend = 0.25
        XCTAssertEqual(try JSONDecoder().decode(UVMapping.self, from: encoder.encode(blended)), blended)
        XCTAssertTrue(blended.isValid && blended.blends && !plain.blends)
        for wrong: Float in [-0.1, 0.51, .nan] { XCTAssertFalse(UVMapping(projection: .box, blend: wrong).isValid) }
        XCTAssertFalse(UVMapping(projection: .planar, blend: 0.3).blends)
    }

    /// The mesh keeps its charts, for files and for renderers that only know
    /// coordinates, and surfaces that must read their maps once keep to them.
    /// glTF and USD cannot say "mix projections by the normal". A blended
    /// part is exported with a layout of its own and maps baked from the
    /// blend, unless asked not to; a part without a blend exports as before.
    func testExportsKeepTheChartsWithoutABlendOrWhenAskedTo() throws {
        func exported(_ blend: Float, bake: Bool) throws -> (glb: Data, usd: String) {
            let game = try exporting(blend)
            XCTAssertEqual(game.scene().draws.first?.material.boxBlend != nil, blend > 0)
            var options = USDExportOptions()
            options.bakeBlend = bake
            return (try game.exportGLB(entity: "rock", bakeBlend: bake), try game.exportUSD(options).layer)
        }
        let charted = try exported(0, bake: false)
        for (blend, bake) in [(Float(0), true), (0.3, false)] {
            let other = try exported(blend, bake: bake)
            XCTAssertEqual(charted.glb, other.glb, "blend \(blend), bake \(bake)")
            XCTAssertEqual(charted.usd, other.usd, "blend \(blend), bake \(bake)")
        }
        XCTAssertNotEqual(charted.glb, try exported(0.3, bake: true).glb)
    }

    func testGLBCarriesTheBlendWithoutItsLines() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-blend-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let blended = try exporting(0.3), charted = try exporting(0)
        let entity = try XCTUnwrap(blended.presentedEntity("rock"))
        let live = try XCTUnwrap(blended.draws(for: entity, eye: entity.position).first)
        func imported(_ game: Game) throws -> Draw {
            let part = try XCTUnwrap(Model(data: game.exportGLB(entity: "rock"), baseURL: folder).parts.first)
            return Draw(mesh: part.mesh, material: part.material, offset: .zero)
        }
        let baked = try imported(blended)
        XCTAssertTrue(baked.mesh.vertices.allSatisfy { (0...1).contains($0.uv.x) && (0...1).contains($0.uv.y) })
        XCTAssertEqual(baked.mesh.indices.count, live.mesh.indices.count, "the same triangles")
        try assertCarriesTheBlend(baked, of: live, "glTF")
        // The charted file, read the same way, is far off where projections turn.
        let lined = try compare(try imported(charted), with: live)
        XCTAssertGreaterThan(lined.colour.worst, 0.15, "the charted export shows no line: the test shows nothing")
    }

    func testUSDCarriesTheBlendWithoutItsLines() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-blend-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try exporting(0.3)
        let package = try game.exportUSD()
        XCTAssertEqual(Set(package.files.map(\.path)), ["textures/rock_color.png", "textures/rock_normal.png", "textures/rock_orm.png"])
        let url = folder.appendingPathComponent("export/rock.usda"), project = folder.appendingPathComponent("project")
        for path in [url.deletingLastPathComponent(), project] {
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        }
        try package.write(to: url)
        let fresh = Game(seed: 5, terrain: false)
        let report = try fresh.importUSD(from: url, assetRoot: project, options: USDImportOptions(name: "Rock"))
        XCTAssertTrue(report.warnings.isEmpty, "\(report.warnings)")
        let back = try XCTUnwrap(fresh.presentedEntity("rock")), source = try XCTUnwrap(game.presentedEntity("rock"))
        let draw = try XCTUnwrap(fresh.draws(for: back, eye: .zero).first)
        XCTAssertNil(draw.material.boxBlend)
        try assertCarriesTheBlend(draw, of: try XCTUnwrap(game.draws(for: source, eye: .zero).first), "USD")
    }

    /// A rock whose maps differ in every direction, mapped by a box turned
    /// every way, with `blend`.
    private func exporting(_ blend: Float) throws -> Game {
        let game = Game(terrain: false)
        let look = try material()
        game.register(texture: try XCTUnwrap(look.albedo), as: "Stone/color")
        game.register(texture: try XCTUnwrap(look.normalMap), as: "Stone/normal")
        game.register(texture: try XCTUnwrap(look.orm), as: "Stone/orm")
        var entity = Entity(id: "rock", mesh: "sphere", position: D3(0.3, 1, -0.2), scale: V3(1.4, 1, 0.8),
                            yaw: 0.5, pitch: 0.4, roll: 0.3)
        entity.texture = "Stone/color"
        entity.normalMap = "Stone/normal"
        entity.orm = "Stone/orm"
        entity.uv = UVMapping(projection: .box, rotation: 0.3, blend: blend)
        try game.upsert(entity)
        return game
    }

    private struct Gap {
        var colour = (worst: Float(0), mean: Float(0)), orm = (worst: Float(0), mean: Float(0))
        /// Cosine of the widest angle between normals, and its mean.
        var normal = (worst: Float(1), mean: Float(0))
        /// Points where two or three projections share the weight.
        var turning = 0, count = 0
    }

    /// What a file's coordinates and maps give at the middle of each of its
    /// triangles, against what the blend gives there on the live draw. Both
    /// draws are in the same place.
    private func compare(_ file: Draw, with live: Draw) throws -> Gap {
        let box = try XCTUnwrap(live.material.boxBlend), look = live.material
        let albedo = try XCTUnwrap(look.albedo), normals = try XCTUnwrap(look.normalMap), orm = try XCTUnwrap(look.orm)
        var gap = Gap()
        let v = file.mesh.vertices, indices = file.mesh.indices
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = v[Int(indices[i])], b = v[Int(indices[i + 1])], c = v[Int(indices[i + 2])]
            let p = file.transform((a.position + b.position + c.position) / 3)
            let n = file.transformNormal(a.normal + b.normal + c.normal)
            let uv = (a.uv + b.uv + c.uv) / 3
            let pa = file.transform(a.position), ab = file.transform(b.position) - pa, ac = file.transform(c.position) - pa
            let s = b.uv - a.uv, t = c.uv - a.uv, det = s.x * t.y - s.y * t.x
            guard det != 0 else { continue }
            let taps = BoxTaps(box, draw: live, position: p, normal: n, dx: .zero, dy: .zero)
            let local = V3(dot(live.rotate(box.x), n), dot(live.rotate(box.y), n), dot(live.rotate(box.z), n))
            if box.weights(local).max() < 0.99 { gap.turning += 1 }
            func add(_ x: Float, to entry: inout (worst: Float, mean: Float)) {
                entry.worst = max(entry.worst, x)
                entry.mean += x
            }
            let colour = try XCTUnwrap(file.material.albedo).sample(uv, lod: 0) - taps.sample(albedo)
            add(max(abs(colour.x), abs(colour.y), abs(colour.z)), to: &gap.colour)
            let rough = try XCTUnwrap(file.material.orm).sample(uv, lod: 0) - taps.sample(orm)
            add(max(abs(rough.x), abs(rough.y), abs(rough.z)), to: &gap.orm)
            // The file's texel turned on to the surface in its triangle's own
            // frame, the way the renderers turn a charted texel.
            let along = (ab * t.y - ac * s.y) / det, down = (ac * s.x - ab * t.x) / det
            let texel = try XCTUnwrap(file.material.normalMap).sample(uv, lod: 0)
            let m = V3(texel.x, texel.y, texel.z) * 2 - V3(repeating: 1)
            let tangent = normalized(along - n * dot(n, along)), bitangent = cross(n, tangent)
            let hand: Float = dot(bitangent, down) < 0 ? -1 : 1
            let turned = normalized(tangent * m.x + bitangent * (m.y * hand) + n * m.z)
            let cosine = dot(turned, taps.mapped(normals, around: n).normal)
            gap.normal.worst = min(gap.normal.worst, cosine)
            gap.normal.mean += cosine
            gap.count += 1
        }
        let count = Float(max(1, gap.count))
        gap.colour.mean /= count
        gap.orm.mean /= count
        gap.normal.mean = gap.normal.mean / count
        return gap
    }

    private func assertCarriesTheBlend(_ file: Draw, of live: Draw, _ label: String,
                                       file path: StaticString = #filePath, line: UInt = #line) throws {
        let gap = try compare(file, with: live)
        XCTAssertGreaterThan(gap.turning, gap.count / 10, "\(label): too few points where projections turn", file: path, line: line)
        // Eight-bit maps, read between texels.
        XCTAssertLessThan(gap.colour.worst, 0.015, "\(label) colour", file: path, line: line)
        XCTAssertLessThan(gap.colour.mean, 0.004, "\(label) colour", file: path, line: line)
        XCTAssertLessThan(gap.orm.worst, 0.015, "\(label) ORM", file: path, line: line)
        XCTAssertLessThan(gap.orm.mean, 0.004, "\(label) ORM", file: path, line: line)
        XCTAssertGreaterThan(gap.normal.worst, 0.999, "\(label) normal", file: path, line: line)
        XCTAssertGreaterThan(gap.normal.mean, 0.9999, "\(label) normal", file: path, line: line)
    }

    func testChartsStayInTheMeshAndServeTheSurfacesThatCannotBlend() throws {
        let plain = UVMapping(projection: .box, rotation: 0.4), blended = UVMapping(projection: .box, rotation: 0.4, blend: 0.3)
        let look = try material()
        let a = try draws("sphere", material: look, mapping: plain), b = try draws("sphere", material: look, mapping: blended)
        XCTAssertEqual(a.mesh.vertices.map(\.uv), b.mesh.vertices.map(\.uv))
        XCTAssertEqual(a.mesh.indices, b.mesh.indices)
        XCTAssertNil(a.material.boxBlend)
        XCTAssertNotNil(b.material.boxBlend)
        XCTAssertNil(try draws(material: Material(), mapping: blended).material.boxBlend, "no map to blend")
        var cutout = look
        cutout.alphaCutoff = 0.5
        XCTAssertNil(try draws(material: cutout, mapping: blended).material.boxBlend)
        for kind in [SurfaceKind.standard, .foliage, .skin, .fabric, .glass, .hair, .eye, .liquid, .water, .terrain, .rain, .whitewater] {
            var other = look
            other.kind = kind
            let blends = try draws(material: other, mapping: blended).material.boxBlend != nil
            XCTAssertEqual(blends, [.standard, .foliage, .skin, .fabric, .glass].contains(kind), "\(kind)")
        }
    }

    /// On a flat face one projection has all the weight, and it must then be
    /// the chart the face had: same place, same size, same way round, same
    /// light off the normal map, however the object and its maps are turned.
    func testFlatFacesLookTheSameBlendedAsChartedInEveryRenderer() throws {
        let look = try material(), settings = try RenderSettings(width: 96, height: 72)
        let mappings = [UVMapping(projection: .box), UVMapping(projection: .box, scale: V2(1.5, 0.7), offset: V2(0.2, 0.1), rotation: 0.7),
                        UVMapping(projection: .box, scale: V2(-1.2, 1), rotation: -2)]
        for (name, render) in try Renderers.all() {
            for (i, mapping) in mappings.enumerated() {
                for turn: (Float, Float, Float) in [(0.5, 0, 0), (0.5, 0.4, 0.3), (2.7, -2.4, 1.9)] {
                    var blended = mapping
                    blended.blend = 0.35
                    let charted = try render(scene([draws(material: look, mapping: mapping, yaw: turn.0, pitch: turn.1, roll: turn.2)]), settings)
                    let frame = try render(scene([draws(material: look, mapping: blended, yaw: turn.0, pitch: turn.1, roll: turn.2)]), settings)
                    XCTAssertLessThan(difference(charted, frame), 0.002, "\(name), mapping \(i), turned \(turn)")
                }
            }
        }
    }

    /// Round the edge of a box no shared normal leans past, colour and normal
    /// change no faster than they do within a chart, and the charts do jump.
    func testNothingJumpsWhereTheProjectionTurns() throws {
        let look = try material()
        let blended = try draws("sphere", material: look, mapping: UVMapping(projection: .box, blend: 0.3), scale: V3(repeating: 2))
        let box = try XCTUnwrap(blended.material.boxBlend)
        let albedo = try XCTUnwrap(look.albedo), map = try XCTUnwrap(look.normalMap)
        let steps = 20_000
        for plane in 0..<3 {
            var last: (V3, V3)?, worst: Float = 0, bend: Float = 0, chart: Float = 0, lastChart: V3?
            for i in 0...steps {
                let t = 2 * Float.pi * Float(i) / Float(steps)
                // Circles that cross every side, off the axes so that all three directions meet.
                var n = V3.zero
                n[plane] = cosf(t)
                n[(plane + 1) % 3] = sinf(t)
                n[(plane + 2) % 3] = 0.62 * sinf(2 * t + 0.3)
                n = normalized(n)
                let taps = BoxTaps(box, draw: blended, position: blended.offset + n, normal: n, dx: .zero, dy: .zero)
                let now = (taps.rgb(albedo), taps.mapped(map, around: n).normal)
                XCTAssertEqual(length(now.1), 1, accuracy: 1e-4)
                XCTAssertGreaterThan(dot(now.1, n), 0)
                if let last {
                    worst = max(worst, length(now.0 - last.0))
                    bend = max(bend, length(now.1 - last.1))
                }
                last = now
                let local = V3(dot(blended.rotate(box.x), n), dot(blended.rotate(box.y), n), dot(blended.rotate(box.z), n))
                let w = box.weights(local)
                XCTAssertEqual(w.sum(), 1, accuracy: 1e-5)
                let axis = w.x >= max(w.y, w.z) ? 0 : w.y >= w.z ? 1 : 2
                let uv = box.place(local, axis: axis, sign: local[axis] < 0 ? -1 : 1), c = albedo.sample(uv, lod: 0)
                let single = V3(c.x, c.y, c.z)
                if let lastChart { chart = max(chart, length(single - lastChart)) }
                lastChart = single
            }
            XCTAssertLessThan(worst, 0.02, "colour, plane \(plane)")
            XCTAssertLessThan(bend, 0.02, "normal, plane \(plane)")
            XCTAssertGreaterThan(chart, 0.2, "one projection at a time no longer jumps: the test shows nothing")
        }
    }

    /// A texel that leans one way is turned on to the surface per projection.
    /// On a flat slope between two directions each frame is worked out here by
    /// hand, from where the map's first coordinate grows along the slope.
    func testNormalMapsAreBlendedInTheirOwnFrames() throws {
        let lean = normalized(V3(0.5, 0.2, 1)), texel = lean * 0.5 + V3(repeating: 0.5)
        var look = Material()
        look.normalMap = try Texture2D(width: 1, height: 1, pixels: [V4(texel, 1)])
        let draw = try draws("sphere", material: look, mapping: UVMapping(projection: .box, blend: 0.5),
                             scale: V3(repeating: 1), yaw: 0, pitch: 0, roll: 0)
        let n = normalized(V3(1, 0.9, 0.2))
        let found = BoxTaps(try XCTUnwrap(draw.material.boxBlend), draw: draw, position: draw.offset + n, normal: n,
                            dx: .zero, dy: .zero).mapped(try XCTUnwrap(look.normalMap), around: n).normal
        // The chart facing +X runs U along -Z and V along -Y; the one facing +Y runs U along X and V along Z.
        func turned(_ axis: V3, _ u: V3, _ v: V3) -> V3 {
            let along = u - axis * (dot(u, n) / dot(axis, n)), down = v - axis * (dot(v, n) / dot(axis, n))
            let t = normalized(along), b = cross(n, t) * (dot(cross(n, t), down) < 0 ? -1 : 1)
            return normalized(t * lean.x + b * lean.y + n * lean.z)
        }
        let x = turned(V3(1, 0, 0), V3(0, 0, -1), V3(0, -1, 0)), y = turned(V3(0, 1, 0), V3(1, 0, 0), V3(0, 0, 1))
        let wx = powf(0.5, 2), wy = powf(n.y - n.x + 0.5, 2)
        let expected = normalized(x * wx + y * wy)
        XCTAssertLessThan(n.x - 0.5, n.y)
        XCTAssertGreaterThan(n.x - 0.5, n.z, "the third direction must have no say here")
        XCTAssertLessThan(length(found - expected), 0.002)
        XCTAssertGreaterThan(length(x - y), 0.3, "the two frames must differ for this to show anything")
    }

    /// On a round surface much of the picture lies between directions. What
    /// the blend changes there is the same change in every renderer.
    ///
    /// The rasterisers light alike, so their whole change is held to the
    /// software rasteriser's. A path tracer lights by another model, and a
    /// change of roughness, metalness or normal shows differently under it:
    /// only its change of colour is held to the rasteriser's, and its whole
    /// change to the other path tracer's. At these sample counts the noise
    /// alone is about a tenth of the colour change and a quarter of the whole.
    /// The rasterisers' fitted sky, ground bounce and Fresnel put a change of
    /// colour about a third differently from a traced sky.
    func testRenderersMakeTheSameChangeOnARoundSurface() throws {
        let full = try material(), settings = try RenderSettings(width: 120, height: 120)
        var plain = full
        plain.normalMap = nil
        plain.orm = nil
        func change(_ render: Rasterisers.Render, _ look: Material) throws -> [V3] {
            func frame(_ blend: Float) throws -> HDRFrame {
                let mapping = UVMapping(projection: .box, rotation: 0.3, blend: blend)
                return try render(scene([draws("sphere", material: look, mapping: mapping, scale: V3(1.6, 1.9, 1.6))]), settings)
            }
            return zip(try frame(0.35).pixels, try frame(0).pixels).map { $0 - $1 }
        }
        func apart(_ a: [V3], _ b: [V3]) -> Float {
            zip(a, b).reduce(Float(0)) { $0 + abs($1.0 - $1.1).sum() } / a.reduce(Float(0)) { $0 + abs($1).sum() }
        }
        let renderers = try Renderers.all(samples: 64)
        let software = try XCTUnwrap(renderers.first).render
        let whole = try change(software, full), colour = try change(software, plain)
        XCTAssertGreaterThan(whole.reduce(Float(0)) { $0 + abs($1).sum() } / Float(whole.count * 3), 0.02, "the blend changes nothing")
        var traced = [[V3]]()
        for (name, render) in renderers.dropFirst() {
            if name.contains("path") {
                let difference = apart(colour, try change(render, plain))
                print("box blend, \(name): change of colour differs from the software rasteriser's by \(difference) of it")
                XCTAssertLessThan(difference, 0.4, name)
                traced.append(try change(render, full))
            } else {
                let difference = apart(whole, try change(render, full))
                print("box blend, \(name): change differs from the software rasteriser's by \(difference) of it")
                XCTAssertLessThan(difference, 0.15, name)
            }
        }
        if traced.count == 2 {
            let difference = apart(traced[0], traced[1])
            print("box blend: the path tracers' changes differ by \(difference) of the first")
            XCTAssertLessThan(difference, 0.45)
        }
    }

    /// A map on a round lamp, bright on one half of each repeat.
    private func lamp(_ blend: Float) throws -> Draw {
        var glow = Material(color: .zero, roughness: 1, emission: V3(2, 1.5, 1))
        glow.emissionMap = try Self.map { u, v in
            let on: Float = u < 0.5 ? 4 : 0.1
            return V4(on, on * (0.5 + 0.4 * sinf(2 * .pi * v)), on * 0.5, 1)
        }
        return try draws("sphere", material: glow, mapping: UVMapping(projection: .box, scale: V2(1.3, 0.9), rotation: 0.4, blend: blend),
                         scale: V3(1.2, 1.5, 1.2))
    }

    /// The glow itself, with no light on the lamp to hide a difference.
    func testEveryRendererDrawsTheSameBlendedGlow() throws {
        let settings = try RenderSettings(width: 96, height: 96), draw = try lamp(0.35)
        var dark = scene([draw])
        dark.sunColor = .zero
        let world = RayCache().world([draw]), camera = dark.camera, slope = tanf(camera.fovY * 0.5)
        for (name, render) in try Renderers.all(samples: 16, bounces: 1) {
            let frame = try render(dark, settings)
            var sum: Float = 0, count: Float = 0
            for y in stride(from: 4, to: 92, by: 4) {
                for x in stride(from: 4, to: 92, by: 4) {
                    let ray = normalized(camera.forward + camera.right * ((Float(x) + 0.5) / 48 - 1) * slope
                                         + camera.up * (1 - (Float(y) + 0.5) / 48) * slope)
                    guard let hit = world.hit(origin: .zero, direction: ray, minimum: 0.01, maximum: 100) else { continue }
                    // Edges of the map and of the lamp are filtered differently: take the middle of even patches.
                    let expected = draw.material.emitted(draw, triangle: hit.triangle, at: V2(hit.weights.y, hit.weights.z))
                    guard dot(hit.normal, ray) < -0.4 else { continue }
                    sum += abs(frame.pixels[y * 96 + x] - expected).sum() / 3
                    count += expected.sum() / 3
                }
            }
            print("box blend, \(name): glow off by \(sum / count)")
            XCTAssertLessThan(sum / count, 0.08, name)
        }
    }

    /// The lists both path tracers sample hold the light the lamp is seen to
    /// give: with and without them the floor gets the same. The Metal path
    /// tracer has no switch for its list, and its floor here sits 5 to 10
    /// percent under the CPU's with or without a blend, so it is held to the
    /// CPU's change from a charted lamp to a blended one instead.
    func testPathTracersSampleTheBlendedGlowTheySee() throws {
        let settings = try RenderSettings(width: 16, height: 16)
        func room(_ blend: Float) throws -> RenderScene {
            let floor = Draw(mesh: EmissionRoom.quad(V3(-3, -3, -7), V3(3, -3, -7), V3(3, 3, -7), V3(-3, 3, -7), normal: V3(0, 0, 1)),
                             material: Material(color: V3(repeating: 0.8), roughness: 1), offset: V3(1.6, 0, 0))
            return RenderScene(camera: Camera(yaw: -0.28, fovY: 0.2), draws: [try lamp(blend), floor], sunColor: .zero, fogDensity: 0)
        }
        func mean(_ set: RenderScene, _ sampling: Bool, _ samples: Int) throws -> Float {
            let renderer = RayRenderer()
            renderer.samplesLights = sampling
            return EmissionRoom.mean(try renderer.render(set, settings: settings, samples: samples, bounces: 1))
        }
        let blended = try room(0.35), charted = try room(0)
        let sampled = try mean(blended, true, 256), found = try mean(blended, false, 4096)
        XCTAssertEqual(sampled, found, accuracy: found * 0.03)
        for (name, render) in try Renderers.all(samples: 2048, bounces: 1) where name == "metal path" {
            let cpu = found / (try mean(charted, false, 4096))
            let metal = EmissionRoom.mean(try render(blended, settings)) / EmissionRoom.mean(try render(charted, settings))
            XCTAssertEqual(metal, cpu, accuracy: 0.015)
        }
    }

    /// The lights a rasteriser makes of the lamp have the power of the glow it
    /// draws, and are made again when the blend changes.
    func testLightsFittedToABlendedGlowCarryItsPower() throws {
        var totals = [Float]()
        for blend: Float in [0, 0.35] {
            let draw = try lamp(blend), mesh = draw.mesh
            var power: Float = 0
            for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                let p = (0..<3).map { mesh.vertices[Int(mesh.indices[i + $0])].position * draw.scale }
                let area = 0.5 * length(cross(p[1] - p[0], p[2] - p[0]))
                var light: Float = 0
                for at in [V2(1, 1) / 6, V2(4, 1) / 6, V2(1, 4) / 6] { light += rayLuminance(draw.material.emitted(draw, triangle: i, at: at)) / 3 }
                power += .pi * area * light
            }
            let lights = EmitterLights(RenderScene(camera: Camera(), draws: [draw])).lights
            let fitted = lights.reduce(Float(0)) { $0 + $1.range.z }
            XCTAssertEqual(fitted, power, accuracy: power * 0.05, "blend \(blend)")
            totals.append(fitted)
        }
        XCTAssertGreaterThan(abs(totals[0] - totals[1]), totals[0] * 0.001, "the same lights for a different glow")
    }

    /// A scene can mix blended and charted draws in any order, in front of
    /// glass and under emitters, and each is drawn with its own shader.
    func testMixedDrawsKeepTheirOwnProjection() throws {
        let look = try material(), settings = try RenderSettings(width: 96, height: 64)
        let charted = UVMapping(projection: .box), blended = UVMapping(projection: .box, blend: 0.35)
        let game = Game(terrain: false)
        func ball(_ x: Double, _ mapping: UVMapping) throws -> Draw {
            var entity = Entity(id: "ball \(x)", mesh: "sphere", position: D3(x, 0, -5), scale: V3(repeating: 0.9))
            entity.uv = mapping
            return game.draw(entity, mesh: try XCTUnwrap(game.mesh("sphere")), material: look, part: 0, eye: .zero)
        }
        let lamp = Draw(mesh: .cube(), material: Material(color: .zero, emission: V3(3, 3, 3)), offset: V3(0, 1.3, -5), scale: V3(1, 0.05, 1))
        for (name, render) in try Rasterisers.all() {
            for extra in [[], [lamp]] {
                let left = try render(scene([ball(-1, blended)] + extra), settings), right = try render(scene([ball(1, charted)] + extra), settings)
                let both = try render(scene([ball(-1, blended), ball(1, charted)] + extra), settings)
                let turned = try render(scene([ball(1, charted), ball(-1, blended)] + extra), settings)
                // Each ball's own middle, clear of what the other one does to the light.
                for y in 28..<36 {
                    for x in 18..<26 { XCTAssertLessThan(length(both.pixels[y * 96 + x] - left.pixels[y * 96 + x]), 0.02, "\(name) \(x) \(y)") }
                    for x in 70..<78 { XCTAssertLessThan(length(both.pixels[y * 96 + x] - right.pixels[y * 96 + x]), 0.02, "\(name) \(x) \(y)") }
                }
                XCTAssertLessThan(difference(both, turned), 1e-5, name)
            }
        }
    }
}
