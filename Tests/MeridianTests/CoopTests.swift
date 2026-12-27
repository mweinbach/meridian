import Foundation
import XCTest
@testable import Meridian

final class CoopTests: XCTestCase {
    private let right = CoopInput(Input(move: V3(3, 0, 0)))
    private let use = CoopInput(interact: true)

    func testRelayWithLossDelayReorderingAndRewind() throws {
        let level = try CoopLevel.relay()
        let link = try CoopLoopback(level: level, upstream: [1, nil, 3, 0, 1, 1], downstream: [0, 3, nil, 0, 1, 0])
        let a = try link.join(.runner), b = try link.join(.receiver)
        func rest(_ count: Int) {
            for _ in 0..<count { link.step() }
        }
        func agree(_ stage: CoopParcel.Stage, line: UInt = #line) {
            XCTAssertEqual(link.host.state.parcel.stage, stage, line: line)
            XCTAssertEqual(a.state, link.host.state, line: line)
            XCTAssertEqual(b.state, link.host.state, line: line)
        }
        link.step(runner: use, receiver: use)
        rest(11)
        agree(.carried)
        link.step(receiver: use) // Too far apart to take the parcel.
        rest(11)
        agree(.carried)
        for _ in 0..<60 { link.step(runner: right) }
        rest(12)
        agree(.carried)
        let start = link.host.state
        XCTAssertEqual(try XCTUnwrap(start.players[.runner]).pose.feet.x, 0, accuracy: 0.01)
        let checkpoint = try link.host.checkpoint()
        link.step(receiver: use)
        rest(11)
        agree(.passed)
        for _ in 0..<60 { link.step(receiver: right) }
        link.step(receiver: use)
        rest(11)
        agree(.delivered)
        XCTAssertEqual(a.state.parcel.position, level.destination)
        XCTAssertEqual(try XCTUnwrap(b.state.players[.receiver]).pose.feet.x, 4, accuracy: 0.01)

        // Delayed pre-restore packets are still in the link. The first full
        // state of the new epoch must clear both prediction histories.
        let late = link.host.snapshot()
        let previous = try XCTUnwrap(a.submit(right))
        let reset = try link.host.restore(checkpoint)
        XCTAssertTrue(a.receive(reset))
        XCTAssertTrue(b.receive(reset))
        XCTAssertFalse(a.receive(late))
        XCTAssertFalse(link.host.receive(previous, from: .runner))
        XCTAssertEqual(a.outstanding, 0)
        XCTAssertEqual(a.predicted.controller, start.players[.runner]?.controller)
        XCTAssertEqual(b.view(at: Double(late.tick)).poses[.runner], start.players[.runner]?.pose)
        XCTAssertEqual(link.host.state.tick, start.tick)
        XCTAssertEqual(link.host.state.parcel, start.parcel)
        agree(.carried)
        link.step(receiver: use)
        rest(11)
        agree(.passed)
    }

    func testPredictionReplaysOnlyUnacknowledgedSamplesAndCannotRunAway() throws {
        let level = try CoopLevel.relay(), host = try CoopHost(level: level)
        let client = try CoopPeer(level: level, seat: .runner, welcome: host.join(.runner, scene: level.id))
        let old = try XCTUnwrap(client.submit(right))
        _ = client.submit(right)
        _ = client.submit(right)
        let fourth = try XCTUnwrap(client.submit(right))
        XCTAssertEqual(client.predicted.pose.feet.x, -2.8, accuracy: 1e-6)
        XCTAssertEqual(host.state.players[.runner]?.pose.feet.x, -3)
        // Packet four carries 2...4. Sample one is permanently lost.
        XCTAssertTrue(host.receive(fourth, from: .runner))
        XCTAssertFalse(host.receive(fourth, from: .runner))
        XCTAssertTrue(client.receive(host.step()))
        XCTAssertFalse(host.receive(old, from: .runner))
        XCTAssertEqual(client.outstanding, 2)
        XCTAssertEqual(client.state.players[.runner]?.acknowledged, 2)
        XCTAssertEqual(client.predicted.pose.feet.x, -2.85, accuracy: 1e-6)
        for _ in 0..<2 { client.receive(host.step()) }
        XCTAssertEqual(client.outstanding, 0)
        XCTAssertEqual(client.predicted, host.state.players[.runner])
        for _ in 0..<80 { _ = client.submit(right) }
        XCTAssertEqual(client.outstanding, CoopCommand.window)
        let frozen = client.predicted
        let retry = try XCTUnwrap(client.submit(right))
        XCTAssertEqual(client.predicted, frozen)
        XCTAssertTrue(host.receive(retry, from: .runner))
        let before = try XCTUnwrap(host.state.players[.runner]?.pose.feet.x)
        host.step()
        XCTAssertEqual(try XCTUnwrap(host.state.players[.runner]?.pose.feet.x), before + 0.05, accuracy: 1e-6)
    }

