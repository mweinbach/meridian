import XCTest
@testable import Meridian

/// Every correction to the solver can be left out, and with all of them
/// left out a scene is solved to the bytes it gave before any of them.
final class PhysicsChangesTests: XCTestCase {
    /// Checksums after 120 ticks: as each scene was before the corrections,
    /// and as it is with them. Only `carried` touches a stack of boxes.
    static let pinned: [(scene: PhysicsBenchmark, before: String, now: String)] = [
        (.stack, "e36f61f9d8f06b54", "9b7fe24d997c489b"),
        (.bridge, "1efbdd701c663bdf", "2e5bc6fae9ed5991"),
        (.pile, "118b2b9824c281f1", "c876d468ca79fbfa"),
        (.shapes, "cba83c2e693aa8f", "aba3161d4ffe3e2c"),
        (.cart, "112c02fed30a54e7", "2ee93e99dd290552"),
        (.ragdolls, "4161b94bcbd5dc69", "5fdbcf6cbb92eedc")
    ]

    func testWithEveryCorrectionLeftOutEachSceneIsSolvedAsItWasBefore() throws {
        try skipUnlessRecordedHere()
        for (scene, before, _) in Self.pinned {
            let result = try scene.run(ticks: 120, timed: false, without: Set(PhysicsChange.allCases))
            XCTAssertEqual(result.checksum, before, scene.rawValue)
        }
    }

