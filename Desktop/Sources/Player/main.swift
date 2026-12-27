import DesktopHost
import CSDL3
import Foundation
@_spi(MeridianShaders) import Meridian
import MeridianGL

struct Options {
    var scene: URL?
    var smoke: URL?
    var sequence: String?
    var replay: URL?
    var ticks = 0
    var scale: Float?
    var view: ViewMode?
    var exposure: Float = 0
    var mute = false

    init() throws {
        var args = CommandLine.arguments.dropFirst().makeIterator()
        while let option = args.next() {
            if option == "--mute" { mute = true; continue }
            guard let value = args.next() else { throw DesktopError("Missing value for \(option)") }
            switch option {
            case "--scene": scene = URL(fileURLWithPath: value)
            case "--sequence": sequence = value
            case "--replay": replay = URL(fileURLWithPath: value)
            case "--ticks":
                guard let ticks = Int(value), (0...216000).contains(ticks) else { throw DesktopError("Invalid tick count") }
                self.ticks = ticks
            case "--smoke": smoke = URL(fileURLWithPath: value)
            case "--view":
                guard let mode = ViewMode(rawValue: value) else {
                    throw DesktopError("Expected fly, firstPerson or thirdPerson")
                }
                view = mode
            case "--scale":
                guard let scale = Float(value) else { throw DesktopError("Invalid render scale") }
                self.scale = scale
            case "--exposure":
                guard let ev = Float(value) else { throw DesktopError("Invalid exposure") }
                exposure = ev
            default: throw DesktopError("Unknown option: \(option)")
            }
        }
    }
}

