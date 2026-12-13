import XCTest
@testable import Meridian

final class CurveTests: XCTestCase {
    private func ramp(_ shape: CurveInterpolation? = nil, before: Extrapolation? = nil, after: Extrapolation? = nil) -> Curve {
        Curve(keys: [CurveKey(tick: 0, value: 0, interpolation: shape), CurveKey(tick: 30, value: 3, interpolation: shape),
                     CurveKey(tick: 60, value: 1, interpolation: shape)], before: before, after: after)
    }

    func testInterpolationsHitKeysAndBetween() {
        XCTAssertEqual(ramp(.constant).value(at: 29.99), 0)
        XCTAssertEqual(ramp(.constant).value(at: 30), 3)
        XCTAssertEqual(ramp(.linear).value(at: 15), 1.5)
        XCTAssertEqual(ramp(.linear).value(at: 45.5), 3 - 2 * 15.5 / 30, accuracy: 1e-12)
        let smooth = ramp()
        for key in smooth.keys { XCTAssertEqual(smooth.value(at: key.tick), key.value) }
        // Auto-clamped handles flatten at the peak and never overshoot it.
        let samples = smooth.sampled(from: 0, through: 60, step: 0.25)
        XCTAssertEqual(samples.max(), 3)
        XCTAssertGreaterThanOrEqual(samples.min()!, 0)
        XCTAssertEqual(smooth.handles(at: 1).out.value, 0)
        var loose = smooth
        loose.keys[1].handleMode = .auto
        XCTAssertGreaterThan(loose.sampled(from: 0, through: 60, step: 0.25).max()!, 3)
    }

    func testEasingPresetsMatchSmoothstepAndCubicTiming() {
        for u in stride(from: 0.0, through: 1, by: 0.05) {
            XCTAssertEqual(CurveEasing.smooth(u), u * u * (3 - 2 * u), accuracy: 1e-12)
        }
        XCTAssertLessThan(CurveEasing.easeIn(0.25), 0.25)
        XCTAssertGreaterThan(CurveEasing.easeOut(0.25), 0.25)
        XCTAssertGreaterThan((0...100).map { CurveEasing.backOut(Double($0) / 100) }.max()!, 1)
        XCTAssertLessThan((0...100).map { CurveEasing.backIn(Double($0) / 100) }.min()!, 0)
        var curve = ramp(.linear)
        curve.keys[0].easing = .easeInOut
        let eased = curve.value(at: 7)
        curve.convertEasingToHandles(at: 0)
        XCTAssertEqual(curve.keys[0].shape, .bezier)
        XCTAssertEqual(curve.value(at: 7), eased, accuracy: 1e-9)
    }

    func testFreeHandlesStayAFunctionOfTime() {
        // Handles reaching past the neighbouring key are shortened to the segment.
        let curve = Curve(keys: [
            CurveKey(tick: 0, value: 0, handleMode: .free, outHandle: CurveHandle(ticks: 80, value: 40)),
            CurveKey(tick: 10, value: 1, handleMode: .free, inHandle: CurveHandle(ticks: -80, value: 40))
        ])
        XCTAssertEqual(curve.handles(at: 0).out, CurveHandle(ticks: 10, value: 5))
        var previous = -Double.infinity, crossings = 0
        for x in stride(from: 0.0, through: 10, by: 0.01) {
            let v = curve.value(at: x)
            XCTAssertTrue(v.isFinite)
            if v < previous { crossings += 1 }
            previous = v
        }
        XCTAssertGreaterThan(crossings, 0, "the curve may bend back in value, never in time")
        XCTAssertEqual(curve.value(at: 10), 1)
        // Aligned keeps the in handle opposite the out handle.
        let aligned = Curve(keys: [
            CurveKey(tick: 0, value: 0), CurveKey(tick: 10, value: 1, handleMode: .aligned, inHandle: CurveHandle(ticks: -2, value: 0),
                                                outHandle: CurveHandle(ticks: 3, value: 3)),
            CurveKey(tick: 20, value: 0)
        ])
        let h = aligned.handles(at: 1)
        XCTAssertEqual(h.in.ticks / h.in.value, h.out.ticks / h.out.value, accuracy: 1e-12)
        XCTAssertEqual(h.in.length, 2, accuracy: 1e-12)
        let vector = Curve(keys: [CurveKey(tick: 0, value: 0, handleMode: .vector), CurveKey(tick: 9, value: 9, handleMode: .vector)])
        XCTAssertEqual(vector.value(at: 4.5), 4.5, accuracy: 1e-9)
    }

