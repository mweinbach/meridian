#if os(macOS)
import AppKit
import Foundation
import Meridian
import SwiftUI
import XCTest
@testable import MeridianStudio

final class CameraCompositionGuidesTests: XCTestCase {
    func testDefaultsMatchPriorStudioDefaults() {
        let guides = ShotSession.Guides()
        XCTAssertTrue(guides.mask)
        XCTAssertTrue(guides.focus)
        XCTAssertFalse(guides.safe)
        XCTAssertFalse(guides.thirds)
        XCTAssertFalse(guides.composition.actionSafe)
        XCTAssertFalse(guides.composition.titleSafe)
        XCTAssertFalse(guides.composition.goldenRatio)
        XCTAssertFalse(guides.composition.centerCross)
        XCTAssertFalse(guides.composition.diagonal)
        XCTAssertEqual(guides.composition.passepartoutOpacity, 0.62, accuracy: 1e-9)

        var mutable = guides
        mutable.composition.passepartoutOpacity = 2.5
        XCTAssertEqual(mutable.composition.clampedPassepartoutOpacity, 1.0)
        mutable.composition.passepartoutOpacity = -0.3
        XCTAssertEqual(mutable.composition.clampedPassepartoutOpacity, 0.0)
        mutable.composition.passepartoutOpacity = .nan
        XCTAssertEqual(mutable.composition.clampedPassepartoutOpacity, 0.62, accuracy: 1e-9)
    }

    func testGoldenRatioCenterCrossAndDiagonalsGeometry() {
        let frame = CGRect(x: 100, y: 50, width: 800, height: 400)
        let invPhi = 1.0 / CameraCompositionGuides.phi

        let golden = CameraGuides.goldenRatio(frame)
        XCTAssertEqual(golden.count, 4)
        XCTAssertEqual(golden[0].0.x, 100 + 800 * (1 - invPhi), accuracy: 1e-6)
        XCTAssertEqual(golden[1].0.y, 50 + 400 * (1 - invPhi), accuracy: 1e-6)
        XCTAssertEqual(golden[2].0.x, 100 + 800 * invPhi, accuracy: 1e-6)
        XCTAssertEqual(golden[3].0.y, 50 + 400 * invPhi, accuracy: 1e-6)

        let cross = CameraGuides.centerCross(frame)
        XCTAssertEqual(cross.count, 2)
        XCTAssertEqual((cross[0].0.x + cross[0].1.x) * 0.5, frame.midX, accuracy: 1e-9)
        XCTAssertEqual(cross[0].0.y, frame.midY, accuracy: 1e-9)
        XCTAssertEqual(cross[1].0.x, frame.midX, accuracy: 1e-9)
        XCTAssertEqual((cross[1].0.y + cross[1].1.y) * 0.5, frame.midY, accuracy: 1e-9)

        let diag = CameraGuides.diagonals(frame)
        XCTAssertEqual(diag.count, 6)
        // Main diagonals connect corners.
        XCTAssertEqual(diag[0].0, CGPoint(x: 100, y: 50))
        XCTAssertEqual(diag[0].1, CGPoint(x: 900, y: 450))
        // Reciprocal diagonals are perpendicular to their main diagonals.
        let main1 = CGPoint(x: diag[0].1.x - diag[0].0.x, y: diag[0].1.y - diag[0].0.y)
        let rec1 = CGPoint(x: diag[2].1.x - diag[2].0.x, y: diag[2].1.y - diag[2].0.y)
        XCTAssertEqual(main1.x * rec1.x + main1.y * rec1.y, 0, accuracy: 1e-6)

        // Portrait frame reciprocals stay inside bounds and remain perpendicular.
        let portrait = CGRect(x: 0, y: 0, width: 300, height: 600)
        let pDiag = CameraGuides.diagonals(portrait)
        XCTAssertEqual(pDiag.count, 6)
        for (a, b) in pDiag {
            XCTAssertTrue(portrait.insetBy(dx: -1e-6, dy: -1e-6).contains(a))
            XCTAssertTrue(portrait.insetBy(dx: -1e-6, dy: -1e-6).contains(b))
        }
        let pm = CGPoint(x: pDiag[0].1.x - pDiag[0].0.x, y: pDiag[0].1.y - pDiag[0].0.y)
        let pr = CGPoint(x: pDiag[2].1.x - pDiag[2].0.x, y: pDiag[2].1.y - pDiag[2].0.y)
        XCTAssertEqual(pm.x * pr.x + pm.y * pr.y, 0, accuracy: 1e-6)

        XCTAssertTrue(CameraGuides.goldenRatio(.zero).isEmpty)
        XCTAssertTrue(CameraGuides.centerCross(.zero).isEmpty)
        XCTAssertTrue(CameraGuides.diagonals(.zero).isEmpty)
    }

