import Foundation
import XCTest
@testable import Meridian

final class LiquidResonanceTests: XCTestCase {
    func testNormalPressureUsesBulkCompressionAndBudgetStaysBounded() {
        var sample = PhysicalMaterial.preset(.rubber)
        let bending = sample.waveSpeed
        let soft = sample.liquidTransfer(density: 1000)
        sample.poissonRatio = 0
        let t = sample.impedance / (sample.impedance + AcousticMedium(liquidDensity:1000).impedance)
        XCTAssertEqual(sample.liquidTransfer(density:1000).splash,
                       t * t * (1 - sample.porosity) * (1 - sample.lossFactor), accuracy:1e-12)
        XCTAssertGreaterThan(soft.splash,sample.liquidTransfer(density:1000).splash)
        for nu in [-0.99,0,0.4,0.49,0.5] {
            sample.poissonRatio = nu
            let response = sample.liquidTransfer(density: 1025)
            XCTAssertTrue((0...1).contains(response.splash + response.flexure))
            XCTAssertEqual(sample.waveSpeed,bending)
        }
        XCTAssertEqual(sample.liquidTransfer(density:1000).flexure,0)
        sample.porosity = 1
        XCTAssertEqual(sample.liquidTransfer(density:1000).splash,0)
    }

    private func drop(_ surface: FootstepSurface, shell: Bool = false) throws -> Game {
        let game = Game(seed:941, terrain:false)
        game.physics.reflectionPaths = 0
        game.usesRecordedAudio = false
        game.camera = Camera(position:D3(0,0.52,0.9))
        var water = Entity(id:"water",position:.zero)
        water.liquid = LiquidSettings(size: V3(repeating:1),spacing:0.1,fillMin:V3(0.45,0.65,0.45),
                                      fillMax:V3(0.55,0.75,0.55),viscosity:0)
        try game.upsert(water)
        let center = D3(0.04,-0.2675,0.02), size = V3(0.69,0.035,0.46)
        var board = Entity(id:"face",position:center,scale:size,solid:true,surface:surface)
        if shell {
            var member = Entity(id:"shell",position:center,scale:size,surface:.metal)
            member.wallThickness = 0.009
            try game.upsert(member)
            board.parent = member.id
            board.scale = V3(repeating:1)
            board.position = .zero
            board.hidden = true
        }
        try game.upsert(board)
        game.step(ticks:17)
        return game
    }

    func testMaterialIsTheOnlyChangeAndWaterCannotExciteASecondSolid() throws {
        var loads = [LiquidResonance]()
        var positions: [V3]?
        for material in [FootstepSurface.wood,.stone,.metal,.rubber] {
            let g = try drop(material)
            let state = try XCTUnwrap(g.liquidState("water"))
            if let positions { XCTAssertEqual(state.positions,positions) }
            positions = state.positions
            let load = try XCTUnwrap(g.liquidResonances().first)
            loads.append(load)
            XCTAssertEqual(load.input.energy,3.86015,accuracy:0.001)
            XCTAssertEqual(load.input.impulse,2.77854,accuracy:0.001)
            XCTAssertEqual(load.point.y,-0.25,accuracy:0.00001)
            XCTAssertTrue(g.contactSoundEvents.isEmpty)
            XCTAssertEqual(g.liquidResonances(involving:"water").count,1)
            XCTAssertEqual(g.liquidResonances(involving:"face").count,1)
            XCTAssertLessThanOrEqual(load.structuralWork + load.splashWork,load.input.energy)
            XCTAssertGreaterThan(load.structuralWork,0)
            XCTAssertEqual(g.liquidResonances(involving:"unrelated").count,0)
            g.step()
            XCTAssertTrue(g.liquidResonances().isEmpty)
        }
        XCTAssertGreaterThan(loads[2].splashWork,loads[1].splashWork)
        XCTAssertGreaterThan(loads[1].splashWork,loads[0].splashWork)
        XCTAssertGreaterThan(loads[0].splashWork,loads[3].splashWork)
        XCTAssertGreaterThan(loads[2].modes[0].decay60Seconds,loads[0].modes[0].decay60Seconds)
        XCTAssertGreaterThan(loads[2].modes[0].frequencyHz,loads[3].modes[0].frequencyHz)
    }

