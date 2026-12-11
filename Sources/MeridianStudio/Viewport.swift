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
    private let guides = Guides()
    private let objectives = MissionOverlay(frame: .zero)
    private var sound: AppleSound?
    private var completed: Int?
    private var held = Set<UInt16>()
    private var pad = GamepadController()
    private var lastTime: CFTimeInterval?
    private var reportTime: CFTimeInterval = 0
    private var frames = 0
    private var drag: Drag?
    private var look = V2.zero
    private var lastError: String?
    private var cursor: V2?
    private var feedback: (message: String, until: CFTimeInterval)?
    private var aim = false
    private(set) var waterReading: (uv: V2, text: String)?
    var waterAim = false { didSet { refreshGuides() } }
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
        for view in [metal as NSView, guides, objectives] {
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
                                                            .mouseMoved, .mouseEnteredAndExited], owner: self, userInfo: nil))
        metal.preferredFramesPerSecond = 60
        metal.autoResizeDrawable = true
        editor.viewport = self
        metal.delegate = self
    }
    required init?(coder: NSCoder) { nil }
    override func layout() {
        super.layout()
        if metal.frame != bounds {
            clearWaterReading()
            metal.frame = bounds
            guides.frame = bounds
            objectives.frame = bounds
            needsFrame = true
        }
    }
    func setPlaying(_ active: Bool) {
        feedback = nil
        clearWaterReading()
        aim = active && editor.game.entities.values.contains { $0.fracture != nil }
        refreshGuides()
        objectives.isHidden = !active
        if active {
            completed = editor.game.mission?.completedCount
            guard editor.audioEnabled else { return }
            do { sound = try AppleSound() }
            catch { editor.report(StudioError.message("Audio unavailable: \(error.localizedDescription)")) }
        } else {
            sound?.stop()
            sound = nil
        }
    }

    func stop() { metal.delegate = nil; setPlaying(false) }
    func releaseKeys() {
        pad.reset()
        held.removeAll(keepingCapacity: true)
        look = .zero
        lastTime = nil
        if drag != nil { drag = nil; editor.finishGesture() }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { needsFrame = true }

    private func settings() throws -> RenderSettings {
        try RenderSettings(width: Int(metal.drawableSize.width), height: Int(metal.drawableSize.height),
                           scale: editor.renderScale, exposure: editor.exposure)
    }

    var renderAspect: Float { (try? settings().renderAspect) ?? aspect }

    func draw(in view: MTKView) {
        guard view.drawableSize.width > 0, view.drawableSize.height > 0 else { return }
        let now = CACurrentMediaTime()
        let dt = min(now - (lastTime ?? now), 0.1)
        lastTime = now
        let running = editor.playing && editor.game.playback?.paused != true
        guard needsFrame || running || !held.isEmpty else { return }
        if editor.resumeAfterSeek == nil { advance(dt) }
        needsFrame = false
        if editor.playing {
            if editor.testingPhysics, editor.entity?.basin != nil { refreshGuides() }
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
            let settings = try settings()
            let scene = editor.game.scene(aspect: settings.renderAspect)
            try renderer.present(scene, settings: settings, in: metal, edr: false)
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

    private func describe(_ scene: RenderScene, settings: RenderSettings, fps: Int? = nil) {
        let count = scene.visibleDraws(aspect:settings.renderAspect, height:settings.renderHeight).reduce(0) { $0 + $1.mesh.indices.count/3 }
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
        let scene = editor.game.scene(aspect:settings.renderAspect)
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
        let frame = try renderer.render(scene, settings: settings)
        publishTextureUsage()
        return (frame, settings)
    }

    /// A CAMetalLayer has no NSView backing-store pixels. Composite an offscreen draw
    /// of exactly the same frame into the window capture; no screen-reading permission.
    func composite(in content: NSView, bitmap: NSBitmapImageRep, prepared: (HDRFrame, RenderSettings)? = nil) throws {
        let (frame, settings) = try prepared ?? renderCapture()
        let rgba = frame.rgba8(settings: settings)
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: settings.width, height: settings.height, bitsPerComponent: 8,
                                  bitsPerPixel: 32, bytesPerRow: settings.width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
                                  decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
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
        cg.draw(image, in: rect)
        cg.translateBy(x: rect.minX, y: rect.maxY)
        cg.scaleBy(x: 1, y: -1)
        // AppKit text needs the same flipped-coordinate hint as the on-screen guides.
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        drawTools()
        context.flushGraphics()
    }

    override func keyDown(with event: NSEvent) {
        pad.showsPrompts = false
        let key = event.keyCode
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
            if editor.playing { editor.togglePlay() }
            else if editor.pickingDestination { editor.pickingDestination = false }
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
            if !event.isARepeat { impact() }
        case 0, 1, 2, 12, 13, 14, 49, 123...126: held.insert(key)
        default: super.keyDown(with: event)
        }
    }
    override func keyUp(with event: NSEvent) { held.remove(event.keyCode) }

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
            if window?.isKeyWindow == true && window?.firstResponder === self {
                pad.pollApple()
                input = pad.input(for: editor.game, merging: input)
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
    private var focal: Float { 0.5 * Float(bounds.height) / tanf(editor.game.camera.fovY * 0.5) }
    private func project(_ point: D3) -> V2? {
        let camera = editor.testingPhysics ? editor.game.viewCamera : editor.game.camera
        let focal = 0.5 * Float(bounds.height) / tanf(camera.fovY * 0.5)
        let relative = V3(point - camera.position)
        let z = Meridian.dot(relative, camera.forward)
        guard z >= camera.near, z <= camera.far else { return nil }
        let center = V2(Float(bounds.midX), Float(bounds.midY))
        return center + V2(Meridian.dot(relative, camera.right), -Meridian.dot(relative, camera.up)) * (focal / z)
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

    private func track(_ point: V2?) {
        cursor = point.flatMap { p in
            p.x >= 0 && p.y >= 0 && p.x < size.x && p.y < size.y ? p : nil
        }
        if editor.tool == .sculpt && !editor.playing { refreshGuides() }
    }

    override func mouseEntered(with event: NSEvent) { track(pixel(event)) }
    override func mouseMoved(with event: NSEvent) { track(pixel(event)) }
    override func mouseExited(with event: NSEvent) { track(nil) }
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
    private func projectedAxis(_ index: Int) -> V2 {
        let camera = editor.game.camera
        return V2(camera.right[index], -camera.up[index])
    }
    private func axisHit(_ p: V2) -> Int? {
        guard editor.tool == .move || editor.tool == .scale,
              let point = editor.worldPosition, let start = project(point) else { return nil }
        for index in 0..<3 {
            let dir = projectedAxis(index)
            let t = ((p.x - start.x) * dir.x + (p.y - start.y) * dir.y) / max(0.001, dir.x * dir.x + dir.y * dir.y)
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
        if editor.pickingDestination { badge("Click a walkable surface  ·  Esc to cancel", tint: .white) }
        if let id = editor.entity?.id, let route = editor.game.routes[id] {
            let path = NSBezierPath()
            var connected = false
            for node in route.path.points {
                guard let p = project(node + D3(0, 0.04, 0)) else { connected = false; continue }
                if connected { path.line(to: point(p)) } else { path.move(to: point(p)) }
                ring(p, 3, .systemTeal, 1.5)
                connected = true
            }
            stroke(path, .systemTeal, 2)
        }
        if let goal = editor.destination, let p = project(goal) { ring(p, 7, .systemOrange, 2) }
        if editor.tool == .sculpt {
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
                badge(action.rawValue + values, tint: color)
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
        guard let world = editor.worldPosition, let p = project(world) else { return }
        let tint = NSColor(srgbRed: 0.27, green: 0.93, blue: 0.81, alpha: 1)
        if editor.tool == .select {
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
                let dir = projectedAxis(i)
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
                stroke(path, [NSColor.systemRed, .systemGreen, .systemBlue][i], 2.4)
            }
            ring(p, 5, .white, 2)
        }
    }

    private struct Drag {
        enum Kind { case orbit, pan, transform, sculpt }
        let kind: Kind
        let start: V2
        let camera: Camera
        let pivot: D3
        let item: Entity?
        let axis: Int?
    }

    private func start(_ kind: Drag.Kind, at p: V2, axis: Int? = nil) {
        let camera = editor.game.camera
        let pivot = editor.worldPosition ?? (camera.position + D3(camera.forward) * 12)
        drag = Drag(kind: kind, start: p, camera: camera, pivot: pivot, item: editor.entity, axis: axis)
        if kind == .transform { editor.beginGesture() }
    }

    override func mouseDown(with event: NSEvent) {
        pad.showsPrompts = false
        window?.makeFirstResponder(self)
        let p = pixel(event)
        if editor.playing { inspectWater(at:p); return }
        track(p)
        if editor.pickingDestination { editor.pickDestination(at: p / size, aspect: aspect); return }
        if event.modifierFlags.contains(.option) { start(.orbit, at: p); return }
        if editor.tool == .sculpt {
            start(.sculpt, at: p)
            editor.beginStroke()
            editor.paint(at: brushHit, shift: event.modifierFlags.contains(.shift))
            return
        }
        let axis = axisHit(p)
        let offset = editor.worldPosition.flatMap(project).map { distance($0, p) } ?? .infinity
        let grab = axis != nil || offset <= 8 || (editor.tool == .rotate && abs(offset - 50) < 8)
        if !grab {
            let lights = editor.game.environment.lights
            let uv = p / size
            if let index = lights.indices.first(where: { i in
                guard let pos = project(lights[i].position) else { return false }
                return distance(p, pos) <= 8
            }) { editor.choose(.light(index)) }
            else if let id = editor.game.pick(uv: uv, aspect: aspect) { editor.choose(.entity(id)) }
            else { editor.choose(.world) }
        }
        if event.clickCount > 1 { editor.focus() }
        else if editor.tool != .select && editor.worldPosition != nil { start(.transform, at: p, axis: axis) }
    }

    override func otherMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if !editor.playing && drag == nil { start(.pan, at: pixel(event)) }
    }
    override func otherMouseDragged(with event: NSEvent) { mouseDragged(with: event) }
    override func otherMouseUp(with event: NSEvent) { mouseUp(with: event) }
    override func rightMouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
    override func rightMouseDragged(with event: NSEvent) {
        let delta = V2(Float(event.deltaX), -Float(event.deltaY)) * 0.004
        if editor.playing { look += delta; return }
        guard drag?.kind != .sculpt else { return }
        track(pixel(event))
        var camera = editor.game.camera
        turn(&camera, by: delta)
        editor.navigate(camera)
    }
    override func scrollWheel(with event: NSEvent) {
        guard !editor.playing, drag?.kind != .sculpt else { return }
        var camera = editor.game.camera
        let amount = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.045 : 1.3)
        camera.position += D3(camera.forward) * Double(amount)
        editor.navigate(camera)
    }
    override func mouseUp(with event: NSEvent) {
        if event.type == .otherMouseUp && drag?.kind != .pan { return }
        track(pixel(event))
        drag = nil
        editor.finishGesture()
    }
    override func mouseDragged(with event: NSEvent) {
        if editor.playing { rightMouseDragged(with: event); return }
        guard let drag else { return }
        let p = pixel(event)
        track(p)
        let delta = p - drag.start
        var camera = drag.camera
        let relative = V3(drag.pivot - camera.position)
        let step = max(0.1, Meridian.dot(relative, camera.forward)) / max(1, focal)
        var offset = (camera.right * delta.x - camera.up * delta.y) * step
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
        case .transform:
            if let axis = drag.axis {
                let dir = projectedAxis(axis)
                let t = (delta.x * dir.x + delta.y * dir.y) / max(0.03, dir.x * dir.x + dir.y * dir.y)
                offset = .zero
                offset[axis] = t * step
            }
            let snap = editor.snap != event.modifierFlags.contains(.shift)
            if snap {
                for i in 0..<3 { offset[i] = (offset[i] * 4).rounded() / 4 }
            }
            guard let item = drag.item else {
                editor.modifyLight { $0.position = drag.pivot + D3(offset) }
                return
            }
            if editor.tool == .move, let parent = item.parent.flatMap(editor.game.worldEntity) {
                // Undo world orientation in reverse TRS order, then remove parent scale.
                let cy = cosf(parent.yaw), sy = sinf(parent.yaw)
                let cp = cosf(parent.pitch ?? 0), sp = sinf(parent.pitch ?? 0)
                let cr = cosf(parent.roll ?? 0), sr = sinf(parent.roll ?? 0)
                let a = V3(cy * offset.x + sy * offset.z, offset.y, cy * offset.z - sy * offset.x)
                let b = V3(a.x, cp * a.y + sp * a.z, cp * a.z - sp * a.y)
                offset = V3(cr * b.x + sr * b.y, cr * b.y - sr * b.x, b.z) / parent.scale
            }
            let tool = editor.tool
            editor.modify { value in
                switch tool {
                case .move: value.position = item.position + D3(offset)
                case .rotate:
                    let angle = delta.x * 0.012
                    value.yaw = item.yaw + (snap ? (angle * 12 / .pi).rounded() * .pi / 12 : angle)
                case .scale:
                    if let axis = drag.axis { value.scale[axis] = max(0.001, item.scale[axis] + offset[axis]) }
                    else {
                        var factor = expf(min(8, max(-8, (delta.x - delta.y) * 0.008)))
                        if snap { factor = max(0.1, (factor * 10).rounded() / 10) }
                        value.scale = item.scale * factor
                    }
                case .select, .sculpt: break
                }
            }
        }
    }
}
#endif
