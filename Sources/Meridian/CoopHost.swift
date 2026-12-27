import Foundation

/// One connection owns exactly one seat. The host binds the sender at join.
/// The three most recent samples ride together so a lost press can be recovered.
public struct CoopCommand: Codable, Equatable, Sendable {
    public let connection, epoch, sequence: Int
    public let samples: [CoopInput]
    static let redundancy = 3
    static let window = 12
}

public struct CoopState: Equatable, Sendable {
    public internal(set) var tick: Int
    public internal(set) var players: [CoopSeat: CoopPlayer]
    public internal(set) var parcel: CoopParcel

    var isValid: Bool {
        guard tick >= 0, parcel.position.inWorld,
              parcel.carrier.map({ players[$0] != nil }) ?? true else { return false }
        return players.values.allSatisfy {
            $0.connection > 0 && (0...(Int.max - CoopCommand.window)).contains($0.acknowledged)
                && $0.controller.isValid && $0.camera.isValid
        }
    }
}

/// A keyframe has no base. A delta replaces changed entries from one specific
/// keyframe, never from another delta. Roster changes always force keyframes.
public struct CoopSnapshot: Codable, Equatable, Sendable {
    public let scene: CoopSceneID
    public let epoch, sequence, tick: Int
    public let base: Int?
    public let players: [CoopSeat: CoopPlayer]
    public let parcel: CoopParcel?

    func state(over keyframe: Self?) -> CoopState? {
        if let base {
            guard let keyframe, keyframe.sequence == base, keyframe.epoch == epoch,
                  let cargo = parcel ?? keyframe.parcel else { return nil }
            return CoopState(tick: tick, players: keyframe.players.merging(players) { _, new in new }, parcel: cargo)
        }
        guard let parcel else { return nil }
        return CoopState(tick: tick, players: players, parcel: parcel)
    }
}

/// Host-local rewind point. No peer leases, packet histories or authored
/// document changes are saved here. The host forks again on every restore.
public struct CoopCheckpoint {
    fileprivate let scene: CoopSceneID
    fileprivate let game: Game
    fileprivate let state: CoopState
}

/// Single writer. A caller supplies the connection's seat separately from
/// its packet and drives step() once per Game.timeStep, even during silence.
public final class CoopHost {
    public static let timeout = 180
    public let level: CoopLevel
    public private(set) var state: CoopState
    public private(set) var epoch = 0
    public private(set) var sequence = 0
    private var game: Game
    private var keyframe: CoopSnapshot?

    private struct Channel {
        var quiet = 0
        var queue = [Int: CoopInput]()
    }
    private var channels = [CoopSeat: Channel]()

    public init(level: CoopLevel) throws {
        self.level = level
        game = try level.makeGame()
        state = CoopState(tick: game.tick, players: [:], parcel: .init(stage: .waiting, position: level.pickup))
        placeActors()
    }

    private func placeActors() {
        level.place(state.players.mapValues(\.pose), state.parcel, in: game)
    }

    public func join(_ seat: CoopSeat, scene: CoopSceneID) throws -> CoopSnapshot {
        guard scene == level.id else { throw CoopError.incompatibleScene }
        guard state.players[seat] == nil else { throw CoopError.seatTaken }
        sequence += 1
        state.players[seat] = level.spawn(seat, connection: sequence)
        channels[seat] = Channel()
        placeActors()
        return snapshot()
    }

    @discardableResult public func leave(_ seat: CoopSeat, connection: Int) -> Bool {
        guard state.players[seat]?.connection == connection else { return false }
        sequence += 1
        channels[seat] = nil
        state.players[seat] = nil
        if state.parcel.carrier == seat { state.parcel = .init(stage: .waiting, position: level.pickup) }
        keyframe = nil
        placeActors()
        return true
    }

    @discardableResult public func receive(_ packet: CoopCommand, from seat: CoopSeat) -> Bool {
        guard let player = state.players[seat], packet.connection == player.connection, packet.epoch == epoch,
              (1...CoopCommand.redundancy).contains(packet.samples.count),
              packet.sequence >= packet.samples.count, packet.sequence > player.acknowledged,
              packet.sequence - player.acknowledged <= CoopCommand.window, packet.samples.allSatisfy(\.isValid)
        else { return false }
        let first = packet.sequence - packet.samples.count + 1
        var accepted = false
        for (offset, input) in packet.samples.enumerated() {
            let id = first + offset
            if id > player.acknowledged, channels[seat]?.queue[id] == nil {
                channels[seat]?.queue[id] = input
                accepted = true
            }
        }
        if accepted { channels[seat]?.quiet = 0 }
        return accepted
    }