    func testSequencedDeltasInterpolationAndKeyframeRecovery() throws {
        let level = try CoopLevel.relay(), host = try CoopHost(level: level)
        let a = try CoopPeer(level: level, seat: .runner, welcome: host.join(.runner, scene: level.id))
        let b = try CoopPeer(level: level, seat: .receiver, welcome: host.join(.receiver, scene: level.id))
        func send() throws -> CoopSnapshot {
            let command = try XCTUnwrap(b.submit(right))
            let wire = try JSONEncoder().encode(command)
            XCTAssertTrue(try host.receive(JSONDecoder().decode(CoopCommand.self, from: wire), from: .receiver))
            let frame = host.step()
            b.receive(frame)
            return try JSONDecoder().decode(CoopSnapshot.self, from: JSONEncoder().encode(frame))
        }
        let first = try send()
        XCTAssertNil(first.base)
        XCTAssertTrue(a.receive(first))
        let lost = try send(), newer = try send()
        XCTAssertEqual(newer.base, first.sequence)
        XCTAssertNil(newer.parcel)
        XCTAssertTrue(a.receive(newer))
        XCTAssertFalse(a.receive(lost))
        XCTAssertFalse(a.receive(newer))
        XCTAssertEqual(try XCTUnwrap(a.view(at: Double(first.tick + 1)).poses[.receiver]).feet.x, 1.1, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(a.view(at: 1e8).poses[.receiver]).feet.x, 1.15, accuracy: 1e-6)
        XCTAssertEqual(a.state, host.state)
        for _ in 0..<3 { a.receive(try send()) }
        let missingBase = try send()
        XCTAssertNil(missingBase.base)
        XCTAssertFalse(a.receive(try send()))
        for _ in 0..<5 { a.receive(try send()) }
        XCTAssertEqual(a.state, host.state)
        XCTAssertEqual(b.state, host.state)
    }

    func testDisconnectRejoinTimeoutAndDelayedCommands() throws {
        let link = try CoopLoopback(level: .relay())
        let a = try link.join(.runner), b = try link.join(.receiver)
        XCTAssertThrowsError(try link.join(.runner))
        link.step(runner: use)
        XCTAssertEqual(b.state.parcel.carrier, .runner)
        let old = try XCTUnwrap(a.submit(right))
        link.leave(.runner)
        XCTAssertFalse(a.connected)
        XCTAssertNil(a.submit())
        XCTAssertNil(b.state.players[.runner])
        XCTAssertEqual(b.state.parcel.stage, .waiting)
        let fresh = try link.join(.runner)
        XCTAssertNotEqual(a.connection, fresh.connection)
        XCTAssertFalse(link.host.receive(old, from: .runner))
        XCTAssertFalse(link.host.leave(.runner, connection: old.connection))
        XCTAssertEqual(fresh.state, b.state)
        link.step(runner: use)
        for _ in 0..<CoopHost.timeout {
            let keepAlive = try XCTUnwrap(b.submit())
            link.host.receive(keepAlive, from: .receiver)
            let frame = link.host.step()
            b.receive(frame)
            fresh.receive(frame)
        }
        XCTAssertFalse(fresh.connected)
        XCTAssertFalse(b.state.players.keys.contains(.runner))
        XCTAssertEqual(b.state.parcel.stage, .waiting)
        XCTAssertEqual(b.state, link.host.state)
    }

