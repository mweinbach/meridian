import Foundation
import XCTest
@testable import Meridian
#if canImport(MetalKit)
import Metal
#endif

/// Live textures, canvas revisions, the paint display and the rough edges
/// of strokes that Studio's paint mode depends on.
final class SurfacePaintLiveTests: XCTestCase {
    /// Where pictures go when MERIDIAN_PAINT_PICTURES names a folder.
    private static var pictures: URL? {
        ProcessInfo.processInfo.environment["MERIDIAN_PAINT_PICTURES"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private static func save(_ data: Data, _ name: String) throws {
        guard let folder = pictures else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent(name))
    }

    private static func png(_ width: Int, _ height: Int, _ pixel: (Int, Int) -> SIMD3<UInt8>) -> Data {
        let output = PNGScanlines(width: width, height: height, format: .rgb, compress: false)
        for y in 0..<height {
            var row = [UInt8]()
            row.reserveCapacity(width * 3)
            for x in 0..<width {
                let p = pixel(x, y)
                row += [p.x, p.y, p.z]
            }
            output.append(row)
        }
        return output.finish()
    }

    private func cube(_ size: Int = 256) throws -> PaintSurface {
        let mesh = try Mesh.cube().uvUnwrapped(MeshUnwrapOptions(method: .angle, resolution: size, margin: 6)).mesh
        return try PaintSurface(parts: [(0, mesh)])
    }

    /// A unit square facing +Z whose texture covers it exactly.
    private func plate() throws -> PaintSurface {
        let n = V3(0, 0, 1)
        let vertices = [V2(0, 0), V2(1, 0), V2(1, 1), V2(0, 1)].map { q in
            Vertex(position: V3(q.x - 0.5, 0.5 - q.y, 0), normal: n, uv: q)
        }
        return try PaintSurface(parts: [(0, Mesh(vertices: vertices, indices: [0, 2, 1, 0, 3, 2]))])
    }

    private func stroke(_ points: [V3], radius: Float, values: PaintValues = PaintValues(color: V3(1, 0, 0)), flow: Float = 1,
                        hardness: Float = 0, falloff: BrushFalloff = .smooth, spacing: Float = 0.2) -> PaintStroke {
        PaintStroke(brush: BrushStroke(samples: points.map { BrushSample($0, normal: V3(0, 0, 1)) }, radius: radius, strength: flow,
                                       falloff: falloff, hardness: hardness, spacing: spacing), values: values)
    }

    // MARK: Live textures

    func testLiveTextureKeepsEveryLevelAndEverySnapshot() throws {
        let side = 300
        let live = try LiveTexture(width: side, height: side, sRGB: true, filling: SIMD4(10, 20, 30, 255), threads: 3)
        XCTAssertEqual(live.levelCount, 9)
        XCTAssertEqual(live.tileCount, 25)
        let before = live.texture
        XCTAssertTrue(before === live.texture, "no change, same snapshot")
        XCTAssertTrue(before.isLive)
        // Write a pattern into a few tiles.
        let pattern: @Sendable (Int, Int) -> SIMD4<UInt8> = { x, y in SIMD4(UInt8(x & 255), UInt8(y & 255), UInt8((x * y) & 255), 255) }
        let written = [0, 6, 12, 24]
        live.update(tiles: written) { tile, texels in
            let across = 5, x0 = (tile % across) * 64, y0 = (tile / across) * 64
            for y in 0..<64 { for x in 0..<64 { texels[y * 64 + x] = pattern(x0 + x, y0 + y) } }
        }
        let after = live.texture
        XCTAssertFalse(before === after)
        // The old snapshot still shows the fill everywhere.
        XCTAssertEqual(before.levels[0][0], Texture2D.Level(validatedWidth: 1, height: 1, storage: .rgba8([SIMD4(10, 20, 30, 255)], sRGB: true))[0])
        // The new top level holds the pattern in written tiles and the fill elsewhere.
        var expected = [SIMD4<UInt8>](repeating: SIMD4(10, 20, 30, 255), count: side * side)
        for tile in written {
            let x0 = (tile % 5) * 64, y0 = (tile / 5) * 64
            for y in y0..<min(side, y0 + 64) { for x in x0..<min(side, x0 + 64) { expected[y * side + x] = pattern(x, y) } }
        }
        guard case .tiled(let top) = after.levels[0].storage else { return XCTFail("live levels are paged") }
        XCTAssertEqual(top.rows, expected)
        // Every level below is the 2 by 2 box of the one above, colour averaged in linear light.
        var above = expected, w = side, h = side
        for level in 1..<after.levels.count {
            let nw = max(1, w / 2), nh = max(1, h / 2)
            var reduced = [SIMD4<UInt8>](repeating: .zero, count: nw * nh)
            for y in 0..<nh {
                for x in 0..<nw {
                    let xs = [min(w - 1, 2 * x), min(w - 1, 2 * x + 1)], ys = [min(h - 1, 2 * y), min(h - 1, 2 * y + 1)]
                    let four = ys.flatMap { yy in xs.map { above[yy * w + $0] } }
                    var out = SIMD4<UInt8>.zero
                    for k in 0..<3 {
                        out[k] = LiveTexture.encode(four.reduce(0) { $0 + TextureTransfer.byte[Int($1[k])] } * 0.25)
                    }
                    out.w = UInt8((four.reduce(0) { $0 + Int($1.w) } + 2) / 4)
                    reduced[y * nw + x] = out
                }
            }
            guard case .tiled(let pages) = after.levels[level].storage else { return XCTFail("level \(level) is paged") }
            XCTAssertEqual(pages.rows, reduced, "level \(level)")
            (above, w, h) = (reduced, nw, nh)
        }
        // Sampling reads the pages like any byte texture.
        let flat = Texture2D(liveLevels: [Texture2D.Level(validatedWidth: side, height: side, storage: .rgba8(expected, sRGB: true))])
        for uv in [V2(0.1, 0.1), V2(0.5, 0.6), V2(0.93, 0.97)] {
            XCTAssertEqual(after.sample(uv, lod: 0), flat.sample(uv, lod: 0))
        }
    }

    func testLiveTextureGivesNewVersionsOnlyToChangedPages() throws {
        let live = try LiveTexture(width: 512, height: 256, sRGB: false)
        let first = try XCTUnwrap(live.texture.livePages)
        live.update(tiles: [9]) { _, texels in texels.update(repeating: SIMD4(255, 0, 0, 255)) }
        let second = try XCTUnwrap(live.texture.livePages)
        for level in first.indices {
            let changed = first[level].versions.indices.filter { first[level].versions[$0] != second[level].versions[$0] }
            // Tile 9 is at column 1, row 1 of 8 by 4; each level below holds its corner.
            let expected: [Int]
            switch level {
            case 0: expected = [9]
            case 1: expected = [0]
            default: expected = [0]
            }
            XCTAssertEqual(changed, expected, "level \(level)")
        }
    }

    // MARK: Revisions

    func testRestoreSwapsTilesBackWithoutReplaying() throws {
        let surface = try cube(1024)
        let document = SurfacePaint(name: "c", source: "c", width: 1024, height: 1024,
                                    layers: [PaintLayer(name: "a", kind: .paint), PaintLayer(name: "b", kind: .paint)])
        let canvas = try SurfacePaintCanvas(document: document, surface: surface, textures: { _ in nil })
        try canvas.paint([stroke([V3(-0.3, 0.1, 0.5), V3(0.3, -0.1, 0.5)], radius: 0.12)], layer: "a")
        let base = canvas.maps(), start = canvas.checkpoint()
        _ = canvas.takeChangedTiles()
        // A live stroke, then a stack edit as an agent would make it.
        let live = try canvas.beginStroke(PaintStroke(brush: BrushStroke(samples: [], radius: 0.1, strength: 0.7),
                                                      values: PaintValues(color: V3(0, 0, 1), roughness: 0.2)), layer: "b")
        for k in 0...12 { live.add(BrushSample(V3(-0.4 + Float(k) * 0.06, 0.2, 0.5), normal: V3(0, 0, 1))) }
        live.finish()
        let painted = canvas.checkpoint(), paintedMaps = canvas.maps()
        var edited = canvas.document
        try edited.replaceLayer(PaintLayer(name: "b", kind: .paint, opacity: 0.5, blend: .multiply))
        _ = try canvas.update(edited)
        let editedMaps = canvas.maps()
        XCTAssertNotEqual(editedMaps, paintedMaps)
        // Back to the painted state: only a change of how layers combine recomposites every tile.
        let back = try canvas.restore(painted)
        XCTAssertEqual(Set(back), Set(canvas.atlas.coveredTiles.map { Int($0) }).union(back))
        XCTAssertEqual(canvas.maps(), paintedMaps)
        XCTAssertEqual(canvas.document, painted.document)
        // Back to the start: only the stroke's tiles are composited again.
        _ = canvas.takeChangedTiles()
        let undone = try canvas.restore(start)
        XCTAssertFalse(undone.isEmpty)
        XCTAssertLessThan(undone.count, canvas.atlas.coveredTiles.count)
        XCTAssertEqual(canvas.maps(), base)
        XCTAssertEqual(canvas.document.layers[1].strokes ?? [], [])
        // And forward again to the stroke, then paint on: the redone tiles are the ones the stroke left.
        try canvas.restore(painted)
        XCTAssertEqual(canvas.maps(), paintedMaps)
        try canvas.paint([stroke([V3(0, 0, 0.5)], radius: 0.05)], layer: "b")
        // The revision still holds the tiles as they were when it was taken.
        try canvas.restore(painted)
        XCTAssertEqual(canvas.maps(), paintedMaps)
        // A fresh canvas from the painted document gives the same bytes.
        let fresh = try SurfacePaintCanvas(document: painted.document, surface: surface, textures: { _ in nil })
        XCTAssertEqual(fresh.maps(), paintedMaps)
    }

    func testRestoreUndoesFlattenAndRefusesAnotherCanvas() throws {
        let surface = try cube()
        let document = SurfacePaint(name: "c", source: "c", width: 256, height: 256, layers: [PaintLayer(name: "a", kind: .paint)])
        let canvas = try SurfacePaintCanvas(document: document, surface: surface, textures: { _ in nil })
        try canvas.paint([stroke([V3(0, 0, 0.5), V3(0.2, 0.1, 0.5)], radius: 0.1)], layer: "a")
        let before = canvas.checkpoint(), maps = canvas.maps()
        let files = try canvas.flattenOutputs(["a"])
        XCTAssertNotNil(files["layers/a.tiles"])
        XCTAssertEqual(files["color.png"], maps["color"])
        XCTAssertNotNil(files[SurfacePaintCanvas.cacheFile])
        XCTAssertNil(canvas.document.layers[0].strokes)
        XCTAssertTrue(try canvas.restore(before).isEmpty, "flattening changes no texel")
        XCTAssertEqual(canvas.document.layers[0].strokes?.count, 1)
        let other = try SurfacePaintCanvas(document: document, surface: surface, textures: { _ in nil })
        XCTAssertThrowsError(try other.restore(before))
    }

    func testLayerEditsMatchWhatTheyName() throws {
        var document = SurfacePaint(name: "d", source: "s", width: 256, height: 256, layers: [
            PaintLayer(name: "base", kind: .fill, fill: PaintFill(values: PaintValues(roughness: 0.4))),
            PaintLayer(name: "group", kind: .group, layers: [PaintLayer(name: "inner", kind: .paint)]),
        ])
        try document.addLayers([PaintLayer(name: "top", kind: .paint)])
        try document.addLayers([PaintLayer(name: "deep", kind: .paint)], group: "group")
        XCTAssertEqual(document.allLayers.map(\.name), ["base", "group", "inner", "deep", "top"])
        try document.moveLayer("top", to: 0, group: "group")
        XCTAssertEqual(document.allLayers.map(\.name), ["base", "group", "top", "inner", "deep"])
        let copy = try document.duplicateLayer("group")
        XCTAssertEqual(copy, "group copy")
        XCTAssertEqual(document.layers.map(\.name), ["base", "group", "group copy"])
        XCTAssertEqual(document.layer("group copy")?.layers?.map(\.name), ["top copy", "inner copy", "deep copy"])
        try document.renameLayer("deep", to: "lowest")
        XCTAssertThrowsError(try document.renameLayer("lowest", to: "base"))
        XCTAssertEqual(document.removeLayer("lowest")?.name, "lowest")
        XCTAssertNil(document.removeLayer("lowest"))
        XCTAssertEqual(document.freeLayerName("base"), "base 2")
        XCTAssertThrowsError(try document.moveLayer("base", to: 9))
        try document.validate()
    }

    // MARK: Display

    func testDisplayMirrorsTheMapsAndShowsOneChannelFlat() throws {
        let surface = try cube()
        let document = SurfacePaint(name: "c", source: "c", width: 256, height: 256,
                                    layers: [PaintLayer(name: "a", kind: .paint, mask: PaintMask(base: 0.25))])
        let canvas = try SurfacePaintCanvas(document: document, surface: surface, textures: { _ in nil })
        let display = try SurfacePaintDisplay(canvas: canvas)
        func top(_ texture: Texture2D) -> [SIMD4<UInt8>] {
            guard case .tiled(let pages) = texture.levels[0].storage else { return [] }
            return pages.rows
        }
        func rows(_ buffer: UnsafeMutableBufferPointer<SIMD4<UInt8>>) -> [SIMD4<UInt8>] {
            (0..<(256 * 256)).map { buffer[canvas.atlas.index($0 % 256, $0 / 256)] }
        }
        let shown = display.look.color
        try canvas.paint([stroke([V3(-0.2, 0, 0.5), V3(0.2, 0.1, 0.5)], radius: 0.1,
                                 values: PaintValues(color: V3(0, 1, 0), roughness: 0.1, metallic: 1))], layer: "a")
        let tiles = display.update()
        XCTAssertFalse(tiles.isEmpty)
        XCTAssertLessThan(tiles.count, canvas.tileCount)
        XCTAssertEqual(top(display.look.color), rows(canvas.composite.color))
        XCTAssertEqual(top(display.look.normal), rows(canvas.composite.normal))
        XCTAssertEqual(top(display.look.orm), rows(canvas.composite.orm))
        XCTAssertNotEqual(top(shown), top(display.look.color), "a snapshot taken before keeps what it showed")
        XCTAssertTrue(display.update().isEmpty)
        display.show(.roughness)
        let flat = try XCTUnwrap(display.look.flat)
        let orm = rows(canvas.composite.orm)
        XCTAssertEqual(top(flat).map(\.x), orm.map(\.y))
        display.show(.mask("a"))
        let mask = top(try XCTUnwrap(display.look.flat))
        let covered = (0..<(256 * 256)).first { canvas.atlas.triangle[canvas.atlas.index($0 % 256, $0 / 256)] >= 0 }!
        XCTAssertEqual(mask[covered].x, 64)
        display.show(nil)
        XCTAssertNil(display.look.flat)
        // The eyedropper reads the maps under a point.
        let picked = try XCTUnwrap(canvas.shownValues(at: V3(0, 0.05, 0.5)))
        XCTAssertEqual(picked.metallic ?? 0, 0.25, accuracy: 0.01)
        XCTAssertEqual(picked.roughness ?? 0, 0.5 + (0.1 - 0.5) * 0.25, accuracy: 0.01)
        // The emission map stays black until something emits, follows the canvas while it does, and clears after.
        XCTAssertEqual(Set(top(display.look.emission)), [SIMD4(0, 0, 0, 255)])
        try canvas.paint([stroke([V3(0, -0.2, 0.5)], radius: 0.1, values: PaintValues(emission: V3(4, 2, 0)))], layer: "a")
        display.update()
        XCTAssertEqual(top(display.look.emission), rows(canvas.composite.emission))
        XCTAssertGreaterThan(Set(top(display.look.emission)).count, 1)
        var cleared = canvas.document
        _ = cleared.removeLayer("a")
        _ = try canvas.update(cleared)
        display.update()
        XCTAssertEqual(Set(top(display.look.emission)), [SIMD4(0, 0, 0, 255)])
        XCTAssertEqual(top(display.look.color), rows(canvas.composite.color))
    }

    func testPaintedLookReplacesTheMaterialOfOnePart() throws {
        let game = Game()
        let live = try LiveTexture(width: 64, height: 64, sRGB: true, filling: SIMD4(255, 0, 0, 255))
        let look = PaintedLook(color: live.texture, normal: live.texture, orm: live.texture, emission: live.texture)
        let entity = Entity(id: "box", mesh: "cube", position: .zero)
        let material = Material(color: V3(0.2, 0.3, 0.4), metallic: 0.3, roughness: 0.6)
        XCTAssertEqual(game.stagedMaterial(material, for: entity, part: 0).albedo == nil, true)
        game.present(look: look, for: "box")
        let shown = game.stagedMaterial(material, for: entity, part: 0)
        XCTAssertTrue(shown.albedo === live.texture)
        XCTAssertEqual(shown.color, V3(repeating: 1))
        XCTAssertEqual(shown.metallic, 1)
        XCTAssertFalse(shown.emissionLight)
        XCTAssertNil(game.stagedMaterial(material, for: entity, part: 1).albedo, "other parts keep their own")
        game.present(look: PaintedLook(color: live.texture, normal: live.texture, orm: live.texture, emission: live.texture, flat: live.texture), for: "box")
        let flat = game.stagedMaterial(material, for: entity, part: 0)
        XCTAssertNil(flat.albedo)
        XCTAssertEqual(flat.color, .zero)
        XCTAssertTrue(flat.emissionMap === live.texture)
        game.present(look: nil, for: "box")
        XCTAssertNil(game.stagedMaterial(material, for: entity, part: 0).albedo)
    }

    // MARK: Rough edges

    /// Coverage a stroke of dabs leaves on a grid of texels, one minus the product of what each dab leaves.
    private func coverage(_ dabs: [BrushDab], side: Int, hardness: Float, falloff: BrushFalloff) -> [Float] {
        var left = [Float](repeating: 1, count: side * side)
        for dab in dabs {
            let r = dab.radius * Float(side)
            let cx = (dab.position.x + 0.5) * Float(side), cy = (0.5 - dab.position.y) * Float(side)
            for y in max(0, Int(cy - r) - 1)...min(side - 1, Int(cy + r) + 1) {
                for x in max(0, Int(cx - r) - 1)...min(side - 1, Int(cx + r) + 1) {
                    let dx = Float(x) + 0.5 - cx, dy = Float(y) + 0.5 - cy, d = (dx * dx + dy * dy).squareRoot() / r
                    guard d < 1 else { continue }
                    left[y * side + x] *= 1 - dab.strength * falloff.weight(at: d, hardness: hardness)
                }
            }
        }
        return left.map { 1 - $0 }
    }

    func testZigzagCornersStayEven() throws {
        // A hard-edged zigzag seen at one texel per pixel, as the brief asks.
        let side = 512
        let corners = [V3(-0.4, -0.25, 0), V3(-0.25, 0.25, 0), V3(-0.1, -0.25, 0), V3(0.05, 0.25, 0), V3(0.2, -0.25, 0), V3(0.35, 0.25, 0)]
        // Fed as a pointer would: a sample every two texels or so.
        var samples: [BrushSample] = []
        for (a, b) in zip(corners, corners.dropFirst()) {
            let steps = Int(length(b - a) * Float(side) / 2)
            for k in 0..<steps { samples.append(BrushSample(mix(a, b, Float(k) / Float(steps)), normal: V3(0, 0, 1))) }
        }
        samples.append(BrushSample(corners.last!, normal: V3(0, 0, 1)))
        let brush = BrushStroke(samples: samples, radius: 0.03, strength: 0.25, falloff: .constant, hardness: 1, spacing: 0.25)
        var results: [Bool: (dabs: [BrushDab], cover: [Float])] = [:]
        for even in [false, true] {
            var sampler = BrushSampler(brush, evenCorners: even)
            let dabs = samples.flatMap { sampler.add($0) }
            results[even] = (dabs, coverage(dabs, side: side, hardness: 1, falloff: .constant))
        }
        // Along each straight leg, the middle of the stroke builds the same coverage either way.
        func at(_ p: V3, _ cover: [Float]) -> Float {
            cover[Int((0.5 - p.y) * Float(side)) * side + Int((p.x + 0.5) * Float(side))]
        }
        let even = results[true]!, plain = results[false]!
        let middle = at(mix(corners[1], corners[2], 0.5), even.cover)
        // At each corner's tip the dabs neither pile up nor leave a gap: the tip matches the middle of a leg.
        var worst: Float = 0
        for corner in corners.dropFirst().dropLast() {
            let tip = at(corner, even.cover)
            worst = max(worst, abs(tip - middle))
        }
        print(String(format: "Zigzag: middle %.3f, worst tip difference %.3f; dabs %d even, %d by path length",
                     middle, worst, even.dabs.count, plain.dabs.count))
        XCTAssertLessThan(worst, 0.08)
        try Self.save(Self.png(side * 2 + 8, side) { x, y in
            let left = x < side, cx = left ? x : x - side - 8
            guard cx >= 0 else { return SIMD3(255, 255, 255) }
            let c = (left ? plain : even).cover[y * side + cx]
            let v = UInt8(255 - min(255, Int(c * 255)))
            return SIMD3(v, v, v)
        }, "zigzag-path-length-then-even.png")
    }

    func testBoxProjectionOnAFlatFaceLeavesNoLine() throws {
        // A stripe texture through box projection on a face turned 45 degrees about the vertical,
        // where two sides of the box meet, at the lowest sharpness.
        let stripes = try Texture2D(base: Texture2D.Level(width: 64, height: 64, pixels: (0..<(64 * 64)).map { i in
            let x = i % 64, y = i / 64
            return ((x / 8) + (y / 8)) % 2 == 0 ? V4(0.9, 0.9, 0.9, 1) : V4(0.1, 0.1, 0.1, 1)
        }))
        let n = normalized(V3(1, 0, 1)), u = normalized(V3(1, 0, -1))
        let vertices = [V2(0, 0), V2(1, 0), V2(1, 1), V2(0, 1)].map { q in
            Vertex(position: u * (q.x - 0.5) + V3(0, 0.5 - q.y, 0), normal: n, uv: q)
        }
        let surface = try PaintSurface(parts: [(0, Mesh(vertices: vertices, indices: [0, 2, 1, 0, 3, 2]))])
        var sides: [Float: [SIMD4<UInt8>]] = [:]
        for sharpness: Float in [1, 8] {
            let document = SurfacePaint(name: "b", source: "b", width: 256, height: 256, layers: [
                PaintLayer(name: "f", kind: .fill, fill: PaintFill(material: "m", projection: .box, scale: 3, sharpness: sharpness))
            ])
            let canvas = try SurfacePaintCanvas(document: document, surface: surface, textures: { $0 == "m/color" ? stripes : nil })
            let rows = (0..<(256 * 256)).map { canvas.composite.color[canvas.atlas.index($0 % 256, $0 / 256)] }
            sides[sharpness] = rows
            // A line shows as a column whose brightness jumps from both neighbours.
            var jumps = 0
            for y in stride(from: 20, to: 236, by: 4) {
                for x in 21..<235 {
                    let l = Int(rows[y * 256 + x - 1].x), c = Int(rows[y * 256 + x].x), r = Int(rows[y * 256 + x + 1].x)
                    if abs(c - l) > 40 && abs(c - r) > 40 && (c - l) * (c - r) > 0 { jumps += 1 }
                }
            }
            XCTAssertEqual(jumps, 0, "sharpness \(sharpness)")
        }
        try Self.save(Self.png(512 + 8, 256) { x, y in
            let left = x < 256, cx = left ? x : x - 264
            guard cx >= 0 else { return SIMD3(255, 255, 255) }
            let p = sides[left ? 1 : 8]![y * 256 + cx]
            return SIMD3(p.x, p.y, p.z)
        }, "box-sharpness-1-then-8.png")
    }

    // MARK: Speed

    func testLiveDabCostAt4096() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_MEASURE_PAINT"] == "1", "Set MERIDIAN_MEASURE_PAINT=1 to measure")
        func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
        let mesh = try Mesh.sphere(segments: 48).uvUnwrapped(MeshUnwrapOptions(method: .angle, resolution: 4096, margin: 8)).mesh
        let surface = try PaintSurface(parts: [(0, mesh)])
        let document = SurfacePaint(name: "s", source: "s", width: 4096, height: 4096, layers: [PaintLayer(name: "p", kind: .paint)])
        let canvas = try SurfacePaintCanvas(document: document, surface: surface, textures: { _ in nil })
        var start = now()
        let display = try SurfacePaintDisplay(canvas: canvas)
        let open = now() - start
        let texel = canvas.atlas.medianTexelMeters
        let values = PaintValues(color: V3(0.8, 0.2, 0.1), roughness: 0.3, metallic: 1, height: 0.5)
        let session = try canvas.beginStroke(PaintStroke(brush: BrushStroke(samples: [], radius: 200 * texel, strength: 0.5, spacing: 0.25),
                                                         values: values), layer: "p")
        #if canImport(MetalKit)
        let device = MTLCreateSystemDefaultDevice()
        let slot = MetalLiveBuffers()
        if let device {
            for texture in [display.look.color, display.look.normal, display.look.orm] { _ = try slot.texture(for: texture, device: device) }
            slot.endFrame()
        }
        #endif
        var engine: [Double] = [], screen: [Double] = [], upload: [Double] = [], uploadBytes: [Int] = []
        var tileCounts: [Int] = []
        for k in 0..<80 {
            let a = Float(k) * 50 * texel
            let p = normalized(V3(cosf(a), 0.2, sinf(a)))
            start = now()
            session.add(BrushSample(p, normal: normalized(p)))
            engine.append(now() - start)
            start = now()
            tileCounts.append(display.update().count)
            let look = display.look
            screen.append(now() - start)
            #if canImport(MetalKit)
            if let device {
                start = now()
                for texture in [look.color, look.normal, look.orm] { _ = try slot.texture(for: texture, device: device) }
                slot.endFrame()
                upload.append(now() - start)
                uploadBytes.append(slot.lastCopied)
            }
            #endif
        }
        session.finish()
        func median(_ list: [Double]) -> Double { list.isEmpty ? 0 : list.dropFirst().sorted()[(list.count - 1) / 2] * 1000 }
        func late(_ list: [Double]) -> Double { list.isEmpty ? 0 : list.dropFirst().sorted()[(list.count - 1) * 95 / 100] * 1000 }
        print(String(format: "Live paint 4096, 200 px dab, median %d tiles: display open %.0f ms; engine median %.2f ms, 95th %.2f; maps and mips median %.2f ms, 95th %.2f; Metal pages median %.2f ms, 95th %.2f, %.1f MB a dab",
                     tileCounts.sorted()[tileCounts.count / 2], open * 1000, median(engine), late(engine), median(screen), late(screen), median(upload), late(upload),
                     Double(uploadBytes.dropFirst().sorted().last ?? 0) / 1e6))
        XCTAssertLessThan(median(engine), 8)
        XCTAssertLessThan(median(screen) + median(upload), 2)
    }
}
