import XCTest
@testable import Meridian

/// Fallback fonts, ligatures, variable fonts, text bent along a path, and loft interpolation.
final class TextFeatureTests: XCTestCase {
    typealias B = TestFonts.Bytes

    static func name(_ records: [Int: String]) -> [UInt8] {
        var b = B(), strings: [UInt8] = []
        let ids = records.keys.sorted()
        b.u16(0); b.u16(ids.count); b.u16(6 + 12 * ids.count)
        for id in ids {
            let text = Array(records[id]!.utf16)
            b.u16(3); b.u16(1); b.u16(0x409); b.u16(id); b.u16(text.count * 2); b.u16(strings.count)
            for u in text { strings += [UInt8(u >> 8), UInt8(u & 0xFF)] }
        }
        return b.data + strings
    }

    static func glyf(_ glyphs: [[UInt8]]) -> (glyf: [UInt8], loca: [UInt8]) {
        var glyf: [UInt8] = [], loca = B()
        for g in glyphs {
            loca.u32(glyf.count)
            glyf += g
            while glyf.count % 4 != 0 { glyf.append(0) }
        }
        loca.u32(glyf.count)
        return (glyf, loca.data)
    }

    static func square(_ width: Int) -> [UInt8] {
        TestFonts.simpleGlyph([[(0, 0, true), (width, 0, true), (width, 100, true), (0, 100, true)]])
    }

    /// A font mapping f through l to glyphs 1 to 7 (squares 100 units wide on a 120 advance),
    /// with liga ligatures ffi (glyph 9) and fi (glyph 8), each a 300 unit wide bar.
    static func ligatureFont() -> Data {
        let (glyf, loca) = glyf([[]] + (1...7).map { _ in square(100) } + [square(300), square(300)])
        // GSUB: one feature (liga) with one lookup of type 4, format 1, for first glyph f.
        var g = B()
        g.u16(1); g.u16(0); g.u16(0); g.u16(10); g.u16(24)
        // Feature list at 10: one record, feature at 8 from the list.
        g.u16(1); g.tag("liga"); g.u16(8)
        g.u16(0); g.u16(1); g.u16(0)
        // Lookup list at 24: one lookup at 4 from the list.
        g.u16(1); g.u16(4)
        g.u16(4); g.u16(0); g.u16(1); g.u16(8)
        // Substitution at 36: coverage at 8, one ligature set at 14.
        g.u16(1); g.u16(8); g.u16(1); g.u16(14)
        g.u16(1); g.u16(1); g.u16(1)
        // Ligature set at 50: two ligatures, ffi first.
        g.u16(2); g.u16(6); g.u16(14)
        g.u16(9); g.u16(3); g.u16(1); g.u16(4)
        g.u16(8); g.u16(2); g.u16(4)
        return TestFonts.file(["head": TestFonts.head(), "hhea": TestFonts.hhea(glyphs: 10), "maxp": TestFonts.maxp(glyphs: 10),
                               "hmtx": TestFonts.hmtx([500] + Array(repeating: 120, count: 7) + [320, 320]),
                               "cmap": TestFonts.cmap(first: "f", count: 7), "glyf": glyf, "loca": loca,
                               "OS/2": TestFonts.os2(fsType: 0), "name": name([1: "Liga Sans"]), "GSUB": g.data])
    }

