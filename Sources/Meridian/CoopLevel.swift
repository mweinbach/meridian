import Foundation

public enum CoopSeat: String, CaseIterable, Codable, Sendable {
    case runner, receiver
}

public enum CoopError: Error, Equatable {
    case invalidMarker(String), incompatibleScene, seatTaken, invalidWelcome
}

public struct CoopSceneID: Codable, Equatable, Sendable {
    public let version: Int
    public let digest: String
}

/// Four ordinary visual roots bind a relay to a scene. The editor's game,
/// player, save format and undo history are never used as session storage.
public struct CoopLevel {
    public let id: CoopSceneID
    private let runner, receiver: Entity
    let parcel: String
    public let pickup, destination: D3
    private let template: Game

    public init(scene: Game, runner: String = "runner", receiver: String = "receiver",
                parcel: String = "parcel", goal: String = "goal", assetRevision: String = "") throws {
        let ids = [runner, receiver, parcel, goal]
        var seen = Set<String>()
        func marker(_ key: String) throws -> Entity {
            guard seen.insert(key).inserted, let entity = scene.entities[key], entity.canNavigate,
                  scene.routes[key] == nil, entity.hidden != true,
                  !scene.subtree(key).contains(where: { scene.entities[$0]?.collides == true })
            else { throw CoopError.invalidMarker(key) }
            return entity
        }
        self.runner = try marker(runner)
        self.receiver = try marker(receiver)
        self.parcel = parcel
        pickup = try marker(parcel).position
        destination = try marker(goal).position
        var bytes = try scene.save()
        bytes.append(try JSONEncoder().encode(ids + [assetRevision]))
        id = CoopSceneID(version: 1, digest: RenderDigest.of(bytes))
        template = try scene.fork(suspendingGameplay: true)
        template.setView(.fly)
    }

    /// The visual roots sit at foot height so authored models and children
    /// can replace the two stand-ins without changing the movement solver.
    public static func relay() throws -> Self {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "deck", position: D3(0, -0.25, 0), scale: V3(20, 0.5, 8),
                               color: V3(0.21, 0.29, 0.34), solid: true))
        func actor(_ name: String, _ x: Double, _ color: V3) throws {
            try game.upsert(Entity(id: name, position: D3(x, 0, 0), scale: V3(repeating: 0.08), color: color))
            try game.upsert(Entity(id: name + "-body", position: D3(0, 10, 0), scale: V3(6, 18, 5),
                                   color: color, parent: name))
            try game.upsert(Entity(id: name + "-head", position: D3(0, 21, 0), scale: V3(repeating: 4),
                                   color: V3(1, 0.84, 0.62), parent: name))
        }
        try actor("runner", -3, V3(0.1, 0.58, 0.98))
        try actor("receiver", 1, V3(0.95, 0.33, 0.12))
        try game.upsert(Entity(id: "parcel", position: D3(-3, 1, -0.55), scale: V3(repeating: 0.38),
                               color: V3(0.96, 0.68, 0.14)))
        try game.upsert(Entity(id: "goal", position: D3(4, 0.03, 0), scale: V3(1.4, 0.06, 1.4),
                               color: V3(0.18, 0.89, 0.38)))
        return try Self(scene: game)
    }

    func makeGame() throws -> Game { try template.fork() }

    func start(_ seat: CoopSeat) -> Entity { seat == .runner ? runner : receiver }

    func spawn(_ seat: CoopSeat, connection: Int) -> CoopPlayer {
        let marker = start(seat)
        var player = CoopPlayer(connection: connection, controller: .init(mode: .thirdPerson, feet: marker.position),
                                camera: Camera(position: marker.position, yaw: marker.yaw))
        player.move(Input(), in: template, dt: 0)
        return player
    }

    func place(_ poses: [CoopSeat: CoopPose], _ cargo: CoopParcel, in game: Game) {
        for seat in CoopSeat.allCases {
            let id = start(seat).id
            game.setVisibility(id, hidden: poses[seat] == nil)
            if let pose = poses[seat] { game.setRoutePose(id, position: pose.feet, yaw: pose.yaw) }
        }
        game.setRoutePose(parcel, position: cargo.position, yaw: 0)
    }
}

/// One local movement sample per fixed tick. Interact is a press, not a held axis.
public struct CoopInput: Codable, Equatable, Sendable {
    public var movement: Input
    public var interact: Bool

    public init(_ movement: Input = Input(), interact: Bool = false) {
        self.movement = movement
        self.interact = interact
    }

    var isValid: Bool {
        length(movement.move) <= 6 && abs(movement.move.y) <= 1
            && abs(movement.look.x) <= 6 && abs(movement.look.y) <= 6
    }
}

public struct CoopPose: Equatable, Sendable {
    public let feet: D3
    public let yaw: Float

    var hand: D3 { feet + D3(0.5 * Double(sin(yaw)), 1, -0.5 * Double(cos(yaw))) }
}

public struct CoopPlayer: Codable, Equatable, Sendable {
    public let connection: Int
    public internal(set) var acknowledged = 0
    public internal(set) var controller: CharacterController
    public internal(set) var camera: Camera
    public var pose: CoopPose { CoopPose(feet: controller.feet, yaw: controller.gait.heading ?? camera.yaw) }

    /// Both host and prediction replay use the same controller and sorted
    /// collision candidates, including the project's authored collider shapes.
    mutating func move(_ input: Input, in game: Game, dt: Double = Game.timeStep) {
        let turn = input.look * Float(dt)
        camera.yaw = (camera.yaw + turn.x).remainder(dividingBy: 2 * .pi)
        camera.pitch = min(.pi / 2, max(-.pi / 2, camera.pitch + turn.y))
        var obstacles = [Entity]()
        let reach = D3(repeating: 8)
        game.collisionIndex.visit(game, low: controller.feet - reach, high: controller.feet + reach) { entity in
            if entity.body?.kind != .trigger { obstacles.append(entity) }
        }
        obstacles.sort { $0.id < $1.id }
        controller.update(input: input, camera: &camera, dt: dt,
                          ground: { game.groundHeight(x: $0, z: $1) }, obstacles: obstacles,
                          colliders: game.colliderSource, waterLevel: game.waterLevel, physics: game.physics)
    }
}

public struct CoopParcel: Codable, Equatable, Sendable {
    public enum Stage: String, Codable, Sendable { case waiting, carried, passed, delivered }
    public internal(set) var stage: Stage
    public internal(set) var position: D3

    public var carrier: CoopSeat? {
        switch stage {
        case .waiting, .delivered: nil
        case .carried: .runner
        case .passed: .receiver
        }
    }
}