func play(window: OpaquePointer, options: Options) throws {
    var game = Game()
    let renderer = try GLRenderer()
    func load(restarting: Bool = false) throws {
        if let url = options.scene {
            try game.openScene(at: url)
        } else if restarting {
            game = Game()
        }
        if let view = options.view { game.setView(view) }
        if let name = options.sequence { try game.playCutscene(name) }
        if game.mission != nil { try game.markLevelStart() }
        if let url = options.replay { try game.playReplay(JSONDecoder().decode(GameReplay.self, from: Data(contentsOf: url))) }
        game.step(ticks: options.ticks)
    }
    try load()
    let audio = options.mute || options.smoke != nil ? nil : Playback(game)
    let pad = options.smoke == nil ? SDLGamepadInput() : nil
    var feedback: String?, feedbackUntil: UInt64 = 0
    func notify(_ message: String) {
        feedback = message
        feedbackUntil = SDL_GetTicksNS() + 1_800_000_000
    }
    func perform(_ action: PortableHUD.Action) {
        var width: Int32 = 0, height: Int32 = 0
        guard SDL_GetWindowSizeInPixels(window, &width, &height), width > 0, height > 0 else { return }
        do {
            notify(try action.perform(on: game, aspect: Float(width) / Float(height)))
        } catch {
            notify("Edit unavailable")
            print("Cannot apply edit: \(error)")
        }
    }
    var resolution = try DynamicResolution(targetFPS: 60, minimumScale: 0.5)
    var previous = SDL_GetTicksNS(), event = SDL_Event()
    var first = true
    var pendingTicks = 0.0, mouse = V2.zero
    var captured = false, jump = false
    var ownedKeys = Set<Int>()
    func routeHUD(_ point: V2, press: Bool) -> Bool {
        guard game.hud != nil, !captured else { return false }
        var w: Int32 = 0, h: Int32 = 0, pw: Int32 = 0, ph: Int32 = 0
        guard SDL_GetWindowSize(window, &w, &h), SDL_GetWindowSizeInPixels(window, &pw, &ph), w > 0, h > 0 else {
            return game.hudCapturesInput
        }
        let size = V2(Float(pw), Float(ph))
        let p = point * size / V2(Float(w), Float(h))
        return game.handleHUDPointer(at: p, in: HUDViewport(size: size), press: press)
    }
    while true {
        if captured && game.hudCapturesInput {
            SDL_SetWindowRelativeMouseMode(window, false)
            captured = false
        }
        var completed = game.mission?.completedCount ?? 0
        while SDL_PollEvent(&event) {
            if event.type == SDL_EVENT_QUIT.rawValue { return }
            if event.type == SDL_EVENT_KEY_UP.rawValue { ownedKeys.remove(Int(event.key.scancode.rawValue)) }
            if event.type == SDL_EVENT_GAMEPAD_ADDED.rawValue || event.type == SDL_EVENT_GAMEPAD_REMOVED.rawValue {
                pad?.refresh()
            }
            if event.type == SDL_EVENT_WINDOW_FOCUS_LOST.rawValue {
                ownedKeys.removeAll()
                SDL_SetWindowRelativeMouseMode(window, false)
                captured = false
                mouse = .zero
                jump = false
            } else if event.type == SDL_EVENT_MOUSE_BUTTON_DOWN.rawValue {
                pad?.useKeyboard()
                if routeHUD(V2(event.button.x, event.button.y), press: true) { continue }
                if game.hudCapturesInput { continue }
                if SDL_SetWindowRelativeMouseMode(window, !captured) { captured.toggle() }
            } else if event.type == SDL_EVENT_MOUSE_MOTION.rawValue && captured {
                if !game.hudCapturesInput { mouse += V2(event.motion.xrel, -event.motion.yrel) }
            } else if event.type == SDL_EVENT_MOUSE_MOTION.rawValue && game.hudCapturesInput {
                _ = routeHUD(V2(event.motion.x, event.motion.y), press: false)
            } else if event.type == SDL_EVENT_KEY_DOWN.rawValue && !event.key.repeat {
                pad?.useKeyboard()
                if game.hud != nil {
                    let input: HUDInput?
                    switch event.key.scancode {
                    case SDL_SCANCODE_UP, SDL_SCANCODE_LEFT, SDL_SCANCODE_W: input = .previous
                    case SDL_SCANCODE_DOWN, SDL_SCANCODE_RIGHT, SDL_SCANCODE_S: input = .next
                    case SDL_SCANCODE_SPACE, SDL_SCANCODE_RETURN, SDL_SCANCODE_KP_ENTER, SDL_SCANCODE_F: input = .accept
                    case SDL_SCANCODE_ESCAPE, SDL_SCANCODE_BACKSPACE: input = .cancel
                    case SDL_SCANCODE_TAB: input = .toggle
                    default: input = nil
                    }
                    if game.hudCapturesInput || input == .toggle {
                        let consumed = input.map { game.handleHUD($0) } ?? true
                        if consumed {
                            ownedKeys.insert(Int(event.key.scancode.rawValue))
                            jump = false
                            mouse = .zero
                            continue
                        }
                    }
                }
                if game.replay != nil && event.key.scancode != SDL_SCANCODE_R { continue }
                if game.playback != nil && event.key.scancode != SDL_SCANCODE_R {
                    if event.key.scancode == SDL_SCANCODE_F { game.skipCutscene() }
                    continue
                }
                switch event.key.scancode {
                case SDL_SCANCODE_1: game.setView(.fly)
                case SDL_SCANCODE_2: game.setView(.firstPerson)
                case SDL_SCANCODE_3: game.setView(.thirdPerson)
                case SDL_SCANCODE_SPACE: jump = game.viewMode != .fly
                case SDL_SCANCODE_G: perform(.impact)
                case SDL_SCANCODE_LEFTBRACKET: perform(.lower)
                case SDL_SCANCODE_RIGHTBRACKET: perform(.raise)
                case SDL_SCANCODE_F:
                    if !game.interact(), let step = game.mission?.current, game.viewMode != .fly {
                        notify(step.automatic ? "Enter the area" : "Move closer to interact")
                    }
                case SDL_SCANCODE_BACKSPACE:
                    if game.respawn() {
                        jump = false
                        mouse = .zero
                        notify("Respawned")
                    }
                case SDL_SCANCODE_RETURN, SDL_SCANCODE_KP_ENTER:
                    if game.mission?.finished == true, game.playAgain() {
                        jump = false
                        mouse = .zero
                        notify("Expedition restarted")
                    }
                case SDL_SCANCODE_R:
                    do {
                        try load(restarting: true)
                        completed = game.mission?.completedCount ?? 0
                        feedback = nil
                        jump = false
                        mouse = .zero
                        pendingTicks = 0
                        previous = SDL_GetTicksNS()
                    } catch { print("Scene unchanged: \(error)") }
                default: break
                }
            }
        }
        let keys = SDL_GetKeyboardState(nil)!
        func down(_ key: SDL_Scancode) -> Bool { !ownedKeys.contains(Int(key.rawValue)) && keys[Int(key.rawValue)] }
        if down(SDL_SCANCODE_ESCAPE) { return }
        func axis(_ positive: SDL_Scancode, _ negative: SDL_Scancode) -> Float {
            (down(positive) ? 1 : 0) - (down(negative) ? 1 : 0)
        }
        let flying = game.viewMode == .fly
        let sprint = down(SDL_SCANCODE_LSHIFT) || down(SDL_SCANCODE_RSHIFT)
        let speed: Float = flying ? (sprint ? 250 : 28) : (sprint ? 10 : 5)
        var move = normalized(V3(axis(SDL_SCANCODE_D, SDL_SCANCODE_A),
                                 flying ? axis(SDL_SCANCODE_E, SDL_SCANCODE_Q) : 0,
                                 axis(SDL_SCANCODE_W, SDL_SCANCODE_S))) * speed
        if !flying && jump { move.y = 1 }
        let now = SDL_GetTicksNS()
        let dt = Double(now - previous) * 1e-9
        previous = now
        // Keep relative motion and jump taps until a simulation tick actually consumes them.
        pendingTicks += options.smoke == nil ? min(0.25, dt) / Game.timeStep : 1
        let ticks = Int(pendingTicks)
        if ticks > 0 {
            pendingTicks -= Double(ticks)
            let arrows = V2(axis(SDL_SCANCODE_RIGHT, SDL_SCANCODE_LEFT), axis(SDL_SCANCODE_UP, SDL_SCANCODE_DOWN))
            let look = arrows * 1.45 + mouse * (0.0025 / Float(Game.timeStep * Double(ticks)))
            let input = game.hudCapturesInput ? Input() : Input(move: move, look: look)
            game.step(pad?.input(input, window: window, game: game) ?? input, ticks: ticks)
            mouse = .zero
            jump = false
        }
        audio?.update(game)
        if let mission = game.mission, mission.completedCount > completed {
            notify(mission.steps[mission.completedCount - 1].checkpoint ? "Checkpoint saved" : "Objective complete")
        }
        if now >= feedbackUntil { feedback = nil }
        var width: Int32 = 0, height: Int32 = 0
        guard SDL_GetWindowSizeInPixels(window, &width, &height) else { throw DesktopError() }
        if width == 0 || height == 0 { SDL_Delay(50); continue }
        if !first && options.scale == nil { resolution.update(frameSeconds: dt) }
        let settings = try RenderSettings(width: Int(width), height: Int(height), scale: options.scale ?? resolution.scale,
                                          exposure: options.exposure)
        let scene = game.scene(aspect: settings.renderAspect)
        // A capture shows blended parts from their bakes, not as they look while baking.
        if options.smoke != nil && !first { scene.settleBakes() }
        try renderer.present(scene, settings: settings)
        try renderer.drawMission(game, settings: settings, feedback: feedback, gamepad: pad?.showsPrompts == true)
        if let url = options.smoke, !first {
            let image = try renderer.capture(settings: settings, png: url.pathExtension.lowercased() == "png")
            try image.write(to: url)
            print("GL \(settings.renderWidth)x\(settings.renderHeight) -> \(width)x\(height), \(scene.draws.count) draws, \(game.residentCount) resident, \(game.viewMode.rawValue), \(scene.lights.count) lights")
            return
        }
        // A hidden Cocoa window has no display-link ticks to unblock swap.
        if options.smoke == nil && !SDL_GL_SwapWindow(window) { throw DesktopError() }
        first = false
    }
}

func launch() throws {
    let options = try Options()
    try withWindow(title: "Meridian", width: 1152, height: 648, hidden: options.smoke != nil) {
        try play(window: $0, options: options)
    }
}

do { try launch() } catch {
    FileHandle.standardError.write(Data("meridian-play: \(error)\n".utf8))
    exit(1)
}