    func testWithTheCorrectionsEachSceneIsPinnedAgain() throws {
        try skipUnlessRecordedHere()
        for (scene, _, now) in Self.pinned {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false).checksum, now, scene.rawValue)
        }
    }

    /// The corrections made after `stacked` (`487199f` + `t3/hull-stack-settling`).
    static let afterStacked: Set<PhysicsChange> = [.paired, .islandTOI]

    /// The corrections made after `downslope` (commit `487199f`).
    static let afterDownslope: Set<PhysicsChange> = [.stacked, .paired, .islandTOI]

    /// The corrections made after `rolled`.
    static let afterRolled: Set<PhysicsChange> = [.downslope, .stacked, .paired, .islandTOI]

    /// The corrections made after `slack`.
    static let afterSlack: Set<PhysicsChange> = [.rolled, .downslope, .stacked, .paired, .islandTOI]

    /// The corrections made after `carried`.
    static let afterCarried: Set<PhysicsChange> = [.slack, .rolled, .downslope, .stacked, .paired, .islandTOI]

    /// The corrections made after `shared` and `meshCorners`.
    static let afterShared: Set<PhysicsChange> = [.carried, .slack, .rolled, .downslope, .stacked, .paired, .islandTOI]

    /// The corrections made after `wedged`.
    static let afterWedged: Set<PhysicsChange> = [.shared, .meshCorners, .carried, .slack, .rolled, .downslope, .stacked, .paired, .islandTOI]

    /// The corrections made after `held`.
    static let afterHeld: Set<PhysicsChange> = [.claimed, .corners, .wedged, .shared, .meshCorners, .carried, .slack, .rolled, .downslope, .stacked, .paired, .islandTOI]

    /// Without `held` and those after it, the bytes `rollingLoad` gave
    /// alone; with `rollingLoad` left out, leaving `held` out as well
    /// changes nothing.
    func testHeldMovesOnlyWhatRollingLoadGave() throws {
        try skipUnlessRecordedHere()
        for (scene, alone) in [(PhysicsBenchmark.pile, "f0e544aa1be6e323"), (.shapes, "45c32a890d64e1ec"), (.ragdolls, "cc0d0eae02a7a017")] {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: Self.afterHeld.union([.held])).checksum, alone, scene.rawValue)
        }
        for scene in [PhysicsBenchmark.pile, .loaded] {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: [.springs, .rollingLoad]).checksum,
                           try scene.run(ticks: 120, timed: false, without: [.springs, .rollingLoad, .held]).checksum, scene.rawValue)
        }
    }

    /// Without the corrections made after `held`, the bytes every scene had
    /// with it.
    func testTheCorrectionsAfterHeldLeftOutGiveItsBytes() throws {
        try skipUnlessRecordedHere()
        let held: [(PhysicsBenchmark, String)] = [(.bridge, "59c5b1e2bac9d4b1"), (.pile, "70c4ede5845cdbf2"), (.shapes, "86cab516c56047f0"),
                                                  (.cart, "2ee93e99dd290552"), (.ragdolls, "cc0d0eae02a7a017")]
        for (scene, bytes) in held {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: Self.afterHeld).checksum, bytes, scene.rawValue)
        }
    }

    /// Without `shared`, `meshCorners` and `carried`, the bytes every scene had
    /// with the first thirteen corrections.
    func testTheCorrectionsAfterWedgedLeftOutGiveItsBytes() throws {
        try skipUnlessRecordedHere()
        let wedged: [(PhysicsBenchmark, String)] = [(.bridge, "58bef4f9ab9098f"), (.pile, "51444b0f86fd2884"), (.shapes, "5230e244e7566f50"),
                                                    (.cart, "2ee93e99dd290552"), (.ragdolls, "d15e248a097b314b")]
        for (scene, bytes) in wedged {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: Self.afterWedged).checksum, bytes, scene.rawValue)
        }
    }

    /// Without `carried` and `slack`, the bytes every scene had with the first
    /// fifteen corrections (`shared` and `meshCorners`).
    func testTheCorrectionsAfterSharedLeftOutGiveItsBytes() throws {
        try skipUnlessRecordedHere()
        let shared: [(PhysicsBenchmark, String)] = [(.stack, "e36f61f9d8f06b54"), (.bridge, "96ee45cf0ae54e01"),
                                                    (.pile, "c0cae5d753613ecd"), (.shapes, "87f675088fc9fb43"),
                                                    (.cart, "2ee93e99dd290552"), (.ragdolls, "f623ae04071576df")]
        for (scene, bytes) in shared {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: Self.afterShared).checksum, bytes, scene.rawValue)
        }
    }

    /// Without `slack`, `rolled`, `downslope`, `stacked` and `paired`, the bytes
    /// every scene had with the first sixteen corrections (`carried`). None of
    /// these six benchmarks diverges at 120 ticks under `slack`, `rolled` or
    /// `downslope`, so `afterCarried`, `afterSlack`, `afterRolled` and
    /// `afterDownslope` (commit `487199f`) all match them.
    static let carriedBytes: [(PhysicsBenchmark, String)] = [(.stack, "9b7fe24d997c489b"), (.bridge, "8acd199983c68eac"),
                                                             (.pile, "e94fc52cf7f549b2"), (.shapes, "9b5c483b0d7982db"),
                                                             (.cart, "2ee93e99dd290552"), (.ragdolls, "ce3eec5b84835cd5")]

    /// Without `paired`, the bytes every scene had with the first twenty
    /// corrections (`rolled`, `downslope` and `stacked`).
    func testTheCorrectionsAfterStackedLeftOutGiveItsBytes() throws {
        try skipUnlessRecordedHere()
        let stacked: [(PhysicsBenchmark, String)] = [(.stack, "9b7fe24d997c489b"), (.bridge, "8acd199983c68eac"),
                                                     (.pile, "986e30aafc957488"), (.shapes, "956f2db5d541b7c"),
                                                     (.cart, "2ee93e99dd290552"), (.ragdolls, "ce3eec5b84835cd5")]
        for (scene, bytes) in stacked {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: Self.afterStacked).checksum, bytes, scene.rawValue)
        }
    }

    /// Without `stacked` and `paired`, the bytes every scene had with the first
    /// nineteen corrections (`rolled` and `downslope`, commit `487199f`).
    func testTheCorrectionsAfterDownslopeLeftOutGiveItsBytes() throws {
        try skipUnlessRecordedHere()
        for (scene, bytes) in Self.carriedBytes {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: Self.afterDownslope).checksum, bytes, scene.rawValue)
        }
    }

    /// Without `downslope`, `stacked` and `paired`, the bytes every scene had
    /// with the first eighteen corrections (`rolled`).
    func testTheCorrectionsAfterRolledLeftOutGiveItsBytes() throws {
        try skipUnlessRecordedHere()
        for (scene, bytes) in Self.carriedBytes {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: Self.afterRolled).checksum, bytes, scene.rawValue)
        }
    }

    /// Without `rolled`, `downslope`, `stacked` and `paired`, the bytes every
    /// scene had with the first seventeen corrections (`carried` and `slack`).
    func testTheCorrectionsAfterSlackLeftOutGiveItsBytes() throws {
        try skipUnlessRecordedHere()
        for (scene, bytes) in Self.carriedBytes {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: Self.afterSlack).checksum, bytes, scene.rawValue)
        }
    }

    func testTheCorrectionsAfterCarriedLeftOutGiveItsBytes() throws {
        try skipUnlessRecordedHere()
        for (scene, bytes) in Self.carriedBytes {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: Self.afterCarried).checksum, bytes, scene.rawValue)
        }
    }

    /// Which correction moves which scene: friction against spin moves
    /// whatever holds a ball, the answer of the locks whatever has a stop, a
    /// motor or joint friction, and only `carried` moves a stack of boxes (its
    /// landing contacts keep their load when closing past `slop / duration`,
    /// still settling at tick 38).
    func testEachCorrectionMovesOnlyTheScenesItTouches() throws {
        try skipUnlessRecordedHere()
        func moved(_ scene: PhysicsBenchmark, by change: PhysicsChange, ticks: Int = 60) throws -> Bool {
            try scene.run(ticks: ticks, timed: false).checksum != scene.run(ticks: ticks, timed: false, without: [change]).checksum
        }
        for change in PhysicsChange.allCases where change != .carried { XCTAssertFalse(try moved(.stack, by: change), change.rawValue) }
        XCTAssertTrue(try moved(.stack, by: .carried), "landing contacts in the stack keep their warm-start load sooner")
        XCTAssertTrue(try moved(.cart, by: .spin), "the wheels are balls")
        XCTAssertTrue(try moved(.cart, by: .stops), "the axles have motors and steering stops")
        XCTAssertFalse(try moved(.cart, by: .depths))
        XCTAssertFalse(try moved(.cart, by: .squeezed))
        XCTAssertFalse(try moved(.cart, by: .drives), "a wheel on its axle turns about its own centre")
        XCTAssertFalse(try moved(.cart, by: .parted), "a wheel is a ball, and a ball has one point")
        XCTAssertTrue(try moved(.shapes, by: .parted), "capsules and cylinders lie over the edges of boxes")
        XCTAssertTrue(try moved(.cart, by: .springs), "the axles are sprung and the wheels driven")
        XCTAssertTrue(try moved(.mill, by: .springs), "a motor pushes each blade at its post")
        XCTAssertFalse(try moved(.ragdolls, by: .springs), "nothing pushes a limp figure")
        XCTAssertFalse(try moved(.bridge, by: .springs))
        XCTAssertTrue(try moved(.cart, by: .rollingLoad), "the wheels are balls and bear the cart")
        XCTAssertTrue(try moved(.loaded, by: .rollingLoad))
        XCTAssertFalse(try moved(.bridge, by: .rollingLoad), "nothing in it is round")
        XCTAssertFalse(try moved(.sprung, by: .rollingLoad))
        XCTAssertTrue(try moved(.shapes, by: .held), "balls, capsules and drums come to rest on one another and the walls")
        XCTAssertFalse(try moved(.loaded, by: .held), "everything on the mat is rolling or under a board on the flat")
        XCTAssertFalse(try moved(.cart, by: .held))
        XCTAssertTrue(try moved(.landscape, by: .claimed), "bodies roll over the gentle ridges of the dish")
        XCTAssertFalse(try moved(.scatter, by: .claimed), "a flat sheet has no ridge and no peak")
        // With `paired`, crates keep their multi-point plank patches through tick 60
        // (without `paired`, a transient single-point corner moves `bridge` by tick 60);
        // `corners` still moves `bridge` by tick 120 once the deck sways onto corners.
        XCTAssertTrue(try moved(.bridge, by: .corners, ticks: 120), "planks touch at their corners")
        XCTAssertTrue(try moved(.pile, by: .corners), "boxes and gems tumble onto their corners")
        XCTAssertFalse(try moved(.cart, by: .corners), "a wheel is a ball")
        XCTAssertFalse(try moved(.field, by: .corners))
        XCTAssertFalse(try moved(.pile, by: .wedged), "a rule of sleep moves nothing awake")
        XCTAssertFalse(try moved(.cart, by: .slack), "live springs with nil maxForce stay active")
        XCTAssertFalse(try moved(.sprung, by: .slack), "live springs at zero error stay active")
        XCTAssertFalse(try moved(.ragdolls, by: .slack), "benchmark ragdolls have no drive")
        XCTAssertFalse(try moved(.cart, by: .rolled), "a rule of sleep moves nothing awake")
        XCTAssertFalse(try moved(.pile, by: .rolled), "a rule of sleep moves nothing awake")
        XCTAssertFalse(try moved(.cart, by: .downslope), "a rule of sleep moves nothing awake")
        XCTAssertFalse(try moved(.pile, by: .downslope), "a rule of sleep moves nothing awake")
        XCTAssertTrue(try moved(.shapes, by: .stacked), "hulls and cylinders produce clipped flat face patches")
        XCTAssertTrue(try moved(.pile, by: .stacked), "box-box flat face patches keep their prior reference face")
        XCTAssertFalse(try moved(.ragdolls, by: .stacked), "no box-box flat face flips within the first 60 ticks")
        XCTAssertFalse(try moved(.bridge, by: .stacked), "bridge crate-plank contacts stay below three corners")
        XCTAssertTrue(try moved(.ragdolls, by: .paired), "limbs lie on rigid stops and meet box-on-box")
        XCTAssertTrue(try moved(.bridge, by: .paired), "crates meet hinged box planks")
        XCTAssertFalse(try moved(.cart, by: .paired), "the wheels are balls")
        XCTAssertFalse(try moved(.sprung, by: .paired), "obstacles are static, not dynamic-dynamic")
        XCTAssertFalse(try moved(.mill, by: .paired), "posts are static")
        XCTAssertFalse(try moved(.piles, by: .paired), "separate walls do not transiently part")
        XCTAssertFalse(try moved(.field, by: .paired))
    }

    func testTheSwitchesNameEveryCorrection() {
        XCTAssertEqual(PhysicsChanges(), PhysicsChanges(without: []))
        for change in PhysicsChange.allCases {
            XCTAssertNotEqual(PhysicsChanges(without: [change]), PhysicsChanges(), change.rawValue)
        }
        XCTAssertEqual(PhysicsChange.allCases.map(\.rawValue), ["drives", "depths", "spin", "squeezed", "stops", "stalls", "parted", "springs", "rollingLoad", "held",
                                                                    "claimed", "corners", "wedged", "shared", "meshCorners", "carried", "slack", "rolled", "downslope", "stacked", "paired", "islandTOI"])
    }

    /// A measurement that leaves corrections out goes on leaving them out in
    /// a copy of the game and after a load, so that both replay it exactly.
    func testAForkAndALoadKeepTheSwitchesOfTheGameTheyCameFrom() throws {
        let (game, _) = try PhysicsBenchmark.cart.build()
        game.physicsWorld.changes = PhysicsChanges(without: [.spin, .stops])
        game.step(ticks: 20)
        let fork = try game.fork(), saved = try game.save()
        let loaded = Game(terrain: false)
        loaded.physicsWorld.changes = game.physicsWorld.changes
        try loaded.load(saved)
        XCTAssertEqual(fork.physicsWorld.changes, game.physicsWorld.changes)
        XCTAssertEqual(loaded.physicsWorld.changes, game.physicsWorld.changes)
        for copy in [game, fork, loaded] { copy.step(ticks: 40) }
        XCTAssertEqual(try fork.save(), try game.save())
        XCTAssertEqual(try loaded.save(), try game.save())
        // And a game with all of them replays across both as well.
        let (plain, _) = try PhysicsBenchmark.cart.build()
        plain.step(ticks: 20)
        let twin = try plain.fork()
        plain.step(ticks: 40); twin.step(ticks: 40)
        XCTAssertEqual(try twin.save(), try plain.save())
        XCTAssertNotEqual(try plain.save(), try game.save())
    }
}
