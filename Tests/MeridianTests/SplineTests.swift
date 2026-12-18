import XCTest
@testable import Meridian

final class SplineTests: XCTestCase {
    /// A Bézier circle of radius 1 in the XY plane, four points with auto handles.
    static func circle(_ r: Float = 1, z: Float = 0, handle: SplineHandle? = nil) -> Spline {
        Spline(points: [V3(r, 0, z), V3(0, r, z), V3(-r, 0, z), V3(0, -r, z)].map { SplinePoint($0, handle: handle) }, closed: true)
    }

    func testEvaluationLengthAndResampling() throws {
        let line = Spline(points: [SplinePoint(V3(0, 0, 0)), SplinePoint(V3(3, 0, 0))])
        XCTAssertEqual(line.arcLength, 3, accuracy: 1e-9)
        XCTAssertEqual(line.point(at: 0.5).x, 1.5, accuracy: 1e-6)
        // Exact rational quarter circle: a clamped NURBS of order 3 with weight √2/2 at the corner.
        let w = Float(0.5.squareRoot())
        let nurbs = Spline(.nurbs, points: [SplinePoint(V3(1, 0, 0)), SplinePoint(V3(1, 1, 0), weight: w), SplinePoint(V3(0, 1, 0))],
                           order: 3)
        for sample in nurbs.samples(SplineResolution(segments: 16)) {
            let r = (sample.position.x * sample.position.x + sample.position.y * sample.position.y).squareRoot()
            XCTAssertEqual(r, 1, accuracy: 1e-6)
        }
        XCTAssertEqual(nurbs.arcLength, .pi / 2, accuracy: 1e-6)
        // An auto-handled four point circle is within 0.03% of round.
        let circle = Self.circle()
        XCTAssertEqual(circle.arcLength, 2 * .pi, accuracy: 2e-3)
        for sample in circle.samples(SplineResolution(segments: 16)) {
            XCTAssertEqual((sample.position * sample.position).sum().squareRoot(), 1, accuracy: 3e-4)
        }
        let even = try circle.resampled(count: 32)
        XCTAssertEqual(even.count, 32)
        let gaps = zip(even, even.dropFirst() + [even[0]]).map { Double(length($0 - $1)) }
        XCTAssertLessThan(gaps.max()! - gaps.min()!, 1e-3)
        let near = circle.nearest(to: V3(2, 0.0, 0))
        XCTAssertEqual(near.point.x, 1, accuracy: 1e-4)
        XCTAssertEqual(near.distance, 1, accuracy: 1e-4)
    }

    func testInsertKeepsShapeAndRemoveRefits() throws {
        let s = Spline(points: [SplinePoint(V3(0, 0, 0)), SplinePoint(V3(1, 1, 0)), SplinePoint(V3(3, 0, 0)), SplinePoint(V3(4, 2, 1))])
        let before = s.samples(SplineResolution(segments: 64)).map(\.position)
        let (inserted, index) = try s.inserting(at: 1.37)
        XCTAssertEqual(index, 2)
        XCTAssertEqual(inserted.points.count, 5)
        // Same curve: every old sample lies on the new curve.
        for p in before { XCTAssertLessThan(inserted.nearest(to: V3(p)).distance, 2e-4) }
        XCTAssertEqual(inserted.arcLength, s.arcLength, accuracy: 1e-5)
        let removed = try inserted.removing(index)
        XCTAssertEqual(removed.points.count, 4)
        for p in before { XCTAssertLessThan(removed.nearest(to: V3(p)).distance, 0.02) }
        XCTAssertThrowsError(try Spline(points: [SplinePoint(V3(0, 0, 0)), SplinePoint(V3(1, 0, 0))]).removing(0))
    }

    func testSplitJoinReverseCloseOpen() throws {
        let s = Spline(points: (0..<5).map { SplinePoint(V3(Float($0), Float($0 % 2), 0)) })
        let parts = try s.splitting(at: 2)
        XCTAssertEqual(parts.map(\.points.count), [3, 3])
        XCTAssertEqual(parts[0].arcLength + parts[1].arcLength, s.arcLength, accuracy: 1e-5)
        let joined = try parts[1].reversed().joined(parts[0].reversed())
        XCTAssertEqual(joined.points.count, 5)
        XCTAssertEqual(joined.arcLength, s.arcLength, accuracy: 1e-5)
        let closed = try s.closing()
        XCTAssertTrue(closed.isClosed)
        XCTAssertGreaterThan(closed.arcLength, s.arcLength)
        let reopened = try closed.opening()
        XCTAssertFalse(reopened.isClosed)
        XCTAssertEqual(reopened.points.count, closed.points.count, "opening drops the closing span, not a point")
        XCTAssertEqual(reopened.point(at: 1.5), closed.point(at: 1.5))
        XCTAssertEqual(s.reversed().point(at: 0), s.point(at: Double(s.spanCount)))
    }

    func testFilletAndOffset() throws {
        let corner = Spline(.poly, points: [SplinePoint(V3(0, 0, 0)), SplinePoint(V3(2, 0, 0)), SplinePoint(V3(2, 2, 0))])
        let round = try corner.filleting(at: 1, radius: 0.5)
        // A quarter circle of radius 0.5 replaces the corner: the path shortens by 2r - πr/2.
        XCTAssertEqual(round.arcLength, 4 - 1 + .pi / 4, accuracy: 2e-3)
        let mid = round.nearest(to: V3(2, 0, 0))
        XCTAssertEqual(Double(mid.distance), (2.0.squareRoot() - 1) * 0.5, accuracy: 2e-3)
        let ring = Self.circle()
        let outer = try ring.reversed().offset(by: 0.25)
        for p in outer.samples().map(\.position) {
            XCTAssertEqual((p.x * p.x + p.y * p.y).squareRoot(), 1.25, accuracy: 0.01)
        }
    }

    func testValidationAndCoding() throws {
        XCTAssertThrowsError(try Spline(points: [SplinePoint(V3(0, 0, 0)), SplinePoint(V3(0, 0, 0))]).validate())
        XCTAssertThrowsError(try Spline(points: [SplinePoint(V3(0, 0, 0)), SplinePoint(V3(1, 0, 0), radius: -1)]).validate())
        XCTAssertThrowsError(try Spline(.poly, points: [SplinePoint(V3(0, 0, 0), weight: 2), SplinePoint(V3(1, 0, 0))]).validate())
        XCTAssertThrowsError(try Spline(points: [SplinePoint(V3(0, 0, 2e6)), SplinePoint(V3(1, 0, 0))]).validate())
        let json = #"{"points":[[0,0],[1,0,0],{"position":[2,1,0],"in":[-0.3,0,0],"out":[0.3,0,0],"handle":"aligned","radius":0.5,"tilt":0.2}],"closed":false}"#
        let s = try JSONDecoder().decode(Spline.self, from: Data(json.utf8))
        XCTAssertEqual(s.points[2].kind, .aligned)
        XCTAssertEqual(s.points[0].position, V3(0, 0, 0))
        let again = try JSONDecoder().decode(Spline.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(again, s)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertTrue(String(decoding: try encoder.encode(s), as: UTF8.self).hasPrefix(#"{"closed":false,"points":[[0,0,0]"#))
    }
}
