import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class ShoreEditTests: XCTestCase {
    private let wave = Ocean.Breaker(center:.zero, direction:V2(0,1), width:3.1, height:1.6,
                                     firstTick:0, duration:1.48, seed:804)

    private func stage(_ body: Body? = nil, x: Double = 0) throws -> Game {
        let game = Game(terrain:false)
        game.camera = Camera(position:D3(0,1,4))
        game.environment.ocean = Ocean(height:0, breakers:[wave])
        try game.upsert(Entity(id:"Wall",position:D3(x,0.28,0),scale:V3(1,3.2,0.235),body:body))
        return game
    }

    private func lee(_ game: Game) throws -> Double {
        try XCTUnwrap(game.oceanSample(x:0,z:0.45,includeContact:true)).elevation
    }

    private func check(_ game: Game, blocked: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        let fresh = try game.fork()
        let reference = try lee(fresh)
        if blocked { XCTAssertLessThan(reference,0.01,file:file,line:line) }
        else { XCTAssertGreaterThan(reference,0.5,file:file,line:line) }
        XCTAssertEqual(try lee(game),reference,accuracy:0.00001,file:file,line:line)
    }

    private func shot(_ id: String) -> Cutscene {
        Cutscene(duration:90,cameras:[CameraKey(tick:0,position:D3(0,1,4))],
                 actors:[id:[ActorKey(tick:0,position:D3(0,0.28,0),hidden:false),
                             ActorKey(tick:30,position:D3(0,5,0))]])
    }

    func testAddingAndRemovingAStagedAncestorRebuildsTheWaveShadow() throws {
        let game = try stage()
        try game.upsert(Entity(id:"Carrier",position:.zero,surface:.water))
        try game.reparent("Wall",to:"Carrier")
        try check(game,blocked:true)
        try game.setCutscene(shot("Carrier"),named:"Lift")
        try check(game,blocked:false)
        let cold = try game.fork()
        try check(cold,blocked:false)
        try cold.setCutscene(nil,named:"Lift")
        try check(cold,blocked:true)
    }

    func testRepeatedSeekAndStopRefreshTheContactChartAtTheSameWorldTick() throws {
        let game = try stage()
        try game.setCutscene(shot("Wall"),named:"Lift")
        try game.playCutscene("Lift")
        game.pauseCutscene()
        XCTAssertNotNil(game.scene().oceanContact)
        try game.seekCutscene(to:30)
        XCTAssertNil(try game.fork().scene().oceanContact)
        XCTAssertNil(game.scene().oceanContact)
        try game.seekCutscene(to:0)
        XCTAssertNotNil(game.scene().oceanContact)
        try game.seekCutscene(to:30)
        _ = game.scene()
        game.stopCutscene()
        XCTAssertNotNil(game.scene().oceanContact)
        XCTAssertEqual(game.tick,0)
    }

    func testDirectorCanRevealAnAuthoredHiddenPropForContact() throws {
        let game = try stage()
        game.setVisibility("Wall",hidden:true)
        try game.setCutscene(shot("Wall"),named:"Lift")
        try game.playCutscene("Lift")
        XCTAssertEqual(game.presentedEntity("Wall")?.hidden,false)
        XCTAssertNotNil(game.scene().oceanContact)
        XCTAssertEqual(game.oceanSample(x:0,z:-0.1175,includeContact:true)?.contact?.entity,"Wall")
    }

    func testTriggerBindingReclassifiesStationarySlideTargets() throws {
        let game = try stage(Body(kind:.kinematic))
        try game.upsert(Entity(id:"Trigger",position:D3(3,0,0),body:Body(kind:.trigger)))
        let slide = Slide(target:"Wall",to:D3(4,0,0),duration:15)
        try check(game,blocked:true)
        try game.setTrigger(TriggerBinding(enter:TriggerAction(slide:slide)),on:"Trigger")
        try check(game,blocked:false)
        let cold = try game.fork()
        try check(cold,blocked:false)
        try cold.setTrigger(nil,on:"Trigger")
        try check(cold,blocked:true)
    }

    func testManualSlideStartsStopsAndCompletesWithCorrectBathymetry() throws {
        let game = try stage(Body(kind:.kinematic))
        try check(game,blocked:true)
        try game.slide(Slide(target:"Wall",to:D3(4,0.28,0),duration:15))
        try check(game,blocked:false)
        let cold = try game.fork()
        try check(cold,blocked:false)
        cold.stopSlide("Wall")
        try check(cold,blocked:true)

        let arriving = try stage(Body(kind:.kinematic),x:4)
        try arriving.slide(Slide(target:"Wall",to:D3(0,0.28,0),duration:2))
        try check(arriving,blocked:false)
        arriving.step(ticks:2)
        XCTAssertTrue(arriving.slides.isEmpty)
        try check(arriving,blocked:true)
    }

    func testStartingAndStoppingANavigationRouteInvalidatesTheBed() throws {
        let game = try stage()
        try game.upsert(Entity(id:"Floor",position:D3(0,-0.22,0),scale:V3(12,1,12),solid:true,surface:.water))
        try check(game,blocked:true)
        try game.navigate("Wall",to:D3(3,0.28,0))
        try check(game,blocked:false)
        let cold = try game.fork()
        try check(cold,blocked:false)
        cold.stopNavigation("Wall")
        try check(cold,blocked:true)
    }

    func testImpulseUpdatesRunUpInAPausedFrame() throws {
        let game = try stage(Body(mass:1))
        game.environment.ocean = Ocean(height:0,windSpeed:8)
        let a = try XCTUnwrap(game.scene().oceanContact)
        try game.applyImpulse(D3(2,0,0),to:"Wall")
        let b = try XCTUnwrap(game.scene().oceanContact)
        let fresh = try XCTUnwrap(try game.fork().scene().oceanContact)
        XCTAssertFalse(a.levels[0].pixels == fresh.levels[0].pixels)
        XCTAssertTrue(b.levels[0].pixels == fresh.levels[0].pixels)
    }
    private func animatedWall() throws -> Game {
        let game = try stage()
        let cube = Mesh.cube()
        var positions = [Float]()
        for index in cube.indices {
            let p = cube.vertices[Int(index)].position
            positions += [p.x, p.y, p.z]
        }
        let vertexBytes = positions.count * 4
        let data = (positions + [0, 1, 0, 0, 0, 60, 0, 0]).withUnsafeBytes { Data($0) }
        let json = """
        {"asset":{"version":"2.0"},"nodes":[{"mesh":0}],
         "buffers":[{"uri":"data:application/octet-stream;base64,\(data.base64EncodedString())","byteLength":\(data.count)}],
         "bufferViews":[{"buffer":0,"byteLength":\(data.count)}],
         "accessors":[{"bufferView":0,"componentType":5126,"count":\(cube.indices.count),"type":"VEC3"},
                      {"bufferView":0,"byteOffset":\(vertexBytes),"componentType":5126,"count":2,"type":"SCALAR"},
                      {"bufferView":0,"byteOffset":\(vertexBytes + 8),"componentType":5126,"count":2,"type":"VEC3"}],
         "meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],
         "animations":[{"name":"Move","samplers":[{"input":1,"output":2}],
                "channels":[{"sampler":0,"target":{"node":0,"path":"translation"}}]}]}
        """
        game.register(model:try Model(data:Data(json.utf8),baseURL:FileManager.default.temporaryDirectory),as:"model")
        var wall = try XCTUnwrap(game.entities["Wall"])
        wall.mesh = "model"
        wall.surface = .wood
        try game.upsert(wall)
        return game
    }

    func testWorldAndCinematicClipTracksNeverFreezeTheInitialPoseIntoTheBed() throws {
        for cinematic in [false,true] {
            let game = try animatedWall()
            let clip = AnimationKey(tick:0,clip:"Move")
            if cinematic {
                try check(game,blocked:true)
                let shot = Cutscene(duration:30,cameras:[CameraKey(tick:0,position:D3(0,1,4))],clips:["Wall":[clip]])
                try game.setCutscene(shot,named:"Shift")
                try game.playCutscene("Shift")
            } else {
                try game.playAnimation("Move",on:"Wall")
            }
            _ = try lee(game)
            game.step(ticks:6)
            try check(game,blocked:false)
            XCTAssertTrue(game.oceanObstacles(game.environment.ocean!,eye:.zero,clock:game.poseClock,bedFor:wave).isEmpty)
        }
    }

    func testAvatarRegistrationAndInspectionDoNotLeaveAStaleWaterline() throws {
        let game = try animatedWall()
        let camera = game.camera
        try check(game,blocked:true)
        try game.setAvatar(PlayerAvatar(entity:"Wall",idle:"Move",walk:"Move"))
        try check(game,blocked:false)
        game.setView(.firstPerson,at:D3(0,0.28,0))
        XCTAssertNil(game.scene(from:camera).oceanContact)
        XCTAssertNotNil(try game.fork().scene(from:camera,showAvatar:true).oceanContact)
        XCTAssertNotNil(game.scene(from:camera,showAvatar:true).oceanContact)
        XCTAssertNil(game.scene(from:camera).oceanContact)
        try game.setAvatar(nil)
        try check(game,blocked:true)
    }

    func testWindEditsChangeTheCurrentShoreSprayWithoutAdvancingTime() throws {
        let game = try stage()
        try game.upsert(Entity(id:"Wall",position:D3(0,0.28,0),scale:V3(0.24,3.2,6.4)))
        game.camera = Camera(position:D3(-3,0.8,0),yaw:.pi/2,pitch:-0.2)
        game.environment.ocean = Ocean(height:1.5,direction:V2(1,0),spray:0.95,windSpeed:10)
        game.environment.weather = Weather(wind:V3(-1,0,0))
        game.step(ticks:41)
        _ = game.scene()
        XCTAssertFalse(try XCTUnwrap(game.oceanSurface?.contact?.spray).isEmpty)
        game.environment.weather?.wind = V3(4,0,0)
        let fresh = try game.fork()
        _ = fresh.scene()
        _ = game.scene()
        XCTAssertEqual(game.oceanSurface?.contact?.spray.first?.wind,fresh.oceanSurface?.contact?.spray.first?.wind)
    }

    private func rain(_ game: Game) throws -> [V3] {
        _ = game.scene()
        return try XCTUnwrap(game.rainField?.draw).mesh.vertices.map(\.position)
    }

    func testSkippingPastTheEventDoesNotKeepRetiredWakeInRain() throws {
        let game = Game(terrain:false)
        game.camera = Camera(position:D3(0,1.2,4),pitch:-0.25)
        game.environment.ocean = Ocean(height:0,breakers:[wave])
        game.environment.weather = Weather(rain:1)
        game.environment.weatherSystem = WeatherSystem(gustSpeed:0)
        try game.upsert(Entity(id:"Shelf",position:D3(0,0.49,0.30),scale:V3(2.66,0.24,1.98)))
        game.step(ticks:110)
        _ = game.scene()
        let flow = try XCTUnwrap(game.breakerStates[0])
        XCTAssertTrue(flow.wake.active)
        game.step(ticks:230)
        let cold = try game.fork()
        let fresh = try rain(cold)
        let present = try rain(game)
        XCTAssertTrue(present == fresh)
    }

    func testRainMatchesColdForkWhenAVisibleShorelineChangesAtTheSameTick() throws {
        let game = try stage()
        game.environment.weather = Weather(rain:1)
        game.environment.weatherSystem = WeatherSystem(gustSpeed:0)
        let first = try rain(game)
        game.setVisibility("Wall",hidden:true)
        let fresh = try rain(game.fork())
        XCTAssertFalse(first == fresh)
        XCTAssertTrue(try rain(game) == fresh)
    }
}