    /// A variable font with a wght axis (100 to 900, default 400) and a Bold instance at 900.
    /// A's square widens by 100 units and its advance grows by 100 at full weight; avar maps
    /// a normalized 0.5 to 0.25. Only points 0 and 1 carry deltas: 2 and 3 are inferred.
    static func variableFont(cff2: Bool = false) -> Data {
        let (glyf, loca) = glyf([[], square(100)])
        var fvar = B()
        fvar.u16(1); fvar.u16(0); fvar.u16(16); fvar.u16(2); fvar.u16(1); fvar.u16(20); fvar.u16(1); fvar.u16(8)
        fvar.tag("wght"); fvar.u32(100 << 16); fvar.u32(400 << 16); fvar.u32(900 << 16); fvar.u16(0); fvar.u16(257)
        fvar.u16(256); fvar.u16(0); fvar.u32(900 << 16)
        var avar = B()
        avar.u16(1); avar.u16(0); avar.u16(0); avar.u16(1)
        avar.u16(4)
        for (from, to) in [(-16384, -16384), (0, 0), (8192, 4096), (16384, 16384)] { avar.u16(from); avar.u16(to) }
        // Glyph 1's variation data: one tuple peaking at wght 1 with private points 0, 1 and 5 (the advance phantom).
        var data = B()
        data.u16(1); data.u16(10)
        data.u16(10); data.u16(0x8000 | 0x2000); data.u16(0x4000)
        data.u8(3); data.u8(2); data.u8(0); data.u8(1); data.u8(4)
        data.u8(2); data.u8(0); data.u8(100); data.u8(100)
        data.u8(0x82)
        var gvar = B()
        gvar.u16(1); gvar.u16(0); gvar.u16(1); gvar.u16(0); gvar.u32(0); gvar.u16(2); gvar.u16(0); gvar.u32(26)
        gvar.u16(0); gvar.u16(0); gvar.u16(data.data.count / 2)
        gvar.data += data.data
        var tables: [String: [UInt8]] = [
            "head": TestFonts.head(), "hhea": TestFonts.hhea(glyphs: 2), "maxp": TestFonts.maxp(glyphs: 2),
            "hmtx": TestFonts.hmtx([500, 120]), "cmap": TestFonts.cmap(first: "A", count: 1),
            "OS/2": TestFonts.os2(fsType: 0), "name": name([1: "Vary Sans", 256: "Bold", 257: "Weight"]),
            "fvar": fvar.data, "avar": avar.data]
        if cff2 {
            tables["CFF2"] = TestFonts.cff2()
            return TestFonts.file(tables, version: 0x4F54_544F)
        }
        tables["glyf"] = glyf
        tables["loca"] = loca
        tables["gvar"] = gvar.data
        return TestFonts.file(tables)
    }

    func game(_ fonts: [String: Data]) throws -> (Game, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let game = Game(terrain: false)
        for (name, data) in fonts.sorted(by: { $0.key < $1.key }) {
            try data.write(to: root.appendingPathComponent("\(name).ttf"))
            try game.register(SceneAsset(kind: "font", path: "\(name).ttf"), as: name, assetRoot: root)
        }
        return (game, root)
    }

    func text(_ string: String, font: String, _ change: (inout TextShape) -> Void = { _ in }) -> ShapeRecipe {
        var recipe = ShapeRecipe(kind: "text")
        var text = TextShape(string: string, font: font, size: 10)
        change(&text)
        recipe.text = text
        return recipe
    }

    func testLigaturesReplaceTheirComponentsUnlessSwitchedOff() throws {
        let font = try FontFile(data: Self.ligatureFont())
        let f = font.glyph(for: "f")!, i = font.glyph(for: "i")!, l = font.glyph(for: "l")!
        XCTAssertEqual(font.ligature([f, f, i], at: 0).map { [$0.count, $0.glyph] }, [3, 9])
        XCTAssertEqual(font.ligature([f, i, l], at: 0).map { [$0.count, $0.glyph] }, [2, 8])
        XCTAssertNil(font.ligature([f, l], at: 0))
        let (game, root) = try game(["liga": Self.ligatureFont()])
        defer { try? FileManager.default.removeItem(at: root) }
        // "ffil": ffi is one 300 unit bar on a 320 advance, then l: two faces, ending at 320 + 100.
        try game.modelShape(text("ffil", font: "liga"), as: "t")
        var mesh = try game.shapePolygons("t")
        XCTAssertEqual(mesh.faceCount, 2)
        XCTAssertEqual(mesh.bounds.high.x, 4.2, accuracy: 1e-4)
        try game.modelShape(text("ffil", font: "liga") { $0.ligatures = false }, as: "t")
        mesh = try game.shapePolygons("t")
        XCTAssertEqual(mesh.faceCount, 4)
        XCTAssertEqual(mesh.bounds.high.x, 4.6, accuracy: 1e-4)
        // Copied glyphs keep the ligatures whose characters they hold, so a saved recipe sets the same.
        let copied = try TextFont(copying: font, characters: ["f", "i", "l"])
        XCTAssertEqual(copied.glyphs.map(\.character), ["f", "i", "l", "ffi", "fi"])
        var recipe = ShapeRecipe(kind: "text")
        recipe.text = TextShape(string: "ffil fil", size: 10)
        recipe.text?.glyphs = copied
        XCTAssertEqual(try recipe.polygons().faceCount, 4)
    }

