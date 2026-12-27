#if os(macOS)
import SwiftUI
import XCTest
import Meridian
@testable import MeridianStudio

final class LiveViewportLookTests: XCTestCase {
    @MainActor func testManagedViewFollowsShotAndSceneThroughStudioRenderDraft() throws {
        var draft = RenderDraft(sequence: "Intro", folder: URL(fileURLWithPath: "/tmp/out"))
        draft.output = .png
        var env = SceneEnvironment()
        env.grade = CompositeStack(transform: .filmicRec709, workingSpace: .acescg)
        let live = ViewportRenderSettings()
        XCTAssertNil(draft.item().transform)
        var shot = Shot(name: "hero", start: 0, end: 60)
        for selected in DisplayTransform.allCases where selected.isSDR {
            shot.transform = selected
            let viewport = live.resolvedPresentation(shot: shot, environment: env)
            let render = try draft.item().plan().transform(for: shot, environment: env)
            XCTAssertEqual(viewport.grade?.workingSpace, .acescg)
            XCTAssertEqual(viewport.transform, render)
            XCTAssertEqual(render, selected)
        }
        shot.transform = nil
        XCTAssertEqual(try draft.item().plan().transform(for: shot, environment: env), .filmicRec709)
        draft.transform = .agx
        XCTAssertEqual(try draft.item().plan().transform(for: shot, environment: env), .agx)
        XCTAssertEqual(live.resolvedPresentation(shot: shot, environment: env).transform, .filmicRec709)
        XCTAssertEqual(CompositorOperations.editTransform(master: .init(transform: .hlg), scene: env.grade), .hlg)
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        CompositorOperations.mutate(for: .scene, in: editor, label: "Choose ACEScg") { $0.workingSpace = .acescg }
        XCTAssertEqual(editor.game.environment.grade?.workingSpace, .acescg)
        editor.undo()
        XCTAssertNil(editor.game.environment.grade?.workingSpace)
        editor.redo()
        XCTAssertEqual(editor.game.environment.grade?.workingSpace, .acescg)
    }

    @MainActor func testResolvedPresentationPrecedence() throws {
        var settings = ViewportRenderSettings()
        var env = SceneEnvironment()
        XCTAssertEqual(settings.resolvedPresentation(shot: nil, environment: env).transform, .filmic)
        XCTAssertNil(settings.resolvedPresentation(shot: nil, environment: env).grade)

        let envGrade = CompositeStack(transform: .agx, layers: [
            CompositeLayer(kind: .exposure(ExposureGrade(stops: 0.5)))
        ])
        env.grade = envGrade
        let r1 = settings.resolvedPresentation(shot: nil, environment: env)
        XCTAssertEqual(r1.transform, .agx)
        XCTAssertEqual(r1.grade, envGrade)

        // Session-only transform override wins.
        settings.viewTransform = .agxPunchy
        XCTAssertEqual(settings.resolvedPresentation(shot: nil, environment: env).transform, .agxPunchy)

        // Shot grade wins over environment grade; disabled shot grade suppresses both.
        let shotGrade = CompositeStack(transform: .filmic, layers: [
            CompositeLayer(kind: .cdl(CDLGrade(saturation: 0.5)))
        ])
        var shot = Shot(name: "s1", start: 0, end: 60)
        shot.grade = shotGrade
        settings.viewTransform = nil
        let r2 = settings.resolvedPresentation(shot: shot, environment: env)
        XCTAssertEqual(r2.transform, .filmic)
        XCTAssertEqual(r2.grade, shotGrade)

        shot.grade = CompositeStack(enabled: false, transform: .agxPunchy)
        let r3 = settings.resolvedPresentation(shot: shot, environment: env)
        XCTAssertEqual(r3.transform, .filmic)
        XCTAssertNil(r3.grade)

        // Toggling liveGrade off bypasses grade & grade transform, keeps explicit override.
        shot.grade = nil
        settings.liveGrade = false
        let r4 = settings.resolvedPresentation(shot: shot, environment: env)
        XCTAssertEqual(r4.transform, .filmic)
        XCTAssertNil(r4.grade)
        settings.viewTransform = .agx
        XCTAssertEqual(settings.resolvedPresentation(shot: shot, environment: env).transform, .agx)
        XCTAssertNil(settings.resolvedPresentation(shot: shot, environment: env).grade)
    }

    @MainActor func testWeatherPanelAmbientOcclusionUndoAndSessionOnlyLook() throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        let tokenBefore = editor.token
        editor.viewportRender.viewTransform = .agx
        editor.viewportRender.liveGrade = false
        XCTAssertEqual(editor.token, tokenBefore, "Viewport look override must be session-only")

        editor.environment { $0.effects = SceneEffects(ambientOcclusion: AmbientOcclusionSettings(enabled: true, radius: 1.4)) }
        XCTAssertEqual(editor.game.environment.effects?.ambientOcclusion?.radius, 1.4)
        editor.undo()
        XCTAssertNil(editor.game.environment.effects)
        editor.redo()
        XCTAssertEqual(editor.game.environment.effects?.ambientOcclusion?.enabled, true)

        let weather = WeatherPanel(editor: editor).frame(width: 295, height: 600).preferredColorScheme(.dark)
        XCTAssertNotNil(ImageRenderer(content: weather).cgImage)
        let comp = CompositorPanel(editor: editor).frame(width: 295, height: 560).preferredColorScheme(.dark)
        XCTAssertNotNil(ImageRenderer(content: comp).cgImage)
    }
}
#endif
