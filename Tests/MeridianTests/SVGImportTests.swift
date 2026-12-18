import XCTest
@testable import Meridian

final class SVGImportTests: XCTestCase {
    /// A logo: a ring drawn with even-odd, a rounded square with a circle cut by winding,
    /// a rotated bar in a group, and things that draw nothing here.
    static let logo = """
    <?xml version="1.0"?>
    <!DOCTYPE svg>
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100" width="200px" height="100px">
      <!-- a comment with <tags> inside -->
      <title>Logo</title>
      <defs><circle id="unused" cx="0" cy="0" r="500"/></defs>
      <path fill-rule="evenodd" d="M10 50 a40 40 0 1 0 80 0 a40 40 0 1 0 -80 0 Z M30 50 a20 20 0 1 0 40 0 a20 20 0 1 0 -40 0 Z"/>
      <g transform="translate(100 0)">
        <rect x="10" y="10" width="80" height="80" rx="10" style="fill:#123456"/>
        <circle cx="50" cy="50" r="20" transform="scale(1)" fill="#fff" />
      </g>
      <g transform="rotate(90 100 50)"><rect x="97.5" y="45" width="5" height="10" fill="black"/></g>
      <text x="0" y="0">Hello</text>
      <line x1="0" y1="0" x2="10" y2="10" stroke="black"/>
    </svg>
    """

    func testLogoWithHolesFillsAndExtrudes() throws {
        let result = try SVGImport(scale: 0.01).read(Self.logo)
        XCTAssertTrue(result.filled)
        XCTAssertEqual(result.skipped["text"], 1)
        XCTAssertEqual(result.skipped["stroke-only shape"], 1)
        XCTAssertNil(result.skipped["circle"])
        // Drawn from x 10 to 190 and y 10 to 90: centered and y up, 1.8 m by 0.8 m.
        XCTAssertEqual(result.low.x, -0.9, accuracy: 1e-5)
        XCTAssertEqual(result.high.x, 0.9, accuracy: 1e-5)
        XCTAssertEqual(result.high.y, 0.4, accuracy: 1e-5)
        let curve = CurveShape(splines: result.splines, resolution: SplineResolution(segments: 16),
                               fill: CurveFill(depth: 0.1, parts: result.splineParts))
        let mesh = try curve.polygons()
        XCTAssertTrue(mesh.isClosed)
        XCTAssertGreaterThan(CurveGeometry.volume(mesh), 0)
        // Ring: π(0.4² - 0.2²); the white circle is painted too, so square and circle cover
        // 0.8² less the corner rounding; the bar: 0.1 × 0.05.
        let ring = Double.pi * (0.16 - 0.04), square = 0.64 - (4 - .pi) * 0.01, bar = 0.005
        XCTAssertEqual(CurveGeometry.area(mesh, facing: V3(0, 0, 1)), ring + square + bar, accuracy: 0.004)
        // Three colours make three parts: the white circle cuts its own place out of the square.
        // Shells: the ring, the holed square, the circle, and the bar, upright in the gap.
        XCTAssertEqual(result.parts.map(\.hex), ["#000000", "#123456", "#ffffff"])
        XCTAssertEqual(Set(mesh.shells()).count, 4)
        let united = try SVGImport(scale: 0.01, colors: .unite).read(Self.logo)
        XCTAssertEqual(Set(try CurveShape(splines: united.splines, fill: CurveFill(depth: 0.1)).polygons().shells()).count, 3)
    }

    func testFillRulesAndOrientationMakeTheUnion() throws {
        // Two overlapping squares wound opposite ways, each its own path: the union is painted.
        let svg = """
        <svg><path d="M0 0 H10 V10 H0 Z"/><path d="M5 5 V15 H15 V5 Z"/>
        <path fill-rule="nonzero" d="M20 0 h10 v10 h-10 z M22 2 h6 v6 h-6 z"/></svg>
        """
        let result = try SVGImport(scale: 1, center: false).read(svg)
        let mesh = try CurveShape(splines: result.splines, fill: CurveFill()).polygons()
        // 175 for the union; the third path's inner square has the same winding, so nonzero fills it: 100.
        XCTAssertEqual(CurveGeometry.area(mesh, facing: V3(0, 0, 1)), 175 + 100, accuracy: 1e-6)
        // Same with even-odd: the inner square becomes a hole.
        let holed = try SVGImport(scale: 1).read(svg.replacingOccurrences(of: "nonzero", with: "evenodd"))
        XCTAssertEqual(CurveGeometry.area(try CurveShape(splines: holed.splines, fill: CurveFill()).polygons(), facing: V3(0, 0, 1)),
                       175 + 64, accuracy: 1e-6)
    }

    func testStrokesBecomeTubes() throws {
        let svg = #"<svg><polyline points="0,0 100,0 100,100" fill="none" stroke="red" stroke-width="10"/></svg>"#
        let result = try SVGImport(size: 1).read(svg)
        XCTAssertFalse(result.filled)
        XCTAssertEqual(result.splines.count, 1)
        XCTAssertEqual(result.splines[0].points[0].radius ?? 0, 0.05, accuracy: 1e-6)
        let mesh = try CurveShape(splines: result.splines, bevel: CurveBevel(radius: 1)).polygons()
        XCTAssertTrue(mesh.isClosed)
        XCTAssertEqual(Double(mesh.bounds.high.z), 0.05, accuracy: 1e-3)
    }

    func testTransformsAndShapes() throws {
        let svg = """
        <svg><g transform="matrix(2 0 0 2 10 0)"><ellipse cx="0" cy="0" rx="5" ry="2"/></g>
        <polygon points="0 20 10 20 5 30" transform="skewX(0) translate(0,0)"/></svg>
        """
        let result = try SVGImport(scale: 1, center: false).read(svg)
        XCTAssertEqual(result.splines.count, 2)
        XCTAssertEqual(result.low.x, 0, accuracy: 1e-6)
        XCTAssertEqual(result.high.x, 20, accuracy: 1e-6)
        // y is flipped: the triangle points down to y = -30.
        XCTAssertEqual(result.low.y, -30, accuracy: 1e-6)
        XCTAssertThrowsError(try SVGImport().read("<html></html>"))
        XCTAssertThrowsError(try SVGImport().read("<svg><path d=\"M0 0 L 1\"/></svg>"))
        XCTAssertThrowsError(try SVGImport().read("<svg><g transform=\"spin(3)\"><rect width=\"1\" height=\"1\"/></g></svg>"))
        XCTAssertThrowsError(try SVGImport(scale: 1, size: 1).read("<svg/>"))
        XCTAssertThrowsError(try SVGImport().read("<svg></svg>"))
    }
}
