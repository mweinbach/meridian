import XCTest
@testable import Meridian

final class LogicGraphTests: XCTestCase {
    private func room() throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        try game.upsert(Entity(id: "door", position: D3(0, 1, -2), scale: V3(3, 2, 0.1), body: Body(kind: .kinematic)))
        try game.upsert(Entity(id: "pad", position: D3(0, 1, 0), scale: V3(4, 2, 2), hidden: true, body: Body(kind: .trigger)))
        try game.upsert(Entity(id: "lamp", position: D3(0, 2.2, -1.5), hidden: true))
        game.setView(.firstPerson, at: .zero)
        return game
    }

    private var lock: LogicGraph {
        LogicGraph(name: "Double press", parameters: ["window": .integer(6), "code": .text("amber")],
                   locals: ["phase": .text(""), "solved": .flag(false)], nodes: [
            LogicNode("press", .interact, next: "locked"),
            LogicNode("locked", .branch, next: "match", variable: "solved", value: .flag(false)),
            LogicNode("match", .branch, next: "open", otherwise: "arm", variable: "phase", source: "code"),
            LogicNode("arm", .set, next: "deadline", variable: "phase", source: "code"),
            LogicNode("deadline", .wait, next: "reset", source: "window"),
            LogicNode("reset", .set, variable: "phase", value: .text("")),
            LogicNode("open", .action, next: "done", action: TriggerAction(show: "lamp", slide:
                Slide(target: "door", to: D3(0, 4, -2), duration: 4))),
            LogicNode("done", .set, variable: "solved", value: .flag(true))
        ])
    }

    func testDoorPuzzleMidTimerRestoreAndReplay() throws {
        let game = try room()
        try game.setLogic(lock, on: "pad")
        let start = try game.save()
        let replay = GameReplay(duration: 14, keys: [.init(tick: 1, action: .interact), .init(tick: 4, action: .interact)])
        try game.playReplay(replay)
        game.step(ticks: 3)
        XCTAssertEqual(game.logic["pad"]?.locals["phase"], .text("amber"))
        XCTAssertEqual(game.logic["pad"]?.timers, ["deadline": 5])
        XCTAssertTrue(game.slides.isEmpty)
        let restored = Game(terrain: false)
        try restored.load(game.save())
        XCTAssertEqual(restored.logic, game.logic)
        XCTAssertTrue(restored.logicTrace.isEmpty)
        for level in [game, restored] {
            level.step(ticks: 2)
            XCTAssertEqual(level.slides["door"]?.tick, 0)
            XCTAssertEqual(level.entities["lamp"]?.hidden, false)
            level.step(ticks: 9)
            XCTAssertEqual(level.logic["pad"]?.locals["solved"], .flag(true))
            XCTAssertEqual(level.logic["pad"]?.locals["phase"], .text(""))
            XCTAssertTrue(try XCTUnwrap(level.logic["pad"]).timers.isEmpty)
            XCTAssertEqual(level.entities["door"]?.position, D3(0, 4, -2))
        }
        XCTAssertEqual(try game.save(), try restored.save())
        XCTAssertEqual(game.logicTrace.filter { $0.tick > 3 }, restored.logicTrace)
        let repeatRun = Game(terrain: false)
        try repeatRun.load(start)
        try repeatRun.playReplay(replay)
        repeatRun.step(ticks: 14)
        XCTAssertEqual(game.logicTrace, repeatRun.logicTrace)
        XCTAssertEqual(try game.save(), try repeatRun.save())
    }

    func testSimultaneousCrossingInteractionAndTickHaveStableOrder() throws {
        let game = try room()
        var copy = try XCTUnwrap(game.entities["pad"])
        copy.id = "alpha"
        try game.upsert(copy)
        let graph = LogicGraph(name: "Sensor", locals: ["state": .integer(0)], nodes: [
            LogicNode("enter", .enter, next: "ready"),
            LogicNode("ready", .set, variable: "state", value: .integer(1)),
            LogicNode("exit", .exit, next: "clear"),
            LogicNode("clear", .set, variable: "state", value: .integer(0)),
            LogicNode("button", .interact, next: "pressed"),
            LogicNode("pressed", .set, variable: "state", value: .integer(2)),
            LogicNode("tick", .tick, next: "test"),
            LogicNode("test", .branch, next: "reveal", otherwise: "dark", variable: "state",
                      value: .integer(1), comparison: .greater),
            LogicNode("reveal", .action, action: TriggerAction(show: "lamp")),
            LogicNode("dark", .action, action: TriggerAction(hide: "lamp"))
        ])
        // Insert in reverse order. A pending press is coalesced per volume
        // and must survive a fork before the accepting fixed step.
        try game.setLogic(graph, on: "pad")
        try game.setLogic(graph, on: "alpha")
        XCTAssertTrue(game.interact())
        XCTAssertTrue(game.interact())
        let fork = try game.fork()
        let path = ["enter", "ready", "button", "pressed", "tick", "test", "reveal"]
        for level in [game, fork] {
            level.step()
            XCTAssertEqual(level.logicTrace.map(\.node), path + path)
            XCTAssertEqual(level.logicTrace.map(\.owner), ["alpha", "pad"].flatMap { Array(repeating: $0, count: path.count) })
            XCTAssertEqual(level.entities["lamp"]?.hidden, false)
            level.setView(.firstPerson, at: D3(0, 0, 4))
            XCTAssertFalse(level.interact())
            level.step()
            XCTAssertEqual(level.logic["pad"]?.locals["state"], .integer(0))
            XCTAssertEqual(level.entities["lamp"]?.hidden, true)
            XCTAssertEqual(level.logicTrace.suffix(5).map(\.node), ["exit", "clear", "tick", "test", "dark"])
        }
        XCTAssertEqual(try game.save(), try fork.save())
    }

    func testOneShotTimersBoundTickWorkAndResumeInAuthoredOrder() throws {
        let game = try room()
        try game.setLogic(LogicGraph(name: "Pulse", nodes: [
            LogicNode("tick", .tick, next: "A"),
            LogicNode("A", .wait, next: "B", value: .integer(2)),
            LogicNode("B", .wait, next: "light", value: .integer(1)),
            LogicNode("light", .action, action: TriggerAction(show: "lamp"))
        ]), on: "floor")
        game.step(ticks: 3)
        XCTAssertEqual(game.logic["floor"]?.timers, ["A": 2, "B": 1])
        XCTAssertEqual(game.entities["lamp"]?.hidden, true)
        game.step()
        XCTAssertEqual(game.entities["lamp"]?.hidden, false)
        XCTAssertEqual(game.logicTrace.suffix(3).map(\.node), ["light", "tick", "A"])
        game.step(ticks: 100)
        XCTAssertEqual(game.logicTrace.count, 128)
        XCTAssertLessThanOrEqual(try XCTUnwrap(game.logic["floor"]).timers.count, 2)
    }

    func testLegacyActionsAndCompetingSequencesUseOneDirector() throws {
        let game = try room()
        game.register(sound: try AudioClip(sampleRate: 48000, frames: Array(repeating: V2(0.1, 0.1), count: 4800)), as: "bell")
        for name in ["Opening", "Late"] {
            try game.setCutscene(Cutscene(duration: 5, cameras: [.init(tick: 0, position: .zero)]), named: name)
        }
        try game.setTrigger(TriggerBinding(enter: TriggerAction(hide: "lamp", cutscene: "Opening")), on: "pad")
        try game.setLogic(LogicGraph(name: "Bell", nodes: [
            LogicNode("on", .enter, next: "show"),
            LogicNode("show", .action, action: TriggerAction(show: "lamp", sound: "bell", cutscene: "Late"))
        ]), on: "pad")
        game.step()
        XCTAssertEqual(game.cutsceneStatus?.name, "Opening")
        XCTAssertEqual(game.entities["lamp"]?.hidden, false)
        XCTAssertEqual(game.soundEvents.count, 1)
        XCTAssertTrue(try XCTUnwrap(game.logicTrace.last).result.contains("busy"))
        XCTAssertThrowsError(try game.setCutscene(nil, named: "Late"))
    }

    func testConcurrentDeadlinesPrecedeCrossingsAndNewInput() throws {
        let game = try room()
        let graph = LogicGraph(name: "Timers", locals: ["winner": .text("")], nodes: [
            LogicNode("cross", .enter, next: "z"),
            LogicNode("press", .interact, next: "a"),
            LogicNode("z", .wait, next: "first", value: .integer(2)),
            LogicNode("a", .wait, next: "second", value: .integer(2)),
            LogicNode("first", .set, variable: "winner", value: .text("z")),
            LogicNode("second", .set, variable: "winner", value: .text("a")),
            LogicNode("leave", .exit, next: "third"),
            LogicNode("third", .set, variable: "winner", value: .text("exit"))
        ])
        try game.setLogic(graph, on: "pad")
        XCTAssertTrue(game.interact())
        game.step(ticks: 2)
        XCTAssertEqual(game.logic["pad"]?.timers, ["z": 1, "a": 1])
        XCTAssertTrue(game.interact())
        game.setView(.firstPerson, at: D3(0, 0, 4))
        game.step()
        let visits = game.logicTrace.filter { $0.tick == 3 }
        XCTAssertEqual(visits.map(\.node), ["first", "second", "leave", "third", "press", "a"])
        XCTAssertEqual(visits.map(\.origin), ["z", "a", "leave", "leave", "press", "press"])
        XCTAssertEqual(game.logic["pad"]?.locals["winner"], .text("exit"))
        XCTAssertEqual(game.logic["pad"]?.timers, ["a": 2])
    }

    func testExecutionCapsRejectOversizedDefinitionsBeforeReplacing() throws {
        let game = try room()
        try game.setLogic(lock, on: "pad")
        func chain(_ count: Int, waits: Int) -> LogicGraph {
            var nodes = [LogicNode("tick", .tick, next: "1")]
            for i in 1..<count {
                let next = i + 1 == count ? nil : String(i + 1)
                if i <= waits { nodes.append(LogicNode(String(i), .wait, next: next, value: .integer(1))) }
                else { nodes.append(LogicNode(String(i), .set, next: next, variable: "hit", value: .flag(true))) }
            }
            return LogicGraph(name: "Budget", locals: ["hit": .flag(false)], nodes: nodes)
        }
        XCTAssertThrowsError(try game.setLogic(chain(LogicGraph.maximumNodes + 1, waits: 0), on: "pad"))
        XCTAssertThrowsError(try game.setLogic(chain(16, waits: LogicGraph.maximumTimers + 1), on: "pad"))
        XCTAssertEqual(game.logic["pad"]?.graph, lock)
        try game.setLogic(chain(LogicGraph.maximumNodes, waits: 0), on: "pad")
        game.step()
        XCTAssertEqual(game.logicTrace.count, LogicGraph.maximumNodes)
        XCTAssertEqual(game.logic["pad"]?.locals["hit"], .flag(true))
    }

    func testRejectedCandidatesAndBadSaveKeepPriorState() throws {
        let game = try room()
        try game.setLogic(lock, on: "pad")
        XCTAssertTrue(game.interact())
        game.step()
        let saved = try game.save()
        func reject(_ edit: (inout LogicGraph) -> Void) {
            var invalid = lock
            edit(&invalid)
            XCTAssertThrowsError(try game.setLogic(invalid, on: "pad"))
        }
        reject { $0.nodes[0].next = "missing" }
        reject { $0.nodes[0].next = "press" }
        reject { $0.nodes[0].otherwise = "open" }
        reject { $0.nodes[0].id = "open" }
        reject { $0.nodes[4].next = "match" }
        reject { $0.nodes[0].next = "done" }
        reject { $0.nodes[1].value = .integer(0) }
        reject { $0.nodes[1].comparison = .less }
        reject { $0.nodes[3].variable = "code" }
        reject { $0.nodes[3].value = .text("both") }
        reject { $0.parameters["window"] = .integer(0) }
        reject { $0.nodes[6].action?.slide?.target = "lamp" }
        reject { $0.nodes[6].action?.show = "missing" }
        reject { $0.nodes[6].action?.cutscene = "missing" }
        reject { $0.nodes[6].action?.sound = "missing" }
        XCTAssertThrowsError(try game.setLogic(lock, on: "floor"))
        XCTAssertFalse(game.remove("door"))
        XCTAssertFalse(game.remove("lamp"))
        var sensor = try XCTUnwrap(game.entities["pad"])
        sensor.body = nil
        XCTAssertThrowsError(try game.upsert(sensor))
        XCTAssertEqual(try game.save(), saved)
        var snapshot = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        var entries = try XCTUnwrap(snapshot["logic"] as? [String: [String: Any]])
        entries["pad"]?["timers"] = ["deadline": 7]
        snapshot["logic"] = entries
        XCTAssertThrowsError(try game.load(JSONSerialization.data(withJSONObject: snapshot)))
        XCTAssertEqual(try game.save(), saved)
    }

    func testLegacyLoadAndCloneRemapOnlyReferencesInTheSubtree() throws {
        let game = try room()
        try game.upsert(Entity(id: "marker", position: .zero, parent: "pad", hidden: true))
        let old = try game.save()
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: old) as? [String: Any])
        XCTAssertNil(document["logic"])
        var graph = lock
        graph.nodes[6].action?.show = "marker"
        try game.setLogic(graph, on: "pad")
        try game.clone("pad", as: "second", offset: D3(4, 0, 0))
        let cloned = try XCTUnwrap(game.logic["second"]?.graph.nodes[6].action)
        XCTAssertEqual(cloned.show, "second/marker")
        XCTAssertEqual(cloned.slide?.target, "door")
        XCTAssertTrue(game.remove("pad"))
        XCTAssertFalse(game.remove("second/marker"))
        try game.load(old)
        XCTAssertTrue(game.logic.isEmpty)
        XCTAssertEqual(try game.save(), old)
    }
}
