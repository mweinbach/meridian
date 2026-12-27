#if os(Android)
import Android
import CAndroidApp
import Dispatch
import Foundation
import Meridian

// The NDK adapter calls android_main on its own thread. The looper dispatches
// lifecycle and input callbacks synchronously on that same thread.
@_cdecl("android_main")
public func runMeridian(_ app: UnsafeMutablePointer<android_app>) {
    let host = AndroidHost()
    app.pointee.userData = Unmanaged.passUnretained(host).toOpaque()
    app.pointee.onAppCmd = { app, command in
        let host = Unmanaged<AndroidHost>.fromOpaque(app!.pointee.userData).takeUnretainedValue()
        host.handle(command, app: app!)
    }
    app.pointee.onInputEvent = { app, event in
        let host = Unmanaged<AndroidHost>.fromOpaque(app!.pointee.userData).takeUnretainedValue()
        return host.handleTouch(event!) ? 1 : 0
    }
    host.run(app)
    app.pointee.userData = nil
}

private final class AndroidHost {
    private let game = Game()
    private let renderer = SoftwareRenderer()
    private var graphics: AndroidGraphics?
    private var useSoftware = false
    private let sound = AndroidSound()
    private let format = Int32(AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM.rawValue)
    private var controls = TouchNavigation()
    private var pad = GamepadController()
    private var hud = PortableHUD()
    private var content = ARect()
    private var feedback: (message: String, until: UInt64)?
    private var layout: SurfaceLayout?
    private var focused = false
    private var redraw = false
    private var lastFrame: UInt64?
    private var lastCornerTap: UInt64?

    func run(_ app: UnsafeMutablePointer<android_app>) {
        defer { graphics = nil; sound.suspend() }
        let saved = app.pointee.savedState.map { Data(bytes: $0, count: app.pointee.savedStateSize) }
        do {
            try AndroidProject.load(game, activity: app.pointee.activity, saved: saved)
        } catch {
            warn("Cannot load project: \(error)")
            ANativeActivity_finish(app.pointee.activity)
            return
        }
        while app.pointee.destroyRequested == 0 {
            let active = focused && app.pointee.activityState == Int32(APP_CMD_RESUME)
            var timeout: Int32 = -1 // Block without consuming CPU while suspended.
            if layout != nil && (active || redraw) {
                timeout = 0
                if let lastFrame, !redraw {
                    let elapsed = DispatchTime.now().uptimeNanoseconds - lastFrame
                    let interval: UInt64 = 1_000_000_000 / 60
                    if elapsed < interval {
                        timeout = Int32((interval - elapsed + 999_999) / 1_000_000)
                    }
                }
            }

            var data: UnsafeMutableRawPointer?
            let id = ALooper_pollOnce(timeout, nil, nil, &data)
            if id >= 0, let data {
                let source = data.assumingMemoryBound(to: android_poll_source.self)
                source.pointee.process(app, source)
                continue // Re-evaluate window and activity state after each event.
            }
            if id == Int32(ALOOPER_POLL_ERROR) {
                warn("Activity looper failed")
                ANativeActivity_finish(app.pointee.activity)
                return
            }
            guard active || redraw, let layout, let window = app.pointee.window else { continue }
            let now = DispatchTime.now().uptimeNanoseconds
            let elapsed = lastFrame.map { Double(now - $0) / 1_000_000_000 }
            if active, let elapsed {
                if game.hudCapturesInput { controls = TouchNavigation() }
                var input = controls.input
                if game.viewMode != .fly { input.move *= 6.0 / 36.0 }
                game.advance(pad.input(for: game, merging: input), seconds: elapsed)
            }
            lastFrame = active ? now : nil
            if active { sound.update(game) }
            redraw = false
            draw(window, layout: layout, frameStart: active ? now : nil)
        }
    }

