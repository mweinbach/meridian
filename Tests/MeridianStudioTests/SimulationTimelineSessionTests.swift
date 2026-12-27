#if os(macOS)
import Foundation
import XCTest
import Meridian
@testable import MeridianStudio

final class SimulationTimelineSessionTests: XCTestCase {
    @MainActor func testRefreshPreviewsTheRetainedBandAndCancellationKeepsTheOldFile() async throws {
        let editor = try CacheScene.editor(self)
        let url = try XCTUnwrap(editor.sequenceCacheURL)
        let name = editor.sequenceName
        editor.updateSequence { take in
            take.cameras = [
                CameraKey(tick: 0, position: D3(0, 3, 9)),
                CameraKey(tick: 40, position: D3(1, 3, 9), interpolation: .linear),
                CameraKey(tick: 80, position: D3(2, 3, 9))
            ]
        }
        editor.caches.start(.bake, editor: editor)
        await editor.caches.bakeTask?.value
        let previous = try Data(contentsOf: url)
        XCTAssertTrue(editor.caches.timelines[name]?.ready == true)

        editor.updateSequence { $0.cameras[2].position.x = -2 }
        let saved = try editor.game.save()
        let undo = editor.history.undo.count
        let state = await CacheScene.refreshed(editor)
        XCTAssertEqual(state?.kind, .stale)
        XCTAssertEqual(state?.frames, 39)
        XCTAssertEqual(editor.caches.timelines[name]?.reusable, 39)
        editor.caches.start(.rebake, editor: editor)
        editor.caches.cancelBake()
        await editor.caches.bakeTask?.value
        XCTAssertEqual(try Data(contentsOf: url), previous)
        XCTAssertEqual(editor.caches.lane(name)?.kind, .stale)
        editor.caches.start(.rebake, editor: editor)
        await editor.caches.bakeTask?.value
        XCTAssertEqual(editor.caches.lane(name)?.kind, .ready)
        XCTAssertEqual(try editor.game.save(), saved)
        XCTAssertEqual(editor.history.undo.count, undo)
        XCTAssertEqual(try SimulationCachePlayer(url: url, scene: editor.game).frames, 91)
    }
}
#endif
