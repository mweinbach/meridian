#if os(macOS)
import SwiftUI
import MetalKit
import Meridian

struct Viewport: NSViewRepresentable {
    let editor: Editor
    let renderer: AppleRenderer

    func makeNSView(context: Context) -> StageView { StageView(editor: editor, renderer: renderer) }
    func updateNSView(_ nsView: StageView, context: Context) {}
    static func dismantleNSView(_ nsView: StageView, coordinator: ()) { nsView.stop() }
}

private final class Guides: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { (superview as? StageView)?.drawTools() }
}

@MainActor final class StageView: NSView, MTKViewDelegate {
    private let editor: Editor
    private let metal: MTKView
    private let renderer: AppleRenderer
    private var rayRenderer: MetalRayRenderer?
    private var wasPathTracing = false
    private var looking = false
    private let guides = Guides()
    private let mix = EditMixView(frame: .zero)
    private let quadOverlay = QuadViewOverlay(frame: .zero)
    private let objectives = MissionOverlay(frame: .zero)
    private var hudDrag = false
    private var sound: AppleSound?
    private var completed: Int?
    private var held = Set<UInt16>()
    private var pad = GamepadController()
    private var lastTime: CFTimeInterval?
    private var reportTime: CFTimeInterval = 0
    private var frames = 0
    private var drag: Drag?
    private var quadGizmo: (view: ViewRays, origin: V2, start: V2)?
    private var quadDrag: (pane: QuadViewPane, start: V2, startPivot: D3, startCamera: Camera, kind: Drag.Kind, paneSize: CGSize)?
    private var look = V2.zero
    private var lastError: String?
    private var lastCompositeError: String?
    private var cursor: V2?
    private var feedback: (message: String, until: CFTimeInterval)?
    private var aim = false
    /// A keyboard transform follows the pointer from where it started, without a button held.
    private var modal: (start: V2, last: V2)?
    private var marquee: (start: V2, end: V2)?
    /// A plain click on an already selected object keeps the group for a drag and
    /// reduces the selection to that object only if the mouse comes up without moving.
    private var narrowOnRelease: Selection?
    private(set) var waterReading: (uv: V2, text: String)?
    var waterAim = false { didSet { refreshGuides() } }
    private(set) lazy var meshInput = MeshEditInput(editor: editor)
    private(set) lazy var physicsInput = PhysicsInput(editor: editor)
    var needsFrame = true
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func resignFirstResponder() -> Bool { releaseKeys(); return super.resignFirstResponder() }

