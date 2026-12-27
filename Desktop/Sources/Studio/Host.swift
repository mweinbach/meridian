import CSDL3
import DesktopHost
import Foundation
@_spi(MeridianShaders) import Meridian
import MeridianGL

private func windowSize(_ window: OpaquePointer) throws -> (logical: V2, pixels: V2) {
    var w: Int32 = 0, h: Int32 = 0, pw: Int32 = 0, ph: Int32 = 0
    guard SDL_GetWindowSize(window, &w, &h), SDL_GetWindowSizeInPixels(window, &pw, &ph) else { throw DesktopError() }
    return (V2(Float(w), Float(h)), V2(Float(pw), Float(ph)))
}

func studio(window: OpaquePointer, editor: Workspace, smoke: URL?) throws {
    let renderer = try GLRenderer()
    let initial = try windowSize(window)
    let valid = initial.pixels.x > 0 && initial.pixels.y > 0
    let controls = StudioControls(editor, pixels: valid ? initial.pixels : V2(1280, 800))
    let pad = smoke == nil ? SDLGamepadInput() : nil
    var sound: Playback?
    var event = SDL_Event(), previous = SDL_GetTicksNS(), pending = 0.0
    var textActive = false, inPlay = false, frames = 2
    SDL_SetWindowMinimumSize(window, 900, 600)
    defer { editor.export?.worker.cancel() }
    while !editor.quitting {
        let (logical, pixels) = try windowSize(window)
        let drawable = pixels.x >= 2 && pixels.y >= 2 && logical.x > 0 && logical.y > 0
        let ratio = drawable ? pixels / logical / controls.canvas.scale : V2(repeating: 1)
        while SDL_PollEvent(&event) {
            if event.type != SDL_EVENT_MOUSE_MOTION.rawValue || controls.drag != nil { frames = 2 }
            do { try controls.handle(event, window: window, ratio: ratio) }
            catch { editor.report(error) }
            if textActive != (editor.prompt != nil) {
                textActive = editor.prompt != nil
                if textActive { SDL_StartTextInput(window) }
                else { SDL_StopTextInput(window) }
            }
        }

        if editor.export != nil {
            editor.pollFilm()
            if editor.export == nil { frames = 2 }
            else if frames == 0 { SDL_Delay(60); frames = 1 }
        }
        if !drawable {
            if smoke != nil { throw StudioIssue("The hidden window has no drawable framebuffer.") }
            SDL_Delay(50)
            previous = SDL_GetTicksNS()
            continue
        }
        let doc = editor.doc
        if doc.playing != inPlay {
            inPlay = doc.playing
            pending = 0
            controls.release()
            controls.mouse = .zero
            controls.jump = false
            previous = SDL_GetTicksNS()
            sound = doc.session.flatMap { Playback($0) }
            SDL_SetWindowRelativeMouseMode(window, inPlay)
        }
        if controls.refreshPads { pad?.refresh(); controls.refreshPads = false }
        if controls.keyboard { pad?.useKeyboard(); controls.keyboard = false }
        let now = SDL_GetTicksNS()
        let dt = min(0.2, Double(now - previous) * 1e-9)
        previous = now
        let keys = SDL_GetKeyboardState(nil)!
        func down(_ code: SDL_Scancode) -> Bool { keys[Int(code.rawValue)] }
        func axis(_ a: SDL_Scancode, _ b: SDL_Scancode) -> Float { (down(a) ? 1 : 0) - (down(b) ? 1 : 0) }
        let fast = down(SDL_SCANCODE_LSHIFT) || down(SDL_SCANCODE_RSHIFT)
        let flying = doc.session?.viewMode == .fly || !doc.playing
        let vector = V3(axis(SDL_SCANCODE_D, SDL_SCANCODE_A), flying ? axis(SDL_SCANCODE_E, SDL_SCANCODE_Q) : 0,
                        axis(SDL_SCANCODE_W, SDL_SCANCODE_S))
        if doc.playing || doc.previewing {
            pending += dt / Game.timeStep
            let ticks = Int(pending)
            if ticks > 0 {
                pending -= Double(ticks)
                let speed: Float = flying ? (fast ? 120 : 12) : (fast ? 10 : 5)
                var motion = normalized(vector) * speed
                if !flying && controls.jump { motion.y = 1 }
                let look = controls.mouse * (0.0025 / Float(Game.timeStep * Double(ticks)))
                let input = Input(move: motion, look: look)
                let mapped = pad?.input(input, window: window, game: doc.displayed) ?? input
                try doc.step(mapped, ticks: ticks)
                controls.jump = false
                controls.mouse = .zero
                sound?.update(doc.displayed)
            }
            frames = 2
        } else if !editor.reviewing && editor.prompt == nil && vector != .zero && SDL_GetKeyboardFocus() == window &&
                  !down(SDL_SCANCODE_LCTRL) && !down(SDL_SCANCODE_RCTRL) &&
                  !down(SDL_SCANCODE_LGUI) && !down(SDL_SCANCODE_RGUI) {
            let basis = doc.eye
            let direction = basis.right * vector.x + basis.up * vector.y + basis.forward * vector.z
            var next = basis
            next.position += D3(normalized(direction)) * (dt * (fast ? 35 : 5))
            if next.isValid { doc.eye = next }
            frames = 2
        }
        guard frames > 0 else { SDL_Delay(12); continue }
        frames -= 1
        let full = try RenderSettings(width: Int(pixels.x), height: Int(pixels.y))
        if doc.playing {
            let scene = doc.displayed.scene(aspect: full.renderAspect)
            try renderer.present(scene, settings: full)
            try renderer.drawMission(doc.displayed, settings: full, feedback: "F5 / Esc to stop", gamepad: pad?.showsPrompts == true)
        } else {
            controls.canvas = StudioCanvas(pixels: pixels)
            controls.canvas.layout(editor)
            let canvas = controls.canvas
            let view = canvas.view
            let low = (view.origin * canvas.scale).rounded(.toNearestOrAwayFromZero)
            let high = ((view.origin + view.size) * canvas.scale).rounded(.toNearestOrAwayFromZero)
            let size = high - low
            guard size.x >= 1, size.y >= 1 else { continue }
            let settings = try RenderSettings(width: Int(size.x), height: Int(size.y))
            let scene = doc.displayed.scene(from: editor.camera, aspect: settings.renderAspect)
            if smoke != nil && frames == 0 { scene.settleBakes() }
            try renderer.present(scene, settings: settings, x: Int(low.x), y: full.height - Int(high.y))
            try renderer.drawHUD(canvas.hud, logicalSize: full)
            if let smoke, frames == 0 {
                let image = try renderer.capture(settings: full, png: true)
                try image.write(to: smoke, options: .withoutOverwriting)
                print("Studio GL \(settings.width)x\(settings.height), \(scene.draws.count) draws, \(canvas.hud.strokes.count) overlay strokes")
                return
            }
        }
        if smoke == nil && !SDL_GL_SwapWindow(window) { throw DesktopError() }
    }
}