    func handle(_ command: Int32, app: UnsafeMutablePointer<android_app>) {
        content = app.pointee.contentRect
        switch command {
        case Int32(APP_CMD_CONTENT_RECT_CHANGED):
            redraw = true
        case Int32(APP_CMD_INIT_WINDOW), Int32(APP_CMD_WINDOW_RESIZED):
            controls = TouchNavigation()
            hud = PortableHUD()
            lastFrame = nil
            layout = app.pointee.window.flatMap(configure)
            redraw = true
        case Int32(APP_CMD_WINDOW_REDRAW_NEEDED):
            redraw = true
        case Int32(APP_CMD_TERM_WINDOW):
            sound.suspend()
            pad.reset()
            graphics = nil
            useSoftware = false
            layout = nil
            controls = TouchNavigation()
            lastFrame = nil
        case Int32(APP_CMD_GAINED_FOCUS):
            focused = true
        case Int32(APP_CMD_LOST_FOCUS), Int32(APP_CMD_PAUSE), Int32(APP_CMD_INPUT_CHANGED):
            if command == Int32(APP_CMD_LOST_FOCUS) { focused = false }
            pad.reset()
            sound.suspend()
            controls = TouchNavigation()
            lastFrame = nil
        case Int32(APP_CMD_SAVE_STATE):
            do {
                let data = try AndroidProject.save(game, activity: app.pointee.activity)
                // native_app_glue takes ownership and calls free() on resume.
                if let state = malloc(data.count) {
                    data.copyBytes(to: state.assumingMemoryBound(to: UInt8.self), count: data.count)
                    app.pointee.savedState = state
                    app.pointee.savedStateSize = data.count
                }
            } catch {
                warn("Cannot save activity: \(error)")
            }
        default:
            break
        }
    }

    private func configure(_ window: OpaquePointer) -> SurfaceLayout? {
        if !useSoftware {
            do {
                if let graphics { try graphics.resize() }
                else { graphics = try AndroidGraphics(window) }
                return graphics?.layout
            } catch {
                graphics = nil
                useSoftware = true
                warn("GLES unavailable (\(error)). Using software rendering.")
            }
        }
        // Reset the previous override before querying a resized window.
        guard ANativeWindow_setBuffersGeometry(window, 0, 0, format) == 0,
              let layout = SurfaceLayout(width: ANativeWindow_getWidth(window), height: ANativeWindow_getHeight(window)),
              ANativeWindow_setBuffersGeometry(
                  window, Int32(layout.settings.width), Int32(layout.settings.height), format
              ) == 0 else {
            warn("Cannot configure RGBA window")
            return nil
        }
        return layout
    }

    private func viewport(_ layout: SurfaceLayout) -> HUDViewport {
        let size = V2(Float(layout.settings.width), Float(layout.settings.height))
        guard content.right > content.left, content.bottom > content.top else { return HUDViewport(size: size) }
        let factor = size / layout.windowSize
        let origin = V2(Float(content.left), Float(content.top)) * factor
        let end = V2(Float(content.right), Float(content.bottom)) * factor
        return HUDViewport(size: size, topLeft: V2(max(0, origin.x), max(0, origin.y)),
                           bottomRight: V2(max(0, size.x - end.x), max(0, size.y - end.y)))
    }

    private func draw(_ window: OpaquePointer, layout: SurfaceLayout, frameStart: UInt64?) {
        let settings = layout.settings
        if let expiry = feedback?.until, DispatchTime.now().uptimeNanoseconds >= expiry { feedback = nil }
        let viewport = viewport(layout)
        hud.layout(game, width: settings.width, height: settings.height, touch: true,
                   gamepad: pad.showsPrompts, feedback: feedback?.message,
                   topLeft: viewport.leading, bottomRight: viewport.trailing)
        let scene = game.scene(aspect: settings.renderAspect)
        if graphics != nil {
            do {
                try graphics?.present(scene, hud: hud, frameStart: frameStart)
                return
            } catch {
                warn("GLES frame failed (\(error)). Switching to software rendering.")
                graphics = nil
                useSoftware = true
                self.layout = configure(window)
                redraw = true
                lastFrame = nil
                return
            }
        }
        let frame = renderer.render(scene, settings: settings)
        var pixels = frame.rgba8(settings: settings)
        hud.draw(width: settings.width, height: settings.height, pixels: &pixels)
        var buffer = ANativeWindow_Buffer()
        guard ANativeWindow_lock(window, &buffer, nil) == 0 else { return }
        defer { ANativeWindow_unlockAndPost(window) }
        // Android may have resized the surface while the frame was rendering.
        guard buffer.width == settings.width, buffer.height == settings.height,
              buffer.format == format, let bits = buffer.bits else { return }
        layout.writeRGBA(pixels, to: bits, stride: Int(buffer.stride))
    }

