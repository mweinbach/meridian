#if os(macOS)
import AVFoundation
import Metal
import XCTest
@testable import Meridian

final class MovieShutterTests: XCTestCase {
    func testNativePoseCoverageAndFractionalCadence() throws {
        func weights(_ fps: Int, _ degrees: Double, _ frame: Int) -> [Float] {
            let window = MovieShutter(ticks: 60, fps: fps, degrees: degrees)[frame]
            return (window.first...window.last).map(window.weight)
        }
        XCTAssertEqual(weights(30, 180, 0), [0.5, 0.5])
        XCTAssertEqual(weights(30, 360, 0), [0.5, 1, 0.5])
        XCTAssertEqual(weights(24, 180, 0), [0.5, 0.75])
        XCTAssertEqual(weights(24, 180, 1), [1, 0.25])
        XCTAssertEqual(weights(25, 360, 1), [0.1, 1, 1, 0.3])
        XCTAssertEqual(weights(60, 360, 0), [0.5, 0.5])

        for fps in [24, 25, 30, 60] {
            let minimum = Double(fps * 6)
            XCTAssertThrowsError(try MovieShutter.validate(minimum - 1, fps: fps))
            XCTAssertThrowsError(try MovieShutter.validate(361, fps: fps))
            for angle in [0, minimum, 360] {
                try MovieShutter.validate(angle, fps: fps)
                let schedule = MovieShutter(ticks: 127, fps: fps, degrees: angle)
                XCTAssertEqual(schedule.frames, Int(ceil(127 * Double(fps) / 60)))
                for frame in 0..<schedule.frames {
                    let span = schedule[frame]
                    XCTAssertTrue((0..<127).contains(span.first))
                    XCTAssertTrue((span.first..<127).contains(span.last))
                    XCTAssertLessThanOrEqual(span.last - span.first, 3)
                    if frame > 0 { XCTAssertGreaterThanOrEqual(span.first, schedule[frame - 1].last) }
                    if angle == 0 {
                        XCTAssertEqual(span.first, frame * 60 / fps)
                        XCTAssertEqual(span.last, span.first)
                    } else {
                        let weights = (span.first...span.last).map(span.weight)
                        XCTAssertTrue(weights.allSatisfy { $0 > 0 })
                        XCTAssertEqual(Double(weights.reduce(0, +)), span.close - span.open, accuracy: 1e-6)
                    }
                }
            }
        }
    }

    func testExposureAveragesRadianceBeforeDisplayMapping() {
        var exposure = MovieExposure()
        exposure.add(HDRFrame(width: 1, height: 1, pixels: [V3(12, 0, 3)]), weight: 0.5)
        XCTAssertEqual(exposure.image.pixels, [V3(12, 0, 3)])
        exposure.add(HDRFrame(width: 1, height: 1, pixels: [V3(0, 6, 3)]), weight: 1)
        XCTAssertEqual(exposure.image.pixels, [V3(4, 4, 3)])
    }

    func testCutDetectionDistinguishesFastPansFromCutsAndSeeks() throws {
        for style in [Interpolation.cut, .linear] {
            let game = Game(terrain: false)
            let shot = Cutscene(duration: 6, cameras: [
                CameraKey(tick: 0, position: .zero, interpolation: style),
                CameraKey(tick: 1, position: D3(100, 0, 0))
            ])
            try game.setCutscene(shot, named: "Crossing")
            try game.playCutscene("Crossing")
            let opening = MoviePose(game)
            game.step()
            XCTAssertEqual(opening.continues(into: game), style == .linear)
            let prior = MoviePose(game)
            game.step()
            try game.seekCutscene(to: 4)
            XCTAssertFalse(prior.continues(into: game))
            let ending = MoviePose(game)
            game.stopCutscene()
            game.step()
            XCTAssertFalse(ending.continues(into: game))
        }
    }

    func testReplayRespawnCutsWithoutAChangeOfCameraMode() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "buoy", position: D3(20, 0, 0)))
        game.setView(.firstPerson, at: .zero)
        try game.setMission(title: "Pier", steps: [MissionStep(target: "buoy", title: "Find the buoy")])
        game.setView(.firstPerson, at: D3(10, 0, 0))
        try game.playReplay(GameReplay(duration: 2, keys: [.init(tick: 0, action: .respawn)]))
        let before = MoviePose(game)
        game.step()
        XCTAssertEqual(game.player?.feet.x, 0)
        XCTAssertFalse(before.continues(into: game))
        let after = MoviePose(game)
        game.step()
        XCTAssertTrue(after.continues(into: game))
    }

    @MainActor func testNativeExportRetainsAudioAndTickCadenceAndTruncatesAtCut() async throws {
        guard #available(macOS 26, *), MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal and macOS 26") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "marker", position: D3(0, 0, -3), velocity: D3(2, 0, 0)))
        try game.setCutscene(Cutscene(duration: 60, cameras: [
            CameraKey(tick: 0, position: .zero, interpolation: .cut),
            CameraKey(tick: 1, position: D3(5, 0, 0))
        ]), named: "Cut")
        try game.playCutscene("Cut")
        let baseline = try game.save()
        let renderer = try AppleRenderer()
        let settings = try RenderSettings(width: 160, height: 90)
        for angle in [0.0, 180.0] {
            var calls = [Int]()
            let url = root.appendingPathComponent("exposure-\(angle).mp4")
            let report = try await AppleMovie.export(game, to: url, renderer: renderer, settings: settings,
                                                     ticks: 9, fps: 30, shutter: angle, hud: false) { tick, simulation in
                XCTAssertEqual(simulation.tick, tick)
                calls.append(tick)
                return Input()
            }
            XCTAssertEqual(calls, Array(0..<9))
            XCTAssertEqual(report.frames, 5)
            // The first shutter closes on a cut. The last has one remaining tick.
            XCTAssertEqual(report.integratedFrames, angle == 0 ? 0 : 3)
            XCTAssertEqual(report.renderedPoses, angle == 0 ? 5 : 8)
            let asset = AVURLAsset(url: url)
            for media in [AVMediaType.video, .audio] {
                let tracks = try await asset.loadTracks(withMediaType: media)
                let range = try await XCTUnwrap(tracks.first).load(.timeRange)
                XCTAssertEqual(range.duration.seconds, 9.0 / 60, accuracy: 1.0 / 48000)
            }
            XCTAssertEqual(try game.save(), baseline)
        }
    }
}
#endif
