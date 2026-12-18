import XCTest
@testable import Meridian

final class FontFileTests: XCTestCase {
    func bounds(_ steps: [OutlineStep]) -> (SIMD2<Double>, SIMD2<Double>) {
        var low = SIMD2<Double>(repeating: .infinity), high = -low
        for step in steps {
            for p in SVGImport.points(step) { low = pointwiseMin(low, p); high = pointwiseMax(high, p) }
        }
        return (low, high)
    }

    func testTrueTypeOutlinesCharactersAndKerning() throws {
        let font = try FontFile(data: TestFonts.trueType())
        XCTAssertEqual(font.family, "Test Sans")
        XCTAssertEqual(font.unitsPerEm, 1000)
        XCTAssertEqual([font.ascender, font.descender, font.lineGap], [800, -200, 100])
        XCTAssertEqual(font.glyph(for: "A"), 1)
        XCTAssertEqual(font.glyph(for: "D"), 4)
        XCTAssertNil(font.glyph(for: "E"))
        XCTAssertEqual(font.advance(1), 120)
        XCTAssertEqual(font.kerning(1, 2), -30)
        XCTAssertEqual(font.kerning(2, 1), 0)
        XCTAssertEqual(try font.outline(1), [.move(SIMD2(0, 0)), .line(SIMD2(100, 0)), .line(SIMD2(100, 100)), .line(SIMD2(0, 100)),
                                             .line(SIMD2(0, 0)), .close])
        // All off-curve points: the contour starts at an implied midpoint and stays quadratic.
        let diamond = try font.outline(2)
        XCTAssertEqual(diamond.first, .move(SIMD2(75, 25)))
        XCTAssertEqual(diamond.filter { if case .quad = $0 { true } else { false } }.count, 4)
        XCTAssertEqual(diamond.dropLast().last, .quad(SIMD2(50, 0), SIMD2(75, 25)))
        // A composite places one square 200 units right and another at half size.
        let composite = try font.outline(3)
        XCTAssertEqual(composite.filter { $0 == .close }.count, 2)
        XCTAssertEqual(composite[0], .move(SIMD2(200, 0)))
        XCTAssertTrue(composite.contains(.line(SIMD2(50, 50))))
        let (low, high) = bounds(composite)
        XCTAssertEqual(low, SIMD2(0, 0))
        XCTAssertEqual(high, SIMD2(300, 100))
        XCTAssertTrue(font.allowsCopyingOutlines)
        XCTAssertNil(font.copyRefusal)
    }

    func testEmbeddingBitsDecideCopying() throws {
        for (bits, allowed) in [(0, true), (0x2, false), (0x4, true), (0x8, true), (0x2 | 0x8, true), (0x200, false), (0x208, false)] {
            let font = try FontFile(data: TestFonts.trueType(fsType: bits))
            XCTAssertEqual(font.allowsCopyingOutlines, allowed, "fsType \(bits)")
            XCTAssertEqual(font.copyRefusal == nil, allowed)
        }
        let restricted = try FontFile(data: TestFonts.trueType(fsType: 2))
        XCTAssertThrowsError(try TextFont(copying: restricted, characters: ["A"])) { error in
            XCTAssertTrue("\(error)".contains("restricted license embedding"), "\(error)")
            XCTAssertTrue("\(error)".contains("Test Sans"))
        }
    }

    func testCFFCharstringsWithSubroutinesWidthAndHints() throws {
        let font = try FontFile(data: TestFonts.openType(TestFonts.cff(), tag: "CFF "))
        XCTAssertEqual(try font.outline(1), [.move(SIMD2(10, 20)), .line(SIMD2(110, 20)), .line(SIMD2(110, 120)), .line(SIMD2(10, 120)), .close])
        let drop = try font.outline(2)
        XCTAssertEqual(drop.first, .move(SIMD2(0, 0)))
        XCTAssertEqual(drop[1], .cubic(SIMD2(50, 0), SIMD2(100, 50), SIMD2(100, 100)))
        XCTAssertEqual(drop[2], .cubic(SIMD2(50, 100), SIMD2(0, 50), SIMD2(0, 0)))
        XCTAssertEqual(font.family, "Test Serif")
    }