    func testExtrapolationModes() {
        XCTAssertEqual(ramp(.linear, before: .hold).value(at: -10), 0)
        XCTAssertEqual(ramp(.linear, before: .linear).value(at: -10), -1, accuracy: 1e-12)
        XCTAssertEqual(ramp(.linear, after: .linear).value(at: 75), 0, accuracy: 1e-12)
        let cycle = ramp(.linear, after: .cycle)
        XCTAssertEqual(cycle.value(at: 75), cycle.value(at: 15), accuracy: 1e-12)
        XCTAssertEqual(ramp(.linear, before: .cycle).value(at: -45), cycle.value(at: 15), accuracy: 1e-12)
        XCTAssertEqual(ramp(.linear, after: .cycleOffset).value(at: 135), 2 + 1.5, accuracy: 1e-12)
        let bounce = ramp(.linear, after: .pingPong)
        XCTAssertEqual(bounce.value(at: 70), bounce.value(at: 50), accuracy: 1e-12)
        XCTAssertEqual(bounce.value(at: 130), bounce.value(at: 10), accuracy: 1e-12)
        // A closed cycle gets auto handles across the seam, so it loops smoothly.
        let loop = Curve(keys: [CurveKey(tick: 0, value: 0), CurveKey(tick: 20, value: 1), CurveKey(tick: 40, value: 0.5),
                                CurveKey(tick: 60, value: 0)], before: .cycle, after: .cycle)
        let left = loop.value(at: 60 - 1e-4), right = loop.value(at: 60 + 1e-4), seam = loop.value(at: 60)
        XCTAssertEqual((seam - left) / 1e-4, (right - seam) / 1e-4, accuracy: 1e-3)
    }

    func testInsertionPreservesShapeAndDeletionRetimeBake() {
        var lone = Curve(constant: 3)
        XCTAssertEqual(lone.insertKey(at: 45), 1)
        XCTAssertEqual(lone.insertKey(at: -10), 0)
        XCTAssertEqual(lone.keys.map(\.value), [3, 3, 3])
        XCTAssertTrue(lone.keys.allSatisfy { $0.handleMode == nil && $0.inHandle == nil && $0.outHandle == nil })
        for shape in [CurveInterpolation.bezier, .linear, .constant] {
            var curve = Curve(keys: [CurveKey(tick: 0, value: 0, interpolation: shape), CurveKey(tick: 12, value: 4, interpolation: shape),
                                     CurveKey(tick: 30, value: -2, interpolation: shape), CurveKey(tick: 50, value: 1, interpolation: shape)],
                              after: .linear)
            curve.keys[1].easing = shape == .linear ? .backOut : nil
            let original = curve
            for tick in [5.5, 20.25, 41.0, 60.0] {
                curve.insertKey(at: tick)
                XCTAssertTrue(curve.isValid, curve.problem ?? "")
                for x in stride(from: -5.0, through: 60, by: 0.5) {
                    XCTAssertEqual(curve.value(at: x), original.value(at: x), accuracy: 1e-9, "\(shape) at \(x) after \(tick)")
                }
            }
            XCTAssertEqual(curve.keys.count, 8)
        }
        var curve = ramp(.linear)
        XCTAssertEqual(curve.removeKeys(in: 25...35), 1)
        XCTAssertEqual(curve.value(at: 30), 0.5)
        XCTAssertEqual(curve.removeKeys(in: -1...100), 0)
        XCTAssertEqual(curve.keys.count, 2)
        var timed = ramp()
        XCTAssertTrue(timed.retime(30...60, scale: 2, pivot: 30))
        XCTAssertEqual(timed.keys.map(\.tick), [0, 30, 90])
        XCTAssertFalse(timed.retime(0...0, offset: 40))
        XCTAssertTrue(timed.retime(0...0, offset: 12.5))
        XCTAssertEqual(timed.keys[0].tick, 12.5)
        let baked = ramp().baked(from: 0, through: 60, step: 5)
        XCTAssertEqual(baked?.keys.count, 13)
        XCTAssertEqual(baked!.value(at: 35), ramp().value(at: 35), accuracy: 1e-12)
        var keyed = ramp(.linear)
        keyed.setKey(CurveKey(tick: 30, value: 9, interpolation: .linear))
        keyed.setKey(CurveKey(tick: -5, value: 2))
        XCTAssertEqual(keyed.keys.map(\.value), [2, 0, 9, 1])
    }

    func testValidationAndDeterministicCoding() throws {
        XCTAssertNotNil(Curve(keys: []).problem)
        XCTAssertNotNil(Curve(keys: [CurveKey(tick: 1, value: 0), CurveKey(tick: 1, value: 2)]).problem)
        XCTAssertNotNil(Curve(keys: [CurveKey(tick: 0, value: .nan)]).problem)
        XCTAssertNotNil(Curve(keys: [CurveKey(tick: 0, value: 0, outHandle: CurveHandle(ticks: -1, value: 0))]).problem)
        XCTAssertNotNil(Curve(keys: [CurveKey(tick: 0, value: 0, easing: .smooth)]).problem)
        let curve = Curve(keys: [CurveKey(tick: 0, value: 0, handleMode: .free, outHandle: CurveHandle(ticks: 3, value: 7)),
                                 CurveKey(tick: 10.5, value: 1, interpolation: .linear, easing: .backIn)], after: .pingPong)
        let data = try JSONEncoder().encode(curve)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""outHandle":[3,7]"#))
        XCTAssertEqual(try JSONDecoder().decode(Curve.self, from: data), curve)
        // Fixed bit patterns guard the solver against platform-dependent math.
        let bits = [1.0, 4.4, 7.7, 9.9].map { ramp().value(at: $0 * 5).bitPattern }
        XCTAssertEqual(bits, [0x3fcc71c71c71c71c, 0x4003ca4c00e90452, 0x4004dfe07214c88d, 0x3ff904189374bc6b])
        XCTAssertEqual(Curve.parameter(x1: 0.42, x2: 0.58, at: 0.5), 0.5, accuracy: 1e-14)
    }
}
