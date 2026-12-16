import XCTest
@testable import Meridian

/// Rods, ropes and springs replay exactly as they did before six-axis joints
/// existed. The digests were taken from the commit this work started from.
final class DistanceJointGoldenTests: XCTestCase {
    static func digest(_ data: Data) -> UInt64 {
        data.reduce(0xcbf29ce484222325) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
    }

    static func scene() throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(30, 1, 30), solid: true))
        func bob(_ id: String, _ p: D3, _ v: D3 = .zero, box: Bool = false) throws {
            try game.upsert(Entity(id: id, position: p, scale: V3(repeating: 0.3), velocity: v,
                                   body: Body(mass: box ? 2 : 1, restitution: 0.2, gravity: 1, shape: box ? .box : .sphere)))
        }
        try bob("pendulum", D3(1.5, 3, 0))
        try game.setJoint(DistanceJoint(a: "pendulum", anchorB: D3(0, 3, 0), length: 1.5), named: "pivot")
        for i in 0..<8 {
            try bob("link\(i)", D3(4 + 0.5 * Double(i + 1), 4, 1), box: i % 2 == 0)
            try game.setJoint(DistanceJoint(a: "link\(i)", b: i == 0 ? nil : "link\(i - 1)", anchorB: i == 0 ? D3(4, 4, 1) : .zero,
                                            length: 0.5, mode: i % 3 == 2 ? .rope : .rod), named: "chain\(i)")
        }
        try bob("left", D3(-3, 0.5, -2), D3(1, 0, 0.5), box: true)
        try bob("right", D3(-1, 0.5, -2))
        try game.setJoint(DistanceJoint(a: "left", b: "right", anchorA: D3(0.1, 0.1, 0), length: 1.2, mode: .spring,
                                        frequency: 2.5, dampingRatio: 0.3), named: "spring")
        try bob("kite", D3(-4, 1, 3), D3(0, 6, 1))
        try game.setJoint(DistanceJoint(a: "kite", anchorB: D3(-4, 0, 3), length: 2, mode: .rope, breakForce: 400), named: "line")
        try bob("tug", D3(6, 0.15, -4), D3(9, 0, 0), box: true)
        try game.setJoint(DistanceJoint(a: "tug", anchorB: D3(5, 0.15, -4), length: 1, breakForce: 60, swingDamping: 0.2), named: "string")
        return game
    }

    /// The scene holds several things that never touch. Iterated together
    /// until the last has settled, as before the solver divided a scene into
    /// islands, without handing a held body back the fall of its substep,
    /// and without friction against a ball's spin and rolling or carrying
    /// sustained contact loads above `supportSpeed`, they replay
    /// the bytes of the commit this work started from.
    func testDistanceJointsReplayBitForBit() throws {
        let game = try Self.scene()
        game.physicsWorld.inStep = true
        game.physicsWorld.jointsRest = false
        game.physicsWorld.holds = false
        game.physicsWorld.changes = PhysicsChanges(without: [.spin, .carried])
        var digests = [UInt64](), broke = [String]()
        for tick in 1...240 {
            game.step()
            broke += game.brokenJoints
            if tick % 60 == 0 { digests.append(Self.digest(try game.save())) }
        }
        XCTAssertEqual(digests, Self.golden)
        XCTAssertEqual(broke, Self.broken)
    }

    static let golden: [UInt64] = [7063367194819164660, 11171157915297082072, 14842051018959563948, 11460784758259322249]
    static let broken = ["string", "line"]
}
