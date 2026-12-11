import XCTest
@testable import Meridian

final class LiquidSurfaceTests: XCTestCase {
    /// Every directed triangle edge must occur once with a reverse partner,
    /// including at saddles and where a narrow stream breaks into droplets.
    @discardableResult
    private func verify(_ mesh: Mesh, file: StaticString = #filePath, line: UInt = #line) -> Float {
        XCTAssertFalse(mesh.indices.isEmpty, file: file, line: line)
        XCTAssertEqual(Set(mesh.vertices.map(\.position)).count, mesh.vertices.count, file: file, line: line)
        XCTAssertTrue(mesh.vertices.allSatisfy {
            abs(length($0.normal) - 1) < 0.00001 && $0.uv == V2($0.position.x, $0.position.z)
        }, file: file, line: line)
        var edges = Set<UInt64>()
        var volume: Double = 0
        var minAlignment = Float.infinity
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.vertices[Int(mesh.indices[i])]
            let b = mesh.vertices[Int(mesh.indices[i + 1])]
            let c = mesh.vertices[Int(mesh.indices[i + 2])]
            let face = cross(b.position - a.position, c.position - a.position)
            minAlignment = min(minAlignment, dot(face, a.normal + b.normal + c.normal))
            volume += Double(dot(face, a.position)) / 6
            for j in 0..<3 {
                let start = mesh.indices[i + j], end = mesh.indices[i + (j + 1) % 3]
                edges.insert(UInt64(start) << 32 | UInt64(end))
            }
        }
        XCTAssertGreaterThan(minAlignment, 0, file: file, line: line)
        XCTAssertEqual(edges.count, mesh.indices.count, file: file, line: line)
        XCTAssertTrue(edges.allSatisfy { edges.contains(($0 << 32) | ($0 >> 32)) }, file: file, line: line)
        XCTAssertGreaterThan(volume, 0, file: file, line: line)
        return Float(volume)
    }

    func testRestBlockPreservesVolumeAndSmoothFreeSurface() throws {
        let settings = LiquidSettings()
        let positions = LiquidState(settings: settings).positions
        let d = settings.spacing, rest = Float(positions.count) * d * d * d
        let top = try XCTUnwrap(positions.map(\.y).max()) + d * 0.5
        var triangles = 0
        for quality in LiquidSurface.Quality.allCases {
            let mesh = LiquidSurface.mesh(positions: positions, spacing: d, quality: quality)
            XCTAssertEqual(verify(mesh), rest, accuracy: 0.04 * rest)
            let surface = mesh.vertices.filter {
                abs($0.position.x + 0.6) < 0.29 && abs($0.position.z) < 0.29 && $0.position.y > top - d
            }
            XCTAssertGreaterThan(surface.count, 40)
            XCTAssertTrue(surface.allSatisfy { $0.normal.y > 0.995 && abs($0.position.y - top) < d * 0.04 })
            XCTAssertGreaterThan(mesh.indices.count / 3, triangles)
            triangles = mesh.indices.count / 3
        }
    }

    func testSparseDropsAreClosedAndIndependentOfGridPhase() {
        let d: Float = 0.12
        let drops = [V3.zero, V3(4.25, 0.25, 0.25) * d, V3(-5.15, 0.07, 0.91) * d]
        for quality in LiquidSurface.Quality.allCases {
            let mesh = LiquidSurface.mesh(positions: drops, spacing: d, quality: quality)
            XCTAssertEqual(verify(mesh) / (d * d * d), 3, accuracy: 0.18)
            for center in drops {
                let shell = mesh.vertices.filter { length($0.position - center) < d }
                XCTAssertGreaterThan(shell.count, 12)
                XCTAssertTrue(shell.allSatisfy { dot(normalized($0.position - center), $0.normal) > 0.92 })
            }
            for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = mesh.vertices[Int(mesh.indices[i])].position
                let b = mesh.vertices[Int(mesh.indices[i + 1])].position
                let c = mesh.vertices[Int(mesh.indices[i + 2])].position
                let center = drops.min { length(a - $0) < length(a - $1) }!
                XCTAssertGreaterThan(dot(cross(b - a, c - a), a - center), 0)
            }
        }
    }

    func testRecirculatingTroughChangesTheClosedSurface() throws {
        let pump = LiquidJet(center: V3(-0.72, -0.43, 0), radius: 0.31, velocity: V3(1.9, 3.9, 0))
        let settings = LiquidSettings(size: V3(2.4, 1.44, 0.6), fillMax: V3(1, 0.35, 1), jet: pump)
        var state = LiquidState(settings: settings)
        func extract() -> Mesh {
            LiquidSurface.mesh(positions: state.positions, spacing: settings.spacing, tankSize: settings.size)
        }
        let initial = extract()
        let rest = verify(initial)
        let level = try XCTUnwrap(initial.vertices.map(\.position.y).max())
        for _ in 0..<12 { state.step(settings: settings) }
        let moved = extract()
        XCTAssertEqual(verify(moved), rest, accuracy: 0.1 * rest)
        XCTAssertGreaterThan(try XCTUnwrap(moved.vertices.map(\.position.y).max()), level + settings.spacing)
        XCTAssertTrue(moved.vertices.allSatisfy {
            let p = $0.position, half = settings.size * 0.5
            return abs(p.x) < half.x && abs(p.y) < half.y && abs(p.z) < half.z
        })
        let copy = extract()
        XCTAssertEqual(moved.indices, copy.indices)
        XCTAssertEqual(moved.vertices.map(\.position), copy.vertices.map(\.position))
        XCTAssertEqual(moved.vertices.map(\.normal), copy.vertices.map(\.normal))
    }

    func testDomainBudgetAndInvalidInput() {
        for p: [V3] in [[], [V3(.nan, 0, 1)], [.zero, V3(repeating: .greatestFiniteMagnitude)],
                        [.zero, V3(repeating: 1000)]] {
            XCTAssertTrue(LiquidSurface.mesh(positions: p, spacing: 0.12).indices.isEmpty)
        }
        for d: Float in [0, -1, .nan, .infinity, .leastNormalMagnitude, .greatestFiniteMagnitude] {
            XCTAssertTrue(LiquidSurface.mesh(positions: [.zero], spacing: d).indices.isEmpty)
        }
        let distant = V3(repeating: Float(1 << 28))
        XCTAssertTrue(LiquidSurface.mesh(positions: [distant, distant + 32], spacing: 2).indices.isEmpty)
        XCTAssertTrue(LiquidSurface.mesh(positions: [.zero], spacing: 1, tankSize: V3(2, 0, 2)).indices.isEmpty)
        // The four-sample grid is too large, but a coarser extraction fits.
        let drops = [V3.zero, V3(repeating: 25)]
        let mesh = LiquidSurface.mesh(positions: drops, spacing: 1, quality: .bake)
        XCTAssertEqual(verify(mesh), 2, accuracy: 0.2)
    }

    func testProjectedSpacingSelectsDetailAtCloseRangeAndOnZoom() {
        typealias Quality = LiquidSurface.Quality
        // A 90-degree vertical FoV spans twice the camera distance.
        XCTAssertEqual(Quality.automatic(spacing: 0.12, distance: 2, fovY: .pi / 2), .detail)
        XCTAssertEqual(Quality.automatic(spacing: 0.12, distance: 3, fovY: .pi / 2), .live)
        XCTAssertEqual(Quality.automatic(spacing: 0.12, distance: 6, fovY: 0.55), .detail)
    }

    func testSceneUsesTheActiveCameraAndCachesEachQualityForOneTick() throws {
        let game = Game(terrain: false), center = D3(1e12, 0, -1e12)
        var tank = Entity(id: "tank", position: center)
        tank.liquid = LiquidSettings(size: V3(1.2, 0.72, 0.72))
        try game.upsert(tank)
        let near = Camera(position: center + D3(0, 0, 2), fovY: 1.1)
        let far = Camera(position: center + D3(0, 0, 12), fovY: 1.1)
        game.camera = far
        let live = try XCTUnwrap(game.scene().draws.first?.mesh)
        let detail = try XCTUnwrap(game.scene(from: near).draws.first?.mesh)
        let bake = try XCTUnwrap(game.scene(from: near, liquidQuality: .bake).draws.first?.mesh)
        XCTAssertTrue(live === game.liquidMesh("tank", quality: .live))
        XCTAssertTrue(detail === game.liquidMesh("tank", quality: .detail))
        XCTAssertTrue(bake === game.liquidMesh("tank", quality: .bake))
        XCTAssertLessThan(live.indices.count, detail.indices.count)
        XCTAssertLessThan(detail.indices.count, bake.indices.count)
        var zoom = far
        zoom.fovY = 0.3
        XCTAssertTrue(game.scene(indirect: false, from: zoom).draws.first?.mesh === detail)
        XCTAssertTrue(game.scene().draws.first?.mesh === live)
        let restored = Game(terrain: false)
        try restored.load(game.save())
        XCTAssertEqual(restored.scene(from: near).draws.first?.mesh.vertices.map(\.position),
                       detail.vertices.map(\.position))
        game.step()
        XCTAssertFalse(game.scene(from: near).draws.first?.mesh === detail)
    }
}