    /// Missing input is neutral. Skip a permanent hole when a later sample
    /// arrives and acknowledge through it. Never execute a catch-up burst.
    @discardableResult public func step() -> CoopSnapshot {
        game.step()
        state.tick = game.tick
        var presses = Set<CoopSeat>()
        for seat in CoopSeat.allCases {
            guard var player = state.players[seat], var channel = channels[seat] else { continue }
            channel.quiet += 1
            if channel.quiet >= Self.timeout {
                leave(seat, connection: player.connection)
                continue
            }
            var sample = CoopInput()
            if let index = channel.queue.keys.min(), let next = channel.queue.removeValue(forKey: index) {
                player.acknowledged = index
                sample = next
            }
            channels[seat] = channel
            player.move(sample.movement, in: game)
            if player.controller.feet.y < level.start(seat).position.y - 12 {
                let reset = level.spawn(seat, connection: player.connection)
                player.controller = reset.controller
                player.camera = reset.camera
                if state.parcel.carrier == seat { state.parcel = .init(stage: .waiting, position: level.pickup) }
            } else if sample.interact { presses.insert(seat) }
            state.players[seat] = player
        }
        interact(presses)
        placeActors()
        sequence += 1
        let full = fullState()
        guard let keyframe, sequence - keyframe.sequence < 6 else {
            self.keyframe = full
            return full
        }
        let changed = full.players.filter { keyframe.players[$0.key] != $0.value }
        return CoopSnapshot(scene: level.id, epoch: epoch, sequence: sequence, tick: state.tick,
                            base: keyframe.sequence, players: changed,
                            parcel: full.parcel == keyframe.parcel ? nil : full.parcel)
    }

    /// At most one transition per tick, even if both buttons were pressed.
    private func interact(_ presses: Set<CoopSeat>) {
        let runner = state.players[.runner]?.pose, receiver = state.players[.receiver]?.pose
        func near(_ player: CoopPose, _ point: D3) -> Bool {
            (player.hand - point).norm <= 1.65 &&
                game.castSegment(from: player.hand, to: point) == nil
        }
        switch state.parcel.stage {
        case .waiting:
            if presses.contains(.runner), let runner, near(runner, level.pickup) { state.parcel.stage = .carried }
        case .carried:
            if presses.contains(.receiver), let runner, let receiver, near(receiver, runner.hand) {
                state.parcel.stage = .passed
            }
        case .passed:
            if presses.contains(.receiver), let receiver, near(receiver, level.destination) {
                state.parcel = .init(stage: .delivered, position: level.destination)
            }
        case .delivered: break
        }
        if let carrier = state.parcel.carrier, let player = state.players[carrier] {
            state.parcel.position = player.pose.hand
        }
    }

    /// The next broadcast also establishes a common base for all peers.
    public func snapshot() -> CoopSnapshot {
        keyframe = nil
        return fullState()
    }

    private func fullState() -> CoopSnapshot {
        CoopSnapshot(scene: level.id, epoch: epoch, sequence: sequence, tick: state.tick,
                     base: nil, players: state.players, parcel: state.parcel)
    }

    public func checkpoint() throws -> CoopCheckpoint {
        try CoopCheckpoint(scene: level.id, game: game.fork(), state: state)
    }

    /// Rewind simulation time without rewinding the transport clock or reviving
    /// an old connection. A lost reset is recovered by the next full frame.
    @discardableResult public func restore(_ checkpoint: CoopCheckpoint) throws -> CoopSnapshot {
        guard checkpoint.scene == level.id else { throw CoopError.incompatibleScene }
        game = try checkpoint.game.fork()
        epoch += 1
        sequence += 1
        var restored = checkpoint.state
        for seat in CoopSeat.allCases {
            guard let live = state.players[seat] else {
                restored.players[seat] = nil
                continue
            }
            var player = level.spawn(seat, connection: live.connection)
            if let saved = restored.players[seat] {
                player.controller = saved.controller
                player.camera = saved.camera
            }
            restored.players[seat] = player
            channels[seat] = Channel()
        }
        if let carrier = restored.parcel.carrier, restored.players[carrier] == nil {
            restored.parcel = .init(stage: .waiting, position: level.pickup)
        }
        state = restored
        placeActors()
        return snapshot()
    }
}