    init(editor: Editor, renderer: AppleRenderer) {
        self.editor = editor
        self.renderer = renderer
        metal = MTKView(frame: .zero, device: renderer.device)
        super.init(frame: .zero)
        wantsLayer = true
        guides.wantsLayer = true
        guides.clipsToBounds = true
        objectives.isHidden = true
        for view in [metal as NSView, mix, quadOverlay, guides, objectives] {
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
                                                            .mouseMoved, .mouseEnteredAndExited], owner: self, userInfo: nil))
        metal.preferredFramesPerSecond = 60
        metal.autoResizeDrawable = true
        editor.viewport = self
        editor.enableMaterialDrops()
        metal.delegate = self
    }
    required init?(coder: NSCoder) { nil }
    override func layout() {
        super.layout()
        if metal.frame != bounds {
            clearWaterReading()
            metal.frame = bounds
            guides.frame = bounds
            mix.frame = bounds
            quadOverlay.frame = bounds
            objectives.frame = bounds
            needsFrame = true
        }
    }
    func setPlaying(_ active: Bool) {
        hudDrag = false
        feedback = nil
        clearWaterReading()
        aim = active && editor.game.entities.values.contains { $0.fracture != nil }
        refreshGuides()
        objectives.isHidden = !active || editor.testingPhysics
        if active {
            quadOverlay.clear()
            completed = editor.game.mission?.completedCount
            guard editor.audioEnabled else { return }
            do { sound = try AppleSound() }
            catch { editor.report(StudioError.message("Audio unavailable: \(error.localizedDescription)")) }
        } else {
            sound?.stop()
            sound = nil
        }
    }

    func stop() { metal.delegate = nil; quadOverlay.clear(); setPlaying(false); releasePathTracer() }

    var hasPathTracer: Bool { rayRenderer != nil }
    var isPathTracingActive: Bool { wasPathTracing }
    var accumulatedPathSamples: Int { rayRenderer?.accumulatedSamples ?? 0 }

    func setDisplayPaused(_ paused: Bool) { metal.isPaused = paused }

    func resetPathTracer() {
        rayRenderer?.reset()
        wasPathTracing = false
    }

    func releasePathTracer() {
        rayRenderer?.reset()
        rayRenderer = nil
        wasPathTracing = false
    }

    private func pathTracer() throws -> MetalRayRenderer {
        if let rayRenderer { return rayRenderer }
        guard MetalRayRenderer.isSupported else {
            throw StudioError.message("Path tracing requires a Metal GPU with hardware ray tracing.")
        }
        let created = try MetalRayRenderer()
        rayRenderer = created
        return created
    }

    private var isInteracting: Bool {
        if let drag, drag.kind != .marquee { return true }
        if modal != nil || !held.isEmpty || looking { return true }
        if editor.pending != nil { return true }
        if editor.sculptBench?.stroke != nil || editor.sculptBench?.gesture != nil { return true }
        if editor.openPaint?.stroke != nil { return true }
        if editor.groomBench?.session != nil { return true }
        if editor.posed?.session != nil { return true }
        if editor.boneEditing?.session != nil || editor.weightPaint?.last != nil { return true }
        if physicsInput.deformables.drag != nil { return true }
        return false
    }

    private func resumePathTraceIfNeeded() {
        if editor.viewportRender.mode == .pathTrace && !wasPathTracing && !isInteracting {
            needsFrame = true
        }
    }

    func releaseKeys() {
        pad.reset()
        held.removeAll(keepingCapacity: true)
        look = .zero
        looking = false
        lastTime = nil
        marquee = nil
        meshInput.cancel()
        physicsInput.deformables.cancel()
        if modal != nil { modal = nil; editor.cancelTransform() }
        editor.cancelBoneSession()
        if drag != nil {
            drag = nil
            if editor.transform != nil { editor.confirmTransform() } else { editor.finishGesture() }
        }
        if quadGizmo != nil { quadGizmo = nil; editor.cancelTransform() }
        quadDrag = nil
        resumePathTraceIfNeeded()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { needsFrame = true }

    private func settings() throws -> RenderSettings {
        try RenderSettings(width: Int(metal.drawableSize.width), height: Int(metal.drawableSize.height),
                           scale: editor.renderScale, exposure: max(-24, min(24, editor.exposure + editor.editExposure)))
    }

    var renderAspect: Float { (try? settings().renderAspect) ?? aspect }

    func draw(in view: MTKView) {
        guard view.drawableSize.width > 0, view.drawableSize.height > 0 else { return }
        let now = CACurrentMediaTime()
        let dt = min(now - (lastTime ?? now), 0.1)
        lastTime = now
        let running = editor.playing && editor.game.playback?.paused != true
        guard needsFrame || running || !held.isEmpty else { return }
        if editor.resumeAfterSeek == nil, !editor.advanceCached(seconds: dt) { advance(dt) }
        needsFrame = false
        if editor.playing {
            if editor.testingPhysics, editor.entity?.basin != nil { refreshGuides() }
            if physicsInput.drawsWhilePlaying { refreshGuides() }
            objectives.update(editor.game, gamepad: pad.showsPrompts)
            let shore = editor.monitoredShore
            sound?.update(editor.game, solo: shore == nil ? editor.monitoredSource : nil,
                          waterOnly: editor.testingPhysics && editor.physicsMonitor == .water,
                          receiverOnly: editor.testingPhysics && editor.physicsMonitor == .receiver,
                          oceanContacts: shore)
            if completed != editor.game.mission?.completedCount {
                completed = editor.game.mission?.completedCount
                editor.objectWillChange.send()
            }
        } else { guides.needsDisplay = true }
        do {
            var settings = try settings()
            if editor.quadView && !editor.playing {
                mix.show(nil)
                if rayRenderer != nil { releasePathTracer() }
                editor.pathTraceStatus.clear()
                let rendered = try renderQuadImages(settings: settings)
                quadOverlay.update(rendered)
                let scene = editor.presentedScene(aspect: settings.renderAspect)
                lastError = nil
                describe(scene, settings: settings, fps: nil)
                publishTextureUsage()
                return
            }
            quadOverlay.clear()
            let look = editor.viewportRender.resolvedPresentation(shot: editor.activeShot, environment: editor.game.environment)
            var mixed = try editor.editMix(renderer, settings: settings)
            let graph = try GraphViewport(stack: mixed == nil ? look.grade : nil,
                                          settings: settings, device: renderer.device)
            if let graph { settings = graph.settings }
            let scene = editor.presentedScene(aspect: settings.renderAspect)
            if let frame = scene.worldFrame, frame.pending > 0 || frame.stalls > 0 { needsFrame = true }
            if let graph, graph.fallback != nil {
                mixed = (try editor.portableGraph(renderer, scene: scene, preview: graph), settings)
            }
            let mixedLook = editor.previewedEdit == nil ? look.transform
                : CompositorOperations.editTransform(master: editor.openEdit?.grade, scene: editor.game.environment.grade)
            mix.show(mixed, transform: mixedLook)
            let decision = ViewportPathTraceDecision.decide(
                settings: editor.viewportRender, playing: editor.playing, hasEditMix: mixed != nil,
                interacting: isInteracting, wasTracing: wasPathTracing, hasRenderer: rayRenderer != nil
            )
            let frameIndex = editor.game.tick
            let assetRoot = editor.root
            var compositeError = graph?.fallback
            switch decision.action {
            case .raster:
                if decision.shouldReleaseRenderer { releasePathTracer() }
                editor.pathTraceStatus.clear()
                if mixed == nil {
                    try renderer.present(scene, settings: settings, in: metal, edr: false,
                                         transform: look.transform, grade: look.grade,
                                         frameIndex: frameIndex, assetRoot: assetRoot)
                    compositeError = renderer.lastCompositeError
                }
            case .rasterFallback:
                if decision.shouldResetHistory { resetPathTracer() }
                if mixed == nil {
                    try renderer.present(scene, settings: settings, in: metal, edr: false,
                                         transform: look.transform, grade: look.grade,
                                         frameIndex: frameIndex, assetRoot: assetRoot)
                    compositeError = renderer.lastCompositeError
                }
                if editor.playing || mixed != nil {
                    editor.pathTraceStatus.clear()
                } else {
                    editor.pathTraceStatus.update(completed: 0, target: editor.viewportRender.samples,
                                                  pausedForInteraction: true)
                }
            case let .trace(samples, bounces, denoise, clamp):
                do {
                    let tracer = try pathTracer()
                    let config = editor.viewportRender.clamped()
                    tracer.clamp = clamp
                    tracer.noiseThreshold = config.noiseThreshold
                    tracer.minSamples = config.minSamples
                    let traceScene = scene.particles.isEmpty ? scene : scene.expandingParticles()
                    let presented = try tracer.present(traceScene, settings: settings, samples: samples,
                                                       bounces: bounces, in: metal, edr: false, denoise: denoise,
                                                       transform: look.transform, grade: look.grade,
                                                       frameIndex: frameIndex, assetRoot: assetRoot)
                    compositeError = tracer.lastCompositeError
                    if presented {
                        wasPathTracing = true
                        let done = tracer.accumulatedSamples
                        editor.pathTraceStatus.update(completed: done, target: samples)
                        if ViewportPathTraceDecision.needsAnotherFrame(completed: done, target: samples, presented: true) {
                            needsFrame = true
                        }
                    }
                } catch where rayRenderer == nil {
                    lastError = String(describing: error)
                    editor.report(error)
                    editor.viewportRender.mode = .raster
                    try renderer.present(scene, settings: settings, in: metal, edr: false,
                                         transform: look.transform, grade: look.grade,
                                         frameIndex: frameIndex, assetRoot: assetRoot)
                    compositeError = renderer.lastCompositeError
                }
            }
            reportCompositeError(compositeError)
            editor.updatePictureInPicture(renderer: renderer)
            lastError = nil
            frames += 1
            let elapsed = now - reportTime
            if !running || elapsed >= 0.6 {
                let fps = running && elapsed < 2 ? Int((Double(frames)/elapsed).rounded()) : nil
                describe(scene,settings:settings,fps:fps)
                publishTextureUsage()
                frames = 0
                reportTime = now
            }
        } catch {
            if lastError != String(describing: error) { lastError = String(describing: error); editor.report(error) }
        }
    }

    private func reportCompositeError(_ error: String?) {
        guard error != lastCompositeError else { return }
        if let error { editor.message = error }
        else if editor.message == lastCompositeError { editor.message = nil }
        lastCompositeError = error
    }

    private func describe(_ scene: RenderScene, settings: RenderSettings, fps: Int? = nil) {
        if editor.worldFrame != scene.worldFrame { editor.worldFrame = scene.worldFrame }
        let count = scene.visibleDraws(aspect:settings.renderAspect, height:settings.renderHeight).reduce(0) { $0 + $1.mesh.indexCount/3 }
        let rate = fps.map { "   ·   \($0) FPS" } ?? ""
        let stats = "\(count.formatted()) tris   ·   \(settings.renderWidth) × \(settings.renderHeight)\(rate)"
        if stats != editor.stats { editor.stats = stats }
    }

    private func publishTextureUsage() {
        let usage = renderer.textureResidency
        if editor.textureUsage != usage { editor.textureUsage = usage }
    }

    /// The hidden Metal view does not receive a display callback after
    /// every seek. Publish the count from the exact frame being captured.
    func prepareCapture() throws -> (RenderScene,RenderSettings) {
        let settings = try settings()
        let scene = editor.presentedScene(aspect:settings.renderAspect)
        describe(scene,settings:settings)
        return (scene,settings)
    }

    /// The hidden capture owns its clock. Display timing must never advance
    /// a second frame while the inspector is laying out the sampled state.
    func preparePhysicsCapture(ticks: Int, probe: V2?) throws {
        guard !editor.playing, ticks >= 0 else { throw StudioError.message("Invalid physics preview.") }
        metal.isPaused = true
        editor.testPhysics()
        guard editor.testingPhysics else {
            throw StudioError.message(editor.message ?? "Could not prepare the physics preview.")
        }
        editor.game.step(ticks: ticks)
        if let probe {
            guard editor.entity?.basin != nil, let hit = editor.game.surfaceHit(uv: probe, aspect: renderAspect),
                  hit.id == editor.entity?.id else {
                throw StudioError.message("Aim --probe at the selected shallow basin’s water surface.")
            }
            editor.placeBasinProbe(hit)
        }
        editor.objectWillChange.send()
    }

    /// Residency is known only after Metal has encoded the frame. Update
    /// the status line before the host snapshots the surrounding controls.
    func renderCapture() throws -> (HDRFrame, RenderSettings) {
        let (scene, settings) = try prepareCapture()
        if let mixed = try editor.editMix(renderer, settings: settings) { return mixed }
        let look = editor.viewportRender.resolvedPresentation(shot: editor.activeShot, environment: editor.game.environment)
        func captured(_ beauty: HDRFrame, from camera: RenderScene) throws -> (HDRFrame, RenderSettings) {
            guard let stack = look.grade, stack.graph != nil else { return (beauty, settings) }
            let graded = try CompositeGraphPreview.portableFrame(stack: stack, beauty: beauty, scene: camera,
                                                                  settings: settings, frameIndex: editor.game.tick,
                                                                  assetRoot: editor.root)
            return (graded, settings)
        }
        if editor.viewportRender.mode == .pathTrace && !editor.playing {
            let tracer = try pathTracer()
            let config = editor.viewportRender.clamped()
            tracer.clamp = config.clamp
            let traceScene = scene.particles.isEmpty ? scene : scene.expandingParticles()
            let frame = try tracer.render(traceScene, settings: settings, samples: config.samples,
                                          bounces: config.bounces, denoise: config.denoise)
            editor.pathTraceStatus.update(completed: config.samples, target: config.samples)
            return try captured(frame, from: traceScene)
        }
        let frame = try renderer.render(scene, settings: settings)
        publishTextureUsage()
        return try captured(frame, from: scene)
    }

    /// Render each of the four Quad-View panes via the shared `AppleRenderer`.
    func renderQuadImages(settings: RenderSettings) throws -> [QuadViewPane: CGImage] {
        let scale = max(1, Double(settings.width) / max(1, bounds.width))
        let rects = QuadViewLayout.rects(in: bounds.size)
        let (shown, _) = editor.presented
        let source = shown === editor.game ? editor.retopologyStage() ?? shown : shown
        editor.showModelingView(in: source)
        editor.showPaint(in: source)
        editor.showGroom(in: source)
        editor.showSculptMode(in: source)
        editor.showWeightPaint(in: source)
        let look = editor.viewportRender.resolvedPresentation(shot: editor.activeShot, environment: editor.game.environment)
        let view = look.transform.isSDR ? look.transform : .filmic
        var compositeError: String?
        var rendered = [QuadViewPane: CGImage]()
        for pane in QuadViewPane.allCases {
            guard let rect = rects[pane], rect.width >= 2, rect.height >= 2 else { continue }
            let pw = max(2, Int((rect.width * scale).rounded()))
            let ph = max(2, Int((rect.height * scale).rounded()))
            let request = try RenderSettings(width: pw, height: ph, scale: settings.scale, exposure: settings.exposure)
            let graph = try GraphViewport(stack: look.grade, settings: request, device: renderer.device, quad: true)
            let paneSettings = graph?.settings ?? request
            let cam = editor.quadViewCamera(for: pane, aspect: paneSettings.renderAspect)
            let scene = source.scene(from: cam, aspect: paneSettings.renderAspect, soloCollection: editor.soloCollection,
                                     pinned: Set(editor.selectedIDs))
            if let frame = scene.worldFrame, frame.pending > 0 || frame.stalls > 0 { needsFrame = true }
            if let graph, let reason = graph.fallback {
                let frame = try editor.portableGraph(renderer, scene: scene, preview: graph)
                let rgb = view.rgb8(frame, settings: paneSettings)
                rendered[pane] = CompositorOperations.cgImage(rgb: rgb, width: paneSettings.width, height: paneSettings.height)
                compositeError = reason
            } else if let graph {
                let rgba = try renderer.graphPane(scene, settings: paneSettings, transform: view, grade: graph.stack,
                                                  frameIndex: editor.game.tick, assetRoot: editor.root)
                rendered[pane] = Editor.image(rgba, width: paneSettings.width, height: paneSettings.height)
                compositeError = compositeError ?? renderer.lastCompositeError
            } else {
                let frame = try renderer.render(scene, settings: paneSettings)
                rendered[pane] = Editor.image(frame.rgba8(settings: paneSettings), width: pw, height: ph)
            }
        }
        reportCompositeError(compositeError)
        return rendered
    }

    var hasQuadImages: Bool { !quadOverlay.currentImages.isEmpty }

    func clearQuadImages() { quadOverlay.clear() }

    /// A CAMetalLayer has no NSView backing-store pixels. Composite an offscreen draw
    /// of exactly the same frame into the window capture; no screen-reading permission.
    func composite(in content: NSView, bitmap: NSBitmapImageRep, prepared: (HDRFrame, RenderSettings)? = nil) throws {
        let (frame, settings) = try prepared ?? renderCapture()
        let quadImages: [QuadViewPane: CGImage]?
        if editor.quadView && !editor.playing {
            quadImages = try quadOverlay.currentImages.isEmpty ? renderQuadImages(settings: settings) : quadOverlay.currentImages
        } else {
            quadImages = nil
        }
        let look = editor.viewportRender.resolvedPresentation(shot: editor.activeShot, environment: editor.game.environment)
        let transform = look.grade?.graph == nil || !look.transform.isSDR ? DisplayTransform.filmic : look.transform
        let image = CompositorOperations.cgImage(rgb: transform.rgb8(frame, settings: settings),
                                                 width: settings.width, height: settings.height)
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw StudioError.message("Could not read back the Metal viewport.")
        }
        var rect = convert(bounds, to: content)
        if content.isFlipped { rect.origin.y = content.bounds.height - rect.maxY }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let cg = context.cgContext
        cg.scaleBy(x: CGFloat(bitmap.pixelsWide) / (content.bounds.width * cg.ctm.a),
                   y: CGFloat(bitmap.pixelsHigh) / (content.bounds.height * cg.ctm.d))
        cg.clip(to: rect)
        if let quadImages {
            quadOverlay.drawInto(cg, in: rect, images: quadImages)
        } else {
            cg.draw(image, in: rect)
        }
        cg.translateBy(x: rect.minX, y: rect.maxY)
        cg.scaleBy(x: 1, y: -1)
        // AppKit text needs the same flipped-coordinate hint as the on-screen guides.
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        drawTools()
        context.flushGraphics()
    }

    private var flying: Bool {
        !held.isEmpty || NSEvent.pressedMouseButtons & 0b10 != 0
    }

    /// G, R and S start a modal transform of the selection unless the camera is flying.
    private func beginModal(_ kind: TransformKind) -> Bool {
        guard !editor.playing, editor.tool != .sculpt, !flying, editor.beginTransform(kind) else { return false }
        let start = cursor ?? size * 0.5
        modal = (start, start)
        refreshGuides()
        return true
    }

    override func keyDown(with event: NSEvent) {
        pad.showsPrompts = false
        let key = event.keyCode
        let flags = event.modifierFlags
        if editor.playing, !editor.testingPhysics, objectives.handleHUDKey(event, game: editor.game) {
            held.removeAll(keepingCapacity: true)
            look = .zero
            return
        }
        if !editor.playing, editor.boneEditKey(code: key, text: event.charactersIgnoringModifiers ?? "", shift: flags.contains(.shift),
                                               command: flags.contains(.command), option: flags.contains(.option),
                                               control: flags.contains(.control), repeating: event.isARepeat,
                                               cursor: cursor ?? size * 0.5, view: rays) {
            refreshGuides()
            return
        }
        if !editor.playing, editor.poseKey(code: key, text: event.charactersIgnoringModifiers ?? "", shift: flags.contains(.shift),
                                           command: flags.contains(.command), option: flags.contains(.option),
                                           repeating: event.isARepeat, cursor: cursor ?? size * 0.5, view: rays) {
            refreshGuides()
            return
        }
        if !editor.playing, editor.sculptKey(code: key, keys: editor.sculptKeys(event), repeating: event.isARepeat, view: rays) {
            refreshGuides()
            return
        }
        if meshInput.keyDown(event, view: rays, flying: flying) { refreshGuides(); return }
        if !flags.contains(.command), editor.curveKey(code: key, text: event.charactersIgnoringModifiers ?? "") { refreshGuides(); return }
        if !flags.contains(.command), editor.paintKey(code: key, shift: flags.contains(.shift), repeating: event.isARepeat,
                                                      cursor: cursor ?? size * 0.5, view: rays) { return }
        if !flags.contains(.command), editor.groomKey(code: key, shift: flags.contains(.shift), repeating: event.isARepeat,
                                                      cursor: cursor ?? size * 0.5, view: rays) { return }
        if editor.transform != nil, !event.modifierFlags.contains(.command) {
            let text = key == 53 ? "\u{1b}" : key == 36 || key == 76 ? "\r" : key == 51 ? "\u{7f}" : event.charactersIgnoringModifiers ?? ""
            let constraint = editor.transform?.constraint
            let outcome = editor.transformKey(text, shift: event.modifierFlags.contains(.shift))
            if outcome == .confirm || outcome == .cancel {
                modal = nil
                drag = nil
            } else if outcome == .handled, editor.transform?.constraint != constraint, editor.transform?.typed.isEmpty == true {
                if let modal { editor.drive(from: modal.start, to: modal.last, view: rays) }
                else if let drag { editor.drive(from: drag.start, to: cursor ?? drag.start, view: rays, gizmo: true) }
            }
            refreshGuides()
            return
        }
        if drag != nil && key != 53 { return }
        if event.modifierFlags.contains(.command) { super.keyDown(with: event); return }
        if editor.playing && editor.game.playback != nil && key != 53 {
            if key == 3 && !event.isARepeat && editor.resumeAfterSeek == nil {
                clearWaterReading()
                editor.game.skipCutscene()
            }
            return
        }
        switch key {
        case 53:
            if editor.showingCommandPalette { editor.closeCommandPalette() }
            else if editor.playing { editor.togglePlay() }
            else if editor.pickingDestination { editor.pickingDestination = false }
            else if editor.shots.pickingFocus != nil { editor.shots.pickingFocus = nil }
            else if drag != nil { drag = nil; editor.finishGesture(cancel: true) }
            else if editor.tool == .sculpt { editor.activate(.move) }
            else { editor.choose(.world) }
        case 51, 117:
            if !event.isARepeat {
                if !editor.playing { editor.deleteSelection() }
                else if key == 51 { editor.respawn() }
            }
        case 3:
            if !editor.playing { editor.focus() }
            else if !event.isARepeat { editor.game.interact() }
        case 36, 76:
            if editor.playing && !event.isARepeat && editor.game.mission?.finished == true, editor.game.playAgain() {
                editor.mode = editor.game.viewMode
            }
        case 18, 19, 20, 21:
            if editor.playing {
                if key != 21 { editor.mode = key == 18 ? .fly : key == 19 ? .firstPerson : .thirdPerson }
            } else { editor.activate(Tool.allCases[Int(key - 18)]) }
        case 23:
            editor.activate(.sculpt)
        case 30, 33:
            if editor.tool == .sculpt && !editor.playing {
                editor.brush.radius = min(256, max(0.5, editor.brush.radius * (key == 30 ? 1.25 : 0.8)))
            }
        case 5:
            guard !event.isARepeat else { return }
            if event.modifierFlags.contains(.shift) && !editor.playing && (editor.grooming != nil || editor.canGroom) { editor.toggleGroomMode() }
            else if event.modifierFlags.contains(.shift) || editor.playing || !beginModal(.move) { impact() }
        case 15:
            if !event.isARepeat { _ = beginModal(.rotate) }
        case 1:
            if event.isARepeat || editor.playing || !beginModal(.scale) { held.insert(key) }
        case 4:
            if !editor.playing && !event.isARepeat { editor.setHidden(!event.modifierFlags.contains(.option)) }
        case 34:
            if !editor.playing && !event.isARepeat { editor.insertKeys() }
        case 6:
            if !editor.playing && !event.isARepeat && flags.contains(.shift)
                && !flags.contains(.option) && !flags.contains(.control)
                && !(window?.firstResponder is NSTextView) {
                editor.toggleViewportPathTrace()
            } else {
                super.keyDown(with: event)
            }
        case 11:
            if !editor.playing && !event.isARepeat { editor.togglePaintMode() }
        case 46:
            if !editor.playing && !event.isARepeat && !editor.selectedIDs.isEmpty
                && !flags.contains(.shift) && !flags.contains(.option) && !flags.contains(.control)
                && !(window?.firstResponder is NSTextView) {
                editor.showingMoveToCollection = true
            } else {
                super.keyDown(with: event)
            }
        case 99:
            if !event.isARepeat && !flags.contains(.option) && !flags.contains(.control) {
                editor.toggleCommandPalette()
            }
        case 12:
            if !event.isARepeat && flags.contains(.control) && flags.contains(.option) {
                editor.toggleQuadView()
            } else {
                held.insert(key)
            }
        case 0, 2, 13, 14, 49, 123...126: held.insert(key)
        default: super.keyDown(with: event)
        }
    }

    override func selectAll(_ sender: Any?) {
        if editor.boneEditing != nil { editor.selectAllEditJoints(); refreshGuides() }
        else if editor.posed != nil { editor.selectAllBones(); refreshGuides() } else if !editor.playing { editor.selectAll() }
    }

    /// Edit ▸ Copy and Paste copy the pose while posing; elsewhere they stay off.
    override func responds(to selector: Selector!) -> Bool {
        if selector == #selector(NSText.copy(_:)) || selector == #selector(NSText.paste(_:)) { return MainActor.assumeIsolated { editor.posed != nil } }
        return super.responds(to: selector)
    }
    @objc func copy(_ sender: Any?) { editor.copyPose() }
    @objc func paste(_ sender: Any?) { editor.pastePose() }

    override func keyUp(with event: NSEvent) {
        _ = objectives.handleHUDKey(event, game: editor.game)
        if editor.paintKeyUp(code: event.keyCode) { return }
        if editor.groomKeyUp(code: event.keyCode) { return }
        held.remove(event.keyCode)
        if editor.sculptKeyUp(code: event.keyCode) { refreshGuides() }
        if held.isEmpty { resumePathTraceIfNeeded() }
    }

    private func advance(_ dt: Double) {
        func axis(_ plus: UInt16, _ minus: UInt16) -> Float {
            (held.contains(plus) ? 1 : 0) - (held.contains(minus) ? 1 : 0)
        }
        let walking = editor.playing && editor.mode != .fly
        let boost = NSEvent.modifierFlags.contains(.shift)
        let speed: Float = walking ? (boost ? 10 : 5) : (boost ? 65 : 9)
        let vertical: Float = held.contains(49) ? 1 : axis(14, 12)
        var movement = normalized(V3(axis(2, 0), walking ? 0 : vertical, axis(13, 1))) * speed
        if walking { movement.y = vertical }
        let turning = V2(axis(124, 123), axis(126, 125)) * 1.5
        if editor.playing {
            // Integrate mouse deltas in the same fixed steps as the character, even
            // on displays that deliver several frames per simulation tick.
            let tick = editor.game.tick
            var input = Input(move: movement, look: turning + look / Float(max(Game.timeStep, dt)))
            if !editor.testingPhysics && editor.game.hudCapturesInput {
                held.removeAll(keepingCapacity: true)
                look = .zero
                input = Input()
            }
            if window?.isKeyWindow == true && window?.firstResponder === self {
                pad.pollApple()
                input = pad.input(for: editor.game, merging: input, hudEnabled: !editor.testingPhysics)
                if editor.mode != editor.game.viewMode { editor.mode = editor.game.viewMode }
            }
            editor.game.advance(input, seconds: dt)
            if tick != editor.game.tick { look = .zero }
        } else if !held.isEmpty && drag?.kind != .sculpt {
            var camera = editor.game.camera
            turn(&camera, by: turning * Float(dt))
            let direction = camera.right * movement.x + camera.forward * movement.z + V3(0, movement.y, 0)
            camera.position += D3(direction) * dt
            editor.navigate(camera)
        }
    }

    private func turn(_ camera: inout Camera, by delta: V2) {
        camera.yaw = (camera.yaw + delta.x).remainder(dividingBy: 2 * .pi)
        camera.pitch = min(.pi / 2, max(-.pi / 2, camera.pitch + delta.y))
    }

    private var aspect: Float { Float(bounds.width / max(1, bounds.height)) }
    private func project(_ point: D3) -> V2? {
        let camera = editor.testingPhysics ? editor.game.viewCamera : editor.game.camera
        return camera.project(point, aspect: aspect).map { $0.uv * size }
    }

    private func pixel(_ event: NSEvent) -> V2 {
        let point = convert(event.locationInWindow, from: nil)
        return V2(Float(point.x), Float(point.y))
    }
    func refreshGuides() { guides.needsDisplay = true }

    func clearWaterReading() {
        guard waterReading != nil else { return }
        waterReading = nil
        refreshGuides()
    }

    func inspectWater(at point: V2) {
        if editor.testingPhysics, editor.entity?.basin != nil, size.min() > 0 {
            if let hit = editor.game.surfaceHit(uv: point / size, aspect: renderAspect) { editor.placeBasinProbe(hit) }
            return
        }
        guard editor.canProbeSequence, size.min() > 0 else { return }
        let uv = point/size
        waterReading = editor.probeWaterInView(uv:uv).map { (uv,$0) }
        refreshGuides()
    }

    private var size: V2 { V2(Float(bounds.width), Float(bounds.height)) }
    private var rays: ViewRays { ViewRays(camera: editor.game.camera, size: size) }

    private func track(_ point: V2?) {
        cursor = point.flatMap { p in
            p.x >= 0 && p.y >= 0 && p.x < size.x && p.y < size.y ? p : nil
        }
        if editor.tool == .sculpt && !editor.playing { refreshGuides() }
    }

    override func mouseEntered(with event: NSEvent) { track(pixel(event)) }
    override func mouseMoved(with event: NSEvent) {
        let p = pixel(event)
        if editor.playing, !editor.testingPhysics, editor.game.hudCapturesInput {
            editor.game.handleHUDPointer(at: p, in: objectives.hudViewport, press: false)
            return
        }
        track(p)
        if editor.boneEditPointerMoved(p, view: rays) { refreshGuides() }
        if editor.posePointerMoved(p, view: rays) { refreshGuides() }
        if editor.sculptPointerMoved(p, view: rays) { refreshGuides(); return }
        if editor.weightPointerMoved(p, view: rays) { return }
        if editor.paintPointerMoved(p, view: rays) { return }
        if editor.groomPointerMoved(p, view: rays) { return }
        if editor.curveEditing != nil { return }
        meshInput.mouseMoved(event, at: p, view: rays)
        if let current = modal {
            modal = (current.start, p)
            editor.drive(from: current.start, to: p, view: rays, invertIncrements: event.modifierFlags.contains(.shift))
            refreshGuides()
        }
    }
    override func mouseExited(with event: NSEvent) { track(nil) }
    override func tabletProximity(with event: NSEvent) {
        editor.sculptBench?.eraser = event.isEnteringProximity && event.pointingDeviceType == .eraser
    }
    override func flagsChanged(with event: NSEvent) {
        if editor.tool == .sculpt && !editor.playing { refreshGuides() }
        super.flagsChanged(with: event)
    }

    private var brushHit: D3? {
        guard let cursor else { return nil }
        return editor.game.terrainPoint(uv: cursor / size, aspect: aspect)
    }

    func previewBrush() {
        for uv in [V2(0.34, 0.72), V2(0.67, 0.78), V2(0.5, 0.9)] {
            track(uv * size)
            if brushHit != nil { break }
        }
    }

    private func impact() {
        let uv = editor.playing ? V2(repeating: 0.5) : (cursor ?? size * 0.5) / size
        guard let result = editor.impact(uv: uv, aspect: aspect) else { return }
        let text: String
        if result.affected.isEmpty { text = "No breakable surface" }
        else if result.released == 0 { text = "Surface cracked" }
        else { text = "\(result.released) \(result.released == 1 ? "piece" : "pieces") released" }
        feedback = (text, CACurrentMediaTime() + 1)
        refreshGuides()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refreshGuides() }
    }

    private func distance(_ p: V2, _ q: V2) -> Float {
        let d = p - q
        return (d.x * d.x + d.y * d.y).squareRoot()
    }
    private func projectedAxis(_ index: Int, camera: Camera) -> V2 {
        let axis = V3(editor.transformFrame[index])
        return V2(Meridian.dot(camera.right, axis), -Meridian.dot(camera.up, axis))
    }
    private func axisHit(_ p: V2, view: ViewRays) -> Int? {
        guard editor.tool == .move || editor.tool == .scale,
              let point = editor.transformPivot, let start = view.project(point) else { return nil }
        for index in 0..<3 {
            let dir = projectedAxis(index, camera: view.camera)
            let t = ((p.x - start.x) * dir.x + (p.y - start.y) * dir.y) / max(0.001, dir.x * dir.x + dir.y * dir.y)
            guard (dir * dir).sum() >= 1 / 36.0 else { continue }
            if t >= 8 && t <= 80 && distance(start + dir * t, p) < 8 { return index }
        }
        return nil
    }

    fileprivate func drawTools() {
        func point(_ p: V2) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }
        func stroke(_ path: NSBezierPath, _ color: NSColor, _ width: CGFloat) {
            path.lineWidth = width + 2
            NSColor.black.withAlphaComponent(0.48).setStroke()
            path.stroke()
            path.lineWidth = width
            color.setStroke()
            path.stroke()
        }
        func ring(_ center: V2, _ r: CGFloat, _ color: NSColor, _ width: CGFloat) {
            let rect = CGRect(x: CGFloat(center.x) - r, y: CGFloat(center.y) - r, width: r * 2, height: r * 2)
            stroke(NSBezierPath(ovalIn: rect), color, width)
        }
        func drawGizmo(view: ViewRays) {
            guard editor.canTransform || editor.selection != .world,
                  let world = editor.transformPivot, let p = view.project(world) else { return }
            let tint = NSColor(srgbRed: 0.27, green: 0.93, blue: 0.81, alpha: 1)
            drawTransform(at: p, view: view, tint: tint, ring: ring, stroke: stroke, point: point)
        }
        func badge(_ message: String, tint: NSColor) {
            let label = NSAttributedString(string: message, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium), .foregroundColor: tint
            ])
            let size = label.size()
            let box = CGRect(x: 14, y: bounds.maxY - size.height - 26, width: size.width + 20, height: size.height + 12)
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
            label.draw(at: CGPoint(x: box.minX + 10, y: box.minY + 6))
        }
        if let feedback {
            if feedback.until > CACurrentMediaTime() { badge(feedback.message, tint: .white) }
            else { self.feedback = nil }
        }
        physicsInput.draw(view: ViewRays(camera: editor.playing ? editor.game.viewCamera : editor.game.camera, size: size))
        if editor.playing && editor.agentGuides, let id = editor.entity?.id,
           let actor = editor.game.entities[id], let route = editor.game.routes[id], route.agent != nil {
            AgentOverlay.draw(actor, route: route, camera: editor.game.viewCamera, size: size)
        }
        if editor.testingPhysics, let probe = editor.basinProbePosition, let p = project(probe) {
            ring(p, 6, .systemTeal, 2)
        }
        if editor.playing {
            if editor.canProbeSequence, let reading = waterReading {
                let p = reading.uv*size
                ring(p,5,.systemTeal,1.5)
                let label = NSAttributedString(string:reading.text,attributes:[
                    .font:NSFont.monospacedSystemFont(ofSize:11,weight:.medium),
                    .foregroundColor:NSColor.white
                ])
                let width = min(max(1,bounds.width-40),min(340,label.size().width.rounded(.up)+2))
                let textHeight = label.boundingRect(with:NSSize(width:width,height:bounds.height),
                                                    options:.usesLineFragmentOrigin).height.rounded(.up)
                let right = CGFloat(p.x)+14
                let x = right+width+20 < bounds.width ? right : max(6,CGFloat(p.x)-width-34)
                let y = max(6,min(CGFloat(p.y)-textHeight/2-7,bounds.height-textHeight-20))
                let box = CGRect(x:x,y:y,width:width+20,height:textHeight+14)
                NSColor.black.withAlphaComponent(0.82).setFill()
                NSBezierPath(roundedRect:box,xRadius:7,yRadius:7).fill()
                label.draw(with:box.insetBy(dx:10,dy:7),options:.usesLineFragmentOrigin)
            }
            if aim && editor.game.playback == nil { ring(size * 0.5, 5, .white, 1.4) }
            return
        }
        if waterAim { ring(size * 0.5, 5, .systemTeal, 1.5) }
        if editor.quadView && !editor.playing {
            for (pane, rect) in QuadViewLayout.rects(in: bounds.size) where rect.height > 0 && rect.width > 0 {
                let camera = editor.quadViewCamera(for: pane, aspect: Float(rect.width / rect.height))
                let local = ViewRays(camera: camera, size: V2(Float(rect.width), Float(rect.height)))
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: rect).addClip()
                let transform = NSAffineTransform()
                transform.translateX(by: rect.minX, yBy: rect.minY)
                transform.concat()
                drawGizmo(view: local)
                NSGraphicsContext.restoreGraphicsState()
            }
            QuadViewOverlay.drawChrome(in: bounds.size, active: editor.activeQuadPane)
            return
        }
        DetailBakeOverlay.draw(editor, view: ViewRays(camera: editor.game.camera, size: size))
        if editor.pickingDestination { badge("Click a walkable surface  ·  Esc to cancel", tint: .white) }
        if let id = editor.entity?.id, let route = editor.game.routes[id] {
            if let actor = editor.game.entities[id] {
                AgentOverlay.draw(actor, route: route, camera: editor.game.camera, size: size)
            }
        }
        if let goal = editor.destination, let p = project(goal) { ring(p, 7, .systemOrange, 2) }
        if editor.tool == .sculpt {
            if editor.brush.action == .path {
                let draft = editor.gradeDraft
                var connected = false
                let path = NSBezierPath()
                for sample in draft.preview {
                    guard let p = project(sample) else { connected = false; continue }
                    if connected { path.line(to: point(p)) } else { path.move(to: point(p)) }
                    connected = true
                }
                stroke(path, draft.mode == .road ? .systemYellow : .systemBlue, 2)
                for (i, knot) in draft.points.enumerated() {
                    if let p = project(knot) { ring(p, 5, i == draft.selected ? .systemOrange : .white, 2) }
                }
                if let cursor { ring(cursor, 5, .systemTeal, 1.5) }
                return
            }
            guard let cursor else { return }
            guard let hit = brushHit else {
                ring(cursor, 6, .systemOrange, 1.5)
                if feedback == nil { badge("Aim at the landscape", tint: .white) }
                return
            }
            let brush = editor.brush
            let action = brush.action.applyingShift(NSEvent.modifierFlags.contains(.shift))
            let color = action == .lower ? NSColor.systemOrange : NSColor(srgbRed: 0.32, green: 1, blue: 0.84, alpha: 1)
            func contour(radius: Double, width: CGFloat) {
                let path = NSBezierPath()
                var connected = false
                for i in 0...64 {
                    let angle = Double(i) * .pi / 32
                    let x = hit.x + cos(angle) * radius, z = hit.z + sin(angle) * radius
                    guard let y = editor.game.groundHeight(x: x, z: z), let p = project(D3(x, y, z)) else {
                        connected = false
                        continue
                    }
                    if connected { path.line(to: point(p)) } else { path.move(to: point(p)) }
                    connected = true
                }
                stroke(path, color, width)
            }
            contour(radius: brush.radius, width: 2)
            if brush.falloff > 0 && brush.falloff < 1 { contour(radius: brush.radius * (1 - brush.falloff), width: 0.8) }
            ring(cursor, 3, .white, 1.5)
            if feedback == nil {
                let values = String(format: "  ·  R %.2f m  ·  Y %.2f m", brush.radius, hit.y)
                if action == .paint, let site = editor.game.terrainHabitat(x: hit.x, z: hit.z) {
                    let preset = editor.brush.biome.kind
                    let report = String(format: " %.0f%%  ·  Wet %.2f  ·  %.1f°", 100 * site[preset], site.moisture, site.slope)
                    badge(preset.rawValue.capitalized + report, tint: color)
                } else { badge(action.rawValue + values, tint: color) }
            }
            return
        }
        if editor.showingMission, let mission = editor.game.mission {
            let step = mission.steps[editor.missionStep]
            if let target = editor.game.worldEntity(step.target)?.position {
                let path = NSBezierPath()
                var connected = false
                for i in 0...64 {
                    let angle = Double(i) * .pi / 32
                    let offset = D3(sin(angle), 0, cos(angle)) * step.radius
                    guard let p = project(target + offset) else { connected = false; continue }
                    if connected { path.line(to: point(p)) } else { path.move(to: point(p)) }
                    connected = true
                }
                stroke(path, .systemOrange, 1.3)
                if let p = project(target) { ring(p, 9, .systemOrange, 1.5) }
            }
        }
        for (i, light) in editor.game.environment.lights.enumerated() {
            guard let position = project(light.position) else { continue }
            ring(position, 4, .systemYellow, 1.3)
            if editor.selection == .light(i) { ring(position, 10, .white, 1.4) }
        }
        let fixture = editor.entity.flatMap { editor.game.worldEntity($0.id) }.flatMap { entity in
            entity.light?.attached(to: entity)
        }
        if let light = editor.light ?? fixture, let cone = light.cone {
            let axis = normalized(cone.direction)
            let right = normalized(Meridian.cross(axis, abs(axis.y) > 0.95 ? V3(1, 0, 0) : V3(0, 1, 0)))
            let up = Meridian.cross(right, axis)
            let apex = project(light.position)
            for angle in [cone.inner, cone.outer] {
                let path = NSBezierPath()
                var previous: V2?
                for i in 0...48 {
                    let t = Float(i) * (.pi / 24)
                    let radial = right * cosf(t) + up * sinf(t)
                    let vector = (axis * cosf(angle) + radial * sinf(angle)) * light.radius
                    let sample = project(light.position + D3(vector))
                    if let sample {
                        if let previous { path.move(to: point(previous)); path.line(to: point(sample)) }
                        if let apex, angle == cone.outer, i < 48, i.isMultiple(of: 12) {
                            path.move(to: point(apex)); path.line(to: point(sample))
                        }
                    }
                    previous = sample
                }
                stroke(path, .systemYellow, angle == cone.outer ? 1.2 : 0.7)
            }
        }
        CameraOverlay.draw(editor, size: bounds.size)
        if editor.drawSculptMode(view: rays, in: bounds) { return }
        if meshInput.draw(view: rays, in: bounds, backing: window?.backingScaleFactor) { return }
        if editor.drawBoneEdit(view: rays, badge: badge) { return }
        editor.drawMotionPathAndOnionSkin(view: rays)
        if editor.posed != nil { editor.drawPose(view: rays, badge: badge); return }
        if editor.drawWeights(view: rays, in: bounds) { return }
        if editor.drawCurves(view: rays) { return }
        drawSelection(ring: ring, stroke: stroke, point: point, badge: badge)
    }

    /// Selection markers, the gizmo at the pivot, the 3D cursor, the marquee and the snap target.
    private func drawSelection(ring: (V2, CGFloat, NSColor, CGFloat) -> Void, stroke: (NSBezierPath, NSColor, CGFloat) -> Void,
                               point: (V2) -> CGPoint, badge: (String, NSColor) -> Void) {
        let tint = NSColor(srgbRed: 0.27, green: 0.93, blue: 0.81, alpha: 1)
        if let c = project(editor.cursor3D) {
            ring(c, 7, .white, 1)
            let cross = NSBezierPath()
            for d in [V2(1, 0), V2(0, 1)] {
                cross.move(to: point(c - d * 11)); cross.line(to: point(c - d * 4))
                cross.move(to: point(c + d * 4)); cross.line(to: point(c + d * 11))
            }
            stroke(cross, .systemRed, 1)
        }
        if let box = marquee {
            let rect = CGRect(x: CGFloat(min(box.start.x, box.end.x)), y: CGFloat(min(box.start.y, box.end.y)),
                              width: CGFloat(abs(box.end.x - box.start.x)), height: CGFloat(abs(box.end.y - box.start.y)))
            tint.withAlphaComponent(0.1).setFill()
            NSBezierPath(rect: rect).fill()
            let edge = NSBezierPath(rect: rect)
            edge.setLineDash([4, 3], count: 2, phase: 0)
            stroke(edge, tint, 1)
        }
        if editor.picked.count > 1 {
            for id in editor.selectedIDs {
                guard let world = editor.game.worldEntity(id), let p = project(world.position) else { continue }
                let active = editor.selection == .entity(id)
                let path = NSBezierPath()
                for x in [Float(-1), 1] {
                    for y in [Float(-1), 1] {
                        path.move(to: point(p + V2(x * 4, y * 8)))
                        path.line(to: point(p + V2(x * 8, y * 8)))
                        path.line(to: point(p + V2(x * 8, y * 4)))
                    }
                }
                stroke(path, active ? .white : tint.withAlphaComponent(editor.isLocked(id) ? 0.4 : 0.85), active ? 1.6 : 1.2)
            }
        }
        for i in editor.selectedLights {
            guard editor.game.environment.lights.indices.contains(i), let p = project(editor.game.environment.lights[i].position) else { continue }
            ring(p, 10, editor.selection == .light(i) ? .white : tint, 1.4)
        }
        if let hit = editor.snapIndicator, let p = project(hit.point) {
            ring(p, 6, .systemOrange, 2)
            if let normal = hit.normal, let q = project(hit.point + normal * 0.5) {
                let path = NSBezierPath()
                path.move(to: point(p)); path.line(to: point(q))
                stroke(path, .systemOrange, 1.2)
            }
            let label = NSAttributedString(string: hit.kind.rawValue, attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.systemOrange
            ])
            label.draw(at: CGPoint(x: CGFloat(p.x) + 10, y: CGFloat(p.y) - 16))
        }
        if let session = editor.transform, feedback == nil { badge(session.summary, .white) }
        if editor.canTransform || editor.selection != .world,
           let world = editor.transformPivot, let p = rays.project(world) {
            drawTransform(at: p, view: rays, tint: tint, ring: ring, stroke: stroke, point: point)
        }
    }

    private func drawTransform(at p: V2, view: ViewRays, tint: NSColor,
                               ring: (V2, CGFloat, NSColor, CGFloat) -> Void,
                               stroke: (NSBezierPath, NSColor, CGFloat) -> Void, point: (V2) -> CGPoint) {
        if editor.tool == .select || !editor.canTransform {
            let path = NSBezierPath()
            for x in [Float(-1), 1] {
                for y in [Float(-1), 1] {
                    path.move(to: point(p + V2(x * 6, y * 12)))
                    path.line(to: point(p + V2(x * 12, y * 12)))
                    path.line(to: point(p + V2(x * 12, y * 6)))
                }
            }
            stroke(path, tint, 1.6)
        } else if editor.tool == .rotate { ring(p, 50, tint, 2.4) }
        else {
            for i in 0..<3 {
                let dir = projectedAxis(i, camera: view.camera)
                let end = p + dir * 72
                guard distance(p, end) >= 12 else { continue }
                let path = NSBezierPath()
                path.move(to: point(p))
                path.line(to: point(end))
                if editor.tool == .scale {
                    path.appendRect(CGRect(x: CGFloat(end.x) - 3, y: CGFloat(end.y) - 3, width: 6, height: 6))
                } else {
                    let wing = V2(dir.y, -dir.x) * 5
                    path.move(to: point(end - dir * 10 + wing))
                    path.line(to: point(end))
                    path.line(to: point(end - dir * 10 - wing))
                }
                let lock = editor.transform?.constraint
                let width: CGFloat = lock == .axis(i) ? 3.4 : 2.4
                stroke(path, [NSColor.systemRed, .systemGreen, .systemBlue][i], width)
            }
            ring(p, 5, .white, 2)
        }
    }

    private struct Drag {
        enum Kind { case orbit, pan, transform, sculpt, marquee }
        let kind: Kind
        let start: V2
        let camera: Camera
        let pivot: D3
    }

    private func start(_ kind: Drag.Kind, at p: V2) {
        let camera = editor.game.camera
        let pivot = (kind == .orbit ? editor.sculptOrbitPivot : nil) ?? editor.transformPivot ?? editor.worldPosition
            ?? (camera.position + D3(camera.forward) * 12)
        drag = Drag(kind: kind, start: p, camera: camera, pivot: pivot)
    }

    private var toolKind: TransformKind? {
        switch editor.tool {
        case .move: .move
        case .rotate: .rotate
        case .scale: .scale
        case .select, .sculpt: nil
        }
    }

    override func mouseDown(with event: NSEvent) {
        pad.showsPrompts = false
        window?.makeFirstResponder(self)
        let p = pixel(event)
        hudDrag = editor.playing && !editor.testingPhysics && editor.game.handleHUDPointer(at: p, in: objectives.hudViewport)
        if hudDrag { return }
        if editor.playing { inspectWater(at:p); return }
        track(p)
        if editor.quadView {
            let pt = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
            if let pane = QuadViewLayout.pane(at: pt, in: bounds.size),
               let rect = QuadViewLayout.rects(in: bounds.size)[pane],
               rect.width > 0, rect.height > 0 {
                editor.activeQuadPane = pane
                if event.modifierFlags.contains(.option) {
                    let kind: Drag.Kind = pane.isOrthographic ? .pan : .orbit
                    let pivot = editor.transformPivot ?? editor.worldPosition ?? editor.quadViewState.pivot
                    quadDrag = (pane, p, pane.isOrthographic ? editor.quadViewState.pivot : pivot,
                                editor.game.camera, kind, rect.size)
                    refreshGuides()
                    return
                }
                let paneAspect = Float(rect.width / rect.height)
                let uv = QuadViewLayout.localUV(for: pt, in: rect)
                let cam = editor.quadViewCamera(for: pane, aspect: paneAspect)
                let local = ViewRays(camera: cam, size: V2(Float(rect.width), Float(rect.height)))
                let origin = V2(Float(rect.minX), Float(rect.minY))
                let mode = SelectMode(shift: event.modifierFlags.contains(.shift), command: event.modifierFlags.contains(.command))
                if mode == .replace, editor.canTransform, let kind = toolKind,
                   let centre = editor.transformPivot.flatMap(local.project) {
                    let axis = axisHit(p - origin, view: local)
                    let radius = distance(centre, p - origin)
                    if axis != nil || radius <= 8 || (editor.tool == .rotate && abs(radius - 50) < 8),
                       editor.beginTransform(kind, constraint: axis.map(Constraint.axis) ?? .free) {
                        quadGizmo = (local, origin, p)
                        refreshGuides()
                        return
                    }
                }
                let saved = editor.game.camera
                editor.game.camera = cam
                let hit = editor.game.pick(uv: uv, aspect: paneAspect, soloCollection: editor.soloCollection, where: editor.pickable)
                editor.game.camera = saved
                if let hit {
                    editor.select(.entity(hit), mode: mode)
                } else if mode == .replace {
                    editor.choose(.world)
                }
                refreshGuides()
                return
            }
        }
        let flags = event.modifierFlags
        if editor.boneEditPointerDown(p, view: rays, shift: flags.contains(.shift), command: flags.contains(.command),
                                      option: flags.contains(.option)) { refreshGuides(); return }
        if editor.posePointerDown(p, view: rays, shift: flags.contains(.shift), command: flags.contains(.command),
                                  option: flags.contains(.option)) { refreshGuides(); return }
        if editor.sculptPointerDown(p, view: rays, keys: editor.sculptKeys(event), pressure: editor.sculptPressure(event),
                                    tilt: editor.sculptTilt(event), rotation: editor.sculptRotation(event)) { refreshGuides(); return }
        if editor.weightPointerDown(p, view: rays, shift: flags.contains(.shift), option: flags.contains(.option)) { return }
        if event.type == .leftMouseDown, editor.paintPointerDown(p, view: rays, pressure: Editor.pressure(event),
                                                                 command: flags.contains(.command), option: flags.contains(.option)) { return }
        if event.type == .leftMouseDown, editor.groomPointerDown(p, view: rays, pressure: Editor.pressure(event),
                                                                 option: flags.contains(.option)) { return }
        if editor.curvePointerDown(p, view: rays, shift: flags.contains(.shift), option: flags.contains(.option)) { refreshGuides(); return }
        if meshInput.mouseDown(event, at: p, view: rays) { refreshGuides(); return }
        if physicsInput.mouseDown(p, view: rays) { refreshGuides(); return }
        if modal != nil { modal = nil; editor.confirmTransform(); refreshGuides(); return }
        if editor.pickingDestination { editor.pickDestination(at: p / size, aspect: aspect); return }
        if editor.shots.pickingFocus != nil { editor.pickFocusTarget(uv: p / size, aspect: aspect); refreshGuides(); return }
        if event.modifierFlags.contains(.option) { start(.orbit, at: p); return }
        if editor.tool == .sculpt {
            if editor.brush.action == .path {
                if let hit = brushHit { editor.gradeDraft.add(hit, moving: event.modifierFlags.contains(.shift)) }
                return
            }
            start(.sculpt, at: p)
            editor.beginStroke()
            editor.paint(at: brushHit, shift: event.modifierFlags.contains(.shift))
            return
        }
        let mode = SelectMode(shift: event.modifierFlags.contains(.shift), command: event.modifierFlags.contains(.command))
        let axis = mode == .replace ? axisHit(p, view: rays) : nil
        let offset = editor.transformPivot.flatMap(project).map { distance($0, p) } ?? .infinity
        let grab = mode == .replace && editor.canTransform &&
            (axis != nil || offset <= 8 || (editor.tool == .rotate && abs(offset - 50) < 8))
        if !grab {
            let lights = editor.game.environment.lights
            let target: Selection?
            if let index = lights.indices.first(where: { i in
                guard let pos = project(lights[i].position) else { return false }
                return distance(p, pos) <= 8
            }) { target = .light(index) }
            else if let id = editor.cameraHit(CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)), size: bounds.size) { target = .entity(id) }
            else if let id = editor.game.pick(uv: p / size, aspect: aspect, soloCollection: editor.playing ? nil : editor.soloCollection, where: editor.pickable) {
                target = .entity(id)
            } else { target = nil }
            guard let target else {
                start(.marquee, at: p)
                marquee = (p, p)
                return
            }
            if mode == .replace && editor.isSelected(target) && editor.picked.count > 1 {
                editor.setSelection(editor.picked, active: target)
                narrowOnRelease = target
            } else { editor.select(target, mode: mode) }
            if mode != .replace { return }
        }
        if event.clickCount > 1 { editor.focus() }
        else if let kind = toolKind, editor.beginTransform(kind, constraint: axis.map(Constraint.axis) ?? .free) {
            start(.transform, at: p)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard !editor.playing && drag == nil && modal == nil else { return }
        let p = pixel(event)
        if editor.quadView {
            let pt = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
            if let pane = QuadViewLayout.pane(at: pt, in: bounds.size),
               let rect = QuadViewLayout.rects(in: bounds.size)[pane] {
                editor.activeQuadPane = pane
                quadDrag = (pane, p, editor.quadViewState.pivot, editor.game.camera, .pan, rect.size)
                refreshGuides()
                return
            }
        }
        start(.pan, at: p)
    }
    override func otherMouseDragged(with event: NSEvent) { mouseDragged(with: event) }
    override func otherMouseUp(with event: NSEvent) { mouseUp(with: event) }
    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard !editor.playing else { return }
        if editor.quadView {
            let p = pixel(event)
            let pt = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
            if let pane = QuadViewLayout.pane(at: pt, in: bounds.size),
               let rect = QuadViewLayout.rects(in: bounds.size)[pane] {
                editor.activeQuadPane = pane
                if pane.isOrthographic {
                    quadDrag = (pane, p, editor.quadViewState.pivot, editor.game.camera, .pan, rect.size)
                }
                refreshGuides()
                return
            }
        }
        if editor.boneEditing?.session != nil { editor.cancelBoneEditSession(); refreshGuides(); return }
        if editor.posed?.session != nil { editor.cancelBoneSession(); refreshGuides(); return }
        if meshInput.rightMouseDown(event, view: rays) { refreshGuides(); return }
        if modal != nil || drag?.kind == .transform {
            modal = nil
            drag = nil
            editor.cancelTransform()
        } else if event.modifierFlags.contains(.shift) {
            editor.placeCursor(uv: pixel(event) / size, aspect: aspect)
        }
    }
    override func rightMouseDragged(with event: NSEvent) {
        let delta = V2(Float(event.deltaX), -Float(event.deltaY)) * 0.004
        if editor.playing {
            if editor.testingPhysics || !editor.game.hudCapturesInput { look += delta }
            return
        }
        if editor.quadView, let qd = quadDrag, qd.pane.isOrthographic {
            mouseDragged(with: event)
            return
        }
        guard drag?.kind != .sculpt, modal == nil else { return }
        looking = true
        track(pixel(event))
        var camera = editor.game.camera
        turn(&camera, by: delta)
        editor.navigate(camera)
    }
    override func rightMouseUp(with event: NSEvent) {
        quadDrag = nil
        if looking {
            looking = false
            resumePathTraceIfNeeded()
        }
    }
    override func scrollWheel(with event: NSEvent) {
        guard !editor.playing, drag?.kind != .sculpt, modal == nil else { return }
        if editor.quadView {
            let p = pixel(event)
            let pane = QuadViewLayout.pane(at: CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)), in: bounds.size) ?? editor.activeQuadPane
            if pane.isOrthographic {
                let factor = exp(-Double(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.012 : 0.12))
                editor.quadViewState.zoom(by: factor)
                editor.invalidate()
                return
            }
        }
        if meshInput.scroll(event) { refreshGuides(); return }
        var camera = editor.game.camera
        let amount = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.045 : 1.3)
        if let height = camera.orthographicHeight {
            let next = height * Float(exp(-Double(amount) * 0.1))
            camera.orthographicHeight = min(Camera.heightRange.upperBound, max(Camera.heightRange.lowerBound, next))
        } else {
            camera.position += D3(camera.forward) * Double(amount)
        }
        editor.navigate(camera)
    }
    override func mouseUp(with event: NSEvent) {
        defer { resumePathTraceIfNeeded() }
        if hudDrag && event.type == .leftMouseUp { hudDrag = false; return }
        if let gizmo = quadGizmo {
            quadGizmo = nil
            if distance(gizmo.start, pixel(event)) >= 3 { editor.confirmTransform() } else { editor.cancelTransform() }
            refreshGuides()
            return
        }
        if quadDrag != nil {
            quadDrag = nil
            return
        }
        if event.type == .otherMouseUp && drag?.kind != .pan { return }
        let p = pixel(event)
        track(p)
        if editor.boneEditPointerUp(p, view: rays, shift: event.modifierFlags.contains(.shift),
                                    command: event.modifierFlags.contains(.command)) { refreshGuides(); return }
        if editor.posePointerUp(p, view: rays, shift: event.modifierFlags.contains(.shift),
                                command: event.modifierFlags.contains(.command)) { refreshGuides(); return }
        if event.type == .leftMouseUp, editor.sculptPointerUp(p, view: rays) { refreshGuides(); return }
        if event.type == .leftMouseUp, editor.weightPointerUp() { return }
        if event.type == .leftMouseUp, editor.paintPointerUp() { return }
        if event.type == .leftMouseUp, editor.groomPointerUp() { return }
        if event.type == .leftMouseUp, editor.curvePointerUp() { refreshGuides(); return }
        if event.type == .leftMouseUp, meshInput.mouseUp(event, at: p, view: rays) { refreshGuides(); return }
        if event.type == .leftMouseUp, physicsInput.mouseUp() { refreshGuides(); return }
        let finished = drag
        drag = nil
        if finished?.kind == .marquee, let box = marquee {
            marquee = nil
            let extent = box.end - box.start
            let mode = SelectMode(shift: event.modifierFlags.contains(.shift), command: event.modifierFlags.contains(.command))
            if abs(extent.x) < 4 && abs(extent.y) < 4 {
                if mode == .replace { editor.choose(.world) }
            } else { boxSelect(from: box.start, to: box.end, mode: mode) }
            refreshGuides()
            return
        }
        if finished?.kind == .transform {
            let moved = distance(finished!.start, p) >= 3
            if moved { editor.confirmTransform() } else { editor.cancelTransform() }
            if !moved, let only = narrowOnRelease { editor.choose(only) }
        } else { editor.finishGesture() }
        narrowOnRelease = nil
    }

    /// Objects whose origin projects inside the rectangle. Shift adds, Command removes.
    private func boxSelect(from a: V2, to b: V2, mode: SelectMode) {
        let low = pointwiseMin(a, b), high = pointwiseMax(a, b)
        func inside(_ point: D3) -> Bool {
            guard let q = project(point) else { return false }
            return q.x >= low.x && q.x <= high.x && q.y >= low.y && q.y <= high.y
        }
        var found = Set<Selection>()
        for id in editor.game.entities.keys where editor.pickable(id) {
            if let world = editor.game.worldEntity(id), inside(world.position) { found.insert(.entity(id)) }
        }
        for (i, light) in editor.game.environment.lights.enumerated() where inside(light.position) { found.insert(.light(i)) }
        switch mode {
        case .replace: editor.setSelection(found)
        case .extend: editor.setSelection(editor.picked.union(found))
        case .toggle: editor.setSelection(editor.picked.subtracting(found))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if hudDrag { return }
        if editor.playing { rightMouseDragged(with: event); return }
        if let gizmo = quadGizmo {
            guard editor.transform != nil else { quadGizmo = nil; return }
            editor.drive(from: gizmo.start - gizmo.origin, to: pixel(event) - gizmo.origin, view: gizmo.view,
                         invertIncrements: event.modifierFlags.contains(.shift), gizmo: true)
            refreshGuides()
            return
        }
        if editor.quadView, let qd = quadDrag {
            let p = pixel(event)
            let delta = p - qd.start
            if qd.pane.isOrthographic {
                editor.quadViewState.pivot = qd.startPivot + QuadViewCamera.panOffset(
                    for: qd.pane, delta: delta, paneHeight: qd.paneSize.height, distance: editor.quadViewState.distance
                )
                editor.invalidate()
            } else {
                var camera = qd.startCamera
                let relative = V3(qd.startPivot - camera.position)
                if qd.kind == .orbit {
                    turn(&camera, by: V2(-delta.x, delta.y) * 0.005)
                    camera.position = qd.startPivot - D3(camera.forward * Meridian.length(relative))
                } else {
                    let step = camera.frameHeight(at: max(0.1, Meridian.dot(relative, camera.forward))) / Float(max(1, qd.paneSize.height))
                    let offset = (camera.right * delta.x - camera.up * delta.y) * step
                    camera.position -= D3(offset)
                }
                editor.navigate(camera)
            }
            return
        }
        if editor.boneEditPointerDragged(pixel(event), view: rays) { track(pixel(event)); refreshGuides(); return }
        if editor.posePointerDragged(pixel(event), view: rays) { track(pixel(event)); refreshGuides(); return }
        if event.type == .leftMouseDragged, editor.sculptPointerDragged(pixel(event), view: rays, pressure: editor.sculptPressure(event),
                                                                        tilt: editor.sculptTilt(event), rotation: editor.sculptRotation(event)) {
            track(pixel(event))
            refreshGuides()
            return
        }
        if event.type == .leftMouseDragged, editor.weightPointerDragged(pixel(event), view: rays) { return }
        if event.type == .leftMouseDragged, editor.paintPointerDragged(pixel(event), view: rays, pressure: Editor.pressure(event)) { return }
        if event.type == .leftMouseDragged, editor.groomPointerDragged(pixel(event), view: rays, pressure: Editor.pressure(event)) { return }
        if event.type == .leftMouseDragged, editor.curvePointerDragged(pixel(event), view: rays) { refreshGuides(); return }
        if event.type == .leftMouseDragged, meshInput.mouseDragged(event, at: pixel(event), view: rays) { refreshGuides(); return }
        if event.type == .leftMouseDragged, physicsInput.mouseDragged(pixel(event), view: rays) { refreshGuides(); return }
        guard let drag else { return }
        let p = pixel(event)
        track(p)
        let delta = p - drag.start
        var camera = drag.camera
        let relative = V3(drag.pivot - camera.position)
        let step = camera.frameHeight(at: max(0.1, Meridian.dot(relative, camera.forward))) / max(1, size.y)
        let offset = (camera.right * delta.x - camera.up * delta.y) * step
        switch drag.kind {
        case .sculpt:
            editor.paint(at: brushHit, shift: event.modifierFlags.contains(.shift))
        case .orbit:
            turn(&camera, by: V2(-delta.x, delta.y) * 0.005)
            camera.position = drag.pivot - D3(camera.forward * Meridian.length(relative))
            editor.navigate(camera)
        case .pan:
            camera.position -= D3(offset)
            editor.navigate(camera)
        case .marquee:
            marquee = (drag.start, p)
            refreshGuides()
        case .transform:
            if distance(drag.start, p) >= 3 { narrowOnRelease = nil }
            editor.drive(from: drag.start, to: p, view: ViewRays(camera: drag.camera, size: size),
                         invertIncrements: event.modifierFlags.contains(.shift), gizmo: true)
        }
    }
}
#endif
