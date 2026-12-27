import Foundation
import Meridian

enum CoopCLI {
    private static let help = """
    meridian coop [--demo | PATH]
    Two local seats share the relay. Enter TICKS RUNNER RECEIVER, e.g. 60 d -
    for one second of runner movement. Use w/a/s/d, j to jump, e to interact,
    or - to stand. Save and restore an in-memory checkpoint with save and load.
    The runner picks up the parcel. The receiver takes it and delivers it.
    Try 1 e -, 60 d -, 1 - e, 60 - d, 1 - e on the built-in deck. Type quit to exit.
    """

    static func run(_ args: [String]) throws -> Int32 {
        if args == ["--help"] || args == ["-h"] { print(help); return 0 }
        guard args.count <= 1 else { print(help); return 2 }
        if args == ["--demo"] { return try demo() }
        let level: CoopLevel
        if let path = args.first {
            guard !path.hasPrefix("-") else { print(help); return 2 }
            let (scene, project) = try GameProject.locate(URL(fileURLWithPath: path))
            let game = Game(terrain: false)
            try game.load(Data(contentsOf: scene), assetRoot: project?.root ?? scene.deletingLastPathComponent())
            level = try CoopLevel(scene: game)
        } else { level = try .relay() }
        let link = try CoopLoopback(level: level)
        try link.join(.runner)
        try link.join(.receiver)
        var save = try link.host.checkpoint()
        print(help)
        print("Pickup \(level.pickup)   Goal \(level.destination)")
        describe(link)
        while let line = readLine() {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            if parts.isEmpty { continue }
            if parts == ["quit"] { break }
            if parts == ["save"] { save = try link.host.checkpoint() }
            else if parts == ["load"] { try link.host.restore(save); link.resync() }
            else {
                guard parts.count == 3, let count = Int(parts[0]), (1...600).contains(count),
                      let a = input(parts[1]), let b = input(parts[2]) else { print(help); continue }
                advance(link, count, a, b)
            }
            describe(link)
        }
        return 0
    }

    private static func input(_ key: Substring) -> CoopInput? {
        switch key {
        case "-": .init()
        case "w": .init(Input(move: V3(0, 0, 3)))
        case "a": .init(Input(move: V3(-3, 0, 0)))
        case "s": .init(Input(move: V3(0, 0, -3)))
        case "d": .init(Input(move: V3(3, 0, 0)))
        case "j": .init(Input(move: V3(0, 1, 0)))
        case "e": .init(interact: true)
        default: nil
        }
    }

    private static func advance(_ link: CoopLoopback, _ ticks: Int, _ runner: CoopInput, _ receiver: CoopInput) {
        var a = runner, b = receiver
        for _ in 0..<ticks {
            link.step(runner: a, receiver: b)
            a.interact = false
            b.interact = false
        }
    }

    private static func describe(_ link: CoopLoopback) {
        let state = link.host.state
        func position(_ seat: CoopSeat) -> String {
            guard let point = state.players[seat]?.controller.feet else { return "away" }
            return String(format: "(%.2f, %.2f, %.2f)", point.x, point.y, point.z)
        }
        let clocks = CoopSeat.allCases.compactMap { link.peers[$0]?.state.tick }
        print("tick \(state.tick)  runner \(position(.runner))  receiver \(position(.receiver))  "
              + "parcel \(state.parcel.stage.rawValue)  peer ticks \(clocks)")
    }

    /// Run both input streams through delayed, missing and reordered packets.
    /// Read actual peer state before announcing success.
    private static func demo() throws -> Int32 {
        let level = try CoopLevel.relay()
        let link = try CoopLoopback(level: level, upstream: [1, nil, 3, 0, 1, 1], downstream: [0, 3, nil, 0, 1, 0])
        let a = try link.join(.runner), b = try link.join(.receiver)
        let use = CoopInput(interact: true), right = CoopInput(Input(move: V3(3, 0, 0)))
        advance(link, 12, use, .init())
        describe(link)
        advance(link, 60, right, .init())
        advance(link, 12, .init(), .init())
        let checkpoint = try link.host.checkpoint()
        let saved = link.host.state
        advance(link, 12, .init(), use)
        describe(link)
        guard saved.parcel.stage == .carried, link.host.state.parcel.stage == .passed else { return 1 }
        try link.host.restore(checkpoint)
        link.resync()
        describe(link)
        guard a.state == link.host.state, b.state == link.host.state, a.state.parcel == saved.parcel else { return 1 }
        advance(link, 12, .init(), use)
        advance(link, 60, .init(), right)
        advance(link, 12, .init(), use)
        describe(link)
        guard link.host.state.parcel.stage == .delivered, a.state == link.host.state, b.state == link.host.state else {
            print("Relay did not converge.")
            return 1
        }
        print("Both peers agree on the delivery at tick \(a.state.tick).")
        return 0
    }
}
