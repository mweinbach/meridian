import Foundation
import XCTest
@testable import Meridian
#if canImport(MetalKit)
import Metal
#endif

/// Verifies that `HairGroom` strands (both atlas-cutout cards and fine sub-millimeter strips)
/// render visibly, respect alpha cutout, and cast shadows in CPU `RayRenderer` and Metal
/// `MetalRayRenderer`, including through `Game.scene(aspect:)` (the path Studio's Rendered viewport uses).
final class GroomPathTraceTests: XCTestCase {
    private static func lookCamera(from eye: D3, at target: D3, fovY: Float = 0.68,
                                   near: Float = 0.01, far: Float = 20) -> Camera {
        let d = normalized(V3(target - eye))
        return Camera(position: eye, yaw: atan2f(d.x, -d.z), pitch: asinf(d.y),
                      fovY: fovY, near: near, far: far)
    }

    private static func makeDocsGroomAndHead() throws -> (head: Mesh, groom: HairGroom, atlas: Texture2D) {
        let head = try ShapeRecipe(kind: "sphere", radius: 0.14, segments: 24).build()
        let surface = GroomSurface(head)
        let atlasData = try HairGroom.atlasPNG(size: 512, seed: 5, color: V3(0.28, 0.13, 0.05))
        let atlas = try Texture2D(data: atlasData)
        let sym = BrushSymmetry(mirror: ["x"])
        var groom = try HairGroom.grow(
            GroomGrowth(count: 120, length: 0.1, points: 8, width: 0.016,
                        facing: V3(0, 1, 0), facingMin: 0.25, symmetry: sym, seed: 3),
            on: surface
        )
        let combPts = [V3(0.04, 0.15, 0.08), V3(0.05, 0.16, 0.0), V3(0.05, 0.12, -0.1)]
        groom = try groom.applying(
            GroomStroke(tool: .comb, brush: BrushStroke(samples: combPts.map { BrushSample($0) },
                                                        radius: 0.12, strength: 0.9, symmetry: sym)),
            on: surface
        ).groom
        let partPts = [V3(0, 0.15, 0.1), V3(0, 0.16, 0.0), V3(0, 0.12, -0.1)]
        groom = try groom.applying(
            GroomStroke(tool: .part, brush: BrushStroke(samples: partPts.map { BrushSample($0) },
                                                        radius: 0.08, strength: 0.95, symmetry: sym),
                        amount: 0.025),
            on: surface
        ).groom
        groom = try groom.applying(
            GroomStroke(tool: .clump, brush: BrushStroke(samples: [BrushSample(V3(0.07, 0.11, -0.12))],
                                                         radius: 0.06, strength: 0.85, symmetry: sym)),
            on: surface
        ).groom
        return (head, groom, atlas)
    }

    private static func buildScene(head: Mesh, hairMesh: Mesh?, hairMaterial: Material?) -> RenderScene {
        let eye = D3(0.26, 0.34, 0.56)
        let camera = lookCamera(from: eye, at: D3(-0.04, 0.12, 0.0), fovY: 0.72)
        let shift = -V3(eye)
        let floor = Draw(
            mesh: .cube(),
            material: Material(color: V3(0.78, 0.76, 0.72), roughness: 0.85),
            offset: shift + V3(0, -0.05, 0),
            scale: V3(4, 0.1, 4)
        )
        let headDraw = Draw(
            mesh: head,
            material: Material(color: V3(0.68, 0.56, 0.48), roughness: 0.65),
            offset: shift + V3(0, 0.14, 0)
        )
        var draws = [floor, headDraw]
        if let hairMesh, let hairMaterial {
            draws.append(Draw(mesh: hairMesh, material: hairMaterial, offset: shift + V3(0, 0.14, 0)))
        }
        return RenderScene(
            camera: camera,
            draws: draws,
            sunDirection: normalized(V3(0.68, 0.66, 0.32)),
            sunColor: V3(4.2, 3.8, 3.4),
            fogDensity: 0
        )
    }

    private static func luma(_ p: V3) -> Float {
        0.2126 * p.x + 0.7152 * p.y + 0.0722 * p.z
    }

