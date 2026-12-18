import Foundation
import XCTest
@testable import Meridian

/// Benchmarks and visual verification renders for multiresolution sculpting.
/// Guarded by `MERIDIAN_MULTIRES_BENCHMARKS=1` and `MERIDIAN_MULTIRES_PICTURES=<dir>`.
final class MultiresBenchmarks: XCTestCase {
    private func seconds(_ body: () throws -> Void) rethrows -> Double {
        let clock = ContinuousClock(), start = clock.now
        try body()
        let d = clock.now - start
        return Double(d.components.seconds) + Double(d.components.attoseconds) * 1e-18
    }

    private func ms(_ s: Double) -> String { String(format: "%.2f ms", s * 1000) }

    func testBenchmarks() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_MULTIRES_BENCHMARKS"] == "1",
                          "Set MERIDIAN_MULTIRES_BENCHMARKS=1 to run multires benchmarks")

        // 1. 1M-vertex parity vs plain Sculpt (ball(16) = 1,536 quads -> level 4 = 1,572,866 vertices;
        //    ball(13) = 1,014 quads -> level 5 = 1,038,338 vertices).
        let cage1M = try SculptFixtures.ball(13)
        var mr1M = try MultiresSculpt(cage: cage1M, levels: 5)
        let s1M = try mr1M.sculpt(at: 5)
        let plain1M = s1M
        print("MULTIRES 1M vertexCount:", s1M.vertexCount)

        for (label, radius) in [("10k", Float(0.272)), ("100k", Float(0.735))] {
            let samples = SculptFixtures.arc(V3(0, 1, 0), V3(1, 0, 0), from: -0.25, to: 0.25, count: 17)
            let dabs = try BrushStroke(samples: samples, radius: radius, strength: 0.5, spacing: 0.25).dabs().count
            let plainTime = try seconds {
                let session = try SculptSession(plain1M, stroke: SculptStroke(.draw, BrushStroke(radius: radius, strength: 0.5, spacing: 0.25)))
                for sample in samples { try session.add(sample) }
                _ = session.finish()
            }
            var commitTime = 0.0
            let mrTime = try seconds {
                let session = try SculptSession(try mr1M.sculpt(at: 5), stroke: SculptStroke(.draw, BrushStroke(radius: radius, strength: 0.5, spacing: 0.25)))
                for sample in samples { try session.add(sample) }
                _ = session.finish()
                var copy = mr1M
                commitTime = try seconds { try copy.commit(session.sculpt, at: 5) }
            }
            print("MULTIRES 1M dab \(label): plain=\(ms(plainTime / Double(dabs)))/dab, multires=\(ms((mrTime - commitTime) / Double(dabs)))/dab, commit=\(ms(commitTime))")
        }

        // Level step times (cached vs after lower-level edit) on 1M.
        let stepDownCached = try seconds { try mr1M.setLevel(2); _ = try mr1M.sculpt() }
        let stepUpCached = try seconds { try mr1M.setLevel(5); _ = try mr1M.sculpt() }
        var edited1M = mr1M
        var s2 = try edited1M.sculpt(at: 2)
        try s2.apply(SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, 1, 0))], radius: 0.25, strength: 0.5)))
        let commitL2 = try seconds { try edited1M.commit(s2, at: 2) }
        let stepUpEdited = try seconds { try edited1M.setLevel(5); _ = try edited1M.sculpt() }
        print("MULTIRES 1M step: down(cached)=\(ms(stepDownCached)), up(cached)=\(ms(stepUpCached)), commitL2=\(ms(commitL2)), up(after L2 edit)=\(ms(stepUpEdited))")

        // Save/load time on 1M with one stroke.
        var fileBytes = Data()
        let encodeTime = seconds { fileBytes = edited1M.fileData() }
        var decoded: MultiresSculpt?
        let decodeTime = try seconds { decoded = try MultiresSculpt(file: fileBytes) }
        print("MULTIRES 1M file: bytes=\(fileBytes.count), encode=\(ms(encodeTime)), decode=\(ms(decodeTime)), equal=\(decoded == edited1M)")

        // 2. 6,000-quad cage (6 * 32^2 = 6,144 quads) up to level 5 (6,291,458 vertices).
        let cage6k = try SculptFixtures.ball(32)
        let mr6k = try MultiresSculpt(cage: cage6k, levels: 5)
        for k in 0...5 {
            let t = try seconds { _ = try mr6k.sculpt(at: k) }
            let vc = try mr6k.vertexCount(at: k)
            let fc = try mr6k.faceCount(at: k)
            print("MULTIRES 6k L\(k): verts=\(vc), faces=\(fc), dispBytesMax=\(vc * 12), eval=\(ms(t))")
        }
        // Dab time at 6k L5 (6.29M vertices).
        let samples6k = SculptFixtures.arc(V3(0, 1, 0), V3(1, 0, 0), from: -0.1, to: 0.1, count: 9)
        let dabs6k = try BrushStroke(samples: samples6k, radius: 0.1, strength: 0.5, spacing: 0.25).dabs().count
        var commit6k = 0.0
        let t6k = try seconds {
            let session = try SculptSession(try mr6k.sculpt(at: 5), stroke: SculptStroke(.draw, BrushStroke(radius: 0.1, strength: 0.5, spacing: 0.25)))
            for s in samples6k { try session.add(s) }
            _ = session.finish()
            var copy = mr6k
            commit6k = try seconds { try copy.commit(session.sculpt, at: 5) }
        }
        print("MULTIRES 6k L5 dab: \(ms((t6k - commit6k) / Double(max(1, dabs6k))))/dab, commit=\(ms(commit6k))")

        // 3. Max level-6 cage: 6 * 26^2 = 4,056 quads -> level 6 = 16,613,378 vertices.
        let cage4k = try SculptFixtures.ball(26)
        let mr4k = try MultiresSculpt(cage: cage4k, levels: 6)
        let t4k = try seconds { _ = try mr4k.sculpt(at: 6) }
        print("MULTIRES 4056q L6: verts=\(try mr4k.vertexCount(at: 6)), eval=\(ms(t4k)), dispBytesMax=\(try mr4k.vertexCount(at: 6) * 12)")

        // 4. Skinned per-frame cost on RigFixture tube (204 quads -> L1: 818, L2: 3266, L3: 13058, L4: 52226, L5: 208898, L6: 835586).
        let game = Game(terrain: false)
        try game.modelShape(RigFixture.tube(), as: "tube")
        let tubeCage = try game.shapePolygons("tube")
        try game.createMultires("armMR", from: .polygons(tubeCage), levels: 5, path: "Models/arm.sculpt")
        try game.editMultires("armMR") { mr in
            var s = try mr.sculpt(at: 5)
            try s.apply(SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0.2, 1.5, 0))], radius: 0.1, strength: 0.5)))
            try mr.commit(s, at: 5)
        }
        try game.setSkeleton(RigFixture.arm(), named: "rig")
        var clipInstalled = false
        for level in 1...5 {
            var edit = PolyEdit(kind: "multires")
            edit.modifier.sculpt = "armMR"
            edit.modifier.level = level
            edit.modifier.renderLevel = level
            try game.modelShape(RigFixture.tube(edits: [edit]), as: "tubeMR")
            try game.setBinding(SkinBinding(shape: "tubeMR", skeleton: "rig", vertices: tubeCage.vertexCount,
                                            weights: RigFixture.blended(tubeCage)), named: "arm")
            if !clipInstalled {
                try game.setPoseClip(RigFixture.bend(), named: "Bend")
                clipInstalled = true
            }
            var hero = Entity(id: "hero", mesh: "arm", position: .zero)
            hero.animation = "Bend"
            try game.upsert(hero)
            game.step()
            _ = game.scene(forRender: true)
            let frameTime = seconds {
                game.step()
                _ = game.scene(forRender: true)
            }
            print("MULTIRES skinned L\(level): verts=\(try game.multires("armMR")!.vertexCount(at: level)), frame=\(ms(frameTime))")
        }
    }

    func testPictures() throws {
        guard let dirPath = ProcessInfo.processInfo.environment["MERIDIAN_MULTIRES_PICTURES"] else {
            throw XCTSkip("Set MERIDIAN_MULTIRES_PICTURES=<dir> to render verification PNGs")
        }
        let dir = URL(fileURLWithPath: dirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        func save(_ sculpt: Sculpt, _ name: String, yaw: Float = 0.45, pitch: Float = -0.08, size: Int = 512) throws {
            let png = try SculptFixtures.picture(sculpt, yaw: yaw, pitch: pitch, size: size, raking: true, plain: true)
            try png.write(to: dir.appendingPathComponent(name + ".png"), options: .atomic)
        }

        // 1. Head fixture original beside reprojected retopo cage at levels 1, 3, 5.
        let head = try SculptHead.load().sculpt()
        let retopo = try head.retopologized(QuadRemeshOptions(quads: 1200)).mesh
        var headMR = try MultiresSculpt(cage: retopo, levels: 5)
        var opts = MultiresReprojectOptions()
        opts.includeBase = true
        let rep = try headMR.reproject(from: head, options: opts)
        print("MULTIRES head reproject L5: verts=\(try headMR.vertexCount(at: 5)), meanErr=\(rep.meanError), maxErr=\(rep.maxError), missed=\(rep.missed), clamped=\(rep.clamped)")
        try save(head, "head-original")
        try save(try headMR.sculpt(at: 1), "head-L1")
        try save(try headMR.sculpt(at: 3), "head-L3")
        try save(try headMR.sculpt(at: 5), "head-L5")
        try save(head, "head-ear-original", yaw: 1.5, pitch: 0.0)
        try save(try headMR.sculpt(at: 5), "head-ear-L5", yaw: 1.5, pitch: 0.0)

        // 2. Bent arm with sculpted rings.
        let armCage = try RigFixture.tube(length: 2.0, radius: 0.2, rings: 17, segments: 12).polygons()
        var armMR = try MultiresSculpt(cage: armCage, levels: 3)
        let baseSmooth = try armMR.sculpt(at: 3)
        var s3 = baseSmooth
        let moved: [V4] = (0..<s3.vertexCount).map { v in
            let p = baseSmooth.position(v)
            var h: Float = 0
            for ry: Float in [0.4, 0.55, 0.7, 1.35, 1.5, 1.65] {
                let dy = p.y - ry
                h += 0.018 * expf(-(dy * dy) / (2 * 0.022 * 0.022))
            }
            return V4(p + baseSmooth.normal(v) * h, 0)
        }
        s3.vertices = SculptPages<V4>(count: moved.count, padding: .zero) { moved[$0] }
        try armMR.commit(s3, at: 3)
        try save(try armMR.sculpt(at: 3), "arm-rest", yaw: 0.0, pitch: 0.0)
        let angle: Float = 60 * .pi / 180
        let bentPos = armCage.positions.map { p -> V3 in
            let a = angle * RigFixture.lowerWeight(p, blend: 0.5)
            let rel = p - V3(0, 1, 0)
            return V3(0, 1, 0) + V3(rel.x * cosf(a) - rel.y * sinf(a), rel.x * sinf(a) + rel.y * cosf(a), rel.z)
        }
        try armMR.setCagePositions(bentPos)
        try save(try armMR.sculpt(at: 3), "arm-bent-60", yaw: 0.0, pitch: 0.0)

        // 3. Five-fingered hand reprojection.
        var handRecipe = ShapeRecipe(kind: "skin")
        handRecipe.skin = SkinGraph(
            points: [
                V3(0, 0, 0), V3(0, 0.06, 0),
                V3(-0.045, 0.075, 0), V3(-0.075, 0.115, 0),
                V3(-0.033, 0.105, 0), V3(-0.035, 0.185, 0),
                V3(-0.011, 0.110, 0), V3(-0.011, 0.200, 0),
                V3(0.011, 0.108, 0), V3(0.012, 0.190, 0),
                V3(0.033, 0.100, 0), V3(0.036, 0.165, 0),
            ],
            radii: [0.028, 0.032, 0.013, 0.010, 0.008, 0.0065, 0.008, 0.0065, 0.008, 0.0065, 0.007, 0.0055],
            links: [[0, 1], [1, 2], [2, 3], [1, 4], [4, 5], [1, 6], [6, 7], [1, 8], [8, 9], [1, 10], [10, 11]]
        )
        let hCage = try handRecipe.polygons()
        var hDense = try Sculpt(try hCage.subdivided(levels: 3))
        try hDense.apply(SculptFilter(.noise, strength: 0.5, count: 1, distance: 0.001, size: 0.015, seed: 7))
        var hMR = try MultiresSculpt(cage: hCage, levels: 3)
        let hRep = try hMR.reproject(from: hDense)
        print("MULTIRES hand reproject L3: meanErr=\(hRep.meanError), maxErr=\(hRep.maxError), missed=\(hRep.missed)")
        try save(hDense, "hand-original", yaw: 0.2, pitch: -0.15)
        try save(try hMR.sculpt(at: 3), "hand-reprojected", yaw: 0.2, pitch: -0.15)
    }
}
