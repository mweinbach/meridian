import Foundation

/// The benchmark scenes that show what dividing a scene into islands buys:
/// many islands at once, one island alone, a world asleep but for one
/// body, and jointed figures that come to rest one by one. Like the others
/// they are built from integers and one hash.
extension PhysicsBenchmark {
    func buildIslands(_ game: Game, capsules: Bool = false) throws {
        let floor = Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(120, 1, 120), solid: true)
        func name(_ n: Int) -> String { "b" + String(10_000 + n).dropFirst() }
        switch self {
        case .piles:
            // A hundred walls of six boxes, three on the floor, two on
            // those and one on top, five metres from one another.
            try game.upsert(floor)
            for pile in 0..<100 {
                let centre = D3((Double(pile % 10) - 4.5) * 5, 0, (Double(pile / 10) - 4.5) * 5)
                var n = 0
                for level in 0..<3 {
                    for k in 0..<(3 - level) {
                        let x = (Double(k) - Double(2 - level) * 0.5) * 0.501
                        let y = 0.25 + 0.5 * Double(level) + 0.01 * Double(level + 1)
                        try game.upsert(Entity(id: name(pile * 6 + n), position: centre + D3(x, y, 0), scale: V3(repeating: 0.5),
                                               body: Body(mass: 20, restitution: 0)))
                        n += 1
                    }
                }
            }
        case .mound:
            // Twice the pile, of all five shapes, in one pen on a flat floor.
            try game.upsert(floor)
            game.register(mesh: Self.gem, as: "gem")
            for (n, side) in [D3(1, 0, 0), D3(-1, 0, 0), D3(0, 0, 1), D3(0, 0, -1)].enumerated() {
                try game.upsert(Entity(id: "wall\(n)", position: D3(side.x * 5.6, 12, side.z * 5.6),
                                       scale: side.x != 0 ? V3(1, 24, 12.2) : V3(12.2, 24, 1), solid: true))
            }
            for n in 0..<392 {
                let p = D3(Double(n % 7 - 3) * 1.4 + 0.2 * (Self.unit(n, 1) - 0.5), 1.5 + Double(n / 49) * 1.4,
                           Double(n / 7 % 7 - 3) * 1.4 + 0.2 * (Self.unit(n, 2) - 0.5))
                try game.upsert(Self.mixed(n, named: name(n), at: p))
            }
        case .field:
            // 1,600 crates set down a centimetre above a floor, each alone,
            // and one heavy ball sent rolling through them.
            try game.upsert(floor)
            for n in 0..<1600 {
                let p = D3((Double(n % 40) - 19.5) * 1.5, 0.31, (Double(n / 40) - 19.5) * 1.5)
                try game.upsert(Entity(id: name(n), position: p, scale: V3(repeating: 0.6), body: Body(mass: 20, restitution: 0)))
            }
            try game.upsert(Entity(id: "ball", mesh: "sphere", position: D3(-32, 0.5, -3.2), scale: V3(repeating: 1),
                                   velocity: D3(7, 0, 0.9), body: Body(mass: 300, restitution: 0, shape: .sphere)))
        case .crowd:
            try Self.figures(game, count: 32, apart: true, capsules: capsules)
        default: break
        }
    }
}