    private static func diffStats(_ a: HDRFrame, _ b: HDRFrame,
                                  rows: Range<Int>, cols: Range<Int>) -> (changed: Int, meanAbs: Double, darkened: Int) {
        var changed = 0
        var darkened = 0
        var sum = 0.0
        var count = 0
        for y in rows {
            for x in cols {
                let i = y * a.width + x
                let pa = a.pixels[i], pb = b.pixels[i]
                let d = abs(Double(pa.x - pb.x)) + abs(Double(pa.y - pb.y)) + abs(Double(pa.z - pb.z))
                sum += d / 3.0
                if d > 0.12 { changed += 1 }
                if luma(pb) - luma(pa) > 0.08 { darkened += 1 }
                count += 1
            }
        }
        return (changed, count > 0 ? sum / Double(count) : 0, darkened)
    }

    private static func save(_ frame: HDRFrame, settings: RenderSettings, dir: String?, name: String) throws {
        guard let dir else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try frame.png(settings: settings).write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    @MainActor func testCardGroomRendersCutoutAndCastsShadowsInPathTracers() async throws {
        let (head, groom, atlas) = try Self.makeDocsGroomAndHead()
        let hairMesh = try groom.build()
        XCTAssertGreaterThan(hairMesh.indexCount, 0)
        let hairMat = Material(color: V3(repeating: 1), roughness: 0.45, albedo: atlas, kind: .hair, alphaCutoff: 0.34)
        let opaqueMat = Material(color: V3(repeating: 1), roughness: 0.45, albedo: atlas, kind: .hair, alphaCutoff: 0)
        let clearTex = try Texture2D(width: 4, height: 4, pixels: [V4](repeating: V4(0.28, 0.13, 0.05, 0), count: 16))
        let clearMat = Material(color: V3(repeating: 1), roughness: 0.45, albedo: clearTex, kind: .hair, alphaCutoff: 0.34)

        let bare = Self.buildScene(head: head, hairMesh: nil, hairMaterial: nil)
        let withHair = Self.buildScene(head: head, hairMesh: hairMesh, hairMaterial: hairMat)
        let withOpaque = Self.buildScene(head: head, hairMesh: hairMesh, hairMaterial: opaqueMat)
        let withClear = Self.buildScene(head: head, hairMesh: hairMesh, hairMaterial: clearMat)

        let outDir = ProcessInfo.processInfo.environment["MERIDIAN_GROOM_PT_OUT"]
        let w = outDir != nil ? 320 : 120
        let h = outDir != nil ? 240 : 90
        let settings = try RenderSettings(width: w, height: h)
        let upperRows = 0..<(h * 65 / 100)
        let shadowRows = (h * 62 / 100)..<(h * 92 / 100)
        let shadowCols = (w * 5 / 100)..<(w * 55 / 100)
        let fullRows = 0..<h
        let fullCols = 0..<w

        // Also check Game.scene(aspect:) (the exact path Studio's Rendered viewport renders).
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("groom-pt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try groom.encoded().write(to: temp.appendingPathComponent("hair.groom.json"))
        let game = Game(terrain: false)
        try game.register(SceneAsset(kind: "groom", path: "hair.groom.json"), as: "Hair", assetRoot: temp)
        game.register(texture: atlas, as: "HairAtlas")
        game.register(mesh: head, as: "Head")
        var hairEntity = Entity(id: "hair", mesh: "Hair", position: D3(0, 0.14, 0))
        hairEntity.texture = "HairAtlas"
        hairEntity.alphaCutoff = 0.34
        hairEntity.roughness = 0.45
        try game.upsert(hairEntity)
        try game.upsert(Entity(id: "head", mesh: "Head", position: D3(0, 0.14, 0)))
        game.camera = withHair.camera
        let gameScene = game.scene(aspect: settings.renderAspect)
        let gameHairDraw = try XCTUnwrap(gameScene.allDraws.first { $0.material.kind == .hair })
        XCTAssertEqual(gameHairDraw.material.alphaCutoff, 0.34, accuracy: 1e-5)
        XCTAssertGreaterThan(gameHairDraw.mesh.indexCount, 0)

        let sw = SoftwareRenderer()
        let swHair = sw.render(withHair, settings: settings)
        let swBare = sw.render(bare, settings: settings)
        try Self.save(swHair, settings: settings, dir: outDir, name: "groom-software.png")
        try Self.save(swBare, settings: settings, dir: outDir, name: "groom-software-bare.png")

        let cpu = RayRenderer()
        let cpuSpp = outDir != nil ? 16 : 8
        let cpuBare = try cpu.render(bare, settings: settings, samples: cpuSpp, bounces: 2)
        let cpuHair = try cpu.render(withHair, settings: settings, samples: cpuSpp, bounces: 2)
        let cpuOpaque = try cpu.render(withOpaque, settings: settings, samples: 4, bounces: 1)
        let cpuCut = try cpu.render(withHair, settings: settings, samples: 4, bounces: 1)
        let cpuClear = try cpu.render(withClear, settings: settings, samples: 4, bounces: 1)
        let cpuBare4 = try cpu.render(bare, settings: settings, samples: 4, bounces: 1)
        try Self.save(cpuHair, settings: settings, dir: outDir, name: "groom-cpu-pt.png")
        try Self.save(cpuBare, settings: settings, dir: outDir, name: "groom-cpu-pt-bare.png")

        let cpuUpper = Self.diffStats(cpuHair, cpuBare, rows: upperRows, cols: fullCols)
        let cpuShadow = Self.diffStats(cpuHair, cpuBare, rows: shadowRows, cols: shadowCols)
        let cpuClearDiff = Self.diffStats(cpuClear, cpuBare4, rows: fullRows, cols: fullCols)
        let cpuCutDiff = Self.diffStats(cpuCut, cpuOpaque, rows: upperRows, cols: fullCols)
        let swUpper = Self.diffStats(swHair, swBare, rows: upperRows, cols: fullCols)
        let swShadow = Self.diffStats(swHair, swBare, rows: shadowRows, cols: shadowCols)
        let swVsCpu = Self.diffStats(swHair, cpuHair, rows: fullRows, cols: fullCols)
        if outDir != nil {
            print(String(format: "GROOM_PT sw: upper=%d shadowDark=%d | cpu(%dspp): upper=%d (mean=%.3f) shadowDark=%d clearChanged=%d cutVsOpaque=%d swVsCpu=%.3f",
                         swUpper.changed, swShadow.darkened, cpuSpp, cpuUpper.changed, cpuUpper.meanAbs, cpuShadow.darkened,
                         cpuClearDiff.changed, cpuCutDiff.changed, swVsCpu.meanAbs))
        }
        let minHair = w * h / 40
        let minShadow = w * h / 250
        XCTAssertGreaterThan(cpuUpper.changed, minHair, "CPU PT must visibly render groomed hair")
        XCTAssertGreaterThan(cpuShadow.darkened, minShadow, "CPU PT groomed hair must cast a shadow on floor/scalp")
        XCTAssertEqual(cpuClearDiff.changed, 0, "CPU PT must discard alpha=0 hair cutout cards")
        XCTAssertGreaterThan(cpuCutDiff.changed, minHair / 6, "CPU PT must apply alpha cutout instead of solid cards")

        #if canImport(MetalKit)
        let metalRaster = try AppleRenderer(backend: .classic)
        let mrHair = try metalRaster.render(withHair, settings: settings)
        let mrBare = try metalRaster.render(bare, settings: settings)
        try Self.save(mrHair, settings: settings, dir: outDir, name: "groom-metal.png")
        try Self.save(mrBare, settings: settings, dir: outDir, name: "groom-metal-bare.png")
        if MetalRayRenderer.isSupported {
            let gpu = try MetalRayRenderer()
            let gpuSpp = outDir != nil ? 32 : 8
            let gpuBare = try gpu.render(bare, settings: settings, samples: gpuSpp, bounces: 2)
            let gpuHair = try gpu.render(withHair, settings: settings, samples: gpuSpp, bounces: 2)
            let gpuOpaque = try gpu.render(withOpaque, settings: settings, samples: 4, bounces: 1)
            let gpuCut = try gpu.render(withHair, settings: settings, samples: 4, bounces: 1)
            // Render the alpha=0 and bare 4-spp comparison on fresh instances so the check
            // stays isolated from a pre-existing TLAS-shrink green-channel artifact when
            // reusing a single MetalRayRenderer after removing a draw.
            let gpuClear = try MetalRayRenderer().render(withClear, settings: settings, samples: 4, bounces: 1)
            let gpuBare4 = try MetalRayRenderer().render(bare, settings: settings, samples: 4, bounces: 1)
            try Self.save(gpuHair, settings: settings, dir: outDir, name: "groom-metal-pt.png")
            try Self.save(gpuBare, settings: settings, dir: outDir, name: "groom-metal-pt-bare.png")

            let gpuUpper = Self.diffStats(gpuHair, gpuBare, rows: upperRows, cols: fullCols)
            let gpuShadow = Self.diffStats(gpuHair, gpuBare, rows: shadowRows, cols: shadowCols)
            let gpuClearDiff = Self.diffStats(gpuClear, gpuBare4, rows: fullRows, cols: fullCols)
            let gpuCutDiff = Self.diffStats(gpuCut, gpuOpaque, rows: upperRows, cols: fullCols)
            let mrVsGpu = Self.diffStats(mrHair, gpuHair, rows: fullRows, cols: fullCols)
            let cpuVsGpu = Self.diffStats(cpuHair, gpuHair, rows: fullRows, cols: fullCols)
            if outDir != nil {
                print(String(format: "GROOM_PT metalPT(%dspp): upper=%d (mean=%.3f) shadowDark=%d clearChanged=%d cutVsOpaque=%d mrVsGpu=%.3f cpuVsGpu=%.3f",
                             gpuSpp, gpuUpper.changed, gpuUpper.meanAbs, gpuShadow.darkened,
                             gpuClearDiff.changed, gpuCutDiff.changed, mrVsGpu.meanAbs, cpuVsGpu.meanAbs))
            }
            XCTAssertGreaterThan(gpuUpper.changed, minHair, "Metal PT must visibly render groomed hair")
            XCTAssertGreaterThan(gpuShadow.darkened, minShadow, "Metal PT groomed hair must cast a shadow on floor/scalp")
            XCTAssertEqual(gpuClearDiff.changed, 0, "Metal PT must discard alpha=0 hair cutout cards")
            XCTAssertGreaterThan(gpuCutDiff.changed, minHair / 6, "Metal PT must apply alpha cutout instead of solid cards")
        }
        #endif
    }

    @MainActor func testFineStrandGroomVisibleInPathTracers() async throws {
        let head = try ShapeRecipe(kind: "sphere", radius: 0.14, segments: 24).build()
        let surface = GroomSurface(head)
        let fineGroom = try HairGroom.grow(
            GroomGrowth(count: 600, length: 0.08, points: 6, width: 0.0008,
                        facing: V3(0, 1, 0), facingMin: 0.3, seed: 7),
            on: surface
        )
        let fineMesh = try fineGroom.build()
        XCTAssertEqual(fineMesh.topology.strandColumns, 3)
        let mat = Material(color: V3(0.09, 0.04, 0.015), roughness: 0.45, kind: .hair)
        let bare = Self.buildScene(head: head, hairMesh: nil, hairMaterial: nil)
        let withFine = Self.buildScene(head: head, hairMesh: fineMesh, hairMaterial: mat)
        let outDir = ProcessInfo.processInfo.environment["MERIDIAN_GROOM_PT_OUT"]
        let settings = try RenderSettings(width: outDir != nil ? 240 : 120, height: outDir != nil ? 180 : 90)
        let rows = 0..<(settings.height * 65 / 100), cols = 0..<settings.width
        let cpu = RayRenderer()
        let cpuBare = try cpu.render(bare, settings: settings, samples: 8, bounces: 1)
        let cpuFine = try cpu.render(withFine, settings: settings, samples: 8, bounces: 1)
        let cpuDiff = Self.diffStats(cpuFine, cpuBare, rows: rows, cols: cols)
        try Self.save(cpuFine, settings: settings, dir: outDir, name: "groom-fine-cpu-pt.png")
        if outDir != nil { print("GROOM_PT_FINE cpu changed=\(cpuDiff.changed) mean=\(cpuDiff.meanAbs)") }
        XCTAssertGreaterThan(cpuDiff.changed, 20, "CPU PT must visibly render fine strand groom")
        #if canImport(MetalKit)
        let mr = try AppleRenderer(backend: .classic)
        try Self.save(try mr.render(withFine, settings: settings), settings: settings, dir: outDir, name: "groom-fine-metal.png")
        if MetalRayRenderer.isSupported {
            let gpu = try MetalRayRenderer()
            let gpuBare = try gpu.render(bare, settings: settings, samples: 16, bounces: 1)
            let gpuFine = try gpu.render(withFine, settings: settings, samples: 16, bounces: 1)
            let gpuDiff = Self.diffStats(gpuFine, gpuBare, rows: rows, cols: cols)
            try Self.save(gpuFine, settings: settings, dir: outDir, name: "groom-fine-metal-pt.png")
            if outDir != nil { print("GROOM_PT_FINE metalPT changed=\(gpuDiff.changed) mean=\(gpuDiff.meanAbs)") }
            XCTAssertGreaterThan(gpuDiff.changed, 20, "Metal PT must visibly render fine strand groom")
        }
        #endif
    }
}
