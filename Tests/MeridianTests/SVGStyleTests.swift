import XCTest
@testable import Meridian

/// SVG as design tools export it: style sheets, `use` of `defs` and symbols, nested viewports,
/// colour parts in painter's order, gradients, clip paths, and strokes as ribbons.
final class SVGStyleTests: XCTestCase {
    /// Area facing +Z of the fill of `result`, all parts, or one.
    func area(_ result: SVGImport.Result, part: Int? = nil) throws -> Double {
        var splines = result.splines
        if let part, let parts = result.splineParts { splines = zip(splines, parts).filter { $0.1 == part }.map(\.0) }
        return CurveGeometry.area(try CurveShape(splines: splines, fill: CurveFill()).polygons(), facing: V3(0, 0, 1))
    }

    static let illustrator = """
    <?xml version="1.0" encoding="utf-8"?>
    <!-- Generator: Adobe Illustrator 28.0.0, SVG Export Plug-In . SVG Version: 6.00 Build 0)  -->
    <svg version="1.1" id="Layer_1" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" x="0px" y="0px"
    \t viewBox="0 0 100 100" style="enable-background:new 0 0 100 100;" xml:space="preserve">
    <style type="text/css">
    \t.st0{fill:#E30613;}
    \t.st1{fill:#FFFFFF;}
    \t.st2{fill:none;stroke:#1D1D1B;stroke-width:4;stroke-linejoin:round;stroke-miterlimit:10;}
    </style>
    <rect x="10" y="10" class="st0" width="80" height="80"/>
    <circle class="st1" cx="50" cy="50" r="20"/>
    <polyline class="st2" points="20,80 50,60 80,80 "/>
    </svg>
    """

    func testIllustratorClassesMakeColourParts() throws {
        let result = try SVGImport(scale: 1).read(Self.illustrator)
        XCTAssertEqual(result.parts.map(\.hex), ["#e30613", "#ffffff"])
        XCTAssertEqual(result.parts[1].linear, SIMD3(1, 1, 1))
        XCTAssertEqual(result.parts[0].linear.x, 0.7681, accuracy: 1e-3)
        XCTAssertEqual(result.skipped["stroke-only shape"], 1)
        // The white circle covers the red square: the square keeps a round hole.
        let circle = Double.pi * 400
        XCTAssertEqual(try area(result, part: 0), 6400 - circle, accuracy: 2)
        XCTAssertEqual(try area(result, part: 1), circle, accuracy: 2)
        // The same rules inside CDATA, and united into one part when asked.
        let cdata = Self.illustrator.replacingOccurrences(of: "<style type=\"text/css\">", with: "<style type=\"text/css\"><![CDATA[")
            .replacingOccurrences(of: "</style>", with: "]]></style>")
        XCTAssertEqual(try SVGImport(scale: 1).read(cdata).parts.map(\.hex), ["#e30613", "#ffffff"])
        let united = try SVGImport(scale: 1, colors: .unite).read(Self.illustrator)
        XCTAssertNil(united.splineParts)
        XCTAssertEqual(try area(united), 6400, accuracy: 1e-6)
        // As ribbons the stroke joins as a third colour, on top.
        let ribbons = try SVGImport(scale: 1, strokes: .ribbon).read(Self.illustrator)
        XCTAssertEqual(ribbons.parts.map(\.hex), ["#e30613", "#ffffff", "#1d1d1b"])
        XCTAssertEqual(try area(ribbons), 6400, accuracy: 1e-3)
    }

    static let figma = """
    <svg width="120" height="60" viewBox="0 0 120 60" fill="none" xmlns="http://www.w3.org/2000/svg">
    <g clip-path="url(#clip0_12_7)">
    <rect width="120" height="60" fill="#F5F5F5"/>
    <path d="M10 10H50V50H10V10Z" fill="#0D99FF"/>
    <use href="#dot" x="70" y="10"/>
    </g>
    <defs>
    <g id="dot"><use xlink:href="#inner" fill="#0D99FF"/></g>
    <circle id="inner" cx="20" cy="20" r="20"/>
    <clipPath id="clip0_12_7">
    <rect width="120" height="60" fill="white"/>
    </clipPath>
    </defs>
    </svg>
    """

