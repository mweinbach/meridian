#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class TimelineGeometryTests: XCTestCase {
    func testFractionalFrameSteppingAndRecordReadout() {
        for picture in PictureRate.choices {
            let rate = FrameRate(picture)
            var position = 0.0
            for frame in 1...2_000 {
                position = rate.step(position, by: 1)
                XCTAssertEqual(Int(position), rate.grid.tick(frame))
                XCTAssertEqual(rate.timecode(Int(position)), picture.timecode(frame))
                XCTAssertEqual(EditExport.record(Int(position), rate: picture), picture.timecode(picture.hour + frame))
            }
            XCTAssertEqual(rate.step(position, by: -2000), 0)
        }
    }

    func testFrameSteppingTimecodeAndMinimumShotLengthStayInPhase() {
        for fps in [24, 25, 30, 60] {
            let rate = FrameRate(fps: fps)
            var tick = 0.0
            for f in 0..<(fps * 10) {
                XCTAssertEqual(tick, rate.tick(frame: Double(f)))
                XCTAssertEqual(rate.timecode(Int(tick)), EditExport.timecode(f, fps: fps))
                tick = rate.step(tick, by: 1)
            }
            XCTAssertEqual(tick, 600)
            XCTAssertEqual(rate.step(tick, by: -fps * 10), 0)
            var sequence = Cutscene(duration: 120, cameras: [CameraKey(tick: 0, position: .zero)])
            sequence.shots = [Shot(name: "A", start: 0, end: 60), Shot(name: "B", start: 60, end: 120)]
            let last = ShotOperations.moving(.cut(0), to: 120, in: sequence, rate: rate)
            XCTAssertEqual(last.shots?.last?.start, Int(rate.tick(frame: Double(2 * fps - 1))))
        }
    }

    func testFrameRatesMapTicksFramesAndTimecode() {
        let film = FrameRate(fps: 24), video = FrameRate(fps: 30), pal = FrameRate(fps: 25), full = FrameRate(fps: 60)
        XCTAssertEqual(film.ticksPerFrame, 2.5)
        XCTAssertEqual(film.frame(60), 24)
        XCTAssertEqual(film.tick(frame: 3), 8, "7.5 ticks rounds to the tick clock")
        XCTAssertEqual(video.snap(31), 32)
        XCTAssertEqual(video.snap(30.9), 30)
        XCTAssertEqual(video.step(44, by: 1), 46)
        XCTAssertEqual(video.step(44, by: -1), 42)
        XCTAssertEqual(video.step(45, by: 1), 48, "an off-frame tick snaps first")
        XCTAssertEqual(pal.tick(frame: 25), 60)
        XCTAssertEqual(full.snap(17.4), 17)
        XCTAssertEqual(video.timecode(0), "00:00:00:00")
        XCTAssertEqual(video.timecode(61), "00:00:01:00")
        XCTAssertEqual(video.timecode(62), "00:00:01:01")
        XCTAssertEqual(film.timecode(216_000 + 3_600 + 30), "01:01:00:12")
        XCTAssertEqual(full.timecode(-59), "-00:00:00:59")
    }

    func testTimeAxisZoomKeepsTheAnchorAndRulerFollowsTheLadder() {
        var axis = TimeAxis(start: -10, ticksPerPoint: 2)
        XCTAssertEqual(axis.x(axis.tick(123)), 123, accuracy: 1e-9)
        let anchor = axis.tick(200)
        axis.zoom(by: 4, about: 200)
        XCTAssertEqual(axis.ticksPerPoint, 0.5)
        XCTAssertEqual(axis.tick(200), anchor, accuracy: 1e-9)
        axis.zoom(by: 1e-9, about: 0)
        XCTAssertEqual(axis.ticksPerPoint, TimeAxis.zoomLimits.upperBound)
        axis = TimeAxis(start: 0, ticksPerPoint: 1)
        axis.pan(by: 50)
        XCTAssertEqual(axis.start, -50)

        let fit = TimeAxis.fitting(0, 600, width: 636, margin: 18)
        XCTAssertEqual(fit.x(0), 18, accuracy: 1e-9)
        XCTAssertEqual(fit.x(600), 618, accuracy: 1e-9)

        // 30 fps at 1 tick per point: 2 points a frame, so majors every 50 frames (100 pt) and minors every 10.
        let marks = TimeAxis(start: 0, ticksPerPoint: 1).marks(width: 400, rate: FrameRate(fps: 30), spacing: 56)
        XCTAssertEqual(marks.filter(\.major).map(\.frame), [0, 50, 100, 150, 200])
        XCTAssertEqual(marks.first { !$0.major }?.frame, 10)
        XCTAssertEqual(marks.first { $0.frame == 50 }?.tick, 100)
    }

    func testGraphMappingRoundTripsAndFramesPoints() {
        let mapping = GraphMapping.framing([(0, -2), (120, 6)], width: 500, height: 300, margin: 20)
        let p = mapping.point(60, 1)
        let back = mapping.location(p)
        XCTAssertEqual(back.tick, 60, accuracy: 1e-9)
        XCTAssertEqual(back.value, 1, accuracy: 1e-9)
        XCTAssertEqual(Double(mapping.point(0, -2).y), 280, accuracy: 1e-6)
        XCTAssertEqual(Double(mapping.point(120, 6).y), 20, accuracy: 1e-6)
        var zoomed = mapping
        let anchor = zoomed.location(CGPoint(x: 0, y: 150)).value
        zoomed.zoomValues(by: 2, about: 150)
        XCTAssertEqual(zoomed.location(CGPoint(x: 0, y: 150)).value, anchor, accuracy: 1e-9)
        XCTAssertEqual(zoomed.valuesPerPoint, mapping.valuesPerPoint / 2, accuracy: 1e-12)
        let flat = GraphMapping.framing([(0, 3), (10, 3)], width: 100, height: 100)
        XCTAssertGreaterThan(flat.valuesPerPoint, 0, "a flat curve still gets a value span")
    }

    func testChannelRangeNormalizesAndScalesBack() {
        let range = ChannelRange([2, 10])
        XCTAssertEqual(range.normalize(2), -1)
        XCTAssertEqual(range.normalize(10), 1)
        XCTAssertEqual(range.denormalize(0), 6)
        XCTAssertEqual(range.scale(0.5), 2)
        let flat = ChannelRange([4, 4])
        XCTAssertEqual(flat.normalize(4), 0)
        XCTAssertEqual(flat.denormalize(0.25), 4.25)
    }

    func testPickingFindsNearestAndBoxedItems() {
        let items: [(String, CGPoint)] = [("a", CGPoint(x: 10, y: 10)), ("b", CGPoint(x: 14, y: 10)), ("c", CGPoint(x: 50, y: 50))]
        XCTAssertEqual(Picking.nearest(items, to: CGPoint(x: 13, y: 11)), "b")
        XCTAssertNil(Picking.nearest(items, to: CGPoint(x: 30, y: 30)))
        XCTAssertEqual(Set(Picking.inside(items, from: CGPoint(x: 60, y: 60), to: CGPoint(x: 12, y: 0))), ["b", "c"])
    }

    func testDopeLayoutPlacesSummaryAndChannelDiamonds() {
        let track = PropertyTrack(target: .entity("Box"), path: "position",
                                  keys: [(0, [0, 0, 0]), (30, [1, 2, 3])])
        var doc = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: .zero)], tracks: [track])
        doc.tracks![0].channels[2].keys.append(CurveKey(tick: 45, value: 9))
        let rows = TimelineRows.build(doc, expanded: ["entity:Box", "entity:Box.position"])
        XCTAssertEqual(rows.map(\.title), ["Camera keys", "Box", "position", "X", "Y", "Z"])
        let layout = DopeLayout(rows: rows, axis: TimeAxis(start: 0, ticksPerPoint: 1), scroll: 0)
        XCTAssertEqual(layout.row(at: DopeLayout.ruler + 1), 0)
        XCTAssertEqual(layout.row(at: DopeLayout.ruler + DopeLayout.rowHeight * 3.5), 3)
        XCTAssertNil(layout.row(at: 3))
        let diamonds = layout.diamonds(doc)
        let group = diamonds.filter { $0.point.y == layout.y(row: 1) }
        XCTAssertEqual(group.map(\.point.x), [0, 30, 45])
        XCTAssertEqual(group[1].refs.count, 3, "a summary key stands for every channel at its tick")
        XCTAssertEqual(group[2].refs, [KeyRef(lane: .channel(.entity("Box"), "position", 2), tick: 45)])
        let scrolled = DopeLayout(rows: rows, axis: layout.axis, scroll: 22)
        XCTAssertEqual(scrolled.y(row: 1), layout.y(row: 0))
    }

    func testGraphLayoutExposesHandlesOfSelectedBezierKeysAndFindsCurves() {
        let lane = KeyLane.channel(.entity("Box"), "metallic", 0)
        let curve = Curve(keys: [CurveKey(tick: 0, value: 0), CurveKey(tick: 60, value: 1, interpolation: .linear),
                                 CurveKey(tick: 90, value: 0)])
        let doc = Cutscene(duration: 120, cameras: [], tracks: [PropertyTrack(target: .entity("Box"), path: "metallic", channels: [curve])])
        let mapping = GraphMapping(time: TimeAxis(start: 0, ticksPerPoint: 1), low: -1, valuesPerPoint: 0.01, height: 300)
        let layout = GraphLayout(doc, lanes: [lane], mapping: mapping, normalized: false)
        let middle = KeyRef(lane: lane, tick: 60)
        let targets = layout.targets(selected: [middle])
        let handles = targets.compactMap { hit, _ -> HandleSide? in if case .handle(_, let side) = hit { side } else { nil } }
        XCTAssertEqual(handles, [.incoming], "the outgoing side of a linear key has no handle")
        XCTAssertEqual(targets.filter { if case .key = $0.0 { true } else { false } }.count, 3)
        let onCurve = layout.point(layout.channels[0], 75, curve.value(at: 75))
        XCTAssertEqual(layout.curve(near: CGPoint(x: onCurve.x, y: onCurve.y + 3))?.lane, lane)
        XCTAssertNil(layout.curve(near: CGPoint(x: onCurve.x, y: onCurve.y + 40)))

        let normalized = GraphLayout(doc, lanes: [lane], mapping: mapping, normalized: true)
        let channel = normalized.channels[0]
        XCTAssertEqual(normalized.shown(channel, channel.range.high), 1, accuracy: 1e-9)
        XCTAssertEqual(normalized.valueDelta(channel, 2), channel.range.high - channel.range.low, accuracy: 1e-9)
        XCTAssertEqual(normalized.polyline(channel, width: 100).count, 51)
    }
}
#endif
