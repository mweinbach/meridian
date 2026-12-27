import Foundation

/// Compact fixed-step player input. Each key replaces both axes until the
/// next key. A button action fires on the exact leading edge only.
public struct GameReplay: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case interact, impact, respawn, restart, fly, firstPerson, thirdPerson
    }

    public struct Key: Codable, Equatable, Sendable {
        public var tick: Int
        public var move: V3?
        public var look: V2?
        public var action: Action?
        public var decision: QuestDecision?

        public init(tick: Int, move: V3? = nil, look: V2? = nil, action: Action? = nil,
                    decision: QuestDecision? = nil) {
            self.tick = tick
            self.move = move
            self.look = look
            self.action = action
            self.decision = decision
        }
    }

    public var duration: Int
    public var keys: [Key]

    public init(duration: Int, keys: [Key]) {
        self.duration = duration
        self.keys = keys
    }

    public var isValid: Bool {
        guard (1...216000).contains(duration), keys.count <= duration else { return false }
        var last = -1
        for key in keys {
            if let decision = key.decision {
                guard key.action == nil, !decision.state.isEmpty, decision.state.utf8.count <= 64,
                      let choice = decision.choice, !choice.isEmpty, choice.utf8.count <= 64 else { return false }
            }
            guard key.tick > last, key.tick < duration, length(key.move ?? .zero) <= 10000,
                  abs(key.look?.x ?? 0) <= 1000, abs(key.look?.y ?? 0) <= 1000 else { return false }
            last = key.tick
        }
        return true
    }

    func key(at tick: Int) -> Key? {
        guard let first = keys.first, first.tick <= tick else { return nil }
        var a = 0, b = keys.count
        while a + 1 < b {
            let mid = (a + b) / 2
            if keys[mid].tick <= tick { a = mid } else { b = mid }
        }
        return keys[a]
    }
}

public struct ReplayState: Codable, Equatable, Sendable {
    public let track: GameReplay
    public internal(set) var tick: Int
    public var remaining: Int { track.duration - tick }

    var isValid: Bool { track.isValid && (0..<track.duration).contains(tick) }
}

extension Game {
    public func playReplay(_ track: GameReplay) throws {
        guard track.isValid else { throw SceneError.invalidSnapshot(reason: "A replay needs a duration of 1...216000 ticks and keys in increasing tick order before the end, with move and look in range") }
        replay = ReplayState(track: track, tick: 0)
    }

    public func stopReplay() { replay = nil }

    func nextReplayInput() -> Input {
        guard let current = replay else { return Input() }
        defer {
            if current.remaining == 1 { stopReplay() } else { replay?.tick += 1 }
        }
        guard let key = current.track.key(at: current.tick) else { return Input() }
        if key.tick == current.tick, let decision = key.decision, let choice = decision.choice {
            choose(state: decision.state, choice: choice)
        }
        if key.tick == current.tick, let action = key.action {
            if playback != nil {
                if action == .interact { skipCutscene() }
            } else {
                switch action {
                case .interact: interact()
                case .impact: _ = try? impact(uv: V2(repeating: 0.5), aspect: 16.0 / 9, radius: 1.12, energy: 2.5)
                case .respawn: respawn()
                case .restart: restartMission()
                case .fly: setView(.fly)
                case .firstPerson: setView(.firstPerson)
                case .thirdPerson: setView(.thirdPerson)
                }
            }
        }
        return Input(move: key.move ?? .zero, look: key.look ?? .zero)
    }
}
