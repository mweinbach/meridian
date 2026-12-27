import Foundation
#if canImport(GameController)
import GameController
#endif

/// Adapter-neutral input. Both thumbsticks use +X right and +Y up.
public struct GamepadState: Sendable, Equatable {
    public struct Buttons: OptionSet, Sendable {
        public let rawValue: UInt16
        public init(rawValue: UInt16) { self.rawValue = rawValue }
        public static let jump = Self(rawValue: 1)
        public static let interact = Self(rawValue: 2)
        public static let respawn = Self(rawValue: 4)
        public static let view = Self(rawValue: 8)
        public static let sprint = Self(rawValue: 16)
        public static let impact = Self(rawValue: 32)
        public static let descend = Self(rawValue: 64)
        public static let previous = Self(rawValue: 128)
        public static let next = Self(rawValue: 256)
        public static let menu = Self(rawValue: 512)
    }

    public var movement, aim: V2
    public var buttons: Buttons

    public init(movement: V2 = .zero, aim: V2 = .zero, buttons: Buttons = []) {
        self.movement = movement
        self.aim = aim
        self.buttons = buttons
    }

    #if canImport(GameController)
    @MainActor static func apple() -> Self? {
        guard let pad = GCController.current?.extendedGamepad ?? GCController.controllers().first?.extendedGamepad else {
            return nil
        }
        var state = Self(movement: V2(pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value),
                         aim: V2(pad.rightThumbstick.xAxis.value, pad.rightThumbstick.yAxis.value))
        if pad.buttonA.isPressed { state.buttons.insert(.jump) }
        if pad.dpad.up.isPressed || pad.dpad.left.isPressed { state.buttons.insert(.previous) }
        if pad.dpad.down.isPressed || pad.dpad.right.isPressed { state.buttons.insert(.next) }
        if pad.buttonMenu.isPressed { state.buttons.insert(.menu) }
        if pad.buttonX.isPressed { state.buttons.insert(.interact) }
        if pad.buttonB.isPressed { state.buttons.insert(.respawn) }
        if pad.buttonY.isPressed { state.buttons.insert(.view) }
        if pad.leftShoulder.isPressed { state.buttons.insert(.sprint) }
        if pad.rightTrigger.isPressed { state.buttons.insert(.impact) }
        if pad.rightShoulder.isPressed { state.buttons.insert(.descend) }
        return state
    }
    #endif
}

/// Latch button edges between fixed ticks. Hosts may sample every render
/// frame or supply each OS event, including a complete tap between renders.
public struct GamepadController: Sendable {
    public private(set) var state = GamepadState()
    public var showsPrompts = false
    private var pressed: GamepadState.Buttons = []
    private var jumpTick: Int?
    private var menuDirection = 0
    private var waitForRelease = false
    public var deadZone: Float
    public var turnRate: V2

    public init(deadZone: Float = 0.16, turnRate: V2 = V2(2.5, 1.9)) {
        self.deadZone = deadZone
        self.turnRate = turnRate
    }

    public mutating func update(_ next: GamepadState) {
        let down = next.buttons.subtracting(state.buttons)
        if !down.isEmpty || (next.movement != state.movement && stick(next.movement) != .zero)
            || (next.aim != state.aim && stick(next.aim) != .zero) { showsPrompts = true }
        pressed.formUnion(down)
        let y = next.movement.y
        let direction = y > 0.6 ? -1 : y < -0.6 ? 1 : 0
        if direction != 0 && direction != menuDirection {
            pressed.insert(direction < 0 ? .previous : .next)
        }
        if direction != 0 || abs(y) < 0.35 { menuDirection = direction }
        state = next
    }

    #if canImport(GameController)
    @MainActor public mutating func pollApple() {
        if let sample = GamepadState.apple() { update(sample) }
        else { reset() }
    }
    #endif

    public mutating func reset() {
        state = GamepadState()
        showsPrompts = false
        pressed = []
        jumpTick = nil
        menuDirection = 0
        waitForRelease = false
    }

    private func stick(_ raw: V2) -> V2 {
        let length = (raw * raw).sum().squareRoot()
        let threshold = min(0.95, max(0, deadZone))
        guard length.isFinite, length > threshold else { return .zero }
        return raw * (min(1, (length - threshold) / (1 - threshold)) / length)
    }

    public mutating func input(for game: Game, merging other: Input = Input(), hudEnabled: Bool = true) -> Input {
        let edges = pressed
        pressed = []
        if other != Input(), edges.isEmpty { showsPrompts = false }
        guard game.replay == nil else { return .init() }
        if game.playback != nil {
            if edges.contains(.interact) { game.skipCutscene() }
            jumpTick = nil
            return .init()
        }
        let modal = hudEnabled && game.hudCapturesInput
        if hudEnabled, edges.contains(.menu), game.handleHUD(.toggle) {
            jumpTick = nil
            waitForRelease = true
            return .init()
        }
        if modal {
            jumpTick = nil
            if edges.contains(.respawn) { game.handleHUD(.cancel) }
            else if !edges.isDisjoint(with: [.jump, .interact]) { game.handleHUD(.accept) }
            else if edges.contains(.previous) { game.handleHUD(.previous) }
            else if edges.contains(.next) { game.handleHUD(.next) }
            waitForRelease = !state.buttons.isEmpty || stick(state.movement) != .zero || stick(state.aim) != .zero
            return .init()
        }
        if waitForRelease {
            waitForRelease = !state.buttons.isEmpty || stick(state.movement) != .zero || stick(state.aim) != .zero
            return other
        }
        if edges.contains(.view) {
            switch game.viewMode {
            case .fly: game.setView(.firstPerson)
            case .firstPerson: game.setView(.thirdPerson)
            case .thirdPerson: game.setView(.fly)
            }
        }
        if edges.contains(.respawn) { game.respawn() }
        if edges.contains(.interact) {
            if game.mission?.finished == true { game.playAgain() }
            else { game.interact() }
            if game.playback != nil { return .init() }
        }
        if edges.contains(.impact), game.hasFractures {
            _ = try? game.impact(uv: V2(repeating: 0.5), aspect: 1, radius: 1.12, energy: 2.5)
        }
        var input = other
        let travel = stick(state.movement), aim = stick(state.aim)
        let fast = state.buttons.contains(.sprint), fly = game.viewMode == .fly
        let speed = game.movementSpeed(sprinting: fast)
        if travel != .zero {
            input.move.x = travel.x * speed
            input.move.z = travel.y * speed
        }
        if edges.contains(.jump) { jumpTick = game.tick }
        if state.buttons.contains(.jump) || jumpTick == game.tick { input.move.y = fly ? speed : 1 }
        else if fly && state.buttons.contains(.descend) { input.move.y = -speed }
        if jumpTick != game.tick { jumpTick = nil }
        input.look += aim * turnRate * (aim * aim).sum().squareRoot()
        return input
    }
}