    func handleTouch(_ event: OpaquePointer) -> Bool {
        if AInputEvent_getType(event) == Int32(AINPUT_EVENT_TYPE_KEY), game.hudCapturesInput {
            let input: HUDInput?
            switch AKeyEvent_getKeyCode(event) {
            case Int32(AKEYCODE_ENTER), Int32(AKEYCODE_SPACE), Int32(AKEYCODE_DPAD_CENTER): input = .accept
            case Int32(AKEYCODE_ESCAPE), Int32(AKEYCODE_BACK): input = .cancel
            default: input = nil
            }
            if let input {
                if AKeyEvent_getAction(event) == Int32(AKEY_EVENT_ACTION_DOWN), AKeyEvent_getRepeatCount(event) == 0 {
                    controls = TouchNavigation()
                    game.handleHUD(input)
                }
                return true
            }
        }
        if pad.handleAndroid(event) { return true }
        guard AInputEvent_getType(event) == Int32(AINPUT_EVENT_TYPE_MOTION), let layout else { return false }
        if game.replay != nil { controls = TouchNavigation(); return true }
        let packed = AMotionEvent_getAction(event)
        let action = packed & Int32(AMOTION_EVENT_ACTION_MASK)
        let index = Int((packed & Int32(AMOTION_EVENT_ACTION_POINTER_INDEX_MASK)) >> AMOTION_EVENT_ACTION_POINTER_INDEX_SHIFT)
        func position(_ i: Int) -> V2 {
            V2(AMotionEvent_getX(event, i), AMotionEvent_getY(event, i))
        }
        switch action {
        case Int32(AMOTION_EVENT_ACTION_DOWN), Int32(AMOTION_EVENT_ACTION_POINTER_DOWN):
            pad.showsPrompts = false
            if action == Int32(AMOTION_EVENT_ACTION_DOWN) { controls = TouchNavigation() }
            // Double tap the upper-left corner to cycle modes without taking over a stick.
            let start = position(index)
            let uv = start / layout.windowSize
            if game.playback != nil {
                controls = TouchNavigation()
                if uv.x >= 0.6 && uv.y >= 0.75 { game.skipCutscene() }
                return true
            }
            let display = viewport(layout)
            if game.handleHUDPointer(at: uv * display.size, in: display) {
                controls = TouchNavigation()
                lastCornerTap = nil
                return true
            }
            let id = AMotionEvent_getPointerId(event, index)
            if let action = hud.touchAction(at: uv) {
                controls.press(id: id, at: start, in: layout.windowSize, action: action)
                return true
            }
            if game.hud == nil, let mission = game.mission, game.player != nil {
                if uv.y > 0.7 && (0.22...0.78).contains(uv.x) {
                    if mission.finished { game.playAgain(); return true }
                    if game.interact() { return true }
                }
                if uv.x > 0.8 && uv.y < 0.2 { game.respawn(); return true }
            }
            if start.x < layout.windowSize.x * 0.15 && start.y < layout.windowSize.y * 0.22 {
                let now = DispatchTime.now().uptimeNanoseconds
                if let previous = lastCornerTap, now - previous < 500_000_000 {
                    game.setView(game.viewMode == .fly ? .firstPerson : (game.viewMode == .firstPerson ? .thirdPerson : .fly))
                    lastCornerTap = nil
                } else {
                    lastCornerTap = now
                }
                return true
            }
            controls.press(id: id, at: start, in: layout.windowSize)
        case Int32(AMOTION_EVENT_ACTION_MOVE):
            for i in 0..<AMotionEvent_getPointerCount(event) {
                controls.move(id: AMotionEvent_getPointerId(event, i), to: position(i))
            }
        case Int32(AMOTION_EVENT_ACTION_POINTER_UP), Int32(AMOTION_EVENT_ACTION_UP):
            let id = AMotionEvent_getPointerId(event, index), end = position(index)
            controls.move(id: id, to: end)
            if let action = controls.release(id: id), hud.touchAction(at: end / layout.windowSize) == action {
                let settings = layout.settings
                let message: String
                do {
                    message = try action.perform(on: game, aspect: Float(settings.width) / Float(settings.height))
                } catch {
                    message = "Edit unavailable"
                    warn("Cannot apply edit: \(error)")
                }
                feedback = (message, DispatchTime.now().uptimeNanoseconds + 1_800_000_000)
            }
            if action == Int32(AMOTION_EVENT_ACTION_UP) { controls = TouchNavigation() }
        case Int32(AMOTION_EVENT_ACTION_CANCEL):
            controls = TouchNavigation()
        default:
            return false
        }
        return true
    }

    private func warn(_ message: String) {
        __android_log_write(Int32(ANDROID_LOG_WARN.rawValue), "Meridian", message)
    }
}
#endif
