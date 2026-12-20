import XCTest
@testable import Meridian

/// A ragdoll whose limbs are boxes, as every ragdoll was before capsule
/// limbs existed, is built, saved, loaded and simulated to the same bytes.
/// The digests were taken from the commit this work started from, where a
/// description that asked for a capsule was fitted as a box. The solver has
/// been corrected since: a head, which is a ball, no longer spins in place
/// for ever, and the locks of a joint answer its stops and its friction at
/// once. With those corrections left out the fall is the one saved then, and
/// with them it is pinned again.
final class RagdollGoldenTests: XCTestCase {
    /// The humanoid preset with every limb a box, which is what it built then.
    /// `asBefore` leaves out the corrections the solver has had since.
    static func boxed(asBefore: Bool = false) throws -> Game {
        let game = Game(terrain: false)
        if asBefore { game.physicsWorld.changes = PhysicsChanges(without: Set(PhysicsChange.allCases)) }
        try game.register(SceneAsset(kind: "model", path: "Courier.gltf"), as: "courier", assetRoot: RagdollTests.models)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(40, 1, 40), solid: true))
        try game.upsert(Entity(id: "hero", mesh: "courier", position: .zero, animation: "Wave"))
        var description = try XCTUnwrap(game.model("courier")).humanoidRagdoll()
        for n in description.bones.indices where description.bones[n].shape != .sphere { description.bones[n].shape = .box }
        try game.buildRagdoll("hero", description)
        return game
    }

    /// Struck by the ball of `RagdollTests.knockdown`, limp enough to fall.
    private func strike(_ game: Game) throws {
        game.step(ticks: 20)
        try game.upsert(Entity(id: "ball", mesh: "sphere", position: D3(0, 1.25, 1.2), scale: V3(repeating: 0.3),
                               velocity: D3(0, 0, -9), body: Body(mass: 12, restitution: 0, shape: .sphere)))
        try game.updateRagdoll("hero") { $0.weight = 1; $0.power = 0.25 }
    }

    private func fall(asBefore: Bool, without: Set<PhysicsChange> = []) throws -> [UInt64] {
        let game = try Self.boxed(asBefore: asBefore)
        if !asBefore { game.physicsWorld.changes = PhysicsChanges(without: without) }
        var digests = [DistanceJointGoldenTests.digest(try game.save())]
        try strike(game)
        for tick in 1...180 {
            game.step()
            if tick % 60 == 0 { digests.append(DistanceJointGoldenTests.digest(try game.save())) }
        }
        return digests
    }

    func testBoxLimbsBuildAndFallAsTheyDidBeforeCapsules() throws {
        try skipUnlessRecordedHere()
        XCTAssertEqual(try fall(asBefore: true), Self.golden)
    }

    func testBoxLimbsFallAsPinnedWithTheCorrectionsSince() throws {
        try skipUnlessRecordedHere()
        XCTAssertEqual(try fall(asBefore: false), Self.corrected)
    }

    /// The figure is held up by springs with a quarter of its strength, so
    /// `springs` changes how it falls; its head and the ball that strikes it
    /// are round, so `rollingLoad` does; and its box limbs land on their
    /// corners, so `corners` does. Left out one after the other, the fall is
    /// the one pinned before each.
    func testBoxLimbsFallAsPinnedBeforeEachLaterCorrection() throws {
        try skipUnlessRecordedHere()
        let later: Set<PhysicsChange> = [.claimed, .corners, .wedged, .shared, .meshCorners, .carried, .slack, .rolled, .downslope, .stacked, .paired, .islandTOI]
        XCTAssertEqual(try fall(asBefore: false, without: [.paired]), Self.beforePaired)
        XCTAssertEqual(try fall(asBefore: false, without: [.stacked, .paired]), Self.beforePaired)
        XCTAssertEqual(try fall(asBefore: false, without: [.downslope, .stacked, .paired]), Self.beforePaired)
        XCTAssertEqual(try fall(asBefore: false, without: [.rolled, .downslope, .stacked, .paired]), Self.beforePaired)
        XCTAssertEqual(try fall(asBefore: false, without: [.slack, .rolled, .downslope, .stacked, .paired]), Self.beforePaired)
        XCTAssertEqual(try fall(asBefore: false, without: [.carried, .slack, .rolled, .downslope, .stacked, .paired]), Self.beforePaired)
        XCTAssertEqual(try fall(asBefore: false, without: [.shared, .meshCorners, .carried, .slack, .rolled, .downslope, .stacked, .paired]), Self.beforeShared)
        XCTAssertEqual(try fall(asBefore: false, without: later), Self.beforeCorners)
        XCTAssertEqual(try fall(asBefore: false, without: later.union([.rollingLoad])), Self.beforeRollingLoad)
        XCTAssertEqual(try fall(asBefore: false, without: later.union([.springs, .rollingLoad])), Self.beforeSprings)
    }

    /// The bytes a build before capsules saved mid-fall are the bytes saved
    /// here, so loading them is loading an old scene: it keeps its boxes and,
    /// solved as it was then, goes on to the same end.
    func testASceneSavedBeforeCapsulesLoadsWithItsBoxesAndContinuesTheSame() throws {
        try skipUnlessRecordedHere()
        let game = try Self.boxed(asBefore: true)
        try strike(game)
        game.step(ticks: 60)
        let saved = try game.save()
        XCTAssertEqual(DistanceJointGoldenTests.digest(saved), Self.golden[1])
        let copy = Game(terrain: false)
        copy.physicsWorld.changes = PhysicsChanges(without: Set(PhysicsChange.allCases))
        try copy.load(saved, assetRoot: RagdollTests.models)
        XCTAssertEqual(try copy.save(), saved, "saves back byte for byte")
        for bone in try XCTUnwrap(copy.ragdolls["hero"]).bones where bone.joint != "mixamorig:Head" {
            XCTAssertNil(copy.entities[bone.body]?.body?.shape, "\(bone.joint) keeps the box it was saved with")
        }
        copy.step(ticks: 120)
        XCTAssertEqual(DistanceJointGoldenTests.digest(try copy.save()), Self.golden[3])
    }

    static let golden: [UInt64] = [10124121200173400806, 14696608195050105922, 4143416678503908514, 4291040886103287914]
    /// With every correction in force. The scene as built is the same.
    static let corrected: [UInt64] = [10124121200173400806, 4273004016943776026, 12109263817810658734, 15288268948775265363]
    /// With every correction before `paired`.
    static let beforePaired: [UInt64] = [10124121200173400806, 14622104459662657003, 7870448019303892180, 10492618455748059373]
    /// With every correction before `shared` and `meshCorners`.
    static let beforeShared: [UInt64] = [10124121200173400806, 439912154788399970, 9230951276952587388, 17273591732319163652]
    /// With every correction before `claimed`, `corners` and `wedged`.
    static let beforeCorners: [UInt64] = [10124121200173400806, 2400883804350618708, 2700077071815174037, 17496255580340072370]
    /// And without `rollingLoad` as well, and without that and `springs`.
    static let beforeRollingLoad: [UInt64] = [10124121200173400806, 1486876772893005193, 4182176769833173187, 13725121260796219429]
    static let beforeSprings: [UInt64] = [10124121200173400806, 6990608479186875319, 3414892722242676983, 2076700147267942378]
}