    func testCFF2DefaultInstanceDropsBlendDeltas() throws {
        let font = try FontFile(data: TestFonts.openType(TestFonts.cff2(), tag: "CFF2"))
        XCTAssertEqual(try font.outline(1), [.move(SIMD2(10, 5)), .line(SIMD2(110, 5)), .line(SIMD2(110, 105)), .line(SIMD2(10, 105)), .close])
    }

    func testDamagedFontsFailWithMessages() throws {
        XCTAssertThrowsError(try FontFile(data: Data("not a font at all".utf8)))
        var bytes = [UInt8](TestFonts.trueType())
        bytes.removeLast(bytes.count / 2)
        XCTAssertThrowsError(try FontFile(data: Data(bytes))) { error in XCTAssertTrue("\(error)".contains("damaged") || "\(error)".contains("cut short") || "\(error)".contains("no "), "\(error)") }
    }

    func testPathDataRoundTripsOutlines() throws {
        let font = try FontFile(data: TestFonts.trueType())
        for glyph in 1...4 {
            let steps = try font.outline(glyph)
            XCTAssertEqual(try Outlines.steps(pathData: Outlines.pathData(steps)), steps)
        }
        let arc = try Outlines.steps(pathData: "M0 0 a50 50 0 1 0 100 0z m10,10 l5-5h3v-2l1e1 0")
        XCTAssertEqual(arc.first, .move(SIMD2(0, 0)))
        guard case .cubic(_, _, let end)? = arc.dropFirst().first(where: { if case .cubic = $0 { true } else { false } }) else { return XCTFail() }
        XCTAssertGreaterThan(end.y.magnitude + end.x.magnitude, 0)
        XCTAssertTrue(arc.contains(.move(SIMD2(10, 10))))
        XCTAssertTrue(arc.contains(.line(SIMD2(15, 5))))
        XCTAssertTrue(arc.contains(.line(SIMD2(18, 5))))
        XCTAssertTrue(arc.contains(.line(SIMD2(18, 3))))
        XCTAssertTrue(arc.contains(.line(SIMD2(28, 3))), "\(arc)")
        // With y up, sweep 0 turns clockwise from (0, 0): the half circle rises 50 units above the chord.
        let (low, high) = bounds(Array(arc.prefix(4)))
        XCTAssertEqual(high.y, 50, accuracy: 1e-6)
        XCTAssertEqual(low.y, 0, accuracy: 1e-9)
        XCTAssertThrowsError(try Outlines.steps(pathData: "L 1 2"))
        XCTAssertThrowsError(try Outlines.steps(pathData: "M 1 x"))
    }

    #if os(macOS)
    func testInstalledFontsReadOnMacOS() throws {
        // Georgia carries no kern or GPOS table; Arial kerns with GPOS, STIX (CFF) with a kern table.
        let cases: [(String, kerns: Bool)] = [("/System/Library/Fonts/Supplemental/Georgia.ttf", false),
                                              ("/System/Library/Fonts/Supplemental/Arial.ttf", true),
                                              ("/System/Library/Fonts/Supplemental/STIXGeneral.otf", true)]
        for (path, kerns) in cases where FileManager.default.fileExists(atPath: path) {
            let font = try FontFile(data: Data(contentsOf: URL(fileURLWithPath: path)))
            let a = try XCTUnwrap(font.glyph(for: "A")), v = try XCTUnwrap(font.glyph(for: "V"))
            if kerns { XCTAssertLessThan(font.kerning(a, v), 0, path) } else { XCTAssertEqual(font.kerning(a, v), 0, path) }
            var steps = 0
            for g in 0..<font.glyphCount { steps += try font.outline(g).count }
            XCTAssertGreaterThan(steps, 10_000, path)
            let (low, high) = bounds(try font.outline(font.glyph(for: "o")!))
            XCTAssertGreaterThan(low.y, -0.1 * Double(font.unitsPerEm), path)
            XCTAssertLessThan(high.y, 0.8 * Double(font.unitsPerEm), path)
        }
        // A collection with a variable CFF2 face reads at its default instance.
        let india = "/System/Library/Fonts/SFIndia.ttc"
        if FileManager.default.fileExists(atPath: india) {
            let data = try Data(contentsOf: URL(fileURLWithPath: india))
            var read = 0
            for face in 0..<8 {
                guard let font = try? FontFile(data: data, index: face) else { continue }
                for g in 0..<min(font.glyphCount, 500) { _ = try font.outline(g) }
                read += 1
            }
            XCTAssertGreaterThan(read, 0)
        }
    }
    #endif
}