    func testFigmaDefsNestedUseAndClipPathNote() throws {
        let result = try SVGImport(scale: 1).read(Self.figma)
        XCTAssertEqual(result.parts.map(\.hex), ["#f5f5f5", "#0d99ff"])
        XCTAssertTrue(result.notes.contains { $0.contains("Clip paths are ignored") }, "\(result.notes)")
        // The circle comes through two uses, the outer one moving it; it inherits the inner use's fill.
        let blue = 1600 + Double.pi * 400
        XCTAssertEqual(try area(result, part: 1), blue, accuracy: 2)
        XCTAssertEqual(try area(result, part: 0), 7200 - blue, accuracy: 2)
        XCTAssertEqual(result.high.x - result.low.x, 120, accuracy: 1e-6)
        // A use of a missing id is skipped with a note; a use of itself is refused.
        let missing = try SVGImport(scale: 1).read(##"<svg><rect width="1" height="1"/><use href="#nothing"/></svg>"##)
        XCTAssertTrue(missing.notes.contains { $0.contains("#nothing") }, "\(missing.notes)")
        XCTAssertThrowsError(try SVGImport(scale: 1).read(##"<svg><g id="loop"><use href="#loop"/></g></svg>"##))
    }

    static let inkscape = """
    <?xml version="1.0" encoding="UTF-8" standalone="no"?>
    <svg width="100mm" height="50mm" viewBox="0 0 100 50" version="1.1" id="svg1"
       inkscape:version="1.3 (0e150ed6c4, 2023-07-21)" sodipodi:docname="drawing.svg"
       xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape"
       xmlns:sodipodi="http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd"
       xmlns:xlink="http://www.w3.org/1999/xlink" xmlns="http://www.w3.org/2000/svg" xmlns:svg="http://www.w3.org/2000/svg">
      <sodipodi:namedview id="namedview1" pagecolor="#ffffff" bordercolor="#000000" inkscape:zoom="1.5" />
      <defs id="defs1">
        <linearGradient id="linearGradient1" inkscape:collect="always">
          <stop style="stop-color:#ff6600;stop-opacity:1;" offset="0" id="stop1" />
          <stop style="stop-color:#ffcc00;stop-opacity:1;" offset="1" id="stop2" />
        </linearGradient>
        <linearGradient inkscape:collect="always" xlink:href="#linearGradient1" id="linearGradient2"
           x1="15" y1="35" x2="55" y2="35" gradientUnits="userSpaceOnUse" />
      </defs>
      <g inkscape:label="Layer 1" inkscape:groupmode="layer" id="layer1" transform="translate(-10,-10)">
        <rect style="fill:url(#linearGradient2);fill-opacity:1;stroke:none;stroke-width:0.264583" id="rect1"
           width="40" height="40" x="15" y="15" />
        <path style="fill:#000080;stroke:#000000;stroke-width:2" d="m 65,15 h 40 v 40 h -40 z" id="path1"
           sodipodi:nodetypes="ccccc" />
      </g>
    </svg>
    """

    func testInkscapeGradientsThroughHrefAndStyleAttributes() throws {
        let result = try SVGImport(scale: 1).read(Self.inkscape)
        XCTAssertEqual(result.parts.map(\.hex), ["#ff6600", "#000080"])
        XCTAssertTrue(result.notes.contains { $0.contains("first stop") }, "\(result.notes)")
        XCTAssertEqual(try area(result, part: 0), 1600, accuracy: 1e-6)
        XCTAssertEqual(try area(result, part: 1), 1600, accuracy: 1e-6)
        XCTAssertEqual(result.high.x - result.low.x, 90, accuracy: 1e-6)
    }

    func testStyleSheetPrecedence() throws {
        let svg = """
        <svg><style>rect { fill: #00ff00 } .a { fill: #0000ff } #b { fill: red } .c, .d { fill: #ffff00 !important }
        /* a comment */ @media print { rect { fill: black } }</style>
        <rect width="10" height="10" fill="#123456"/>
        <rect class="a" x="20" width="10" height="10"/>
        <rect id="b" class="a" x="40" width="10" height="10"/>
        <rect class="d" x="60" width="10" height="10" style="fill:#000000"/>
        <rect class="a" x="80" width="10" height="10" style="fill: rgb(255, 0, 255)"/>
        <g fill="hsl(120, 100%, 25%)"><circle class="unknown" cx="105" cy="5" r="5" style="fill:inherit"/></g>
        </svg>
        """
        let result = try SVGImport(scale: 1).read(svg)
        XCTAssertEqual(result.parts.map(\.hex), ["#00ff00", "#0000ff", "#ff0000", "#ffff00", "#ff00ff", "#008000"])
        XCTAssertEqual(result.splineParts?.count, 6)
    }

    func testNestedViewportsAndAspectRatio() throws {
        // The inner viewport maps 10 units onto 100 at x 100.
        var result = try SVGImport(scale: 1, center: false).read("""
        <svg viewBox="0 0 200 100"><rect width="10" height="10"/>
        <svg x="100" width="100" height="100" viewBox="0 0 10 10"><rect width="10" height="10"/></svg></svg>
        """)
        XCTAssertEqual(try area(result), 10100, accuracy: 1e-6)
        XCTAssertEqual(result.high.x, 200, accuracy: 1e-6)
        // A 10 by 5 view box in a square: meet centres it, none stretches it, slice fills and overflows.
        func inner(_ ratio: String) throws -> SVGImport.Result {
            try SVGImport(scale: 1, center: false).read("""
            <svg><svg width="100" height="100" viewBox="0 0 10 5" preserveAspectRatio="\(ratio)"><rect width="10" height="5"/></svg></svg>
            """)
        }
        result = try inner("xMidYMid meet")
        XCTAssertEqual(result.low.y, -75, accuracy: 1e-6)
        XCTAssertEqual(result.high.y, -25, accuracy: 1e-6)
        result = try inner("none")
        XCTAssertEqual(try area(result), 10000, accuracy: 1e-6)
        result = try inner("xMinYMin slice")
        XCTAssertEqual(result.high.x, 200, accuracy: 1e-6)
        XCTAssertEqual(result.low.y, -100, accuracy: 1e-6)
        // Percent lengths follow the viewport.
        result = try SVGImport(scale: 1, center: false).read(#"<svg viewBox="0 0 50 20"><rect width="50%" height="100%"/></svg>"#)
        XCTAssertEqual(try area(result), 500, accuracy: 1e-6)
    }

    func testRibbonJoinsAndCaps() throws {
        func ribbon(_ join: String, _ cap: String) throws -> Double {
            let svg = """
            <svg><polyline points="0,0 100,0 100,100" fill="none" stroke="red" stroke-width="10"
             stroke-linejoin="\(join)" stroke-linecap="\(cap)"/></svg>
            """
            let result = try SVGImport(scale: 1, center: false, strokes: .ribbon).read(svg)
            XCTAssertTrue(result.filled)
            return try area(result)
        }
        // Two 100 by 10 arms overlapping in a 5 by 5 square, plus the outer corner's join.
        XCTAssertEqual(try ribbon("miter", "butt"), 2000, accuracy: 1e-6)
        XCTAssertEqual(try ribbon("bevel", "butt"), 1987.5, accuracy: 1e-6)
        XCTAssertEqual(try ribbon("round", "butt"), 1975 + 25 * Double.pi / 4, accuracy: 0.1)
        XCTAssertEqual(try ribbon("miter", "square"), 2100, accuracy: 1e-6)
        XCTAssertEqual(try ribbon("miter", "round"), 2000 + 25 * Double.pi, accuracy: 0.2)
        // A closed stroke is a ring; with tubes (the default) and nothing filled it stays a spline to sweep.
        let ring = try SVGImport(scale: 1, strokes: .ribbon).read(##"<svg><rect width="100" height="100" fill="none" stroke="#000" stroke-width="10"/></svg>"##)
        XCTAssertEqual(try area(ring), 110 * 110 - 90 * 90, accuracy: 1e-3)
        XCTAssertFalse(try SVGImport(scale: 1).read(##"<svg><rect width="100" height="100" fill="none" stroke="#000"/></svg>"##).filled)
    }
}
