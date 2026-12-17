#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class RenderCutTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("render-cut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func game() throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "Box", position: D3(0, 0, -3)))
        var s = Cutscene(duration: 24, cameras: [CameraKey(tick: 0, position: D3(0, 0, 2))])
        s.shots = [Shot(name: "one", start: 0, end: 12), Shot(name: "two", start: 12, end: 24)]
        s.shots![1].exposure = 1
        try game.setCutscene(s, named: "S")
        try game.setEdit(Edit(clips: [EditClip(sequence: "S", shot: "two"), EditClip(sequence: "S", shot: "one")], fps: 30), named: "Cut")
        return game
    }

    private func draft(_ out: URL, _ cut: RenderCut.Source) -> RenderDraft {
        var draft = RenderDraft(sequence: "S", folder: out)
        draft.name = "S"
        draft.output = .png
        draft.renderer = .software
        draft.width = 16
        draft.height = 16
        draft.cut.source = cut
        return draft
    }

    func testCutsMapOntoCoreJobFields() throws {
        let out = URL(fileURLWithPath: "/tmp/out"), game = try game()
        var d = draft(out, .shot("two"))
        d.cut.handles = 3
        d.startFrame = 4
        var item = d.item()
        XCTAssertEqual(item.shot, "two")
        XCTAssertEqual(item.handles, 6)
        XCTAssertNil(item.startTick, "shots set their own range")
        XCTAssertNil(d.problem)
        XCTAssertEqual(d.frameCount(in: game), 9, "12 ticks plus 6 before, clipped at the end, at 30 fps")

        d.cut.source = .everyShot
        item = d.item()
        XCTAssertEqual(item.shot, "*")
        XCTAssertTrue(item.output.contains("{shot}"))
        XCTAssertNil(d.problem)

        d.cut = RenderCut(source: .edit("Cut"))
        item = d.item()
        XCTAssertEqual(item.edit, "Cut")
        XCTAssertNil(item.sequence)
        XCTAssertNil(item.shot)
        XCTAssertNil(d.problem)
        XCTAssertEqual(d.frameCount(in: game), 12)

        d.cut.animatic = true
        d.shutter = 180
        item = d.item()
        XCTAssertEqual(item.animatic, true)
        XCTAssertNil(item.shutter, "animatics hold still frames")
        XCTAssertNil(d.problem)

        d.cut.animatic = false
        d.cut.contactSheet = true
        item = d.item()
        XCTAssertEqual(item.contactSheet, true)
        XCTAssertEqual(item.output, "/tmp/out/S.png")
        XCTAssertNil(item.fps)
        XCTAssertNil(d.problem)
        XCTAssertEqual(d.frameCount(in: game), 1)

        d.cut = RenderCut(source: .editShots("Cut"), handles: 2)
        item = d.item()
        XCTAssertEqual(item.edit, "Cut")
        XCTAssertEqual(item.shot, "*")
        XCTAssertEqual(item.handles, 4)
        XCTAssertNil(d.problem)
    }

    @MainActor func testQueueRendersShotsEditsAndContactSheets() async throws {
        let out = try folder(), game = try game(), queue = RenderQueue()
        var shot = draft(out, .shot("one"))
        shot.cut.handles = 2
        shot.name = "Handles"
        let one = try XCTUnwrap(queue.enqueueAll(shot.item(), from: game, base: out).first)
        XCTAssertEqual(one.frames, 8, "12 ticks plus 4 after, at 30 fps")

        let every = try queue.enqueueAll(draft(out, .everyShot).item(), from: game, base: out)
        XCTAssertEqual(every.map(\.plan.item.shot), ["one", "two"])
        XCTAssertTrue(every[0].plan.output.hasSuffix("S_one.####.png"))

        var edit = draft(out, .edit("Cut"))
        edit.name = "Edit"
        let cut = try XCTUnwrap(queue.enqueueAll(edit.item(), from: game, base: out).first)
        XCTAssertEqual(cut.frames, 12)

        var sheet = draft(out, .range)
        sheet.cut.contactSheet = true
        sheet.name = "Sheet"
        let contact = try XCTUnwrap(queue.enqueueAll(sheet.item(), from: game, base: out).first)
        XCTAssertEqual(contact.frames, 1)

        XCTAssertThrowsError(try queue.enqueueAll(draft(out, .shot("missing")).item(), from: game, base: out))
        await queue.idle()
        for entry in [one, cut, contact] + every { XCTAssertEqual(entry.status, .done, entry.plan.name) }
        XCTAssertEqual(contact.outputURL.lastPathComponent, "Sheet.png", "a sheet is one file with no frame number")
        XCTAssertEqual(one.outputURL.lastPathComponent, "Handles.0001.png")
        XCTAssertEqual(cut.written, 12)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("Sheet.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("S_two.0001.png").path))
    }
}
#endif
