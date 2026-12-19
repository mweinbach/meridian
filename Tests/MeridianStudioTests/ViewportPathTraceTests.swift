#if os(macOS)
import AppKit
import Combine
import MetalKit
import Meridian
import XCTest
@testable import MeridianStudio

final class ViewportPathTraceTests: XCTestCase {
    private func tempFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeKeyEvent(keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags,
                              isRepeat: Bool = false) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: characters,
            charactersIgnoringModifiers: characters.lowercased(), isARepeat: isRepeat, keyCode: keyCode
        ))
    }

    @MainActor private func makeHost(size: CGSize = CGSize(width: 128, height: 96),
                          editor: Editor) throws -> (window: NSWindow, stage: StageView, metal: MTKView) {
        let stage = StageView(editor: editor, renderer: try AppleRenderer())
        stage.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = stage
        stage.layoutSubtreeIfNeeded()
        let metal = try XCTUnwrap(stage.subviews.compactMap { $0 as? MTKView }.first)
        metal.isPaused = true
        metal.enableSetNeedsDisplay = false
        metal.framebufferOnly = false
        metal.drawableSize = size
        return (window, stage, metal)
    }

    func testSettingsDefaultsClampingToggleAndClampParsing() {
        var settings = ViewportRenderSettings()
        XCTAssertEqual(settings.mode, .raster)
        XCTAssertEqual(settings.samples, 64)
        XCTAssertEqual(settings.bounces, 4)
        XCTAssertTrue(settings.denoise)
        XCTAssertNil(settings.clamp)
        XCTAssertEqual(settings.interactiveScale, 0.5)

        settings.toggleMode()
        XCTAssertEqual(settings.mode, .pathTrace)
        settings.toggleMode()
        XCTAssertEqual(settings.mode, .raster)

        let low = ViewportRenderSettings(mode: .pathTrace, samples: 0, bounces: -3, denoise: false,
                                         clamp: 0, interactiveScale: 0.05).clamped()
        XCTAssertEqual(low.samples, 1)
        XCTAssertEqual(low.bounces, 1)
        XCTAssertNil(low.clamp)
        XCTAssertEqual(low.interactiveScale, 0.25)

        let high = ViewportRenderSettings(mode: .pathTrace, samples: 9999, bounces: 99, denoise: true,
                                          clamp: 100_000, interactiveScale: 4).clamped()
        XCTAssertEqual(high.samples, 1024)
        XCTAssertEqual(high.bounces, 16)
        XCTAssertEqual(high.clamp, 65504)
        XCTAssertEqual(high.interactiveScale, 1.0)

        let bad = ViewportRenderSettings(clamp: .nan, interactiveScale: .infinity).clamped()
        XCTAssertNil(bad.clamp)
        XCTAssertEqual(bad.interactiveScale, 0.5)

        XCTAssertNil(ViewportRenderSettings.parseClamp(""))
        XCTAssertNil(ViewportRenderSettings.parseClamp("   "))
        XCTAssertNil(ViewportRenderSettings.parseClamp("0"))
        XCTAssertNil(ViewportRenderSettings.parseClamp("-2"))
        XCTAssertNil(ViewportRenderSettings.parseClamp("abc"))
        XCTAssertEqual(ViewportRenderSettings.parseClamp(" 8 "), 8)
        XCTAssertEqual(ViewportRenderSettings.parseClamp("99999"), 65504)
        XCTAssertEqual(ViewportRenderSettings.formatClamp(nil), "")
        XCTAssertEqual(ViewportRenderSettings.formatClamp(8), "8")
    }

    func testDecisionLogicPlayEditMixInteractionAndConvergence() {
        let raster = ViewportRenderSettings(mode: .raster)
        XCTAssertEqual(
            ViewportPathTraceDecision.decide(settings: raster, playing: false, hasEditMix: false,
                                             interacting: false, wasTracing: false, hasRenderer: true),
            ViewportPathTraceDecision(action: .raster, shouldResetHistory: false, shouldReleaseRenderer: true)
        )

        let trace = ViewportRenderSettings(mode: .pathTrace, samples: 32, bounces: 6, denoise: false, clamp: 12)
        XCTAssertEqual(
            ViewportPathTraceDecision.decide(settings: trace, playing: false, hasEditMix: false,
                                             interacting: false, wasTracing: false, hasRenderer: false),
            ViewportPathTraceDecision(action: .trace(samples: 32, bounces: 6, denoise: false, clamp: 12),
                                      shouldResetHistory: false, shouldReleaseRenderer: false)
        )
        XCTAssertEqual(
            ViewportPathTraceDecision.decide(settings: trace, playing: true, hasEditMix: false,
                                             interacting: false, wasTracing: true, hasRenderer: true),
            ViewportPathTraceDecision(action: .rasterFallback, shouldResetHistory: true, shouldReleaseRenderer: false)
        )
        XCTAssertEqual(
            ViewportPathTraceDecision.decide(settings: trace, playing: false, hasEditMix: true,
                                             interacting: false, wasTracing: false, hasRenderer: true),
            ViewportPathTraceDecision(action: .rasterFallback, shouldResetHistory: false, shouldReleaseRenderer: false)
        )
        XCTAssertEqual(
            ViewportPathTraceDecision.decide(settings: trace, playing: false, hasEditMix: false,
                                             interacting: true, wasTracing: true, hasRenderer: true),
            ViewportPathTraceDecision(action: .rasterFallback, shouldResetHistory: true, shouldReleaseRenderer: false)
        )

        XCTAssertTrue(ViewportPathTraceDecision.needsAnotherFrame(completed: 0, target: 4, presented: true))
        XCTAssertTrue(ViewportPathTraceDecision.needsAnotherFrame(completed: 3, target: 4, presented: true))
        XCTAssertFalse(ViewportPathTraceDecision.needsAnotherFrame(completed: 4, target: 4, presented: true))
        XCTAssertFalse(ViewportPathTraceDecision.needsAnotherFrame(completed: 1, target: 4, presented: false))
    }

    @MainActor func testEditorStoresPreferenceOutsideSceneAndStatusDoesNotFireEditorWillChange() throws {
        let root = try tempFolder(), file = root.appendingPathComponent("stage.scene.json")
        let editor = try meshEditor()
        try editor.writeScene(to: file)
        let baseline = try Data(contentsOf: file)

        editor.viewportRender = ViewportRenderSettings(mode: .pathTrace, samples: 5000, bounces: 20, denoise: false, clamp: 4)
        XCTAssertEqual(editor.viewportRender.samples, 1024)
        XCTAssertEqual(editor.viewportRender.bounces, 16)
        XCTAssertFalse(editor.dirty)
        try editor.writeScene(to: file)
        XCTAssertEqual(try Data(contentsOf: file), baseline)

        let reopened = try Editor(url: file, audioEnabled: false)
        XCTAssertEqual(reopened.viewportRender, ViewportRenderSettings())

        var editorChanges = 0
        var statusChanges = 0
        let c1 = editor.objectWillChange.sink { editorChanges += 1 }
        let c2 = editor.pathTraceStatus.objectWillChange.sink { statusChanges += 1 }
        defer { c1.cancel(); c2.cancel() }

        editor.pathTraceStatus.update(completed: 1, target: 16)
        editor.pathTraceStatus.update(completed: 2, target: 16)
        editor.pathTraceStatus.update(completed: 2, target: 16) // deduplicated
        XCTAssertEqual(editorChanges, 0, "per-sample progress must not invalidate Editor")
        XCTAssertEqual(statusChanges, 2)
        XCTAssertEqual(editor.pathTraceProgress?.completed, 2)
        XCTAssertEqual(editor.pathTraceProgress?.target, 16)

        // Increasing target preserves completed count; lowering resets to 0.
        editor.viewportRender.samples = 10
        editor.pathTraceStatus.update(completed: 8, target: 10)
        editor.viewportRender.samples = 16
        XCTAssertEqual(editor.pathTraceProgress?.completed, 8)
        XCTAssertEqual(editor.pathTraceProgress?.target, 16)
        editor.viewportRender.samples = 4
        XCTAssertEqual(editor.pathTraceProgress?.completed, 0)
        XCTAssertEqual(editor.pathTraceProgress?.target, 4)

        // Changing bounces/denoise/clamp resets progress.
        editor.pathTraceStatus.update(completed: 3, target: 4)
        editor.viewportRender.bounces = 2
        XCTAssertEqual(editor.pathTraceProgress?.completed, 0)
        editor.pathTraceStatus.update(completed: 3, target: 4)
        editor.viewportRender.denoise = true
        XCTAssertEqual(editor.pathTraceProgress?.completed, 0)
        editor.pathTraceStatus.update(completed: 3, target: 4)
        editor.viewportRender.clamp = 10
        XCTAssertEqual(editor.pathTraceProgress?.completed, 0)

        editor.viewportRender.mode = .raster
        XCTAssertNil(editor.pathTraceProgress)
    }

    @MainActor func testShiftZHotkeyTogglesAndRespectsGuards() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        let editor = try meshEditor()
        let stage = StageView(editor: editor, renderer: try AppleRenderer())
        defer { stage.stop() }
        stage.frame = CGRect(x: 0, y: 0, width: 320, height: 240)
        stage.layoutSubtreeIfNeeded()

        // Plain Z, Cmd+Shift+Z, Option+Shift+Z, Control+Shift+Z and repeats do not toggle.
        stage.keyDown(with: try makeKeyEvent(keyCode: 6, characters: "z", modifiers: []))
        XCTAssertEqual(editor.viewportRender.mode, .raster)
        stage.keyDown(with: try makeKeyEvent(keyCode: 6, characters: "Z", modifiers: [.shift, .command]))
        XCTAssertEqual(editor.viewportRender.mode, .raster)
        stage.keyDown(with: try makeKeyEvent(keyCode: 6, characters: "Z", modifiers: [.shift, .option]))
        XCTAssertEqual(editor.viewportRender.mode, .raster)
        stage.keyDown(with: try makeKeyEvent(keyCode: 6, characters: "Z", modifiers: [.shift, .control]))
        XCTAssertEqual(editor.viewportRender.mode, .raster)
        stage.keyDown(with: try makeKeyEvent(keyCode: 6, characters: "Z", modifiers: [.shift], isRepeat: true))
        XCTAssertEqual(editor.viewportRender.mode, .raster)

        // Shift+Z toggles on and off.
        let shiftZ = try makeKeyEvent(keyCode: 6, characters: "Z", modifiers: [.shift])
        stage.keyDown(with: shiftZ)
        XCTAssertEqual(editor.viewportRender.mode, .pathTrace)
        stage.keyDown(with: shiftZ)
        XCTAssertEqual(editor.viewportRender.mode, .raster)

        // Modal transform claims Shift+Z (XY plane lock).
        XCTAssertTrue(editor.beginTransform(.move))
        stage.keyDown(with: shiftZ)
        XCTAssertEqual(editor.viewportRender.mode, .raster)
        editor.cancelTransform()

        // Focused text view does not toggle.
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 100, height: 22))
        window.contentView?.addSubview(field)
        window.contentView?.addSubview(stage)
        editor.window = window
        stage.keyDown(with: shiftZ)
        XCTAssertEqual(editor.viewportRender.mode, .pathTrace)
        window.makeFirstResponder(field)
        if window.firstResponder is NSTextView {
            stage.keyDown(with: shiftZ)
            XCTAssertEqual(editor.viewportRender.mode, .pathTrace)
        }
        window.makeFirstResponder(stage)
        stage.keyDown(with: shiftZ)
        XCTAssertEqual(editor.viewportRender.mode, .raster)

        // Play mode ignores Shift+Z.
        editor.togglePlay()
        XCTAssertTrue(editor.playing)
        stage.keyDown(with: shiftZ)
        XCTAssertEqual(editor.viewportRender.mode, .raster)
        editor.togglePlay()
    }

    @MainActor func testBarSymbolsExist() {
        let s = ViewportRenderBar.symbols
        for name in [s.raster, s.rendered, s.settings, s.done, s.restart] {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
    }

    private final class DrawDriver: NSObject, MTKViewDelegate {
        var onDraw: ((MTKView) -> Void)?
        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
        func draw(in view: MTKView) { onDraw?(view) }
    }

    @MainActor func testMetalRayRendererPresentInvalidationAndStageToggleStability() throws {
        guard MetalRayRenderer.isSupported else { throw XCTSkip("Metal ray tracing unavailable") }
        let editor = try meshEditor()
        let host = try makeHost(editor: editor)
        defer { host.stage.stop(); host.window.close() }

        func stepStage() {
            autoreleasepool {
                host.stage.needsFrame = true
                host.metal.draw()
            }
        }

        // Lazily constructed: absent in Raster mode even after drawing.
        XCTAssertFalse(host.stage.hasPathTracer)
        stepStage()
        XCTAssertFalse(host.stage.hasPathTracer)

        // Enable Path Trace mode with target 4 samples: increments and stops requesting frames on convergence.
        editor.viewportRender = ViewportRenderSettings(mode: .pathTrace, samples: 4, bounces: 2, denoise: true)
        for expected in 1...4 {
            XCTAssertTrue(host.stage.needsFrame, "expected needsFrame before sample \(expected)")
            autoreleasepool { host.metal.draw() }
            XCTAssertTrue(host.stage.hasPathTracer)
            XCTAssertEqual(host.stage.accumulatedPathSamples, expected)
            XCTAssertEqual(editor.pathTraceProgress?.completed, expected)
        }
        XCTAssertFalse(host.stage.needsFrame, "must stop requesting frames after convergence")
        XCTAssertNil(editor.message)
        host.stage.resetPathTracer()

        // Direct MetalRayRenderer.present invalidation checks using a real MTKView draw cycle.
        let tracer = try MetalRayRenderer()
        defer { tracer.reset() }
        let probeView = MTKView(frame: CGRect(x: 0, y: 0, width: 128, height: 96), device: tracer.device)
        probeView.isPaused = true
        probeView.enableSetNeedsDisplay = false
        probeView.framebufferOnly = false
        probeView.drawableSize = CGSize(width: 128, height: 96)
        let probeWindow = NSWindow(contentRect: probeView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        probeWindow.isReleasedWhenClosed = false
        probeWindow.contentView = probeView
        defer { probeView.delegate = nil; probeWindow.close() }
        let driver = DrawDriver()
        probeView.delegate = driver

        func presentOnce(_ scene: RenderScene, settings: RenderSettings, samples: Int, bounces: Int,
                         edr: Bool = false, denoise: Bool = true) throws -> Bool {
            var outcome: Result<Bool, Error>?
            driver.onDraw = { view in
                outcome = Result {
                    try tracer.present(scene, settings: settings, samples: samples, bounces: bounces,
                                       in: view, edr: edr, denoise: denoise)
                }
            }
            autoreleasepool { probeView.draw() }
            driver.onDraw = nil
            return try XCTUnwrap(outcome).get()
        }

        let scene = editor.presentedScene(aspect: 128.0 / 96.0)
        var settings = try RenderSettings(width: 128, height: 96, exposure: 0)
        for _ in 0..<3 {
            XCTAssertTrue(try presentOnce(scene, settings: settings, samples: 4, bounces: 2))
        }
        XCTAssertEqual(tracer.accumulatedSamples, 3)
        XCTAssertFalse(tracer.hasConverged(target: 4))
        XCTAssertTrue(try presentOnce(scene, settings: settings, samples: 4, bounces: 2))
        XCTAssertTrue(tracer.hasConverged(target: 4))
        // Extra present when converged does not exceed target.
        XCTAssertTrue(try presentOnce(scene, settings: settings, samples: 4, bounces: 2))
        XCTAssertEqual(tracer.accumulatedSamples, 4)

        func assertResets(_ label: String, scene s: RenderScene? = nil, settings rs: RenderSettings? = nil,
                          samples: Int = 4, bounces: Int = 2, edr: Bool = false, denoise: Bool = true,
                          mutate: () -> Void = {}) throws {
            mutate()
            XCTAssertTrue(try presentOnce(s ?? scene, settings: rs ?? settings, samples: samples,
                                          bounces: bounces, edr: edr, denoise: denoise), label)
            XCTAssertEqual(tracer.accumulatedSamples, 1, label)
            // Advance to 2 so subsequent checks distinguish reset from staying at 1.
            XCTAssertTrue(try presentOnce(s ?? scene, settings: rs ?? settings, samples: max(2, samples),
                                          bounces: bounces, edr: edr, denoise: denoise), label)
            XCTAssertEqual(tracer.accumulatedSamples, 2, label)
        }

        try assertResets("clamp") { tracer.clamp = 5 }
        settings = try RenderSettings(width: 128, height: 96, exposure: 1.5)
        try assertResets("exposure", settings: settings)
        try assertResets("denoise off", settings: settings, denoise: false)
        try assertResets("denoise on", settings: settings, denoise: true)
        try assertResets("bounces", settings: settings, bounces: 3)
        try assertResets("edr on", settings: settings, bounces: 3, edr: true)
        try assertResets("edr off", settings: settings, bounces: 3, edr: false)

        let resized = try RenderSettings(width: 128, height: 96, scale: 0.5, exposure: 1.5)
        try assertResets("resize", settings: resized, bounces: 3)

        var moved = scene.camera
        moved.position.x += 0.5
        let movedScene = RenderScene(camera: moved, draws: scene.allDraws, sunDirection: scene.sunDirection,
                                     sunColor: scene.sunColor, fogDensity: scene.fogDensity, lights: scene.lights)
        try assertResets("camera move", scene: movedScene, settings: resized, bounces: 3)

        // emissionLight toggle invalidates world & history.
        var flippedDraws = movedScene.allDraws
        if !flippedDraws.isEmpty {
            var mat = flippedDraws[0].material
            mat.emissionLight.toggle()
            flippedDraws[0] = Draw(mesh: flippedDraws[0].mesh, material: mat, offset: flippedDraws[0].offset,
                                   scale: flippedDraws[0].scale, yaw: flippedDraws[0].yaw)
            let flipped = RenderScene(camera: moved, draws: flippedDraws, sunDirection: scene.sunDirection,
                                      sunColor: scene.sunColor, fogDensity: scene.fogDensity, lights: scene.lights)
            try assertResets("emissionLight", scene: flipped, settings: resized, bounces: 3)
        }

        // Explicit reset drops accumulatedSamples to 0.
        tracer.reset()
        XCTAssertEqual(tracer.accumulatedSamples, 0)

        // Lowering target below accumulated restarts cleanly.
        for _ in 0..<3 {
            XCTAssertTrue(try presentOnce(scene, settings: resized, samples: 4, bounces: 2))
        }
        XCTAssertEqual(tracer.accumulatedSamples, 3)
        XCTAssertTrue(try presentOnce(scene, settings: resized, samples: 2, bounces: 2))
        XCTAssertEqual(tracer.accumulatedSamples, 1)
        tracer.reset()

        // Toggle Raster <-> Path Trace 20 times in a row with AppleRenderer handoff via MTKView.draw().
        for i in 0..<20 {
            editor.viewportRender = ViewportRenderSettings(mode: i.isMultiple(of: 2) ? .raster : .pathTrace,
                                                           samples: 2, bounces: 2, denoise: true)
            stepStage()
            XCTAssertEqual(host.metal.colorPixelFormat, .bgra8Unorm_srgb)
            XCTAssertEqual(host.stage.hasPathTracer, !i.isMultiple(of: 2), "iteration \(i)")
        }
        XCTAssertNil(editor.message)

        // Offscreen renderCapture produces a non-blank path-traced HDR frame.
        editor.viewportRender = ViewportRenderSettings(mode: .pathTrace, samples: 4, bounces: 2, denoise: true)
        let (frame, captureSettings) = try host.stage.renderCapture()
        XCTAssertEqual(frame.width, 128)
        XCTAssertEqual(frame.height, 96)
        let rgba = frame.rgba8(settings: captureSettings)
        XCTAssertTrue(rgba.contains(where: { $0 > 0 }), "path-traced capture must not be blank")
        XCTAssertEqual(editor.pathTraceProgress?.completed, 4)

        // stop() releases the tracer.
        host.stage.stop()
        XCTAssertFalse(host.stage.hasPathTracer)
    }
}
#endif
