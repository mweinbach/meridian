#if os(macOS)
import AppKit
import Meridian
import XCTest
@testable import MeridianStudio

final class ModelingViewBarTests: XCTestCase {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    @MainActor func testTheViewIsOnTheSelectedObjectAndFollowsTheSelection() throws {
        let editor = try meshEditor()
        try editor.game.modelShape(ShapeRecipe(kind: "sphere"), as: "ball")
        try editor.game.upsert(Entity(id: "ball", mesh: "ball", position: D3(2, 1, -5)))
        func shown() -> Int { editor.presentedScene(aspect: 1.5).draws.filter { $0.display != nil }.count }
        XCTAssertEqual(shown(), 0)
        XCTAssertEqual(editor.game.modelingDisplayed, [])

        let view = ModelingView(shading: .clay, cavity: 1, wireframe: true)
        editor.modelingView = view
        XCTAssertEqual(shown(), 1)
        XCTAssertEqual(editor.game.modelingDisplay(for: "crate"), ModelingDisplay(view))
        XCTAssertNil(editor.game.modelingDisplay(for: "ball"))

        editor.choose(.entity("ball"))
        XCTAssertEqual(shown(), 1)
        XCTAssertNil(editor.game.modelingDisplay(for: "crate"))
        XCTAssertEqual(editor.game.modelingDisplay(for: "ball"), ModelingDisplay(view))

        // A ring a tool laid on another object stays, drawn over the scene's own light.
        var ringed = ModelingDisplay(view)
        ringed.addRing(at: V3(0, 0.5, 0), normal: V3(0, 1, 0), radius: 0.2)
        editor.game.display(ringed, for: "crate")
        XCTAssertEqual(shown(), 2)
        XCTAssertEqual(editor.game.modelingDisplay(for: "crate"), ModelingDisplay(rings: ringed.rings))
        editor.game.display(nil, for: "crate")

        // With nothing selected, and with the plain scene view, nothing is drawn differently.
        editor.choose(.world)
        XCTAssertEqual(shown(), 0)
        XCTAssertEqual(editor.game.modelingDisplayed, [])
        editor.choose(.entity("ball"))
        XCTAssertEqual(shown(), 1)
        editor.modelingView = ModelingView()
        XCTAssertEqual(shown(), 0)
        XCTAssertEqual(editor.game.modelingDisplayed, [])
        // A matcap left chosen under the scene's light is still the plain view.
        editor.modelingView = ModelingView(matcap: .chrome)
        XCTAssertEqual(shown(), 0)
    }

    @MainActor func testTheViewLeavesWhileTheGamePlays() throws {
        let editor = try meshEditor()
        editor.modelingView = ModelingView(shading: .matcap, matcap: .pearl)
        XCTAssertEqual(editor.presentedScene(aspect: 1.5).draws.filter { $0.display != nil }.count, 1)
        editor.togglePlay()
        XCTAssertTrue(editor.playing)
        XCTAssertEqual(editor.presentedScene(aspect: 1.5).draws.filter { $0.display != nil }.count, 0)
        editor.togglePlay()
        XCTAssertFalse(editor.playing)
        XCTAssertEqual(editor.presentedScene(aspect: 1.5).draws.filter { $0.display != nil }.count, 1)
        XCTAssertEqual(editor.modelingView, ModelingView(shading: .matcap, matcap: .pearl))
    }

    @MainActor func testTheViewIsKeptWithTheWorkspaceAndNeverInTheScene() throws {
        let root = try folder(), scene = root.appendingPathComponent("crate.json")
        let file = ModelingViewFile.url(in: root)
        XCTAssertEqual(file.path, root.appendingPathComponent(".meridian/modeling-view.json").path)
        let editor = try meshEditor()
        try editor.writeScene(to: scene)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "an untouched workspace gets no file")
        let saved = try Data(contentsOf: scene)

        editor.modelingView = ModelingView(shading: .matcap, matcap: .pearl, cavity: 0.5, wireframe: true)
        XCTAssertEqual(String(decoding: try Data(contentsOf: file), as: UTF8.self),
                       #"{"cavity":0.5,"matcap":"pearl","shading":"matcap","wireframe":true}"#)
        XCTAssertFalse(editor.dirty, "the view is no change to the scene")
        try editor.writeScene(to: scene)
        XCTAssertEqual(try Data(contentsOf: scene), saved)

        let reopened = try Editor(url: scene, audioEnabled: false)
        XCTAssertEqual(reopened.modelingView, editor.modelingView)
        reopened.modelingView = ModelingView()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "the plain view needs no file")
        XCTAssertEqual(try Editor(url: scene, audioEnabled: false).modelingView, ModelingView())

        // A view chosen before the first save goes along to where the scene is saved.
        let other = try folder()
        let fresh = try meshEditor()
        fresh.modelingView = ModelingView(shading: .clay, flat: true)
        try fresh.writeScene(to: other.appendingPathComponent("first.json"))
        XCTAssertEqual(ModelingViewFile.read(in: other), ModelingView(shading: .clay, flat: true))
        // Opening a workspace takes its view, not the one that was showing.
        try fresh.open(scene)
        XCTAssertEqual(fresh.modelingView, ModelingView())
        // A file that holds no view is read as none.
        try Data(#"{"shading":"glossy"}"#.utf8).write(to: ModelingViewFile.url(in: other))
        XCTAssertNil(ModelingViewFile.read(in: other))
        try Data(#"{"cavity":9}"#.utf8).write(to: ModelingViewFile.url(in: other))
        XCTAssertNil(ModelingViewFile.read(in: other))
    }

    @MainActor func testTheBarOffersEveryChoiceAnAgentHas() throws {
        XCTAssertEqual(ModelingViewBar.looks.map(\.look), Matcap.allCases)
        XCTAssertEqual(Set(ModelingViewBar.looks.map(\.name)).count, Matcap.allCases.count)
        let symbols = ModelingViewBar.symbols
        for name in [symbols.scene, symbols.clay, symbols.more, symbols.wire, symbols.cavity] {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
        // Choosing a look shows it, and keeps what is drawn over the surface.
        let before = ModelingView(shading: .clay, cavity: 1.5, wireframe: true, flat: true)
        XCTAssertEqual(ModelingViewBar.choosing(.zebra, in: before),
                       ModelingView(shading: .matcap, matcap: .zebra, cavity: 1.5, wireframe: true, flat: true))
    }
}
#endif
