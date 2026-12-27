import Foundation

/// Presentation is disposable. It never enters an acknowledgement or a save.
public struct CoopView: Equatable, Sendable {
    public let poses: [CoopSeat: CoopPose]
    public let parcel: CoopParcel
}

/// Client for a single seat. Only movement is predicted. The relay and the
/// other seat always come from complete, ordered authoritative states.
public final class CoopPeer {
    public let seat: CoopSeat
    public let connection: Int
    public private(set) var state: CoopState
    public private(set) var predicted: CoopPlayer
    public private(set) var sequence: Int
    public private(set) var epoch: Int
    public private(set) var connected = true
    public var outstanding: Int { pending.count }

    private let level: CoopLevel
    private let game: Game
    private var keyframe: CoopSnapshot
    private var history: [CoopState]
    private var pending = [CoopInput]()

    public init(level: CoopLevel, seat: CoopSeat, welcome: CoopSnapshot) throws {
        guard welcome.scene == level.id else { throw CoopError.incompatibleScene }
        guard welcome.base == nil, let initial = welcome.state(over: nil), initial.isValid,
              let player = initial.players[seat] else { throw CoopError.invalidWelcome }
        self.level = level
        self.seat = seat
        game = try level.makeGame()
        connection = player.connection
        sequence = welcome.sequence
        epoch = welcome.epoch
        keyframe = welcome
        predicted = player
        state = initial
        history = [initial]
    }

    /// Call once per local tick. At the prediction limit, resend the last
    /// packet and hold the pose until the host acknowledges more input.
    public func submit(_ input: CoopInput = CoopInput()) -> CoopCommand? {
        guard connected, input.isValid, let actor = state.players[seat] else { return nil }
        if pending.count < CoopCommand.window {
            pending.append(input)
            predicted.move(input.movement, in: game)
        }
        return CoopCommand(connection: connection, epoch: epoch, sequence: actor.acknowledged + pending.count,
                           samples: Array(pending.suffix(CoopCommand.redundancy)))
    }

    /// Drop late/duplicate frames and deltas whose exact base was lost.
    /// Restore the full controller (jump buffers, support, velocities, gait)
    /// before replaying only unacknowledged samples.
    @discardableResult public func receive(_ frame: CoopSnapshot) -> Bool {
        guard connected, frame.scene == level.id, frame.sequence > sequence, frame.epoch >= epoch,
              frame.epoch > epoch || frame.tick >= state.tick,
              let next = frame.state(over: keyframe), next.isValid else { return false }
        guard let actor = next.players[seat], actor.connection == connection else {
            connected = false
            pending.removeAll()
            history.removeAll()
            state = next
            return false
        }
        if frame.epoch != epoch {
            pending.removeAll()
            history.removeAll()
        } else {
            guard let previous = state.players[seat], actor.acknowledged >= previous.acknowledged else { return false }
            pending.removeFirst(min(pending.count, actor.acknowledged - previous.acknowledged))
        }
        if frame.base == nil { keyframe = frame }
        epoch = frame.epoch
        sequence = frame.sequence
        state = next
        predicted = actor
        for sample in pending { predicted.move(sample.movement, in: game) }
        history.append(next)
        if history.count > 12 { history.removeFirst() }
        return true
    }

    /// Sample the remote clock in fractional ticks. Never extrapolate through
    /// a loss, teleport or seat change. Keep the parcel attached to the same
    /// sampled hand, including when its carrier is the predicted player.
    public func view(at tick: Double) -> CoopView {
        var poses = state.players.mapValues(\.pose)
        if let actor = state.players[seat], actor.connection == connection { poses[seat] = predicted.pose }
        if let first = history.first {
            let end = history.firstIndex { Double($0.tick) >= tick } ?? history.count - 1
            let a = end == 0 ? first : history[end - 1], b = history[end]
            let span = max(1, b.tick - a.tick)
            let t = min(1, max(0, (tick - Double(a.tick)) / Double(span)))
            for other in CoopSeat.allCases where other != seat {
                guard let current = state.players[other], let before = a.players[other], let after = b.players[other],
                      before.connection == current.connection, after.connection == current.connection else { continue }
                let p = before.pose, q = after.pose
                guard (p.feet - q.feet).norm <= 2 else { continue }
                let angle = (q.yaw - p.yaw).remainder(dividingBy: 2 * .pi)
                poses[other] = CoopPose(feet: p.feet + (q.feet - p.feet) * t, yaw: p.yaw + angle * Float(t))
            }
        }
        var cargo = state.parcel
        if let seat = cargo.carrier, let pose = poses[seat] { cargo.position = pose.hand }
        return CoopView(poses: poses, parcel: cargo)
    }

    /// A player host can render the project with the predicted camera and a
    /// short, configurable delay for the remote actor.
    public func scene(at remoteTick: Double, indirect: Bool = true) -> RenderScene {
        let view = view(at: remoteTick)
        level.place(view.poses, view.parcel, in: game)
        return game.scene(indirect: indirect, from: predicted.camera)
    }
}