    func testVariableFontAxesInstancesAvarAndInferredDeltas() throws {
        let font = try FontFile(data: Self.variableFont())
        XCTAssertEqual(font.axes, [FontAxis(tag: "wght", minimum: 100, defaultValue: 400, maximum: 900)])
        XCTAssertEqual(font.instances, [FontInstance(name: "Bold", coordinates: [900])])
        func width(_ f: FontFile) throws -> Double {
            try f.outline(1).flatMap { SVGImport.points($0) }.map(\.x).max()!
        }
        XCTAssertEqual(try width(font), 100)
        let bold = try font.varied(instance: "Bold")
        XCTAssertEqual(bold.coordinates, [1])
        XCTAssertEqual(try width(bold), 200)
        XCTAssertEqual(bold.advance(1), 220)
        // 650 is halfway to the maximum: avar maps 0.5 to 0.25.
        let semibold = try font.varied(axes: ["wght": 650])
        XCTAssertEqual(semibold.coordinates, [0.25])
        XCTAssertEqual(try width(semibold), 125, accuracy: 1e-9)
        // Below the default nothing varies in this font; values clamp to the axis.
        XCTAssertEqual(try width(try font.varied(axes: ["wght": 50])), 100)
        XCTAssertThrowsError(try font.varied(axes: ["wdth": 90])) { XCTAssertTrue("\($0)".contains("no wdth axis"), "\($0)") }
        XCTAssertThrowsError(try font.varied(instance: "Black")) { XCTAssertTrue("\($0)".contains("Bold"), "\($0)") }
        XCTAssertThrowsError(try FontFile(data: TestFonts.trueType()).varied(axes: ["wght": 700])) {
            XCTAssertTrue("\($0)".contains("not a variable font"), "\($0)")
        }
        XCTAssertThrowsError(try FontFile(data: Self.variableFont(cff2: true)).varied(instance: "Bold")) {
            XCTAssertTrue("\($0)".contains("CFF2"), "\($0)")
        }
        // Through a text shape: the variation is saved with the copied glyphs.
        let (game, root) = try game(["vary": Self.variableFont()])
        defer { try? FileManager.default.removeItem(at: root) }
        try game.modelShape(text("AA", font: "vary") { $0.variation = TextVariation(instance: "Bold") }, as: "t")
        XCTAssertEqual(try game.shapePolygons("t").bounds.high.x, 2.2 + 2, accuracy: 1e-4)
        // Beyond the axis the value is held to it; a tag must have four letters.
        try game.modelShape(text("AA", font: "vary") { $0.variation = TextVariation(axes: ["wght": 2000]) }, as: "t")
        XCTAssertEqual(try game.shapePolygons("t").bounds.high.x, 4.2, accuracy: 1e-4)
        XCTAssertThrowsError(try game.modelShape(text("A", font: "vary") { $0.variation = TextVariation(axes: ["weight": 700]) }, as: "u"))
    }

    func testFallbackFontAssetsFillMissingCharacters() throws {
        // The ligature font has no A; the test font's A is a 100 unit square with a 120 advance.
        let (game, root) = try game(["liga": Self.ligatureFont(), "sans": TestFonts.trueType()])
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertThrowsError(try game.modelShape(text("fAi", font: "liga"), as: "t")) { XCTAssertTrue("\($0)".contains("\"A\""), "\($0)") }
        try game.modelShape(text("fAi", font: "liga") { $0.fallback = ["sans"] }, as: "t")
        XCTAssertEqual(try game.shapePolygons("t").faceCount, 3)
        XCTAssertEqual(try game.shapePolygons("t").bounds.high.x, 3.4, accuracy: 1e-4)
        XCTAssertEqual(try game.shapeFontsUsed("t"), ["liga", "sans"])
        XCTAssertEqual(game.shapes["t"]?.dependencies, ["liga", "sans"])
        // Still missing in every font: the error names the character.
        XCTAssertThrowsError(try game.modelShape(text("fZ", font: "liga") { $0.fallback = ["sans"] }, as: "t"))
        XCTAssertThrowsError(try game.modelShape(text("f", font: "liga") { $0.fallback = ["liga"] }, as: "u"))
        XCTAssertThrowsError(try game.modelShape(text("f", font: "liga") { $0.font = nil; $0.systemFont = "Georgia"; $0.fallback = ["sans"] },
                                                 as: "u"))
    }

