import CSDL3
import Meridian

/// Open only the first available standard gamepad. Reacquire on disconnect
/// or device add. SDL's axes use positive Y down, unlike the engine.
package final class SDLGamepadInput {
    private var pad: OpaquePointer?
    private var controller = GamepadController()
    package var showsPrompts: Bool { controller.showsPrompts }
    package func useKeyboard() { controller.showsPrompts = false }

    package init?() {
        guard SDL_InitSubSystem(SDL_INIT_GAMEPAD) else { return nil }
        refresh()
    }

    deinit {
        if let pad { SDL_CloseGamepad(pad) }
        SDL_QuitSubSystem(SDL_INIT_GAMEPAD)
    }

    package func refresh() {
        if let pad {
            if SDL_GamepadConnected(pad) { return }
            SDL_CloseGamepad(pad)
            self.pad = nil
            controller.reset()
        }
        var count: Int32 = 0
        guard let list = SDL_GetGamepads(&count) else { return }
        defer { SDL_free(list) }
        for i in 0..<Int(count) {
            if let opened = SDL_OpenGamepad(list[i]) { pad = opened; return }
        }
    }

    package func input(_ other: Input, window: OpaquePointer, game: Game) -> Input {
        guard let pad, SDL_GetKeyboardFocus() == window else { controller.reset(); return other }
        func axis(_ id: SDL_GamepadAxis) -> Float { Float(SDL_GetGamepadAxis(pad, id)) / 32768 }
        var sample = GamepadState(movement: V2(axis(SDL_GAMEPAD_AXIS_LEFTX), -axis(SDL_GAMEPAD_AXIS_LEFTY)),
                                  aim: V2(axis(SDL_GAMEPAD_AXIS_RIGHTX), -axis(SDL_GAMEPAD_AXIS_RIGHTY)))
        if SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_SOUTH) { sample.buttons.insert(.jump) }
        if SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_DPAD_UP) { sample.buttons.insert(.previous) }
        if SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_DPAD_DOWN) { sample.buttons.insert(.next) }
        if SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_START) { sample.buttons.insert(.menu) }
        if SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_WEST) { sample.buttons.insert(.interact) }
        if SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_EAST) { sample.buttons.insert(.respawn) }
        if SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_NORTH) { sample.buttons.insert(.view) }
        if SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_LEFT_SHOULDER) { sample.buttons.insert(.sprint) }
        if SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER) { sample.buttons.insert(.descend) }
        if axis(SDL_GAMEPAD_AXIS_RIGHT_TRIGGER) > 0.5 { sample.buttons.insert(.impact) }
        controller.update(sample)
        return controller.input(for: game, merging: other)
    }
}
