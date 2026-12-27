import XCTest
@testable import Meridian

final class PoseActionTests: XCTestCase {
    func testSplitAtFractionalSamplesAndInsideFadesPreservesMotionAndWeights() throws {
        let game = try PoseClipTests.game()
        let curve = Curve(keys: [CurveKey(tick: 2.5, value: 0.25, interpolation: .linear), CurveKey(tick: 30, value: 0.9)])
        let strip = PoseLayer(clip: "Wave", blend: .additive, weight: curve, speed: -0.75, offset: 0.25,
                              inTick: 2, outTick: 40, trimFrom: 2, trimTo: 14, blendIn: 8, blendOut: 7)
        var stack = PoseStack(layers: [strip])
        try stack.editStrip(0, action: .split, at: 16)
        try stack.editStrip(0, action: .split, at: 5)
        try stack.editStrip(2, action: .split, at: 38)
        try game.setPoseStack(stack, on: "hero")
        let layers = try XCTUnwrap(stack.layers)
        for tick in [1.999, 2, 4.99, 5, 5.01, 6.125, 15.999, 16, 16.25, 33.75, 37.99, 38, 38.1, 40, 40.01] {
            let active = layers.compactMap { $0.sample(at: tick) }
            XCTAssertEqual(active, strip.sample(at: tick).map { [$0] } ?? [], "tick \(tick)")
        }
        XCTAssertEqual(layers[2].start, 2)
        XCTAssertEqual(layers[2].trimFrom, 2)
        XCTAssertEqual(layers[3].weight, curve)
        XCTAssertEqual(try JSONDecoder().decode(PoseStack.self, from: JSONEncoder().encode(stack)), stack)
        let before = stack
        XCTAssertThrowsError(try stack.editStrip(1, action: .split, at: 5))
        XCTAssertThrowsError(try stack.editStrip(0, action: .reuse, lane: 12))
        XCTAssertEqual(stack, before)
    }

    func testReuseTrimReorderAndBlendOnOtherLanesKeepOriginalClips() throws {
        let game = try PoseClipTests.game()
        let source = PoseClip(model: "courier", duration: 60, joints: [
            JointCurves(joint: "mixamorig:RightHand", translation: PoseClipTests.linear([(0, [0, 0, 0]), (60, [0.5, 0, 0])]))
        ])
        try game.setPoseClip(source, named: "Offer")
        let weight = Curve(keys: [CurveKey(tick: 0, value: 0.25), CurveKey(tick: 6.5, value: 0.85)])
        let first = PoseLayer(clip: "Offer", weight: weight, inTick: 0, outTick: 30, trimFrom: 2.5, trimTo: 42)
        let second = PoseLayer(clip: "Wave", inTick: 30, outTick: 70)
        var stack = PoseStack(layers: [first, second])
        try stack.editStrip(0, action: .reuse, at: 80, lane: 2)
        try stack.editStrip(2, action: .trim, at: 85, through: 108)
        let copy = try XCTUnwrap(stack.layers?.last)
        XCTAssertEqual(copy.sample(at: 86.5), first.sample(at: 6.5))
        XCTAssertNil(copy.sample(at: 84.999))
        XCTAssertEqual(copy.weight?.keys.map(\.tick), [80, 86.5])
        XCTAssertEqual(stack.layers?[0], first)
        try stack.editStrip(2, action: .move, lane: 0)
        XCTAssertEqual(stack.layers?.first, copy)
        try stack.editStrip(1, action: .blend, lane: 2, ticks: 12)
        let layers = try XCTUnwrap(stack.layers)
        XCTAssertEqual(layers[1].outTick, 42)
        XCTAssertEqual(layers[2].blendIn, 12)
        XCTAssertEqual(layers[2].sample(at: 36)?.weight, 0.5)
        XCTAssertEqual(layers[2].sample(at: 30.5)?.weight ?? 0, 0.5 / 12, accuracy: 1e-6)
        XCTAssertEqual(layers[1].sample(at: 36)?.weight, first.sample(at: 30)?.weight)
        try game.setPoseStack(stack, on: "hero")
        let copyGame = try PoseClipTests.game()
        try copyGame.load(game.save(), assetRoot: PoseClipTests.folder)
        XCTAssertEqual(copyGame.poseClips["Offer"], source)
        XCTAssertEqual(copyGame.entities["hero"]?.poseStack, stack)
        let original = stack
        XCTAssertThrowsError(try stack.editStrip(1, action: .blend, lane: 2, ticks: 41))
        XCTAssertEqual(stack, original)
    }
}