    @MainActor
    func testOffscreenStudioUXSnapshots() async throws {
        let captureDir = ProcessInfo.processInfo.environment["MERIDIAN_UX_CAPTURE_DIR"]
        guard let captureDir, !captureDir.isEmpty else { return }
        let outDir = URL(fileURLWithPath: captureDir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let editor = try Editor(url: nil, audioEnabled: false)
        let game = Game(seed: 9, terrain: false)
        game.camera = Camera(position: D3(4.5, 3.2, 6.2), yaw: -0.62, pitch: -0.32)
        try game.upsert(Entity(id: "Floor", mesh: "cube", position: D3(0, -0.5, 0), scale: V3(12, 0.2, 12), color: V3(0.18, 0.21, 0.26), roughness: 0.7))
        try game.upsert(Entity(id: "Hero", mesh: "cube", position: D3(0, 0.5, 0), scale: V3(1.2, 1.8, 1.2), color: V3(0.32, 0.84, 0.72), roughness: 0.35))
        try game.upsert(Entity(id: "Orb", mesh: "sphere", position: D3(2.2, 0.6, -1.0), scale: V3(1.1, 1.1, 1.1), color: V3(0.95, 0.56, 0.26), roughness: 0.25))
        try game.upsert(Entity(id: "Pillar", mesh: "cube", position: D3(-2.1, 1.0, -1.6), scale: V3(0.8, 2.8, 0.8), color: V3(0.45, 0.64, 0.96), roughness: 0.45))
        try game.upsert(Entity(id: "Accent", mesh: "sphere", position: D3(-0.8, 0.3, 1.8), scale: V3(0.65, 0.65, 0.65), color: V3(0.92, 0.78, 0.30), roughness: 0.2))
        editor.install(game, url: nil, root: root, name: "UXStage", selection: .entity("Hero"))

        // Nested collections
        editor.createCollection(named: "Environment", entities: ["Floor"], color: .green)
        editor.createCollection(named: "Architecture", entities: ["Pillar"], color: .blue, parent: "Environment")
        editor.createCollection(named: "Props", entities: ["Orb"], color: .orange, parent: "Architecture")
        editor.createCollection(named: "Small", entities: ["Accent"], color: .yellow, parent: "Props")
        editor.createCollection(named: "Cast", entities: ["Hero"], color: .purple)
        editor.setCollectionHidden("Architecture", true)
        editor.setCollectionLocked("Environment", true)
        editor.collapsedCollections = ["Cast"]

        func saveBitmap(_ bitmap: NSBitmapImageRep, name: String) throws {
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: outDir.appendingPathComponent(name), options: .atomic)
        }

        func captureView<V: View>(_ view: V, size: CGSize, name: String) throws {
            let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height).preferredColorScheme(.dark))
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.appearance = NSAppearance(named: .darkAqua)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            try saveBitmap(bitmap, name: name)
        }

        // (a) Command Palette overlay open
        editor.recordCommand("view.quadView")
        editor.recordCommand("workspace.lookdev")
        let paletteBackdrop = ZStack {
            LinearGradient(colors: [Ink.inset, Ink.surface], startPoint: .top, endPoint: .bottom)
            CommandPaletteOverlay(editor: editor, initialQuery: "")
        }
        try captureView(paletteBackdrop, size: CGSize(width: 960, height: 600), name: "command-palette.png")

        // (b) Nested CollectionOutliner tree
        let outliner = VStack(spacing: 0) {
            CollectionOutliner(editor: editor)
                .padding(.horizontal, 8).padding(.top, 8)
            Spacer()
        }.background(Ink.surface).foregroundStyle(Ink.text).tint(Ink.mint).font(.system(size: 12))
        try captureView(outliner, size: CGSize(width: 300, height: 480), name: "nested-collection-outliner.png")

        // Unhide Architecture for clean 3D renders
        editor.setCollectionHidden("Architecture", false)
        let renderer = try AppleRenderer()

        // (c) Quad-View 2x2 layout
        editor.toggleQuadView()
        editor.activeQuadPane = .perspective
        let quadSize = CGSize(width: 1000, height: 640)
        let stage = StageView(editor: editor, renderer: renderer)
        stage.frame = NSRect(origin: .zero, size: quadSize)
        stage.layoutSubtreeIfNeeded()
        let quadSettings = try RenderSettings(width: Int(quadSize.width), height: Int(quadSize.height))
        let quadImages = try stage.renderQuadImages(settings: quadSettings)
        let quadBitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(quadSize.width), pixelsHigh: Int(quadSize.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        let qCtx = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: quadBitmap))
        NSGraphicsContext.current = qCtx
        let qCG = qCtx.cgContext
        let rects = QuadViewLayout.rects(in: quadSize)
        for pane in QuadViewPane.allCases {
            if let r = rects[pane], let img = quadImages[pane] {
                let dst = CGRect(x: r.minX, y: quadSize.height - r.maxY, width: r.width, height: r.height)
                qCG.draw(img, in: dst)
            }
        }
        qCG.translateBy(x: 0, y: quadSize.height)
        qCG.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: qCG, flipped: true)
        QuadViewOverlay.drawChrome(in: quadSize, active: .perspective)
        qCtx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        try saveBitmap(quadBitmap, name: "quad-view.png")
        stage.stop()
        editor.toggleQuadView()

        // (d) CameraOverlay with all composition guides + passepartout
        let camSize = CGSize(width: 960, height: 600)
        let camSettings = try RenderSettings(width: Int(camSize.width), height: Int(camSize.height))
        let scene = editor.game.scene(from: editor.game.camera, aspect: camSettings.renderAspect)
        let hdr = try renderer.render(scene, settings: camSettings)
        let bg = try XCTUnwrap(Editor.image(hdr.rgba8(settings: camSettings), width: Int(camSize.width), height: Int(camSize.height)))
        var guides = ShotSession.Guides()
        guides.mask = true
        guides.aspect = 16.0 / 9.0
        guides.composition.actionSafe = true
        guides.composition.titleSafe = true
        guides.composition.thirds = true
        guides.composition.goldenRatio = true
        guides.composition.centerCross = true
        guides.composition.diagonal = true
        guides.composition.passepartoutOpacity = 0.68
        let frame = CameraGuides.frame(in: camSize, aspect: guides.aspect, margin: 0.06)

        let camBitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(camSize.width), pixelsHigh: Int(camSize.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        let cCtx = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: camBitmap))
        NSGraphicsContext.current = cCtx
        let cCG = cCtx.cgContext
        cCG.draw(bg, in: CGRect(origin: .zero, size: camSize))
        cCG.translateBy(x: 0, y: camSize.height)
        cCG.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cCG, flipped: true)
        CameraOverlay.drawCompositionFrame(guides: guides, frame: frame, in: camSize)
        cCtx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        try saveBitmap(camBitmap, name: "camera-guides.png")
    }
}
#endif
