/// Opt-in, in-process transport. Delays are measured in fixed ticks and cycle
/// independently in each direction. Nil drops a datagram. Varying delays can
/// put a later datagram ahead of an earlier one. No clocks, tasks or sockets.
public final class CoopLoopback {
    public let host: CoopHost
    public private(set) var peers = [CoopSeat: CoopPeer]()
    private let upstream, downstream: [Int?]
    private var clock = 0
    private var commands = [Int: [(CoopSeat, CoopCommand)]]()
    private var frames = [Int: [CoopSnapshot]]()

    public init(level: CoopLevel, upstream: [Int?] = [0], downstream: [Int?] = [0]) throws {
        self.upstream = upstream
        self.downstream = downstream
        host = try CoopHost(level: level)
    }

    /// Setup and explicit resync are reliable local control operations.
    /// Queued gameplay datagrams stay in flight across leave and restore.
    @discardableResult public func join(_ seat: CoopSeat) throws -> CoopPeer {
        let welcome = try host.join(seat, scene: host.level.id)
        do {
            let peer = try CoopPeer(level: host.level, seat: seat, welcome: welcome)
            peers[seat] = peer
            for other in peers.values where other.seat != seat { other.receive(welcome) }
            return peer
        } catch {
            if let player = welcome.players[seat] { host.leave(seat, connection: player.connection) }
            throw error
        }
    }

    public func leave(_ seat: CoopSeat) {
        guard let peer = peers.removeValue(forKey: seat) else { return }
        host.leave(seat, connection: peer.connection)
        let full = host.snapshot()
        peer.receive(full)
        for other in peers.values { other.receive(full) }
    }

    public func resync() {
        let full = host.snapshot()
        for peer in peers.values { peer.receive(full) }
    }

    private func due(_ pattern: [Int?]) -> Int? {
        guard !pattern.isEmpty, let delay = pattern[clock % pattern.count] else { return nil }
        return clock + min(120, max(0, delay))
    }

    @discardableResult public func step(runner: CoopInput = .init(), receiver: CoopInput = .init()) -> CoopState {
        for seat in CoopSeat.allCases {
            guard let command = peers[seat]?.submit(seat == .runner ? runner : receiver) else { continue }
            if let tick = due(upstream) { commands[tick, default: []].append((seat, command)) }
        }
        for (seat, command) in commands.removeValue(forKey: clock) ?? [] { host.receive(command, from: seat) }
        let frame = host.step()
        if let tick = due(downstream) { frames[tick, default: []].append(frame) }
        for delivered in frames.removeValue(forKey: clock) ?? [] {
            for peer in peers.values { peer.receive(delivered) }
        }
        for seat in CoopSeat.allCases where peers[seat]?.connected == false { peers[seat] = nil }
        clock += 1
        return host.state
    }
}
