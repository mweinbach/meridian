import Foundation
import XCTest
@testable import Meridian

final class SmokeWave2Tests: XCTestCase {
    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-sw2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func meanLuminance(_ frame: HDRFrame, x0: Int, y0: Int, x1: Int, y1: Int) -> Double {
        let loX = max(0, min(frame.width - 1, x0))
        let hiX = max(loX, min(frame.width - 1, x1))
        let loY = max(0, min(frame.height - 1, y0))
        let hiY = max(loY, min(frame.height - 1, y1))
        var sum = 0.0
        var count = 0
        for y in loY...hiY {
            for x in loX...hiX {
                let c = frame.pixels[y * frame.width + x]
                XCTAssertTrue(c.x.isFinite && c.y.isFinite && c.z.isFinite, "Non-finite pixel at (\(x),\(y)): \(c)")
                sum += Double(0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z)
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 0
    }

    private func makeFireAndSmokeGame(resolution: [Int] = [16, 16, 16]) throws -> Game {
        let game = Game(seed: 7, terrain: false)
        game.usesRecordedAudio = false
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0), scale: V3(12, 1, 12), solid: true))
        var dom = Entity(id: "smoke", mesh: "cube", position: D3(0, 2, 0), scale: V3(4, 4, 4))
        dom.smokeVolume = SmokeVolume(
            resolution: resolution, kind: .fireAndSmoke,
            buoyancy: 4.0, smokeWeight: 0.1, vorticity: 2.0,
            dissolve: 0.1, cooling: 1.0, burnRate: 4.0, heatRelease: 2.5, sootYield: 1.5,
            pressureIterations: 16, openBounds: true, closedFloor: true,
            color: V3(0.55, 0.56, 0.60), densityScale: 5.0, emissionStrength: 14.0
        )
        try game.upsert(dom)
        var em = Entity(id: "emitter", mesh: "sphere", position: D3(0, 0.6, 0), scale: V3(0.9, 0.6, 0.9), hidden: true)
        em.smokeEmitter = SmokeEmitter(shape: .sphere, density: 2.0, temperature: 2.5, fuel: 1.8,
                                       velocity: V3(0.8, 3.0, 0), noise: 0.2, rate: 25.0)
        try game.upsert(em)
        return game
    }

    // MARK: - 1. Smoke SimulationCache persistence & sub-tick interpolation

    func testNonSmokeCacheOmitsSmokeKeyAndIsBitIdentical() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let game = Game(seed: 11, terrain: false)
        game.usesRecordedAudio = false
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(10, 1, 10), solid: true))
        try game.upsert(Entity(id: "box", position: D3(0, 2, 0), velocity: D3(1, 0, 0), body: Body(mass: 1)))
        let cols = try game.simulationColumns()
        let shapeStr = String(decoding: cols.shape, as: UTF8.self)
        XCTAssertFalse(shapeStr.contains("smokeStates"), "Non-smoke cache must omit smokeStates")
        let a = dir.appendingPathComponent("a.mcache")
        let b = dir.appendingPathComponent("b.mcache")
        try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 12, to: a)
        try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 12, to: b)
        let ma = try XCTUnwrap(SimulationCache.manifest(of: a))
        let mb = try XCTUnwrap(SimulationCache.manifest(of: b))
        XCTAssertEqual(ma.key, mb.key)
        XCTAssertNil(ma.sections["smokeStates"])
        let info = try XCTUnwrap(SimulationCache.info(of: a))
        XCTAssertGreaterThan(info.bytes, 0)
        XCTAssertTrue(info.finished)
        XCTAssertEqual(info.frames, 12)
        let readerA = try SimulationCacheReader(url: a)
        XCTAssertNil(readerA.smokeCheckpoint)
        XCTAssertNil(try Data(contentsOf: a).range(of: Data("SMCK".utf8)))
    }

    func testSmokeCacheRoundTripCompressionAndGracefulMismatch() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let game = try makeFireAndSmokeGame(resolution: [16, 16, 16])
        // Plain save() must remain free of transient smoke grids.
        let saveText = String(decoding: try game.save(), as: UTF8.self)
        XCTAssertFalse(saveText.contains("smokeStates"))

        let url = dir.appendingPathComponent("fire.mcache")
        let frames = 16
        let t0 = Date()
        let report = try SimulationCache.bake(game, source: SimulationCacheSource(), frames: frames, to: url,
                                              options: SimulationBakeOptions(keyInterval: 8))
        let bakeMs = Date().timeIntervalSince(t0) * 1000.0
        let rawFloatBytes = frames * 16 * 16 * 16 * 6 * 4
        print(String(format: "[SmokeW2] Bake 16x16x16 fireAndSmoke %d frames: %.2f ms (%.1f ms/frame), %d bytes (%.2fx vs raw f32)",
                     frames, bakeMs, bakeMs / Double(frames), report.bytes, Double(rawFloatBytes) / Double(max(1, report.bytes))))
        XCTAssertLessThan(report.bytes, rawFloatBytes, "Half-float byte-plane delta cache should compress smaller than raw Float32")

        let live = try game.fork()
        live.step(ticks: 15)
        let liveReport = try live.smokeReport("smoke")
        let probe = D3(0.1, 1.0, 0.0)
        let liveSample = try live.smokeSample(at: probe, entity: "smoke")
        XCTAssertGreaterThan(liveReport.totalDensity, 0)
        XCTAssertGreaterThan(liveReport.totalFuel, 0)

        let player = try SimulationCachePlayer(url: url, scene: game)
        // Seek in non-sequential order.
        for tick in [15, 0, 10, 5, 15] {
            let shown = try player.seek(tick)
            let rep = try shown.smokeReport("smoke")
            if tick == 0 {
                XCTAssertEqual(rep.totalDensity, 0)
            } else {
                XCTAssertGreaterThan(rep.totalDensity, 0)
                XCTAssertEqual(rep.stepTick, tick)
            }
        }
        let restored = try player.seek(15)
        let restoredSample = try restored.smokeSample(at: probe, entity: "smoke")
        XCTAssertEqual(restoredSample.density, liveSample.density, accuracy: max(0.01, liveSample.density * 0.01))
        XCTAssertEqual(restoredSample.temperature, liveSample.temperature, accuracy: max(0.01, liveSample.temperature * 0.01))
        XCTAssertEqual(restoredSample.fuel, liveSample.fuel, accuracy: max(0.01, liveSample.fuel * 0.01))
        XCTAssertEqual(restoredSample.velocity.x, liveSample.velocity.x, accuracy: 0.02)
        XCTAssertEqual(restoredSample.velocity.y, liveSample.velocity.y, accuracy: 0.02)
        XCTAssertEqual(restoredSample.velocity.z, liveSample.velocity.z, accuracy: 0.02)

        // Dimension mismatch and missing entity are skipped gracefully.
        var bad = [String: CachedSmokeGrid]()
        let validGrid = try XCTUnwrap(live.smokeStates["smoke"]).cachedSnapshot(includeFuel: true)
        bad["smoke"] = CachedSmokeGrid(nx: 8, ny: 8, nz: 8, stepTick: 1, hasActiveContent: true,
                                       smokeDensity: Data(count: 8 * 8 * 8 * 2),
                                       smokeTemperature: Data(count: 8 * 8 * 8 * 2),
                                       smokeFuel: nil,
                                       smokeU: Data(count: 9 * 8 * 8 * 2),
                                       smokeV: Data(count: 8 * 9 * 8 * 2),
                                       smokeW: Data(count: 8 * 8 * 9 * 2))
        bad["missing"] = validGrid
        bad["floor"] = validGrid
        var corrupted = validGrid
        corrupted.smokeDensity = Data(count: 4)
        bad["corrupt"] = corrupted
        let target = try game.fork()
        target.restoreCachedSmokeStates(bad)
        XCTAssertNil(target.smokeStates["smoke"])
        XCTAssertNil(target.smokeStates["missing"])
        XCTAssertNil(target.smokeStates["floor"])

        // Mismatched dimensions in SimulationBlend fall back cleanly to nearer tick.
        let gA = try makeFireAndSmokeGame(resolution: [8, 8, 8])
        gA.step(ticks: 3)
        let gB = try makeFireAndSmokeGame(resolution: [16, 16, 16])
        gB.step(ticks: 3)
        let blendedCols = try SimulationBlend.blend(gA.simulationColumns(), gB.simulationColumns(), 0.25)
        let dst = try gA.fork()
        try dst.restoreSimulation(blendedCols, blended: true)
        XCTAssertEqual(dst.smokeStates["smoke"]?.nx, 8)
    }

    func testSmokeCacheSubTickInterpolationAndDeterminism() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let game = try makeFireAndSmokeGame(resolution: [16, 16, 16])
        let url = dir.appendingPathComponent("interp.mcache")
        try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 12, to: url)

        let playerA = try SimulationCachePlayer(url: url, scene: game)
        let playerB = try SimulationCachePlayer(url: url, scene: game)
        let s10 = try playerA.seek(10).smokeStates["smoke"]!
        let s11 = try playerA.seek(11).smokeStates["smoke"]!
        let midA = try playerA.present(at: 10.5).smokeStates["smoke"]!
        let midB = try playerB.present(at: 10.5).smokeStates["smoke"]!
        let q25 = try playerA.present(at: 10.25).smokeStates["smoke"]!

        XCTAssertEqual(midA.density, midB.density)
        XCTAssertEqual(midA.temperature, midB.temperature)
        XCTAssertEqual(midA.fuel, midB.fuel)
        XCTAssertEqual(midA.revision, midB.revision)
        XCTAssertNotEqual(midA.revision, s10.revision)
        XCTAssertNotEqual(midA.revision, s11.revision)
        XCTAssertNotEqual(midA.revision, q25.revision)

        var checkedChanged = 0
        for i in s10.density.indices {
            let a = s10.density[i], b = s11.density[i]
            if abs(a - b) > 0.005 {
                let expected = 0.5 * (a + b)
                XCTAssertEqual(midA.density[i], expected, accuracy: max(0.01, expected * 0.01))
                checkedChanged += 1
            }
        }
        XCTAssertGreaterThanOrEqual(checkedChanged, 10, "Expected cells to evolve between tick 10 and 11")

        // Also test SimulationCachePlayer.present(at:into:) convenience.
        let inPlace = try game.fork()
        try playerA.present(at: 10.5, into: inPlace)
        XCTAssertEqual(inPlace.smokeStates["smoke"]?.density, midA.density)
        XCTAssertEqual(inPlace.presentationFraction, 0.5 - 1.0, accuracy: 1e-12)
    }

    private func assertSmokeStateBitEqual(
        _ lhs: SmokeGridState, _ rhs: SmokeGridState,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(lhs.nx, rhs.nx, file: file, line: line)
        XCTAssertEqual(lhs.ny, rhs.ny, file: file, line: line)
        XCTAssertEqual(lhs.nz, rhs.nz, file: file, line: line)
        XCTAssertEqual(lhs.stepTick, rhs.stepTick, file: file, line: line)
        XCTAssertEqual(lhs.revision, rhs.revision, file: file, line: line)
        XCTAssertEqual(lhs.hasActiveContent, rhs.hasActiveContent, file: file, line: line)
        XCTAssertEqual(lhs.preProjectionRMSDivergence.bitPattern, rhs.preProjectionRMSDivergence.bitPattern, file: file, line: line)
        XCTAssertEqual(lhs.postProjectionRMSDivergence.bitPattern, rhs.postProjectionRMSDivergence.bitPattern, file: file, line: line)
        XCTAssertEqual(lhs.density.map(\.bitPattern), rhs.density.map(\.bitPattern), file: file, line: line)
        XCTAssertEqual(lhs.temperature.map(\.bitPattern), rhs.temperature.map(\.bitPattern), file: file, line: line)
        XCTAssertEqual(lhs.fuel.map(\.bitPattern), rhs.fuel.map(\.bitPattern), file: file, line: line)
        XCTAssertEqual(lhs.u.map(\.bitPattern), rhs.u.map(\.bitPattern), file: file, line: line)
        XCTAssertEqual(lhs.v.map(\.bitPattern), rhs.v.map(\.bitPattern), file: file, line: line)
        XCTAssertEqual(lhs.w.map(\.bitPattern), rhs.w.map(\.bitPattern), file: file, line: line)
    }

    func testSmokeCacheLongAxisResumeAndTornCheckpoint() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Non-cubic, odd dimensions exercise all three extended MAC face lengths.
        let game = try makeFireAndSmokeGame(resolution: [161, 13, 11])
        let whole = dir.appendingPathComponent("whole.mcache")
        let partial = dir.appendingPathComponent("partial.mcache")
        let torn = dir.appendingPathComponent("torn.mcache")
        try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 4, to: whole)
        try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 3, to: partial)
        let mid = try SimulationCacheReader(url: partial)
        XCTAssertEqual(mid.smokeCheckpoint?.frame, 2)
        try Data(contentsOf: partial).prefix(Int(mid.validEnd)).write(to: torn)
        XCTAssertNil(try SimulationCacheReader(url: torn).smokeCheckpoint)
        let reference = try SimulationCacheReader(url: whole)
        for url in [partial, torn] {
            let report = try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 4, to: url)
            XCTAssertEqual(report.resumedAt, 3)
            let reader = try SimulationCacheReader(url: url)
            XCTAssertEqual(try reference.columns(at: 3), try reader.columns(at: 3))
            let expected = try XCTUnwrap(reference.readSmokeCheckpoint(for: 3, matching: game)?["smoke"])
            let actual = try XCTUnwrap(reader.readSmokeCheckpoint(for: 3, matching: game)?["smoke"])
            assertSmokeStateBitEqual(expected, actual)
            let player = try SimulationCachePlayer(url: url, scene: game)
            let midGrid = try XCTUnwrap(try player.present(at: 2.5).smokeStates["smoke"])
            XCTAssertEqual(midGrid.nx, 161)
            XCTAssertEqual(midGrid.u.count, 162 * 13 * 11)
            XCTAssertGreaterThan(midGrid.fuel.max() ?? 0, 0)
        }
    }

    func testSmokeCacheResumeMatchesUninterruptedBitForBit() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let game = try makeFireAndSmokeGame(resolution: [16, 16, 16])
        var dom = try XCTUnwrap(game.entities["smoke"])
        dom.smokeVolume?.dragStrength = 15.0
        try game.upsert(dom)
        try game.upsert(Entity(
            id: "crate", mesh: "cube", position: D3(0.25, 1.3, 0.0),
            scale: V3(repeating: 0.35), body: Body(kind: .dynamic, mass: 0.5)
        ))

        let live = try game.fork()
        live.step(ticks: 15)
        let liveSmoke15 = try XCTUnwrap(live.smokeStates["smoke"])
        let liveCrate15 = try XCTUnwrap(live.entities["crate"])
        XCTAssertNotEqual(liveCrate15.position.x, 0.25, "Smoke drag should accelerate the crate")

        // 1. Lossless uninterrupted vs resumed/extended bake (uses SMCK fast path).
        let wholeURL = dir.appendingPathComponent("whole.mcache")
        let partURL = dir.appendingPathComponent("part.mcache")
        try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 16, to: wholeURL,
                                 options: SimulationBakeOptions(keyInterval: 8))
        try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 9, to: partURL,
                                 options: SimulationBakeOptions(keyInterval: 8))
        let midReader = try SimulationCacheReader(url: partURL)
        let midCP = try XCTUnwrap(midReader.smokeCheckpoint)
        XCTAssertTrue(midReader.finalized)
        XCTAssertEqual(midCP.frame, 8)
        XCTAssertEqual(midReader.validEnd, midCP.offset, "frameBytes/validEnd must exclude the trailing SMCK chunk")
        let firstOffset = try XCTUnwrap(midReader.entries.first?.offset)
        XCTAssertEqual(midReader.frameBytes, midCP.offset - firstOffset)

        let resumedReport = try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 16, to: partURL,
                                                     options: SimulationBakeOptions(keyInterval: 8))
        XCTAssertEqual(resumedReport.resumedAt, 9)
        XCTAssertEqual(resumedReport.baked, 7)

        let wholeReader = try SimulationCacheReader(url: wholeURL)
        let partReader = try SimulationCacheReader(url: partURL)
        for f in 0..<16 {
            XCTAssertEqual(try wholeReader.columns(at: f), try partReader.columns(at: f), "lossless frame \(f)")
        }
        let wholeData = try Data(contentsOf: wholeURL)
        let partData = try Data(contentsOf: partURL)
        let wStart = Int(try XCTUnwrap(wholeReader.entries.first?.offset))
        let pStart = Int(try XCTUnwrap(partReader.entries.first?.offset))
        XCTAssertEqual(wholeData[wStart..<Int(wholeReader.validEnd)], partData[pStart..<Int(partReader.validEnd)])

        let wholeCP = try XCTUnwrap(wholeReader.readSmokeCheckpoint(for: 15, matching: live)?["smoke"])
        let partCP = try XCTUnwrap(partReader.readSmokeCheckpoint(for: 15, matching: live)?["smoke"])
        assertSmokeStateBitEqual(wholeCP, liveSmoke15)
        assertSmokeStateBitEqual(partCP, liveSmoke15)

        let resumedPlayer = try SimulationCachePlayer(url: partURL, scene: game)
        let resumedCrate15 = try XCTUnwrap(try resumedPlayer.seek(15).entities["crate"])
        XCTAssertEqual(resumedCrate15.position, liveCrate15.position)
        XCTAssertEqual(resumedCrate15.velocity, liveCrate15.velocity)

        // 2. Lossy bake resume retains the last key-frame checkpoint even if stopped before the next key frame.
        let lossyOpts = SimulationBakeOptions(floatBits: 12, keyInterval: 8)
        let lossyWhole = dir.appendingPathComponent("lossy-whole.mcache")
        let lossyPart = dir.appendingPathComponent("lossy-part.mcache")
        try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 18, to: lossyWhole, options: lossyOpts)
        try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 12, to: lossyPart, options: lossyOpts)
        XCTAssertEqual(try SimulationCacheReader(url: lossyPart).smokeCheckpoint?.frame, 8)
        let lossyMid = try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 14, to: lossyPart, options: lossyOpts)
        XCTAssertEqual(lossyMid.resumedAt, 9)
        XCTAssertEqual(try SimulationCacheReader(url: lossyPart).smokeCheckpoint?.frame, 8)
        try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 18, to: lossyPart, options: lossyOpts)
        let lwReader = try SimulationCacheReader(url: lossyWhole)
        let lpReader = try SimulationCacheReader(url: lossyPart)
        XCTAssertEqual(lpReader.smokeCheckpoint?.frame, 16)
        for f in 0..<18 {
            XCTAssertEqual(try lwReader.columns(at: f), try lpReader.columns(at: f), "lossy frame \(f)")
        }

        // 3. Torn (SMCK + INDX stripped), corrupt SMCK payload, and corrupt SMCK header all replay bit-identically.
        let basePartial = dir.appendingPathComponent("base9.mcache")
        try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 9, to: basePartial,
                                 options: SimulationBakeOptions(keyInterval: 8))
        let baseData = try Data(contentsOf: basePartial)
        let baseReader = try SimulationCacheReader(url: basePartial)
        let baseCP = try XCTUnwrap(baseReader.smokeCheckpoint)

        let tornURL = dir.appendingPathComponent("torn.mcache")
        try baseData.prefix(Int(baseReader.validEnd)).write(to: tornURL)
        let tornReader = try SimulationCacheReader(url: tornURL)
        XCTAssertFalse(tornReader.finalized)
        XCTAssertNil(tornReader.smokeCheckpoint)
        try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 16, to: tornURL,
                                 options: SimulationBakeOptions(keyInterval: 8))
        let tornDone = try SimulationCacheReader(url: tornURL)
        for f in 0..<16 {
            XCTAssertEqual(try wholeReader.columns(at: f), try tornDone.columns(at: f), "torn frame \(f)")
        }
        assertSmokeStateBitEqual(try XCTUnwrap(tornDone.readSmokeCheckpoint(for: 15, matching: live)?["smoke"]), liveSmoke15)

        let badPayloadURL = dir.appendingPathComponent("bad-payload.mcache")
        var badPayload = baseData
        badPayload[Int(baseCP.offset) + SimulationCacheFile.chunkHeaderSize] ^= 0x5a
        try badPayload.write(to: badPayloadURL)
        let bpReader = try SimulationCacheReader(url: badPayloadURL)
        XCTAssertTrue(bpReader.finalized)
        XCTAssertNil(bpReader.readSmokeCheckpoint(for: 8, matching: live))
        try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 16, to: badPayloadURL,
                                 options: SimulationBakeOptions(keyInterval: 8))
        assertSmokeStateBitEqual(
            try XCTUnwrap(try SimulationCacheReader(url: badPayloadURL).readSmokeCheckpoint(for: 15, matching: live)?["smoke"]),
            liveSmoke15
        )

        let badHeaderURL = dir.appendingPathComponent("bad-header.mcache")
        var badHeader = baseData
        badHeader[Int(baseCP.offset) + 2] ^= 0xff
        try badHeader.write(to: badHeaderURL)
        let bhReader = try SimulationCacheReader(url: badHeaderURL)
        XCTAssertFalse(bhReader.finalized)
        XCTAssertEqual(bhReader.frameCount, 9)
        XCTAssertNil(bhReader.smokeCheckpoint)
        try SimulationCache.bake(game, source: SimulationCacheSource(), frames: 16, to: badHeaderURL,
                                 options: SimulationBakeOptions(keyInterval: 8))
        assertSmokeStateBitEqual(
            try XCTUnwrap(try SimulationCacheReader(url: badHeaderURL).readSmokeCheckpoint(for: 15, matching: live)?["smoke"]),
            liveSmoke15
        )

        // 4. Pre-stepped scene resumed at frame 0 (torn) preserves exact Float32 start smoke, and codec preserves -0.0 and rejects NaN.
        let preStepped = try game.fork()
        preStepped.step(ticks: 3)
        let preWhole = dir.appendingPathComponent("pre-whole.mcache")
        let prePart = dir.appendingPathComponent("pre-part.mcache")
        try SimulationCache.bake(preStepped, source: SimulationCacheSource(), frames: 6, to: preWhole)
        try SimulationCache.bake(preStepped, source: SimulationCacheSource(), frames: 1, to: prePart)
        let preReader0 = try SimulationCacheReader(url: prePart)
        try Data(contentsOf: prePart).prefix(Int(preReader0.validEnd)).write(to: prePart)
        try SimulationCache.bake(preStepped, source: SimulationCacheSource(), frames: 6, to: prePart)
        let pwReader = try SimulationCacheReader(url: preWhole)
        let ppReader = try SimulationCacheReader(url: prePart)
        for f in 0..<6 {
            XCTAssertEqual(try pwReader.columns(at: f), try ppReader.columns(at: f), "pre-stepped frame \(f)")
        }

        var probeState = SmokeGridState(nx: 16, ny: 16, nz: 16)
        probeState.u[0] = -0.0
        probeState.density[5] = 0.12345679
        let noFuelBytes = try XCTUnwrap(ExactSmokeCheckpoint.encode(["smoke": probeState]))
        let decodedProbe = try XCTUnwrap(ExactSmokeCheckpoint.decode(noFuelBytes, matching: game)?["smoke"])
        XCTAssertEqual(decodedProbe.u[0].bitPattern, (-Float(0)).bitPattern)
        XCTAssertEqual(decodedProbe.density[5].bitPattern, Float(0.12345679).bitPattern)
        probeState.fuel[0] = 1.0
        let withFuelBytes = try XCTUnwrap(ExactSmokeCheckpoint.encode(["smoke": probeState]))
        XCTAssertGreaterThan(withFuelBytes.count, noFuelBytes.count)
        probeState.u[0] = .nan
        let nanBytes = try XCTUnwrap(ExactSmokeCheckpoint.encode(["smoke": probeState]))
        XCTAssertNil(ExactSmokeCheckpoint.decode(nanBytes, matching: game))
    }

    // MARK: - 2. Volumetric shadows onto opaque geometry (all 5 renderers)

    private func makeShadowScene(densityScale: Float?, resolution: [Int] = [24, 24, 24],
                                 simulated: Bool = false) throws -> Game {
        let game = Game(seed: 3, terrain: false)
        game.usesRecordedAudio = false
        game.environment.sunDirection = normalized(V3(0.65, 0.72, 0.25))
        game.environment.sunColor = V3(6.5, 6.0, 5.2)
        game.environment.fogDensity = 0.0
        // Elevated angled view showing both the floating plume and its unobstructed shadow on the floor.
        game.camera = Camera(position: D3(0.0, 5.2, 7.6), yaw: 0.0, pitch: -0.52)
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.25, 0), scale: V3(30, 0.5, 30),
                               color: V3(0.75, 0.74, 0.72), roughness: 0.92, solid: true))
        if let densityScale {
            var dom = Entity(id: "plume", mesh: "cube", position: D3(1.6, 2.4, 0.2), scale: V3(2.4, 2.0, 2.4))
            if simulated {
                dom.smokeVolume = SmokeVolume(
                    resolution: resolution, kind: .smoke,
                    buoyancy: 1.5, smokeWeight: 0.05, vorticity: 8.0,
                    dissolve: 0.05, cooling: 0.8, pressureIterations: 24,
                    color: V3(0.86, 0.88, 0.90), densityScale: densityScale, anisotropy: 0.25,
                    emissionStrength: 0, stepSize: 0.5
                )
                try game.upsert(dom)
                var em = Entity(id: "source", mesh: "sphere", position: D3(1.6, 2.0, 0.2), scale: V3(1.4, 1.0, 1.4), hidden: true)
                em.smokeEmitter = SmokeEmitter(shape: .sphere, density: 2.5, temperature: 1.2,
                                               velocity: V3(0, 0.8, 0), noise: 0.5, rate: 30.0)
                try game.upsert(em)
                game.step(ticks: 30)
            } else {
                dom.smokeVolume = SmokeVolume(
                    resolution: resolution, kind: .smoke,
                    color: V3(0.86, 0.88, 0.90), densityScale: densityScale, anisotropy: 0.25,
                    emissionStrength: 0, stepSize: 0.5,
                    ambientDensity: 1.0, noiseAmount: 0.45, noiseScale: 2.5
                )
                try game.upsert(dom)
            }
        }
        return game
    }

    private func project(_ point: D3, camera: Camera, width: Int, height: Int) -> (Int, Int) {
        let rel = V3(point - camera.position)
        let z = dot(rel, camera.forward)
        let aspect = Float(width) / Float(height)
        let slope = tanf(camera.fovY * 0.5)
        let ndcX = dot(rel, camera.right) / (z * slope * aspect)
        let ndcY = dot(rel, camera.up) / (z * slope)
        let px = Int(((ndcX * 0.5) + 0.5) * Float(width))
        let py = Int(((0.5 - ndcY * 0.5)) * Float(height))
        return (px, py)
    }

    func testVolumetricShadowsAllFiveRenderers() throws {
        let w = 256, h = 192
        let settings = try RenderSettings(width: w, height: h)
        let clearGame = try makeShadowScene(densityScale: nil)
        let midGame = try makeShadowScene(densityScale: 0.35)
        let denseGame = try makeShadowScene(densityScale: 4.5)
        let clearScene = clearGame.scene(indirect: false)
        let midScene = midGame.scene(indirect: false)
        let denseScene = denseGame.scene(indirect: false)

        // Floor shadow center: project plume center (1.6, 2.4, 0.2) along -sunDirection onto y = 0.
        let sun = clearGame.environment.sunDirection
        let tHit = 2.4 / Double(sun.y)
        let shadowWorld = D3(1.6 - Double(sun.x) * tHit, 0.0, 0.2 - Double(sun.z) * tHit)
        let litWorld = D3(shadowWorld.x - 3.2, 0.0, shadowWorld.z + 1.5)
        let (sx, sy) = project(shadowWorld, camera: clearGame.camera, width: w, height: h)
        let (lx, ly) = project(litWorld, camera: clearGame.camera, width: w, height: h)
        let r = 4

        func checkRenderer(_ name: String, clear: HDRFrame, mid: HDRFrame, dense: HDRFrame) {
            let lClear = meanLuminance(clear, x0: sx - r, y0: sy - r, x1: sx + r, y1: sy + r)
            let lMid = meanLuminance(mid, x0: sx - r, y0: sy - r, x1: sx + r, y1: sy + r)
            let lDense = meanLuminance(dense, x0: sx - r, y0: sy - r, x1: sx + r, y1: sy + r)
            let lLit = meanLuminance(dense, x0: lx - r, y0: ly - r, x1: lx + r, y1: ly + r)
            print(String(format: "[SmokeW2] Shadow %@: clear=%.3f mid=%.3f dense=%.3f unshadowedLit=%.3f",
                         name, lClear, lMid, lDense, lLit))
            XCTAssertLessThan(lMid, lClear * 0.85, "\(name): medium plume should darken floor")
            XCTAssertLessThan(lDense, lMid * 0.85, "\(name): denser plume should cast a darker shadow")
            XCTAssertLessThan(lDense, lLit * 0.65, "\(name): shadow patch should be darker than sunlit floor")
        }

        // 1. SoftwareRenderer
        let sw = SoftwareRenderer()
        checkRenderer("Software",
                      clear: sw.render(clearScene, settings: settings),
                      mid: sw.render(midScene, settings: settings),
                      dense: sw.render(denseScene, settings: settings))

        // 2. RayRenderer (CPU PT)
        let ptSettings = try RenderSettings(width: 128, height: 96)
        let (psx, psy) = project(shadowWorld, camera: clearGame.camera, width: 128, height: 96)
        let (plx, ply) = project(litWorld, camera: clearGame.camera, width: 128, height: 96)
        let rpt = RayRenderer()
        let ptClear = try rpt.render(clearScene, settings: ptSettings, samples: 4, bounces: 1, seed: 1)
        let ptMid = try rpt.render(midScene, settings: ptSettings, samples: 4, bounces: 1, seed: 1)
        let ptDense = try rpt.render(denseScene, settings: ptSettings, samples: 4, bounces: 1, seed: 1)
        do {
            let lClear = meanLuminance(ptClear, x0: psx - 2, y0: psy - 2, x1: psx + 2, y1: psy + 2)
            let lMid = meanLuminance(ptMid, x0: psx - 2, y0: psy - 2, x1: psx + 2, y1: psy + 2)
            let lDense = meanLuminance(ptDense, x0: psx - 2, y0: psy - 2, x1: psx + 2, y1: psy + 2)
            let lLit = meanLuminance(ptDense, x0: plx - 2, y0: ply - 2, x1: plx + 2, y1: ply + 2)
            print(String(format: "[SmokeW2] Shadow CPU_PT: clear=%.3f mid=%.3f dense=%.3f unshadowedLit=%.3f",
                         lClear, lMid, lDense, lLit))
            XCTAssertLessThan(lMid, lClear * 0.85, "CPU PT: medium plume should darken floor")
            XCTAssertLessThan(lDense, lMid * 0.85, "CPU PT: denser plume should darken floor more")
            XCTAssertLessThan(lDense, lLit * 0.65, "CPU PT: shadow should be darker than sunlit floor")
        }

        // 3. MetalRenderer (Metal 3)
        #if canImport(MetalKit)
        let mtl = try MetalRenderer()
        let mClear = try mtl.render(clearScene, settings: settings)
        let mMid = try mtl.render(midScene, settings: settings)
        let mDense = try mtl.render(denseScene, settings: settings)
        checkRenderer("Metal3", clear: mClear, mid: mMid, dense: mDense)

        // 4. DirectMetalRenderer (Metal 4)
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let direct = try DirectMetalRenderer()
            checkRenderer("Metal4",
                          clear: try direct.render(clearScene, settings: settings),
                          mid: try direct.render(midScene, settings: settings),
                          dense: try direct.render(denseScene, settings: settings))
        }
        #endif
        #endif

        // 5. MetalRayRenderer (Metal PT)
        #if os(macOS)
        if MetalRayRenderer.isSupported {
            let mpt = try MetalRayRenderer()
            checkRenderer("MetalPT",
                          clear: try mpt.render(clearScene, settings: settings, samples: 4, bounces: 1),
                          mid: try mpt.render(midScene, settings: settings, samples: 4, bounces: 1),
                          dense: try mpt.render(denseScene, settings: settings, samples: 4, bounces: 1))
        }
        #endif

        // Also test principled PBR floor + local point light volumetric shadow.
        let pbrClear = try makeShadowScene(densityScale: nil)
        let pbrDense = try makeShadowScene(densityScale: 6.0)
        for g in [pbrClear, pbrDense] {
            var mat = VisualMaterial(color: V3(0.75, 0.74, 0.72), roughness: 0.92)
            mat.clearcoat = 0.5
            try g.setVisualMaterial(mat, named: "coatFloor")
            var fl = try XCTUnwrap(g.entities["floor"])
            fl.visualMaterial = "coatFloor"
            try g.upsert(fl)
        }
        let pcSw = sw.render(pbrClear.scene(indirect: false), settings: settings)
        let pdSw = sw.render(pbrDense.scene(indirect: false), settings: settings)
        XCTAssertLessThan(meanLuminance(pdSw, x0: sx - r, y0: sy - r, x1: sx + r, y1: sy + r),
                          meanLuminance(pcSw, x0: sx - r, y0: sy - r, x1: sx + r, y1: sy + r) * 0.65)
        #if canImport(MetalKit)
        let pcM = try mtl.render(pbrClear.scene(indirect: false), settings: settings)
        let pdM = try mtl.render(pbrDense.scene(indirect: false), settings: settings)
        XCTAssertLessThan(meanLuminance(pdM, x0: sx - r, y0: sy - r, x1: sx + r, y1: sy + r),
                          meanLuminance(pcM, x0: sx - r, y0: sy - r, x1: sx + r, y1: sy + r) * 0.65)
        #endif

        // Optional PNG visual capture for all 5 renderers + cached interpolated mid-tick frame.
        guard let outPath = ProcessInfo.processInfo.environment["MERIDIAN_SMOKE_W2_VISUAL_DIR"], !outPath.isEmpty else { return }
        let outURL = URL(fileURLWithPath: outPath, isDirectory: true)
        let visSettings = try RenderSettings(width: 512, height: 384)
        let simGame = try makeShadowScene(densityScale: 5.5, resolution: [36, 32, 36], simulated: true)
        let simScene = simGame.scene(indirect: false)

        try sw.render(simScene, settings: visSettings).png(settings: visSettings)
            .write(to: outURL.appendingPathComponent("shadow_software.png"))
        let cpuPTSettings = try RenderSettings(width: 256, height: 192)
        try rpt.render(simScene, settings: cpuPTSettings, samples: 12, bounces: 2, seed: 42).png(settings: cpuPTSettings)
            .write(to: outURL.appendingPathComponent("shadow_cpu_pt.png"))
        #if canImport(MetalKit)
        _ = try mtl.render(simScene, settings: visSettings)
        let m3Start = Date()
        let m3Frame = try mtl.render(simScene, settings: visSettings)
        print(String(format: "[SmokeW2] 512x384 Metal3 with volume shadows: %.2f ms", Date().timeIntervalSince(m3Start) * 1000.0))
        try m3Frame.png(settings: visSettings).write(to: outURL.appendingPathComponent("shadow_metal3.png"))
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let direct = try DirectMetalRenderer()
            _ = try direct.render(simScene, settings: visSettings)
            let m4Start = Date()
            let m4Frame = try direct.render(simScene, settings: visSettings)
            print(String(format: "[SmokeW2] 512x384 Metal4 with volume shadows: %.2f ms", Date().timeIntervalSince(m4Start) * 1000.0))
            try m4Frame.png(settings: visSettings).write(to: outURL.appendingPathComponent("shadow_metal4.png"))
        }
        #endif
        #endif
        #if os(macOS)
        if MetalRayRenderer.isSupported {
            let mpt = try MetalRayRenderer()
            let mptFrame = try mpt.render(simScene, settings: visSettings, samples: 24, bounces: 2)
            try mptFrame.png(settings: visSettings).write(to: outURL.appendingPathComponent("shadow_metal_pt.png"))
        }
        #endif

        // Render cached mid-tick interpolated frame vs live frame (with a fast-moving smoke puff).
        let puffGame = Game(seed: 9, terrain: false)
        puffGame.usesRecordedAudio = false
        puffGame.environment.sunDirection = normalized(V3(0.4, 0.85, 0.35))
        puffGame.environment.sunColor = V3(5.5, 5.0, 4.4)
        puffGame.camera = Camera(position: D3(0, 2.0, 6.2), yaw: 0, pitch: -0.05)
        try puffGame.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.25, 0), scale: V3(20, 0.5, 20),
                                   color: V3(0.25, 0.26, 0.28), roughness: 0.9, solid: true))
        var pDom = Entity(id: "puff", mesh: "cube", position: D3(0, 2.0, 0), scale: V3(6, 4, 3))
        pDom.smokeVolume = SmokeVolume(
            resolution: [32, 24, 16], kind: .fireAndSmoke,
            buoyancy: 6.0, smokeWeight: 0.0, vorticity: 4.0,
            dissolve: 0.05, cooling: 1.2, burnRate: 4.0, heatRelease: 2.5, sootYield: 1.8,
            pressureIterations: 24, openBounds: true, closedFloor: true,
            color: V3(0.85, 0.86, 0.88), densityScale: 5.0, emissionStrength: 16.0
        )
        try puffGame.upsert(pDom)
        var pEm = Entity(id: "jet", mesh: "sphere", position: D3(-1.4, 0.7, 0), scale: V3(0.7, 0.7, 0.7), hidden: true)
        pEm.smokeEmitter = SmokeEmitter(shape: .sphere, density: 2.5, temperature: 2.8, fuel: 1.8,
                                        velocity: V3(8.0, 6.0, 0), noise: 0.4, rate: 28.0)
        try puffGame.upsert(pEm)
        let cacheURL = outURL.appendingPathComponent("puff.mcache")
        let bakeReport = try SimulationCache.bake(puffGame, source: SimulationCacheSource(), frames: 26, to: cacheURL)
        print(String(format: "[SmokeW2] Puff cache 32x24x16 (26 frames): %d bytes (%.1f KB/frame)",
                     bakeReport.bytes, Double(bakeReport.bytes) / 26.0 / 1024.0))
        let player = try SimulationCachePlayer(url: cacheURL, scene: puffGame)
        let live20 = try puffGame.fork()
        live20.step(ticks: 20)
        let live21 = try puffGame.fork()
        live21.step(ticks: 21)
        let blend205 = try player.present(at: 20.5)
        #if canImport(MetalKit)
        try mtl.render(live20.scene(indirect: false), settings: visSettings).png(settings: visSettings)
            .write(to: outURL.appendingPathComponent("cache_live_20.png"))
        try mtl.render(blend205.scene(indirect: false), settings: visSettings).png(settings: visSettings)
            .write(to: outURL.appendingPathComponent("cache_blend_20_5.png"))
        try mtl.render(live21.scene(indirect: false), settings: visSettings).png(settings: visSettings)
            .write(to: outURL.appendingPathComponent("cache_live_21.png"))
        #else
        try sw.render(live20.scene(indirect: false), settings: visSettings).png(settings: visSettings)
            .write(to: outURL.appendingPathComponent("cache_live_20.png"))
        try sw.render(blend205.scene(indirect: false), settings: visSettings).png(settings: visSettings)
            .write(to: outURL.appendingPathComponent("cache_blend_20_5.png"))
        try sw.render(live21.scene(indirect: false), settings: visSettings).png(settings: visSettings)
            .write(to: outURL.appendingPathComponent("cache_live_21.png"))
        #endif
        try? FileManager.default.removeItem(at: cacheURL)
    }

    // MARK: - 3. Aerodynamic drag onto rigid bodies & deformables

    func testSmokeDragValidationAndRigidBodiesAndDeformables() throws {
        // Codable omission & validation.
        let plain = SmokeVolume()
        let enc = JSONEncoder()
        let plainStr = String(decoding: try enc.encode(plain), as: UTF8.self)
        XCTAssertFalse(plainStr.contains("dragStrength"))
        XCTAssertNotNil(SmokeVolume(dragStrength: -0.01).fault)
        XCTAssertNotNil(SmokeVolume(dragStrength: 100.01).fault)
        XCTAssertNotNil(SmokeVolume(dragStrength: .nan).fault)
        XCTAssertNotNil(SmokeVolume(dragStrength: .infinity).fault)
        XCTAssertNil(SmokeVolume(dragStrength: 0).fault)
        XCTAssertNil(SmokeVolume(dragStrength: 100).fault)

        // Rigid body in zero-gravity plume (drag on vs drag off vs extreme clamping).
        func runRigid(drag: Float?, initialVel: D3 = .zero, ticks: Int = 20) throws -> D3 {
            let g = Game(seed: 1, terrain: false)
            g.usesRecordedAudio = false
            g.physics.gravity = 0
            var dom = Entity(id: "dom", mesh: "cube", position: D3(0, 2, 0), scale: V3(4, 4, 4))
            dom.smokeVolume = SmokeVolume(
                resolution: [12, 12, 12], kind: .smoke,
                buoyancy: 0, smokeWeight: 0, vorticity: 0, dissolve: 0, cooling: 0,
                pressureIterations: 8, dragStrength: drag
            )
            try g.upsert(dom)
            // Seed a uniform horizontal +X smoke flow (density 2, vx = 10 m/s).
            var st = SmokeGridState(nx: 12, ny: 12, nz: 12)
            st.density = [Float](repeating: 2.0, count: st.density.count)
            st.u = [Float](repeating: 10.0, count: st.u.count)
            st.hasActiveContent = true
            st.revision = 1
            g.smokeStates["dom"] = st

            var ball = Entity(id: "ball", mesh: "sphere", position: D3(0, 2, 0), scale: V3(0.4, 0.4, 0.4), body: Body(mass: 1))
            ball.velocity = initialVel
            try g.upsert(ball)
            for _ in 0..<ticks {
                // Keep uniform velocity to avoid boundary dropoff across ticks.
                g.smokeStates["dom"] = st
                g.step(ticks: 1)
            }
            return try XCTUnwrap(g.entities["ball"]).velocity
        }

        let vOff = try runRigid(drag: nil, ticks: 10)
        let vZero = try runRigid(drag: 0, ticks: 10)
        let vOn = try runRigid(drag: 8.0, ticks: 10)
        let vClamp = try runRigid(drag: 100.0, ticks: 1)
        XCTAssertEqual(vOff.x, 0, accuracy: 1e-6)
        XCTAssertEqual(vZero.x, 0, accuracy: 1e-6)
        XCTAssertGreaterThan(vOn.x, 2.0, "Body should accelerate in +X smoke flow")
        XCTAssertLessThanOrEqual(vOn.x, 10.01)
        XCTAssertGreaterThan(vClamp.x, 0)
        XCTAssertLessThanOrEqual(vClamp.x, 10.0 + 1e-4, "Extreme drag must clamp without overshooting smoke velocity")

        // Sleeping rigid body: outside stays asleep, inside wakes.
        let sleepGame = Game(seed: 2, terrain: false)
        sleepGame.usesRecordedAudio = false
        try sleepGame.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(40, 1, 40), solid: true))
        try sleepGame.upsert(Entity(id: "far", position: D3(10, 0.5, 0), body: Body(mass: 1)))
        try sleepGame.upsert(Entity(id: "near", position: D3(0, 0.5, 0), body: Body(mass: 1)))
        var plume = Entity(id: "plume", mesh: "cube", position: D3(0, 1.5, 0), scale: V3(3, 3, 3))
        plume.smokeVolume = SmokeVolume(resolution: [10, 10, 10], dragStrength: 20.0)
        try sleepGame.upsert(plume)
        sleepGame.step(ticks: 120)
        XCTAssertTrue(sleepGame.physicsRest.sleeping("far"), "far body should settle to sleep")
        XCTAssertTrue(sleepGame.physicsRest.sleeping("near"), "near body should settle to sleep")

        var pst = SmokeGridState(nx: 10, ny: 10, nz: 10)
        pst.density = [Float](repeating: 2.0, count: pst.density.count)
        pst.u = [Float](repeating: 8.0, count: pst.u.count)
        pst.hasActiveContent = true
        pst.revision = 1
        sleepGame.smokeStates["plume"] = pst
        sleepGame.step(ticks: 1)
        XCTAssertFalse(sleepGame.physicsRest.sleeping("near"), "Body inside active plume must wake")
        XCTAssertTrue(sleepGame.physicsRest.sleeping("far"), "Body outside plume must remain asleep")

        // Deformable cloth sheet pushed by horizontal smoke drag.
        func runCloth(drag: Float?) throws -> Double {
            let g = Game(seed: 4, terrain: false)
            g.usesRecordedAudio = false
            g.physics.gravity = 0
            try g.modelShape(ShapeRecipe(kind: "plane", radius: 0.6, height: 1.2, segments: 6), as: "flag")
            var sheet = Entity(id: "sheet", mesh: "flag", position: D3(0, 2, 0), pitch: .pi / 2)
            var def = Deformable(kind: .cloth)
            def.gravity = 0
            def.windResponse = 0
            sheet.deformable = def
            try g.upsert(sheet)

            var dom = Entity(id: "windBox", mesh: "cube", position: D3(0, 2, 0), scale: V3(4, 4, 4))
            dom.smokeVolume = SmokeVolume(resolution: [10, 10, 10], buoyancy: 0, smokeWeight: 0,
                                          dissolve: 0, cooling: 0, dragStrength: drag)
            try g.upsert(dom)
            var st = SmokeGridState(nx: 10, ny: 10, nz: 10)
            st.density = [Float](repeating: 2.0, count: st.density.count)
            st.u = [Float](repeating: 12.0, count: st.u.count)
            st.hasActiveContent = true
            st.revision = 1
            for _ in 0..<10 {
                g.smokeStates["windBox"] = st
                g.step(ticks: 1)
            }
            let state = try XCTUnwrap(g.deformables.states["sheet"])
            return state.points.reduce(0.0) { $0 + $1.x } / Double(state.points.count)
        }
        let clothOff = try runCloth(drag: nil)
        let clothOn = try runCloth(drag: 10.0)
        XCTAssertGreaterThan(clothOn - clothOff, 0.25, "Cloth should drift in +X smoke flow")
    }

    // MARK: - 4. OpenVDB v224 export & UsdVol

    private struct ParsedVDBGrid {
        let name: String
        let gridType: String
        let compression: UInt32
        let metaStrings: [String: String]
        let metaInt64: [String: Int64]
        let metaVec3i: [String: (Int32, Int32, Int32)]
        let affineMatrix: [Double]
        let leafCount: Int
        let voxels: [SIMD3<Int32>: Float]
    }

    private func parseOpenVDB(_ data: Data) throws -> (uuid: String, grids: [ParsedVDBGrid]) {
        let b = [UInt8](data)
        var i = 0
        func need(_ n: Int) throws {
            guard i + n <= b.count else { throw NSError(domain: "VDBTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "EOF at \(i) needing \(n)"]) }
        }
        func u8() throws -> UInt8 { try need(1); defer { i += 1 }; return b[i] }
        func u32() throws -> UInt32 { try need(4); defer { i += 4 }; return b.readLE(UInt32.self, at: i) }
        func i32() throws -> Int32 { try need(4); defer { i += 4 }; return b.readLE(Int32.self, at: i) }
        func i64() throws -> Int64 { try need(8); defer { i += 8 }; return b.readLE(Int64.self, at: i) }
        func u64() throws -> UInt64 { try need(8); defer { i += 8 }; return b.readLE(UInt64.self, at: i) }
        func f32() throws -> Float { Float(bitPattern: try u32()) }
        func f64() throws -> Double { Double(bitPattern: try u64()) }
        func str() throws -> String {
            let n = Int(try u32())
            try need(n)
            defer { i += n }
            return String(decoding: b[i..<(i + n)], as: UTF8.self)
        }
        func skip(_ n: Int) throws { try need(n); i += n }

        try need(8)
        XCTAssertEqual(Array(b[0..<8]), [0x20, 0x42, 0x44, 0x56, 0x00, 0x00, 0x00, 0x00])
        i += 8
        XCTAssertEqual(try u32(), 224)
        XCTAssertEqual(try u32(), 10)
        XCTAssertEqual(try u32(), 0)
        XCTAssertEqual(try u8(), 1)
        try need(36)
        let uuid = String(decoding: b[i..<(i + 36)], as: UTF8.self)
        i += 36
        XCTAssertEqual(uuid.count, 36)
        XCTAssertEqual(Array(uuid)[8], "-")
        XCTAssertEqual(Array(uuid)[13], "-")
        XCTAssertEqual(Array(uuid)[18], "-")
        XCTAssertEqual(Array(uuid)[23], "-")

        let fileMetaCount = try u32()
        XCTAssertEqual(fileMetaCount, 0)
        let gridCount = Int(try u32())
        var grids: [ParsedVDBGrid] = []
        for _ in 0..<gridCount {
            let name = try str()
            let gType = try str()
            let instParent = try str()
            XCTAssertEqual(gType, "Tree_float_5_4_3")
            XCTAssertEqual(instParent, "")
            let gridPos = Int(try i64())
            let blockPos = Int(try i64())
            let endPos = Int(try i64())
            XCTAssertEqual(i, gridPos, "gridPos must point directly after GridDescriptor")

            let compression = try u32()
            XCTAssertEqual(compression, 0)

            let metaCount = Int(try u32())
            var ms: [String: String] = [:]
            var mi: [String: Int64] = [:]
            var mv: [String: (Int32, Int32, Int32)] = [:]
            for _ in 0..<metaCount {
                let k = try str()
                let t = try str()
                let sz = Int(try u32())
                let start = i
                switch t {
                case "string":
                    try need(sz)
                    ms[k] = String(decoding: b[i..<(i + sz)], as: UTF8.self)
                    i += sz
                case "int64":
                    XCTAssertEqual(sz, 8)
                    mi[k] = try i64()
                case "vec3i":
                    XCTAssertEqual(sz, 12)
                    mv[k] = (try i32(), try i32(), try i32())
                default:
                    try skip(sz)
                }
                XCTAssertEqual(i, start + sz)
            }

            let mapType = try str()
            XCTAssertEqual(mapType, "AffineMap")
            var mat: [Double] = []
            for _ in 0..<16 { mat.append(try f64()) }

            XCTAssertEqual(try u32(), 1) // bufferCount
            XCTAssertEqual(try f32(), 0) // background
            XCTAssertEqual(try u32(), 0) // numTiles
            let numChildren = Int(try u32())

            var leafOrigins: [(SIMD3<Int32>, [UInt64])] = []
            for _ in 0..<numChildren {
                let ox = try i32(), oy = try i32(), oz = try i32()
                var mask5: [UInt64] = []
                for _ in 0..<512 { mask5.append(try u64()) }
                try skip(512 * 8) // valueMask5
                try skip(32_768 * 4) // tile values
                for bit5 in 0..<32_768 where ((mask5[bit5 >> 6] >> (bit5 & 63)) & 1) != 0 {
                    let i4 = Int32((bit5 >> 10) & 31)
                    let j4 = Int32((bit5 >> 5) & 31)
                    let k4 = Int32(bit5 & 31)
                    var mask4: [UInt64] = []
                    for _ in 0..<64 { mask4.append(try u64()) }
                    try skip(64 * 8) // valueMask4
                    try skip(4_096 * 4) // tile values
                    for bit4 in 0..<4_096 where ((mask4[bit4 >> 6] >> (bit4 & 63)) & 1) != 0 {
                        let lx = Int32((bit4 >> 8) & 15)
                        let ly = Int32((bit4 >> 4) & 15)
                        let lz = Int32(bit4 & 15)
                        var lMask: [UInt64] = []
                        var active = false
                        for _ in 0..<8 {
                            let w = try u64()
                            if w != 0 { active = true }
                            lMask.append(w)
                        }
                        XCTAssertTrue(active, "Empty leaf node should have been omitted")
                        let origin = SIMD3<Int32>(ox + (i4 << 7) + (lx << 3),
                                                  oy + (j4 << 7) + (ly << 3),
                                                  oz + (k4 << 7) + (lz << 3))
                        leafOrigins.append((origin, lMask))
                    }
                }
            }
            XCTAssertEqual(i, blockPos, "blockPos must point directly before leaf buffers")

            var voxels: [SIMD3<Int32>: Float] = [:]
            for (origin, topoMask) in leafOrigins {
                var bufMask: [UInt64] = []
                for _ in 0..<8 { bufMask.append(try u64()) }
                XCTAssertEqual(bufMask, topoMask)
                for off in 0..<512 {
                    let v = try f32()
                    let isOn = ((bufMask[off >> 6] >> (off & 63)) & 1) != 0
                    if isOn {
                        let c = SIMD3<Int32>(origin.x + Int32((off >> 6) & 7),
                                             origin.y + Int32((off >> 3) & 7),
                                             origin.z + Int32(off & 7))
                        voxels[c] = v
                    } else {
                        XCTAssertEqual(v, 0)
                    }
                }
            }
            XCTAssertEqual(i, endPos, "endPos must point directly after leaf buffers")
            grids.append(ParsedVDBGrid(name: name, gridType: gType, compression: compression,
                                       metaStrings: ms, metaInt64: mi, metaVec3i: mv,
                                       affineMatrix: mat, leafCount: leafOrigins.count, voxels: voxels))
        }
        XCTAssertEqual(i, b.count, "Parser must consume the entire VDB file")
        return (uuid, grids)
    }

    func testOpenVDBLongAxesAndPartialLeaves() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let game = Game(seed: 5, terrain: false)
        var domain = Entity(id: "wide", mesh: "cube", position: .zero)
        domain.smokeVolume = SmokeVolume(resolution: [255, 17, 9], kind: .fireAndSmoke)
        try game.upsert(domain)
        var state = SmokeGridState(nx: 255, ny: 17, nz: 9)
        let last = state.cellCount - 1
        state.density[127] = 1.25
        state.density[128] = 2.5
        state.temperature[last] = 3.75
        state.fuel[last] = 4.5
        state.hasActiveContent = true
        game.smokeStates["wide"] = state
        let url = dir.appendingPathComponent("wide.vdb")
        let report = try game.exportSmokeVDB(entity: "wide", to: url)
        XCTAssertEqual(report.resolution, [255, 17, 9])
        XCTAssertEqual(report.activeVoxels, 4)
        let grids = try parseOpenVDB(Data(contentsOf: url)).grids
        guard grids.count == 3 else { return XCTFail("Expected density, temperature and fuel") }
        XCTAssertEqual(grids[0].voxels[SIMD3<Int32>(127, 0, 0)], 1.25)
        XCTAssertEqual(grids[0].voxels[SIMD3<Int32>(128, 0, 0)], 2.5)
        XCTAssertEqual(grids[1].voxels[SIMD3<Int32>(254, 16, 8)], 3.75)
        XCTAssertEqual(grids[2].voxels[SIMD3<Int32>(254, 16, 8)], 4.5)
    }

    func testOpenVDBv224ExportAndUsdVol() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let game = Game(seed: 5, terrain: false)
        game.usesRecordedAudio = false
        var dom = Entity(id: "plume-01", mesh: "cube", position: D3(2, 3, -1), scale: V3(4, 2, 6))
        dom.smokeVolume = SmokeVolume(resolution: [16, 8, 12], kind: .fireAndSmoke)
        try game.upsert(dom)

        var st = SmokeGridState(nx: 16, ny: 8, nz: 12)
        func set(_ arr: inout [Float], _ x: Int, _ y: Int, _ z: Int, _ val: Float) {
            arr[z * 16 * 8 + y * 16 + x] = val
        }
        set(&st.density, 1, 2, 3, 1.25)
        set(&st.density, 15, 7, 11, 0.5)
        set(&st.temperature, 1, 2, 3, 2.75)
        set(&st.fuel, 9, 4, 2, 3.5)
        st.hasActiveContent = true
        st.revision = 1
        game.smokeStates["plume-01"] = st

        let vdbA = dir.appendingPathComponent("a.vdb")
        let vdbB = dir.appendingPathComponent("b.vdb")
        let t0 = Date()
        let rep = try game.exportSmokeVDB(entity: "plume-01", to: vdbA)
        print(String(format: "[SmokeW2] Export VDB 16x8x12: %.2f ms, %d bytes, %d leaves, %d active voxels",
                     Date().timeIntervalSince(t0) * 1000.0, rep.bytes, rep.leafNodes, rep.activeVoxels))
        try game.exportSmokeVDB(entity: "plume-01", to: vdbB)
        let dataA = try Data(contentsOf: vdbA)
        let dataB = try Data(contentsOf: vdbB)
        XCTAssertEqual(dataA, dataB, "OpenVDB export must be deterministic")

        let parsed = try parseOpenVDB(dataA)
        XCTAssertEqual(parsed.grids.map(\.name), ["density", "temperature", "fuel"])
        let dGrid = parsed.grids[0]
        XCTAssertEqual(dGrid.leafCount, 2, "Only 2 non-empty leaves should be emitted for 2 distant voxels")
        XCTAssertEqual(dGrid.voxels.count, 2)
        XCTAssertEqual(dGrid.voxels[SIMD3<Int32>(1, 2, 3)], 1.25)
        XCTAssertEqual(dGrid.voxels[SIMD3<Int32>(15, 7, 11)], 0.5)
        XCTAssertEqual(dGrid.metaStrings["class"], "fog volume")
        XCTAssertEqual(dGrid.metaInt64["file_voxel_count"], 2)
        XCTAssertEqual(parsed.grids[1].voxels[SIMD3<Int32>(1, 2, 3)], 2.75)
        XCTAssertEqual(parsed.grids[2].voxels[SIMD3<Int32>(9, 4, 2)], 3.5)

        // Check world-space AffineMap places voxel (1, 2, 3) at exact cell center.
        let m = dGrid.affineMatrix
        let wx = 1.0 * m[0] + 2.0 * m[4] + 3.0 * m[8] + m[12]
        let wy = 1.0 * m[1] + 2.0 * m[5] + 3.0 * m[9] + m[13]
        let wz = 1.0 * m[2] + 2.0 * m[6] + 3.0 * m[10] + m[14]
        XCTAssertEqual(wx, 2.0 + ((1.5 / 16.0) - 0.5) * 4.0, accuracy: 1e-12)
        XCTAssertEqual(wy, 3.0 + ((2.5 / 8.0) - 0.5) * 2.0, accuracy: 1e-12)
        XCTAssertEqual(wz, -1.0 + ((3.5 / 12.0) - 0.5) * 6.0, accuracy: 1e-12)

        // Errors for missing entity or non-smoke entity.
        XCTAssertThrowsError(try game.exportSmokeVDB(entity: "nope", to: vdbA))
        try game.upsert(Entity(id: "cube", position: .zero))
        XCTAssertThrowsError(try game.exportSmokeVDB(entity: "cube", to: vdbA))

        // Empty domain exports valid 0-leaf grids.
        var emptyDom = Entity(id: "empty", position: .zero, scale: V3(2, 2, 2))
        emptyDom.smokeVolume = SmokeVolume(resolution: [8, 8, 8], kind: .smoke)
        try game.upsert(emptyDom)
        let emptyURL = dir.appendingPathComponent("empty.vdb")
        let emptyRep = try game.exportSmokeVDB(entity: "empty", to: emptyURL)
        XCTAssertEqual(emptyRep.grids, ["density", "temperature"])
        XCTAssertEqual(emptyRep.leafNodes, 0)
        XCTAssertEqual(emptyRep.activeVoxels, 0)
        _ = try parseOpenVDB(Data(contentsOf: emptyURL))

        // USDExport emits UsdVol Volume + OpenVDBAsset referencing ./plume_01.vdb.
        let pkg = try game.exportUSD()
        XCTAssertTrue(pkg.layer.contains("def Volume \"plume_01\""))
        XCTAssertTrue(pkg.layer.contains("rel field:density = </World/plume_01/density>"))
        XCTAssertTrue(pkg.layer.contains("rel field:temperature = </World/plume_01/temperature>"))
        XCTAssertTrue(pkg.layer.contains("rel field:fuel = </World/plume_01/fuel>"))
        XCTAssertTrue(pkg.layer.contains("def OpenVDBAsset \"density\""))
        XCTAssertTrue(pkg.layer.contains("asset filePath = @./plume_01.vdb@"))
        XCTAssertEqual(pkg.files.count, 1)
        XCTAssertEqual(pkg.files[0].path, "plume_01.vdb")

        // Verify USD companion VDB uses local-space [-0.5, 0.5]^3 transform (no double-transform).
        let usdVDB = try parseOpenVDB(pkg.files[0].data)
        let lm = usdVDB.grids[0].affineMatrix
        let lx = 1.0 * lm[0] + 2.0 * lm[4] + 3.0 * lm[8] + lm[12]
        let ly = 1.0 * lm[1] + 2.0 * lm[5] + 3.0 * lm[9] + lm[13]
        let lz = 1.0 * lm[2] + 2.0 * lm[6] + 3.0 * lm[10] + lm[14]
        XCTAssertEqual(lx, (1.5 / 16.0) - 0.5, accuracy: 1e-12)
        XCTAssertEqual(ly, (2.5 / 8.0) - 0.5, accuracy: 1e-12)
        XCTAssertEqual(lz, (3.5 / 12.0) - 0.5, accuracy: 1e-12)

        // Write .usda and .usdz and verify companion .vdb exists in both.
        let usdaURL = dir.appendingPathComponent("scene.usda")
        let usdzURL = dir.appendingPathComponent("scene.usdz")
        try pkg.write(to: usdaURL)
        try pkg.write(to: usdzURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("plume_01.vdb").path))
        let zipEntries = try USDZip.entries(Data(contentsOf: usdzURL))
        XCTAssertTrue(zipEntries.contains(where: { $0.name == "plume_01.vdb" }))

        // Opting out omits UsdVol and .vdb.
        var noVol = USDExportOptions()
        noVol.exportVolumes = false
        let noVolPkg = try game.exportUSD(noVol)
        XCTAssertFalse(noVolPkg.layer.contains("def Volume"))
        XCTAssertTrue(noVolPkg.files.isEmpty)

        // Validate emitted .usda syntax with /usr/bin/usdcat on macOS when present.
        #if os(macOS)
        let usdcatPath = "/usr/bin/usdcat"
        if FileManager.default.isExecutableFile(atPath: usdcatPath) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: usdcatPath)
            proc.arguments = [usdaURL.path]
            let errPipe = Pipe()
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = errPipe
            try proc.run()
            let err = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            proc.waitUntilExit()
            XCTAssertEqual(proc.terminationStatus, 0, "usdcat failed: \(err)")
        }
        #endif
    }

    func testAnimatedUsdVolAndAmbientFogWithLiveGrid() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Live grid + ambientDensity > 0 must add ambient fog without mutating smokeStates.
        let fogGame = Game(seed: 7, terrain: false)
        fogGame.usesRecordedAudio = false
        var fogDom = Entity(id: "fog", mesh: "cube", position: D3(0, 1, 0), scale: V3(2, 2, 2))
        fogDom.smokeVolume = SmokeVolume(resolution: [8, 8, 8], kind: .smoke, ambientDensity: 0.25, noiseAmount: 0)
        try fogGame.upsert(fogDom)
        var live = SmokeGridState(nx: 8, ny: 8, nz: 8)
        let idx = 3 * 64 + 2 * 8 + 1
        live.density[idx] = 1.25
        live.hasActiveContent = true
        live.revision = 1
        fogGame.smokeStates["fog"] = live

        let fogURL = dir.appendingPathComponent("fog.vdb")
        let fogRep = try fogGame.exportSmokeVDB(entity: "fog", to: fogURL)
        XCTAssertEqual(fogRep.activeVoxels, 8 * 8 * 8)
        let parsedFog = try parseOpenVDB(Data(contentsOf: fogURL))
        let densityGrid = try XCTUnwrap(parsedFog.grids.first { $0.name == "density" })
        XCTAssertEqual(densityGrid.voxels[SIMD3<Int32>(1, 2, 3)] ?? -1, 1.5, accuracy: 1e-6)
        XCTAssertEqual(densityGrid.voxels[SIMD3<Int32>(0, 0, 0)] ?? -1, 0.25, accuracy: 1e-6)
        XCTAssertEqual(fogGame.smokeStates["fog"]?.density[idx] ?? -1, 1.25, accuracy: 1e-6, "Export must not mutate live smoke state")
        XCTAssertEqual(fogGame.smokeStates["fog"]?.density[0] ?? -1, 0, accuracy: 1e-6)

        // 2. Multi-tick USD export preserves per-sample VDBs with filePath.timeSamples (and deduplicates static ticks).
        let animGame = Game(seed: 8, terrain: false)
        animGame.usesRecordedAudio = false
        var dom = Entity(id: "plume", mesh: "cube", position: D3(0, 1, 0), scale: V3(2, 2, 2))
        dom.smokeVolume = SmokeVolume(resolution: [8, 8, 8], kind: .smoke)
        try animGame.upsert(dom)
        var em = Entity(id: "em", mesh: "sphere", position: D3(0, 0.6, 0), scale: V3(0.5, 0.5, 0.5), hidden: true)
        em.smokeEmitter = SmokeEmitter(shape: .sphere, density: 2.0, temperature: 2.0, fuel: 0,
                                       velocity: V3(0, 2.0, 0), noise: 0.1, rate: 25.0)
        try animGame.upsert(em)
        animGame.step(ticks: 2)

        let pkg = try animGame.exportUSD(USDExportOptions(ticks: 4, stride: 2))
        XCTAssertTrue(pkg.layer.contains("asset filePath.timeSamples = {"), "Animated smoke must emit filePath.timeSamples")
        let vdbFiles = pkg.files.filter { $0.path.hasSuffix(".vdb") }
        XCTAssertEqual(vdbFiles.map(\.path), ["plume.0000.vdb", "plume.0002.vdb", "plume.0004.vdb"])
        XCTAssertNotEqual(vdbFiles[0].data, vdbFiles[1].data)
        XCTAssertNotEqual(vdbFiles[1].data, vdbFiles[2].data)

        // Static ambient-only fog over multiple ticks deduplicates to a single .vdb file.
        let pureFog = Game(seed: 9, terrain: false)
        pureFog.usesRecordedAudio = false
        var pureDom = Entity(id: "fog", mesh: "cube", position: D3(0, 1, 0), scale: V3(2, 2, 2))
        pureDom.smokeVolume = SmokeVolume(resolution: [8, 8, 8], kind: .smoke, ambientDensity: 0.25, noiseAmount: 0)
        try pureFog.upsert(pureDom)
        let staticPkg = try pureFog.exportUSD(USDExportOptions(ticks: 4, stride: 2))
        XCTAssertEqual(staticPkg.files.filter { $0.path.hasSuffix(".vdb") }.map(\.path), ["fog.vdb"])
        XCTAssertTrue(staticPkg.layer.contains("asset filePath = @./fog.vdb@"))

        // 3. Domain starting empty at tick 0 preserves the initial empty VDB so USD does not hold later smoke backward.
        let delayed = Game(seed: 10, terrain: false)
        delayed.usesRecordedAudio = false
        var dDom = Entity(id: "delayed", mesh: "cube", position: D3(0, 1, 0), scale: V3(2, 2, 2))
        dDom.smokeVolume = SmokeVolume(resolution: [8, 8, 8], kind: .smoke)
        try delayed.upsert(dDom)
        var dEm = Entity(id: "em", mesh: "sphere", position: D3(0, 0.6, 0), scale: V3(0.5, 0.5, 0.5), hidden: true)
        dEm.smokeEmitter = SmokeEmitter(shape: .sphere, density: 2.0, temperature: 2.0, fuel: 0,
                                        velocity: V3(0, 2.0, 0), noise: 0.1, rate: 25.0)
        try delayed.upsert(dEm)
        // Always-empty sibling must still emit no Volume prim or VDB file.
        var emptyDom = Entity(id: "alwaysEmpty", mesh: "cube", position: D3(10, 1, 0), scale: V3(2, 2, 2))
        emptyDom.smokeVolume = SmokeVolume(resolution: [8, 8, 8], kind: .smoke)
        try delayed.upsert(emptyDom)
        let delayedPkg = try delayed.exportUSD(USDExportOptions(ticks: 4, stride: 2))
        let delayedFiles = delayedPkg.files.filter { $0.path.hasSuffix(".vdb") }
        XCTAssertEqual(delayedFiles.map(\.path), ["delayed.0000.vdb", "delayed.0002.vdb", "delayed.0004.vdb"])
        XCTAssertFalse(delayedPkg.layer.contains("def Volume \"alwaysEmpty\""))
        let parsed0 = try parseOpenVDB(delayedFiles[0].data)
        let parsed2 = try parseOpenVDB(delayedFiles[1].data)
        XCTAssertEqual(parsed0.grids.first?.voxels.count, 0, "Initial tick-0 VDB must be empty before emission starts")
        XCTAssertGreaterThan(parsed2.grids.first?.voxels.count ?? 0, 0, "Tick-2 VDB must contain emitted smoke")

        #if os(macOS)
        let animURL = dir.appendingPathComponent("anim.usda")
        try pkg.write(to: animURL)
        let usdcatPath = "/usr/bin/usdcat"
        if FileManager.default.isExecutableFile(atPath: usdcatPath) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: usdcatPath)
            proc.arguments = [animURL.path]
            let errPipe = Pipe()
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = errPipe
            try proc.run()
            let err = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            proc.waitUntilExit()
            XCTAssertEqual(proc.terminationStatus, 0, "usdcat failed on animated volume: \(err)")
        }
        #endif
    }
}