    func testLostResetRecoversWithoutRevivingDepartedSeatOrQueuedInput() throws {
        let link = try CoopLoopback(level: .relay())
        let first = try link.join(.runner), second = try link.join(.receiver)
        link.step(runner: use)
        let point = try link.host.checkpoint()
        link.leave(.runner)
        let oldEpoch = try XCTUnwrap(second.submit(right))
        XCTAssertTrue(link.host.receive(oldEpoch, from: .receiver))
        try link.host.restore(point) // Drop the direct reset and first broadcast.
        let lost = link.host.step()
        XCTAssertNil(lost.base)
        XCTAssertFalse(second.receive(link.host.step()))
        for _ in 0..<5 { second.receive(link.host.step()) }
        XCTAssertEqual(second.epoch, link.host.epoch)
        XCTAssertEqual(second.outstanding, 0)
        XCTAssertEqual(second.state, link.host.state)
        XCTAssertNil(second.state.players[.runner])
        XCTAssertEqual(second.state.parcel.stage, .waiting)
        XCTAssertEqual(second.predicted.pose.feet.x, 1, accuracy: 1e-6)
        let fresh = try link.join(.runner)
        XCTAssertNotEqual(first.connection, fresh.connection)
        XCTAssertEqual(fresh.state, second.state)
        link.step(runner: use)
        XCTAssertEqual(second.state.parcel.carrier, .runner)
    }

    func testSceneProtocolAndInputBounds() throws {
        let level = try CoopLevel.relay(), host = try CoopHost(level: level)
        let version = CoopSceneID(version: level.id.version + 1, digest: level.id.digest)
        let wrong = CoopSceneID(version: level.id.version, digest: "another level")
        XCTAssertThrowsError(try host.join(.runner, scene: version))
        XCTAssertThrowsError(try host.join(.runner, scene: wrong))
        XCTAssertTrue(host.state.players.isEmpty)
        let welcome = try host.join(.runner, scene: level.id)
        let peer = try CoopPeer(level: level, seat: .runner, welcome: welcome)
        XCTAssertNil(peer.submit(.init(Input(move: V3(.infinity, 0, 0)))))
        let fast = CoopInput(Input(move: V3(30, 0, 0)))
        let invalid = CoopCommand(connection: peer.connection, epoch: 0, sequence: 1, samples: [fast])
        XCTAssertFalse(host.receive(invalid, from: .runner))
        let ahead = CoopCommand(connection: peer.connection, epoch: 0, sequence: .max, samples: [right])
        XCTAssertFalse(host.receive(ahead, from: .runner))
        let actual = try XCTUnwrap(peer.submit(use))
        XCTAssertFalse(host.receive(actual, from: .receiver))
        XCTAssertTrue(host.receive(actual, from: .runner))
        XCTAssertTrue(peer.receive(host.step()))
        XCTAssertEqual(peer.state.parcel.carrier, .runner)
    }

    func testAuthoredLevelChecksCollisionAndLeavesDocumentAlone() throws {
        let game = Game(terrain: false)
        XCTAssertThrowsError(try CoopLevel(scene: game))
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(10, 1, 10), solid: true))
        try game.upsert(Entity(id: "wall", position: D3(0, 1, -1), scale: V3(10, 2, 0.1), solid: true))
        try game.upsert(Entity(id: "runner", position: .zero))
        try game.upsert(Entity(id: "receiver", position: D3(2, 0, 0)))
        try game.upsert(Entity(id: "parcel", position: D3(0, 1, -1.5)))
        try game.upsert(Entity(id: "goal", position: D3(4, 0, 0)))
        let original = try game.save()
        let level = try CoopLevel(scene: game)
        let revised = try CoopLevel(scene: game, assetRevision: "v2")
        let link = try CoopLoopback(level: level)
        let actor = try link.join(.runner)
        XCTAssertThrowsError(try CoopPeer(level: revised, seat: .runner, welcome: link.host.snapshot()))
        link.step(runner: use)
        XCTAssertEqual(actor.state.parcel.stage, .waiting, "A wall blocks pickup even inside the distance limit")
        for _ in 0..<60 { link.step(runner: .init(Input(move: V3(0, 0, 3)))) }
        XCTAssertGreaterThan(actor.predicted.pose.feet.z, -0.7)
        XCTAssertEqual(actor.state, link.host.state)
        XCTAssertEqual(try game.save(), original)
    }
}
