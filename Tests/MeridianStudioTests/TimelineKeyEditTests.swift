#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class TimelineKeyEditTests: XCTestCase {
    private let box = AnimationTarget.entity("Box")
    private func lane(_ path: String, _ c: Int = 0) -> KeyLane { .channel(box, path, c) }

    private func shot() -> Cutscene {
        Cutscene(duration: 240, cameras: [CameraKey(tick: 0, position: .zero), CameraKey(tick: 120, position: D3(4, 0, 0))],
                 actors: ["Box": [ActorKey(tick: 0, position: .zero), ActorKey(tick: 60, position: D3(1, 0, 0))]],
                 tracks: [PropertyTrack(target: box, path: "metallic", keys: [(0, [0]), (30, [1]), (90, [0.5])]),
                          PropertyTrack(target: box, path: "rotation", keys: [(0, [0, 0, 0]), (60, [1, 0, 0])])])
    }

    func testMovingKeysShiftsEveryKindAndRefusesCollisions() throws {
        let doc = shot()
        let refs: Set = [KeyRef(lane: lane("metallic"), tick: 30), KeyRef(lane: .camera, tick: 120), KeyRef(lane: .actor("Box"), tick: 60)]
        let (moved, selection) = try doc.moving(refs, by: 12)
        XCTAssertEqual(moved.curve(lane("metallic"))?.keys.map(\.tick), [0, 42, 90])
        XCTAssertEqual(moved.cameras.map(\.tick), [0, 132])
        XCTAssertEqual(moved.actors?["Box"]?.map(\.tick), [0, 72])
        XCTAssertEqual(selection, [KeyRef(lane: lane("metallic"), tick: 42), KeyRef(lane: .camera, tick: 132),
                                   KeyRef(lane: .actor("Box"), tick: 72)])
        XCTAssertThrowsError(try doc.moving([KeyRef(lane: lane("metallic"), tick: 30)], by: 60), "lands on the key at 90")
        // Moving every key of a lane together never collides with itself.
        let all = Set(doc.ticks(in: lane("metallic")).map { KeyRef(lane: lane("metallic"), tick: $0) })
        XCTAssertEqual(try doc.moving(all, by: 60).0.curve(lane("metallic"))?.keys.map(\.tick), [60, 90, 150])
    }

    func testRotationKeysMoveAsOneAndNormalizeTheSelection() throws {
        let doc = shot()
        let one = KeyRef(lane: lane("rotation", 1), tick: 60)
        XCTAssertEqual(doc.normalized([one]).count, 3)
        let (moved, selection) = try doc.moving([one], by: -20)
        for c in 0..<3 { XCTAssertEqual(moved.curve(lane("rotation", c))?.keys.map(\.tick), [0, 40]) }
        XCTAssertEqual(selection.count, 3)
    }

    func testScalingAboutAPivotStretchesTimesAndHandles() throws {
        var doc = shot()
        doc.tracks![0].channels[0].keys[1].outHandle = CurveHandle(ticks: 10, value: 0.2)
        doc.tracks![0].channels[0].keys[1].handleMode = .free
        let refs = Set(doc.ticks(in: lane("metallic")).map { KeyRef(lane: lane("metallic"), tick: $0) })
        let (scaled, _) = try doc.scaling(refs, by: 2, about: 0)
        XCTAssertEqual(scaled.curve(lane("metallic"))?.keys.map(\.tick), [0, 60, 180])
        XCTAssertEqual(scaled.curve(lane("metallic"))?.keys[1].outHandle?.ticks, 20)
        XCTAssertThrowsError(try doc.scaling(refs, by: 0, about: 30))
    }

    func testDeletingRefusesTheOpeningCameraAndDropsEmptyLanes() throws {
        let doc = shot()
        XCTAssertThrowsError(try doc.deleting([KeyRef(lane: .camera, tick: 0)]))
        let refs = Set(doc.ticks(in: lane("metallic")).map { KeyRef(lane: lane("metallic"), tick: $0) })
        let pruned = try doc.deleting(refs.union([KeyRef(lane: .camera, tick: 120)]))
        XCTAssertNil(pruned.track(box, "metallic"))
        XCTAssertEqual(pruned.cameras.map(\.tick), [0])
        XCTAssertNotNil(pruned.track(box, "rotation"))
    }

    func testCopyPasteAndDuplicateKeepRelativeTiming() throws {
        let doc = shot()
        let refs: Set = [KeyRef(lane: lane("metallic"), tick: 30), KeyRef(lane: lane("metallic"), tick: 90)]
        let clip = try XCTUnwrap(doc.copying(refs))
        XCTAssertEqual(clip.items.map(\.offset).sorted(), [0, 60])
        let (pasted, selection) = try doc.pasting(clip, at: 150)
        XCTAssertEqual(pasted.curve(lane("metallic"))?.keys.map(\.tick), [0, 30, 90, 150, 210])
        XCTAssertEqual(pasted.curve(lane("metallic"))?.keys.last?.value, 0.5)
        XCTAssertEqual(selection.map(\.tick).sorted(), [150, 210])
        let (twice, copies) = try doc.duplicating(refs, to: 100, step: 2)
        XCTAssertEqual(twice.curve(lane("metallic"))?.keys.count, 5)
        XCTAssertEqual(copies.count, 2)
        XCTAssertThrowsError(try doc.pasting(KeyClipboard(items: [KeyClipboard.Item(lane: .camera, offset: 0,
            payload: .curve(CurveKey(tick: 0, value: 1)))]), at: 10), "keys paste only into their own kind of track")
    }

    func testHandleEditsFollowTheirModes() {
        let doc = shot()
        let ref = KeyRef(lane: lane("metallic"), tick: 30)
        let aligned = doc.settingHandle(ref, .outgoing, to: CurveHandle(ticks: 8, value: 0.4))
        let key = aligned.curve(lane("metallic"))!.keys[1]
        XCTAssertEqual(key.mode, .aligned, "dragging an automatic handle aligns it")
        XCTAssertEqual(key.outHandle, CurveHandle(ticks: 8, value: 0.4))
        let incoming = key.inHandle!
        XCTAssertEqual(incoming.ticks / incoming.value, 8 / 0.4, accuracy: 1e-9, "the partner stays collinear")
        XCTAssertLessThan(incoming.ticks, 0)
        let clamped = doc.settingHandle(ref, .incoming, to: CurveHandle(ticks: 5, value: 0))
        XCTAssertEqual(clamped.curve(lane("metallic"))!.keys[1].inHandle?.ticks, 0, "an incoming handle cannot point forwards")
        var linear = doc.setting(.linear, on: [KeyRef(lane: lane("metallic"), tick: 0)])
        XCTAssertEqual(linear.curve(lane("metallic"))!.keys[0].shape, .linear)
        linear = linear.settingHandle(ref, .incoming, to: CurveHandle(ticks: -6, value: 0))
        XCTAssertEqual(linear.curve(lane("metallic"))!.keys[0].shape, .bezier, "a handle turns its segment into a curve")
        let eased = doc.setting(.linear, easing: .easeIn, on: [ref])
        XCTAssertEqual(eased.curve(lane("metallic"))!.keys[1].easing, .easeIn)
        let free = doc.setting(HandleMode.free, on: [ref])
        XCTAssertNotNil(free.curve(lane("metallic"))!.keys[1].outHandle, "free handles freeze their current shape")
    }

    func testExtrapolationAppliesToWholeRotationTracks() {
        let doc = shot().setting(before: .linear, after: .cycle, on: [lane("rotation", 0), lane("metallic")])
        for c in 0..<3 {
            XCTAssertEqual(doc.curve(lane("rotation", c))?.before, .linear)
            XCTAssertEqual(doc.curve(lane("rotation", c))?.after, .cycle)
        }
        XCTAssertEqual(doc.curve(lane("metallic"))?.after, .cycle)
        let held = doc.setting(before: .hold, after: nil, on: [lane("metallic")])
        XCTAssertNil(held.curve(lane("metallic"))?.before, "hold is the default and is stored as nothing")
    }

    func testInsertingAKeyKeepsTheCurveShape() {
        let doc = shot()
        let before = doc.curve(lane("metallic"))!
        let (inserted, refs) = doc.insertingKey(on: [lane("metallic")], at: 50)
        let after = inserted.curve(lane("metallic"))!
        XCTAssertEqual(after.keys.map(\.tick), [0, 30, 50, 90])
        XCTAssertEqual(refs, [KeyRef(lane: lane("metallic"), tick: 50)])
        for t in stride(from: 0.0, through: 120, by: 7) { XCTAssertEqual(after.value(at: t), before.value(at: t), accuracy: 1e-6) }
    }

    func testKeyingCreatesTracksAndUnkeyingRemovesThem() throws {
        let doc = shot()
        let keyed = try doc.keying(box, "roughness", [0.25], at: 45)
        XCTAssertEqual(keyed.curve(lane("roughness"))?.keys.map(\.value), [0.25])
        let rekeyed = try keyed.keying(box, "metallic", [0.9], at: 30)
        XCTAssertEqual(rekeyed.curve(lane("metallic"))?.keys[1].value, 0.9)
        XCTAssertEqual(rekeyed.curve(lane("metallic"))?.keys.count, 3)
        XCTAssertThrowsError(try doc.keying(box, "no.such.path", [1], at: 0))
        let removed = keyed.unkeying(box, "roughness", at: 45)
        XCTAssertNil(removed.track(box, "roughness"))
    }

    func testMuteAndSoloShapeTheMixedShot() {
        var state = TimelineState()
        let doc = shot()
        XCTAssertEqual(doc.mixed(state), doc)
        state.muted = ["entity:Box.metallic", "camera keys"]
        var mixed = doc.mixed(state)
        XCTAssertNil(mixed.track(box, "metallic"))
        XCTAssertEqual(mixed.cameras.count, 1, "the opening camera always stays")
        state.muted = []
        state.soloed = ["actor:Box"]
        mixed = doc.mixed(state)
        XCTAssertNil(mixed.tracks)
        XCTAssertEqual(mixed.actors?["Box"]?.count, 2)
        XCTAssertTrue(state.plays("actor:Box"))
        XCTAssertFalse(state.plays("entity:Box.rotation"))
    }
}
#endif