    #if os(macOS)
    func testSystemFallbackCoversMissingScriptsOnMacOS() throws {
        let game = Game(terrain: false)
        var recipe = ShapeRecipe(kind: "text")
        recipe.text = TextShape(string: "Aあ", systemFont: "Georgia", size: 0.3, depth: 0.02, bevel: PlanarBevel(width: 0.002))
        try game.modelShape(recipe, as: "t")
        let fonts = try XCTUnwrap(game.shapeFontsUsed("t"))
        XCTAssertEqual(fonts.first, "Georgia")
        XCTAssertEqual(fonts.count, 2)
        let saved = try XCTUnwrap(game.shapes["t"]?.text?.glyphs)
        XCTAssertNotNil(saved.glyphs.first { $0.character == "あ" }?.font)
        let mesh = try game.shapePolygons("t")
        XCTAssertTrue(mesh.isClosed)
        // The fallback glyph sits on the same baseline at a size near the main font's.
        XCTAssertLessThan(Double(mesh.bounds.high.y), 0.35)
    }
    #endif

    func testTextBentAlongAPathFollowsTheCurve() throws {
        let (game, root) = try game(["sans": TestFonts.trueType()])
        defer { try? FileManager.default.removeItem(at: root) }
        let arc = Spline(points: [V3(-5, 0, 0), V3(0, 5, 0), V3(5, 0, 0)].map { SplinePoint($0) })
        try game.modelShape(text("AAAA", font: "sans") { $0.size = 2; $0.path = arc; $0.alignment = .center; $0.deform = true }, as: "t")
        let mesh = try game.shapePolygons("t")
        XCTAssertEqual(mesh.faceCount, 4)
        // Bent letters: every corner stays within the glyph's height of the curve, base on it, top 0.2 m out.
        var outside = 0.0, inside = Double.infinity
        for v in 0..<mesh.vertexCount {
            let p = mesh.positions[v], r = Double((p.x * p.x + p.y * p.y).squareRoot())
            outside = max(outside, r); inside = min(inside, r)
        }
        XCTAssertGreaterThan(inside, 4.95)
        XCTAssertLessThan(outside, 5.25)
        XCTAssertThrowsError(try game.modelShape(text("A", font: "sans") { $0.deform = true }, as: "u"))
    }

    func testMonotoneLoftStaysWithinItsSections() throws {
        let sections = [SplineTests.circle(0.4, z: 0), SplineTests.circle(0.4, z: 0.8), SplineTests.circle(0.12, z: 1.2),
                        SplineTests.circle(0.12, z: 1.5)]
        var loft = LoftShape(sections: sections, points: 32, steps: 6)
        let smooth = try loft.polygons()
        loft.interpolation = .monotone
        let monotone = try loft.polygons()
        XCTAssertTrue(monotone.isClosed)
        XCTAssertGreaterThan(Double(smooth.bounds.high.x), 0.401)
        XCTAssertLessThanOrEqual(Double(monotone.bounds.high.x), 0.4 + 1e-5)
        loft.interpolation = .linear
        XCTAssertLessThanOrEqual(Double(try loft.polygons().bounds.high.x), 0.4 + 1e-5)
        loft.smooth = true
        XCTAssertThrowsError(try loft.polygons()) { XCTAssertTrue("\($0)".contains("not both"), "\($0)") }
        var saved = LoftShape(sections: sections)
        saved.interpolation = .monotone
        let data = try JSONEncoder().encode(saved)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"interpolation\":\"monotone\""))
    }
}