    func testSubstrateMovesUnderAWetProxyAndCheckpointReplaysItsTail() throws {
        let g = try drop(.wood,shell:true)
        let load = try XCTUnwrap(g.liquidResonances(involving:"shell").first)
        XCTAssertEqual(load.input.collider,"face")
        XCTAssertEqual(load.receiver.shellID,"shell")
        XCTAssertEqual(load.receiver.material,.preset(.wood))
        XCTAssertEqual(load.receiver.resonantMaterial,.preset(.metal))
        XCTAssertEqual(try XCTUnwrap(load.receiver.wallThickness),0.009,accuracy:1e-6)
        let saved = try g.save()
        let face = try GameSound.preview(g,frames:12_000,simulating:Input(),solo:"face",receiverOnly:true)
        try g.load(saved)
        let shell = try GameSound.preview(g,frames:12_000,simulating:Input(),solo:"shell",receiverOnly:true)
        XCTAssertEqual(face,shell)
        XCTAssertTrue(try AudioClip(wave:shell).frames.contains { $0 != .zero })
        XCTAssertTrue(try GameSound.preview(g,frames:12_000,simulating:Input(),solo:"shell",waterOnly:true) != shell)
        XCTAssertEqual(try g.save(),saved)
    }

    func testSplitRemovesNamedWorkFromTheTankAndKeepsTheRemainingMoment() {
        let hit = LiquidBoundaryWork(collider:"rim",energy:3,volume:0.002,impulse:2,
                                     momentum:D3(0,-2,0),point:V3(0.2,-0.1,0),normal:V3(0,1,0),
                                     fluidCenter:V3(0.2,0,0),effectiveVolume:0.002,
                                     coupling:0.25,exposure:1,offsetSeconds:0.01)
        let loss = LiquidDissipation(energy:4,boundaryEnergy:3,dischargedVolume:0,involvedVolume:0.003,
                                     center:V3(0.1,0,0),exposure:0.75,coupling:0.4375,
                                     effectiveVolume:16/5500,receivers:[hit])
        var work = FlowWork(), keys = [String?]()
        loss.regions { id,p,e,v,exposure,coupling in
            keys.append(id)
            work.add(e,volume:v,at:p,exposure:exposure,coupling:coupling)
            if id == nil {
                XCTAssertEqual(e,1)
                XCTAssertEqual(v,0.001,accuracy:1e-8)
                XCTAssertEqual(p.x,-0.2,accuracy:1e-6)
                XCTAssertEqual(coupling,1)
            }
        }
        XCTAssertEqual(keys,["rim",nil])
        XCTAssertEqual(work.energy,loss.energy)
        XCTAssertEqual(work.center,loss.center)
        XCTAssertEqual(work.coupling,loss.coupling)
        XCTAssertEqual(work.exposure,loss.exposure)
        XCTAssertEqual(work.effectiveVolume,loss.effectiveVolume)
    }

    func testWetStrikeFrequencyIsPresentInTheRadiatedPCMAndDecaysToSilence() throws {
        let g = try drop(.metal)
        let source = try XCTUnwrap(g.liquidResonances().first)
        let f = try XCTUnwrap(source.modes.first).frequencyHz
        let clip = try AudioClip(wave:GameSound.preview(g,frames:96_000,simulating:Input(),receiverOnly:true))
        let tail = clip.frames[2500..<11000]
        func power(_ hz: Double) -> Double {
            var re = 0.0, im = 0.0
            for (i,s) in tail.enumerated() {
                let phase = Double(i)*2*Double.pi*hz/48000
                re += Double(s.x)*cos(phase)
                im += Double(s.x)*sin(phase)
            }
            return re*re + im*im
        }
        XCTAssertGreaterThan(power(f),20*max(power(f-50),power(f+50)))
        XCTAssertTrue(clip.frames.suffix(800).allSatisfy { $0 == .zero })
    }

    func testMonitorSwitchDoesNotLeakAnOldResonance() throws {
        let g = try drop(.metal)
        var sound = GameSound()
        sound.update(SoundScene(g,receiverOnly:true))
        XCTAssertTrue(sound.render(frames:1500).contains { $0 != 0 })
        g.step()
        sound.update(SoundScene(g,waterOnly:true))
        XCTAssertTrue(sound.render(frames:2000).allSatisfy { $0 == 0 })
    }
}
