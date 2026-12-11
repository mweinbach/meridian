import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class MaterialBindingTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
        try call(#"{"op":"createProject","path":"Works","remember":false}"#)
        try call(#"{"op":"physicalMaterial","name":"Cast","base":"metal","density":8000,"lossFactor":0.011,"youngModulus":170000000000}"#)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult private func call(_ command: String, ok: Bool = true,
                                        file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(command.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(768), as: UTF8.self), file: file, line: line)
        let body = try JSONDecoder().decode(JSON.self, from: response.response)
        return try body.at(ok ? "/result" : "/error") ?? .null
    }

    func testWholePBRSetCarriesMechanicsAndReloadingResolvesMass() throws {
        try call(#"{"op":"generateMaterial","name":"Rust","pattern":"paintedSteel","size":64,"physicalMaterial":"Cast"}"#)
        let entity = try call(#"{"op":"put","name":"Casing","material":"Rust","body":"dynamic","solidFraction":0.5,"scale":[1,0.1,1],"wallThickness":0.01}"#)
        XCTAssertEqual(try XCTUnwrap(entity.at("/body/mass")?.number), (0.1 - 0.98 * 0.08 * 0.98) * 4000, accuracy: 1e-5)
        try call(#"{"op":"physicalMaterial","name":"Cast","density":4000,"friction":0.8}"#)
        try call(#"{"op":"physicalMaterial","name":"Cast","remove":true}"#, ok: false)
        let before = try XCTUnwrap(session.game.entities["Casing"])
        XCTAssertEqual(session.game.physicalMaterialName(of: before), "Cast")
        let graph = try call(#"{"op":"sceneGraph","material":"Cast","component":"dynamicBody"}"#)
        XCTAssertEqual(try graph.at("/matchedCount"), .integer(1))
        XCTAssertEqual(try graph.at("/nodes/0/physicalMaterial"), .string("Cast"))
        XCTAssertEqual(try graph.at("/nodes/0/dynamicOwner"), .string("Casing"))
        XCTAssertEqual(before.body?.friction, 0.8)
        try call(#"{"op":"save"}"#)
        let fresh = try AgentSession(workspace: root, project: "Works")
        XCTAssertEqual(fresh.game.entities["Casing"], before)
        XCTAssertEqual(fresh.game.meridianAssets["Rust/color"]?.physicalMaterial, "Cast")
        try call(#"{"op":"put","name":"Casing","physicalMaterial":"wood"}"#)
        let wood = try XCTUnwrap(session.game.entities["Casing"])
        XCTAssertLessThan(try XCTUnwrap(wood.body?.mass), try XCTUnwrap(before.body?.mass))
        try call(#"{"op":"put","name":"Casing","physicalMaterial":null}"#)
        XCTAssertEqual(session.game.entities["Casing"], before)
        let state = try session.game.save()
        try call(#"{"op":"put","name":"Casing","mass":2,"solidFraction":1}"#, ok: false)
        try call(#"{"op":"put","name":"Casing","friction":0.32}"#, ok: false)
        try call(#"{"op":"physicalMaterial","name":"Cast","density":0.0001}"#, ok: false)
        try call(#"{"op":"physicalMaterial","name":"Cast","youngModulus":-3}"#, ok: false)
        try call(#"{"op":"physics","airPressure":30000,"footwear":"Missing"}"#, ok: false)
        XCTAssertEqual(try session.game.save(), state)
    }

    func testInvalidMaterialReplacementPreservesAllMapsAndLoadedBodies() throws {
        try call(#"{"op":"generateMaterial","name":"Panel","pattern":"paintedSteel","physicalMaterial":"Cast","size":64,"heightMap":true}"#)
        try call(#"{"op":"put","name":"Fastener","material":"Panel","body":"dynamic","solidFraction":1,"scale":[0.01,0.01,0.01]}"#)
        try call(#"{"op":"physicalMaterial","name":"Foam","base":"rubber","density":20}"#)
        let before = try session.game.save()
        let file = try XCTUnwrap(session.game.meridianAssets["Panel/color"]?.path)
        let folder = root.appendingPathComponent("Works/" + file).deletingLastPathComponent()
        func onDisk() throws -> [Data] {
            try ["material.json", "color.png", "normal.png", "orm.png", "height.png"].map {
                try Data(contentsOf: folder.appendingPathComponent($0))
            }
        }
        let files = try onDisk()
        try call(#"{"op":"generateMaterial","name":"Panel","pattern":"paintedSteel","seed":7,"physicalMaterial":"Foam","size":64,"overwrite":true}"#, ok: false)
        try call(#"{"op":"generateMaterial","name":"Panel","pattern":"paintedSteel","seed":7,"physicalMaterial":null,"size":64,"overwrite":true}"#, ok: false)
        XCTAssertEqual(try onDisk(), files)
        XCTAssertEqual(try session.game.save(), before)
    }

    func testMaterialMergedFirstRecomputesMass() throws { try merge("metal", then: "placement") }
    func testScaleMergedFirstRecomputesMass() throws { try merge("placement", then: "metal") }

    private func merge(_ first: String, then second: String) throws {
        try call(#"{"op":"put","name":"Load","body":"dynamic","physicalMaterial":"Cast","solidFraction":0.2}"#)
        try call(#"{"op":"save"}"#)
        try call(#"{"op":"planWork","tasks":[{"task":"metal","title":"Dense alloy","scopes":["/physicalMaterials/Cast"]},{"task":"placement","title":"Position and resize","scopes":["/entities/Load"]}]}"#)
        try call(#"{"op":"claimWork","task":"metal","worker":"physics"}"#)
        try call(#"{"op":"claimWork","task":"placement","worker":"scene"}"#)
        try call(#"{"op":"stageWork","worker":"physics","task":"metal","revision":1,"submit":true,"commands":[{"op":"physicalMaterial","name":"Cast","density":8600,"restitution":0.21}]}"#)
        try call(#"{"op":"stageWork","worker":"scene","task":"placement","revision":1,"submit":true,"commands":[{"op":"put","name":"Load","position":[3,1,2],"scale":[1.5,1,1]}]}"#)
        for task in [first, second] { try call(#"{"op":"mergeWork","task":"\#(task)","revision":2}"#) }
        let load = try XCTUnwrap(session.game.entities["Load"])
        XCTAssertEqual(load.position, D3(3,1,2))
        XCTAssertEqual(load.body?.mass, 2580)
        XCTAssertEqual(load.body?.restitution, 0.21)
        XCTAssertEqual(try call(#"{"op":"projectOverview"}"#).at("/unsavedChanges"), .bool(false))
        let saved = try Data(contentsOf: root.appendingPathComponent("Works/Scenes/main.scene.json"))
        XCTAssertEqual(saved, try session.game.save())
    }

    func testRecordedAudioIsOptionalAndDiagnosticsMatchPhysicalCollision() throws {
        let report = try call(#"{"op":"physics","airTemperature":-10,"airPressure":79000,"surfaceTension":0.083,"gravity":0,"usesRecordedAudio":false,"footwear":"Cast"}"#)
        XCTAssertLessThan(try XCTUnwrap(report.at("/soundSpeed")?.number), 343)
        XCTAssertEqual(try report.at("/usesRecordedAudio"), .bool(false))
        try call(#"{"op":"put","name":"Bar","solid":true,"scale":[2,0.125,1],"physicalMaterial":"Cast"}"#)
        try call(#"{"op":"put","name":"Tool","mesh":"sphere","body":"dynamic","collider":"sphere","mass":0.8,"scale":[0.25,0.25,0.25],"position":[0,0.21,0],"velocity":[0,-2,0],"physicalMaterial":"wood"}"#)
        let result = try call(#"{"op":"acoustics","name":"Tool","ticks":1}"#)
        XCTAssertGreaterThan(try XCTUnwrap(result.at("/impacts/0/peakForce")?.number), 0)
        XCTAssertEqual(try result.at("/impacts/0/input/airPressure"), .integer(79000))
        XCTAssertEqual(try result.at("/impacts/0/input/surfaceTension"), .real(0.083))
        XCTAssertEqual(session.game.tick, 0)
        try call(#"{"op":"sound","path":"@renders/Impact.wav","seconds":0.5,"simulate":true}"#)
        let solo = try call(#"{"op":"sound","path":"@renders/Solo.wav","solo":"Tool","seconds":0.5,"simulate":true}"#)
        XCTAssertEqual(try solo.at("/levels/silent"), .bool(false))
        try call(#"{"op":"sound","path":"@renders/Missing.wav","solo":"Missing","seconds":0.5,"simulate":true}"#, ok: false)
        let view = try call(#"{"op":"acousticPath","from":[0,1,0],"to":[0,-1,0],"name":"Tool"}"#)
        XCTAssertEqual(try view.at("/barriers"), .integer(1))
        XCTAssertGreaterThan(try XCTUnwrap(view.at("/loss4000Hz")?.number), try XCTUnwrap(view.at("/loss250Hz")?.number))
        XCTAssertEqual(session.game.tick, 0)
        try call(#"{"op":"save"}"#)
        let fresh = try AgentSession(workspace: root, project: "Works")
        XCTAssertFalse(fresh.game.usesRecordedAudio)
        XCTAssertEqual(fresh.game.footwear, "Cast")
        XCTAssertTrue(fresh.game.meridianAssets.isEmpty)
        XCTAssertEqual(fresh.game.physics, session.game.physics)
    }

    func testWaterOnlyRendersWithoutPersistingAMixOrChangingPreviewTime() throws {
        try call(#"{"op":"environment","weather":{"rain":1,"wind":[4,0,1]},"ocean":{"height":0}}"#)
        let dry = try call(#"{"op":"sound","path":"@renders/dry.wav","seconds":0.08,"waterOnly":true,"simulate":true}"#)
        XCTAssertEqual(try dry.at("/levels/silent"), .bool(true))
        let normal = try call(#"{"op":"sound","path":"@renders/all.wav","seconds":0.08,"simulate":true}"#)
        XCTAssertEqual(try normal.at("/levels/silent"), .bool(false))
        try call(#"{"op":"environment","ocean":{"height":0.6}}"#)
        let saved = try session.game.save()
        let wave = try call(#"{"op":"sound","path":"@renders/swell.wav","waterOnly":true,"seconds":0.12,"simulate":true}"#)
        XCTAssertEqual(try wave.at("/levels/silent"), .bool(false))
        XCTAssertEqual(try wave.at("/levels/fullScaleSamples"), .integer(0))
        try call(#"{"op":"sound","path":"@renders/bad.wav","waterOnly":"true"}"#, ok: false)
        XCTAssertEqual(try session.game.save(), saved)
    }

    func testFluidContactReadsPressureThenAppliesWorldSpaceMomentum() throws {
        try call(#"{"op":"physics","gravity":10,"waterDensity":1000}"#)
        try call(#"{"op":"put","name":"Pool","basin":{"cellSize":0.1,"columns":30,"rows":14,"level":0.7}}"#)
        let dry = try call(#"{"op":"fluidContact","point":[0,2,0]}"#)
        XCTAssertEqual(dry, .null)
        let wet = try call(#"{"op":"fluidContact","point":[0,0.2,0]}"#)
        XCTAssertEqual(try XCTUnwrap(wet.at("/pressure")?.number), 5000, accuracy: 0.001)
        try call(#"{"op":"fluidImpulse","point":[0,0.2,0],"radius":0.4,"impulse":[4,-1,-2]}"#)
        let p = try XCTUnwrap(session.game.basinReport("Pool")?.momentum)
        XCTAssertEqual(p.x, 4, accuracy: 1e-5)
        XCTAssertEqual(p.y, -2, accuracy: 1e-5)
        try call(#"{"op":"fluidImpulse","point":[0,2,0],"radius":0.4,"impulse":[4,-1,-2]}"#, ok: false)
        XCTAssertEqual(session.game.basinReport("Pool")?.momentum, p)
    }

    func testMeshResponseCanBeProbedSavedOverriddenAndCleared() throws {
        try call(#"{"op":"shape","kind":"plane","segments":8,"name":"Sheet"}"#)
        try call(#"{"op":"put","name":"Sheet metal","mesh":"Sheet","physicalMaterial":"Cast","scale":[1,1,0.08],"wallThickness":0.01,"vibration":{}}"#)
        let probe = try call(#"{"op":"vibrationReport","name":"Sheet metal","point":[0.48,0,0],"direction":[0,1,0]}"#)
        XCTAssertEqual(try probe.at("/order"), .integer(4))
        let nodes = try call(#"{"op":"sceneGraph","component":"vibration"}"#)
        XCTAssertEqual(try nodes.at("/nodes/0/vibrationMesh"), .string("Sheet"))
        XCTAssertGreaterThan(try XCTUnwrap(probe.at("/frequenciesHz/0")?.number), 0)
        XCTAssertEqual(try XCTUnwrap(probe.at("/mass")?.number), 6.4, accuracy: 0.00001)
        try call(#"{"op":"put","name":"Sheet metal","vibration":{"shell":false}}"#, ok: false)
        XCTAssertEqual(try probe.at("/refinement/referenceOrder")?.number, 2)
        XCTAssertLessThan(try XCTUnwrap(probe.at("/refinement/relativeFrequencyChanges/0")?.number), 0)
        try call(#"{"op":"put","name":"Sheet metal","vibration":{"order":11}}"#, ok: false)
        try call(#"{"op":"save"}"#)
        let fresh = try AgentSession(workspace: root, project: "Works")
        XCTAssertEqual(fresh.game.vibrationReport("Sheet metal")?.frequenciesHz, session.game.vibrationReport("Sheet metal")?.frequenciesHz)
        try call(#"{"op":"put","name":"Sheet metal","vibration":null}"#)
        try call(#"{"op":"vibrationReport","name":"Sheet metal"}"#, ok: false)
    }

    func testGeometryRebakeCannotPublishAnInvalidSolid() throws {
        try call(#"{"op":"writeMesh","name":"Tetra","positions":[[0,0,0],[0.18,0,0],[0,0.2,0],[0,0,0.24]],"indices":[0,2,1,0,1,3,0,3,2,1,2,3]}"#)
        try call(#"{"op":"put","name":"Casting","mesh":"Tetra","physicalMaterial":"Cast","vibration":{"shell":false}}"#)
        let file = try XCTUnwrap(session.game.meridianAssets["Tetra"]?.path)
        let url = root.appendingPathComponent("Works/" + file)
        let bytes = try Data(contentsOf: url)
        let response = try XCTUnwrap(session.game.vibrationReport("Casting"))
        try call(#"{"op":"writeMesh","name":"Tetra","positions":[[0,0,0],[0.18,0,0],[0,0.2,0]],"indices":[0,2,1],"overwrite":true}"#, ok: false)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(session.game.vibrationReport("Casting")?.frequenciesHz, response.frequenciesHz)
    }

    func testWorldViscosityAndTankOverrideSharePhysicalUnits() throws {
        let world = try call(#"{"op":"physics","waterDensity":1000,"dynamicViscosity":0.5}"#)
        XCTAssertEqual(try XCTUnwrap(world.at("/kinematicViscosity")?.number), 0.0005, accuracy: 1e-10)
        try call(#"{"op":"put","name":"Bath","liquid":{"size":[1,1,1],"spacing":0.1,"density":500,"viscosity":0}}"#)
        let local = try call(#"{"op":"liquidReport","name":"Bath","ticks":1}"#)
        XCTAssertEqual(try XCTUnwrap(local.at("/kinematicViscosity")?.number), 0.001, accuracy: 1e-10)
        try call(#"{"op":"put","name":"Bath","liquid":{"dynamicViscosity":0}}"#)
        XCTAssertEqual(try call(#"{"op":"liquidReport","name":"Bath"}"#).at("/dynamicViscosity"), .integer(0))
        try call(#"{"op":"put","name":"Bath","liquid":{"dynamicViscosity":null}}"#)
        try call(#"{"op":"physics","dynamicViscosity":1001}"#, ok: false)
        let probe = try call(#"{"op":"fluidContact","point":[0,-0.25,0]}"#)
        XCTAssertEqual(try probe.at("/dynamicViscosity"), .real(0.5))
        try call(#"{"op":"physics","dynamicViscosity":null}"#)
        XCTAssertNil(session.game.physics.dynamicViscosity)
        XCTAssertEqual(session.game.tick, 0)
    }
}
