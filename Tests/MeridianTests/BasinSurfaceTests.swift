import XCTest
@testable import Meridian

final class BasinSurfaceTests: XCTestCase {
    // Two by two exercises all shoreline turns, both saddle configurations,
    // the half-cell wall extension, isolated pools and a dry island.
    func testEveryWetDryMaskStaysInsideTheWetCells() throws {
        for mask in 0..<16 {
            let heights: [Float] = (0..<4).map { mask & (1 << $0) == 0 ? 4 : 0 }
            let settings = BasinSettings(columns: 2, rows: 2, cellSize: 1, level: 1, bed: heights)
            let surface = BasinSurface.mesh(state: BasinState(settings: settings), settings: settings)
            if mask == 0 { XCTAssertNil(surface); continue }
            let mesh = try XCTUnwrap(surface)
            XCTAssertEqual(Set(mesh.vertices.map(\.position)).count, mesh.vertices.count)
            XCTAssertEqual(Set(mesh.indices).count, mesh.vertices.count)
            var area: Float = 0
            var edges = Set<UInt64>()
            for v in mesh.vertices {
                XCTAssertEqual(v.position.y, 1)
                XCTAssertEqual(v.normal, V3(0, 1, 0))
                XCTAssertEqual(v.uv, .zero)
                XCTAssertLessThanOrEqual(max(abs(v.position.x), abs(v.position.z)), 1)
            }
            for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = mesh.vertices[Int(mesh.indices[i])].position
                let b = mesh.vertices[Int(mesh.indices[i + 1])].position
                let c = mesh.vertices[Int(mesh.indices[i + 2])].position
                let normal = cross(b - a, c - a)
                XCTAssertGreaterThan(normal.y, 0)
                area += normal.y * 0.5
                for j in 0..<3 {
                    let u = mesh.indices[i + j], v = mesh.indices[i + (j + 1) % 3]
                    XCTAssertTrue(edges.insert(UInt64(u) << 32 | UInt64(v)).inserted)
                }
                // Any triangle extending inside a dry quadrant is a leak.
                for aWeight in 1...6 {
                    for bWeight in 1...(7 - aWeight) {
                        let p = c + ((a - c) * Float(aWeight) + (b - c) * Float(bWeight)) / 8
                        let index = (p.x < 0 ? 0 : 1) + (p.z < 0 ? 0 : 2)
                        XCTAssertEqual(heights[index], 0, "mask \(mask), position \(p)")
                    }
                }
            }
            let diagonal = mask == 6 || mask == 9
            let expected = Float(mask.nonzeroBitCount)
            XCTAssertEqual(area, expected, accuracy: diagonal ? 0.16 : 1e-5)
            if diagonal {
                XCTAssertTrue(mesh.vertices.allSatisfy { abs($0.position.x) + abs($0.position.z) > 0.1 })
            }
        }
    }

    func testHighWallKeepsDifferentWaterLevelsSeparate() throws {
        let wall = BasinPatch(center: V2(0.25, 0), size: V2(0.5, 2), height: 5)
        let s = BasinSettings(columns: 8, rows: 4, cellSize: 0.5, level: 0.75, patches: [wall])
        var state = BasinState(settings: s)
        for z in 0..<s.rows {
            for x in 5..<s.columns {
                state.addWater(-0.125, at: s.center(column: x, row: z), radius: 0.2, settings: s)
            }
        }
        let mesh = try XCTUnwrap(BasinSurface.mesh(state: state, settings: s))
        XCTAssertTrue(mesh.vertices.contains { $0.position.x == 0 })
        XCTAssertTrue(mesh.vertices.contains { $0.position.x == 0.5 })
        for v in mesh.vertices {
            XCTAssertTrue(v.position.x <= 0 || v.position.x >= 0.5)
            XCTAssertEqual(v.position.y, v.position.x <= 0 ? 0.75 : 0.25)
            XCTAssertEqual(v.normal, V3(0, 1, 0))
        }
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let xs = (i..<(i + 3)).map { mesh.vertices[Int(mesh.indices[$0])].position.x }
            XCTAssertTrue(xs.allSatisfy { $0 <= 0 } || xs.allSatisfy { $0 >= 0.5 })
        }
    }

    func testWavePeakAndAirTrackTheSolvedSurface() throws {
        let s = BasinSettings(columns: 7, rows: 7, cellSize: 0.5, level: 1)
        var state = BasinState(settings: s)
        state.addWater(0.125, at: .zero, radius: 0.2, settings: s)
        let still = try XCTUnwrap(BasinSurface.mesh(state: state, settings: s))
        XCTAssertEqual(still.vertices.map(\.position.y).max(), 1.5)
        XCTAssertTrue(still.vertices.allSatisfy { $0.uv == .zero && abs(length($0.normal) - 1) < 0.00001 })
        XCTAssertTrue(still.vertices.contains { $0.normal.y < 0.99 })
        state.addVelocity(V2(5, 0), at: .zero, radius: 0.2, settings: s)
        let earth = try XCTUnwrap(BasinSurface.mesh(state: state, settings: s))
        let moon = try XCTUnwrap(BasinSurface.mesh(state: state, settings: s, physics: WorldPhysics(gravity: 1.62)))
        let crest = try XCTUnwrap(earth.vertices.firstIndex { $0.position.y == 1.5 })
        XCTAssertEqual(earth.vertices[crest].uv.x, 5)
        XCTAssertGreaterThan(earth.vertices[crest].uv.y, 0)
        XCTAssertGreaterThan(moon.vertices[crest].uv.y, earth.vertices[crest].uv.y)
        XCTAssertTrue(earth.vertices.allSatisfy { (0...1).contains($0.uv.y) })
    }

    func testMapTransformAdvectsTheCurrentButNeverAddsFoamToUniformFlow() throws {
        let s = BasinSettings(columns: 6, rows: 3, cellSize: 0.2, initialVelocity: V2(1.25, -0.5))
        let state = BasinState(settings: s)
        let mapping = UVMapping(projection: .planar, scale: V2(2, -3), offset: V2(0.125, 0.25), rotation: .pi / 2)
        let mesh = try XCTUnwrap(BasinSurface.mesh(state: state, settings: s, mapping: mapping))
        XCTAssertEqual(mesh.vertices.count, (s.columns + 2) * (s.rows + 2))
        for v in mesh.vertices {
            XCTAssertEqual(v.uv.x, 3 * v.position.z + 0.625, accuracy: 0.00001)
            XCTAssertEqual(v.uv.y, 2 * v.position.x + 0.75, accuracy: 0.00001)
            XCTAssertEqual(v.liquidSample.x, sqrtf(1.25 * 1.25 + 0.25), accuracy: 0.002)
            XCTAssertEqual(v.liquidSample.y, 0)
            XCTAssertEqual(v.liquidSample.z, -1.5, accuracy: 0.001)
            XCTAssertEqual(v.liquidSample.w, 2.5, accuracy: 0.001)
        }
    }

    func testDiagonalCurrentsDoNotMixAcrossTheBank() throws {
        let s = BasinSettings(columns: 2, rows: 2, cellSize: 1, bed: [0, 2, 2, 0])
        var state = BasinState(settings: s)
        state.addVelocity(V2(2, 0), at: V2(-0.5, -0.5), radius: 0.1, settings: s)
        state.addVelocity(V2(-3, 0), at: V2(0.5, 0.5), radius: 0.1, settings: s)
        let mesh = try XCTUnwrap(BasinSurface.mesh(state: state, settings: s, mapping: UVMapping()))
        for v in mesh.vertices {
            let expected: Float = v.position.x + v.position.z < 0 ? 2 : -3
            XCTAssertEqual(v.liquidSample.z, expected, accuracy: 0.001)
        }
    }

    func testIsolatedWetCellRetainsItsVelocityAtAllFourWallCorners() throws {
        let bed: [Float] = [2, 2, 2, 2, 0, 2, 2, 2, 2]
        let s = BasinSettings(columns: 3, rows: 3, cellSize: 1, initialVelocity: V2(1, -1), bed: bed)
        let mesh = try XCTUnwrap(BasinSurface.mesh(state: BasinState(settings: s), settings: s, mapping: UVMapping()))
        let corners = mesh.vertices.filter { abs($0.position.x) == 0.5 && abs($0.position.z) == 0.5 }
        XCTAssertEqual(corners.count, 4)
        for v in corners {
            XCTAssertEqual(v.liquidSample.z, 1, accuracy: 0.001)
            XCTAssertEqual(v.liquidSample.w, -1, accuracy: 0.001)
        }
    }

    func testAnAdvancingFrontMeetsTheDryBedWithoutASecondHiddenSheet() throws {
        let s = BasinSettings(columns: 6, rows: 3, cellSize: 0.25, fillMax: V2(0.5, 1))
        let state = BasinState(settings: s)
        let mesh = try XCTUnwrap(BasinSurface.mesh(state: state, settings: s))
        let front = mesh.vertices.filter { $0.position.x == 0 }
        XCTAssertEqual(front.count, s.rows + 2)
        XCTAssertTrue(front.allSatisfy { $0.position.y == 0 })
        XCTAssertTrue(mesh.vertices.allSatisfy { $0.position.x <= 0 && $0.normal.y > 0 })
        XCTAssertNil(BasinSurface.mesh(state: state, settings: BasinSettings()))
        XCTAssertNil(BasinSurface.mesh(state: state, settings: s, mapping: UVMapping(scale: .zero)))
    }

    func testSurgeMovesAroundThePierAndKeepsCellElevationsAndSpeeds() throws {
        let pier = BasinPatch(center: .zero, size: V2(0.4, 0.6), height: 4)
        let s = BasinSettings(columns: 32, rows: 16, cellSize: 0.1, level: 0.6,
                              fillMax: V2(0.375, 1), patches: [pier])
        var state = BasinState(settings: s)
        for _ in 0..<24 { state.step(settings: s) }
        let mesh = try XCTUnwrap(BasinSurface.mesh(state: state, settings: s))
        XCTAssertTrue(mesh.vertices.contains { $0.position.x > 0.25 && $0.uv.x > 0.25 })
        XCTAssertTrue(mesh.vertices.contains { $0.uv.y > 0.01 })
        var centers = 0
        for v in mesh.vertices {
            XCTAssertTrue(abs(v.position.x) >= 0.1999 || abs(v.position.z) >= 0.2999)
            XCTAssertGreaterThan(v.normal.y, 0)
            let p = V2(v.position.x, v.position.z)
            let f = (p + s.size * 0.5) / s.cellSize - 0.5
            if abs(f.x.rounded() - f.x) < 1e-4 && abs(f.y.rounded() - f.y) < 1e-4 {
                let sample = try XCTUnwrap(state.sample(at: p, settings: s))
                XCTAssertEqual(v.position.y, sample.elevation, accuracy: 1e-5)
                XCTAssertEqual(v.uv.x, (sample.velocity * sample.velocity).sum().squareRoot(), accuracy: 1e-5)
                centers += 1
            }
        }
        XCTAssertEqual(centers, state.report(settings: s).wetCells)
    }

    func testMaximumBasinKeepsFullWidthVertexIndices() throws {
        let s = BasinSettings(columns: 256, rows: 256)
        let mesh = try XCTUnwrap(BasinSurface.mesh(state: BasinState(settings: s), settings: s))
        XCTAssertEqual(mesh.vertices.count, 258 * 258)
        XCTAssertEqual(mesh.indices.count, 6 * 257 * 257)
        XCTAssertEqual(mesh.indices.max(), UInt32(mesh.vertices.count - 1))
    }

    func testDetailRoundsAJumpWithoutRingingOrCracks() throws {
        let s = BasinSettings(columns: 10, rows: 8, cellSize: 0.25, level: 0.25, highResolution: true)
        var state = BasinState(settings: s)
        for z in 0..<s.rows {
            for x in 0..<(s.columns / 2) {
                state.addWater(0.03125, at: s.center(column: x, row: z), radius: 0.1, settings: s)
            }
        }
        let before = state.report(settings: s)
        let mesh = try XCTUnwrap(BasinSurface.mesh(state: state, settings: s))
        var centers = 0, sum: Double = 0
        for vertex in mesh.vertices {
            let p = vertex.position
            XCTAssertTrue((0.25...0.75).contains(p.y))
            let xy = (V2(p.x, p.z) + s.size * 0.5) / s.cellSize - 0.5
            if xy.x == xy.x.rounded() && xy.y == xy.y.rounded() {
                sum += Double(p.y)
                centers += 1
            }
        }
        XCTAssertEqual(centers, before.wetCells)
        XCTAssertEqual(sum * Double(s.cellSize * s.cellSize), before.volume, accuracy: 1e-6)
        XCTAssertEqual(before, state.report(settings: s))
        XCTAssertTrue(mesh.vertices.contains { $0.position == V3(0, 0.5, 0) })
        XCTAssertTrue(mesh.vertices.contains { $0.position.y == 0.75 })
        XCTAssertTrue(mesh.vertices.contains { $0.position.y == 0.25 })

        var boundary = Set<UInt64>()
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            for j in 0..<3 {
                let a = mesh.indices[i + j], b = mesh.indices[i + (j + 1) % 3]
                let u = mesh.vertices[Int(a)].position, v = mesh.vertices[Int(b)].position
                if max(abs(u.z), abs(v.z)) < 0.55 {
                    XCTAssertLessThan(abs(u.y - v.y), 0.25)
                }
                let reverse = UInt64(b) << 32 | UInt64(a)
                if boundary.remove(reverse) == nil { boundary.insert(UInt64(a) << 32 | UInt64(b)) }
            }
        }
        // An unmatched interior edge means an adjacent tile skipped a split.
        for edge in boundary {
            let u = mesh.vertices[Int(edge >> 32)].position, v = mesh.vertices[Int(edge & 0xffff_ffff)].position
            XCTAssertTrue((u.x == v.x && abs(u.x) == s.size.x / 2) || (u.z == v.z && abs(u.z) == s.size.y / 2))
        }
    }

    func testDetailCannotPullAnIsolatedFilmDownTheFaceOfABank() throws {
        let bank = BasinPatch(center: .zero, size: V2(0.25, 8), height: 1)
        let s = BasinSettings(columns: 9, rows: 7, cellSize: 0.25, level: 0.25, patches: [bank], highResolution: true)
        var state = BasinState(settings: s)
        for z in 0..<s.rows {
            state.addWater(0.0000625, at: s.center(column: 4, row: z), radius: 0.1, settings: s)
            state.addWater(0.03125, at: s.center(column: 3, row: z), radius: 0.1, settings: s)
            state.addVelocity(V2(0, 2), at: s.center(column: 4, row: z), radius: 0.1, settings: s)
        }
        let mesh = try XCTUnwrap(BasinSurface.mesh(state: state, settings: s, mapping: UVMapping()))
        for v in mesh.vertices {
            let p = v.position
            if p.x >= 0.125 && p.y < 1 { XCTAssertEqual(p.y, 0.25) }
            if abs(p.x) < 0.125 { XCTAssertGreaterThanOrEqual(p.y, 1) }
            XCTAssertEqual(v.liquidSample.w, p.y >= 1 ? 2 : 0, accuracy: 0.001)
            if p.y < 1 { XCTAssertEqual(v.liquidSample.y, 0) }
        }
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let ys = (i..<(i + 3)).map { mesh.vertices[Int(mesh.indices[$0])].position.y }
            XCTAssertTrue(ys.min()! >= 1 || ys.max()! < 1)
        }
    }

    func testRefinementBudget() throws {
        let profile = ProcessInfo.processInfo.environment["MERIDIAN_MEASURE_BASINS"] == "1"
        var s = BasinSettings(columns: profile ? 160 : 20, rows: profile ? 72 : 12, cellSize: 0.05,
                              level: 0.44, initialVelocity: V2(1.5, 0.25))
        var state = BasinState(settings: s)
        state.addWater(0.28, at: .zero, radius: 1.1, settings: s)
        let mapping = UVMapping(projection: .planar, scale: V2(repeating: 0.51), rotation: 0.487)
        for mode in [false, true] {
            s.highResolution = mode
            var times = [Double](), triangles = 0
            for i in 0..<(profile ? 64 : 1) {
                let start = DispatchTime.now().uptimeNanoseconds
                let mesh = try XCTUnwrap(BasinSurface.mesh(state: state, settings: s, mapping: mapping))
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                if i >= 4 { times.append(Double(elapsed) / 1e6) }
                triangles = mesh.indices.count / 3
            }
            let tiles = (s.columns + 1) * (s.rows + 1)
            XCTAssertLessThanOrEqual(triangles, tiles * (mode ? 8 : 2))
            if mode { XCTAssertGreaterThan(triangles, 2 * tiles) }
            if profile {
                times.sort()
                print("Basin mapped surface \(s.columns)x\(s.rows) detail=\(mode), \(triangles) triangles, " +
                      "median \((times[29] + times[30]) / 2) ms, p95 \(times[56]) ms")
            }
        }
    }

    func testPartialOvertoppingHasNoVerticalGapAcrossTheJoiningEdge() throws {
        let bank = BasinPatch(center: V2(0.25, 0), size: V2(0.5, 1), height: 0.5)
        var s = BasinSettings(columns: 4, rows: 4, cellSize: 0.25, level: 0.4, patches: [bank])
        var state = BasinState(settings: s)
        for z in 0..<4 {
            state.addWater(0.05 / 16, at: s.center(column: 2, row: z), radius: 0.1, settings: s)
            if z > 0 { state.addWater(0.4 / 16, at: s.center(column: 1, row: z), radius: 0.1, settings: s) }
        }
        for detail in [false, true] {
            s.highResolution = detail
            let mesh = try XCTUnwrap(BasinSurface.mesh(state: state, settings: s))
            let joining = mesh.vertices.filter { $0.position.z == -0.125 && abs($0.position.x) <= 0.125 }
            let edges = joining.filter { $0.position.x != 0 }
            let cuts = joining.filter { $0.position.x == 0 }
            XCTAssertEqual(edges.count, 2)
            XCTAssertEqual(cuts.count, 1)
            let middle = try XCTUnwrap(cuts.first)
            XCTAssertEqual(middle.position.y, edges.reduce(Float(0)) { $0 + $1.position.y } / 2, accuracy: 1e-6)
        }
    }

    func testObliqueStepReconstructsOneShoreForBothWetLayers() throws {
        // The true lip runs along x = 3.5 + z/2 in cell coordinates.
        // Sampling its height only at cell centers creates a staircase.
        let heights: [Float] = (0..<(16 * 12)).map { i in
            i % 16 >= 4 + (i / 16) / 2 ? 0.8 : 0
        }
        let s = BasinSettings(columns: 16, rows: 12, cellSize: 0.125, level: 0.25, bed: heights, highResolution: true)
        var state = BasinState(settings: s)
        for i in heights.indices where heights[i] > 0 {
            state.addWater(0.01 / 64, at: s.center(column: i % 16, row: i / 16), radius: 0.05, settings: s)
        }
        let mesh = try XCTUnwrap(BasinSurface.mesh(state: state, settings: s))
        let columns = Dictionary(grouping: mesh.vertices) { V2($0.position.x, $0.position.z) }
        var crossings = 0
        for (point, pair) in columns where pair.count > 1 {
            let cell = (point + s.size * 0.5) / s.cellSize
            if cell.y < 1 || cell.y > 11 { continue }
            XCTAssertEqual(pair.count, 2)
            XCTAssertGreaterThan(abs(pair[0].position.y - pair[1].position.y), 0.5)
            XCTAssertLessThan(abs(cell.x - 0.5 * cell.y - 3.5), 0.1)
            crossings += 1
        }
        XCTAssertGreaterThan(crossings, 12)
    }
}
