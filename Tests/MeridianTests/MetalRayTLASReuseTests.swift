import Foundation
import XCTest
@testable import Meridian

final class MetalRayTLASReuseTests: XCTestCase {
    #if os(macOS)
    private static func makeScene(drawCount: Int, floor: Mesh, head: Mesh, hair: Mesh,
                                  hairMaterial: Material) -> RenderScene {
        let eye = D3(0.26, 0.34, 0.56)
        let d = normalized(V3(D3(-0.04, 0.12, 0.0) - eye))
        let camera = Camera(position: eye, yaw: atan2f(d.x, -d.z), pitch: asinf(d.y),
                            fovY: 0.72, near: 0.01, far: 20)
        let shift = -V3(eye)
        var draws = [Draw]()
        if drawCount >= 1 {
            draws.append(Draw(mesh: floor,
                              material: Material(color: V3(0.78, 0.76, 0.72), roughness: 0.85),
                              offset: shift + V3(0, -0.05, 0), scale: V3(4, 0.1, 4)))
        }
        if drawCount >= 2 {
            draws.append(Draw(mesh: head,
                              material: Material(color: V3(0.68, 0.56, 0.48), roughness: 0.65),
                              offset: shift + V3(0, 0.14, 0)))
        }
        if drawCount >= 3 {
            draws.append(Draw(mesh: hair, material: hairMaterial, offset: shift + V3(0, 0.14, 0)))
        }
        return RenderScene(
            camera: camera,
            draws: draws,
            sunDirection: normalized(V3(0.68, 0.66, 0.32)),
            sunColor: V3(4.2, 3.8, 3.4),
            fogDensity: 0
        )
    }

    func testShrinkGrowCyclesMatchFreshReference() throws {
        guard MetalRayRenderer.isSupported else {
            throw XCTSkip("Metal ray tracing unavailable")
        }
        let head = try ShapeRecipe(kind: "sphere", radius: 0.14, segments: 24).build()
        let surface = GroomSurface(head)
        let sym = BrushSymmetry(mirror: ["x"])
        let groom = try HairGroom.grow(
            GroomGrowth(count: 120, length: 0.1, points: 8, width: 0.016,
                        facing: V3(0, 1, 0), facingMin: 0.25, symmetry: sym, seed: 3),
            on: surface
        )
        let hair = try groom.build()
        let clearTex = try Texture2D(width: 4, height: 4, pixels: [V4](repeating: V4(0.28, 0.13, 0.05, 0), count: 16))
        let clearMat = Material(color: V3(repeating: 1), roughness: 0.45, albedo: clearTex, kind: .hair, alphaCutoff: 0.34)
        let floor = Mesh.cube()
        let settings = try RenderSettings(width: 320, height: 240)
        let scenes: [Int: RenderScene] = [
            1: Self.makeScene(drawCount: 1, floor: floor, head: head, hair: hair, hairMaterial: clearMat),
            2: Self.makeScene(drawCount: 2, floor: floor, head: head, hair: hair, hairMaterial: clearMat),
            3: Self.makeScene(drawCount: 3, floor: floor, head: head, hair: hair, hairMaterial: clearMat),
        ]
        var refs = [Int: HDRFrame]()
        for (k, scene) in scenes {
            refs[k] = try MetalRayRenderer().render(scene, settings: settings, samples: 4, bounces: 1)
        }
        let pattern = [3, 2, 3, 1, 2, 3]
        let cycles = ProcessInfo.processInfo.environment["CI"] != nil ? 4 : 20
        let reused = try MetalRayRenderer()
        var mismatches = 0
        for cycle in 0..<cycles {
            for count in pattern {
                let frame = try reused.render(scenes[count]!, settings: settings, samples: 4, bounces: 1)
                let ref = refs[count]!
                var bad = 0
                var firstBad: (Int, Int, V3, V3)?
                var ys = Set<Int>()
                for y in 0..<frame.height {
                    for x in 0..<frame.width {
                        let i = y * frame.width + x
                        let a = frame.pixels[i], b = ref.pixels[i]
                        if a != b {
                            bad += 1
                            ys.insert(y)
                            if firstBad == nil { firstBad = (x, y, a, b) }
                        }
                    }
                }
                if bad > 0 {
                    mismatches += 1
                    let f = firstBad!
                    print("TLAS_REUSE_DIFF cycle=\(cycle) count=\(count) bad=\(bad) ys=\(ys.sorted()) first=(\(f.0),\(f.1)) got=\(f.2) ref=\(f.3)")
                }
            }
        }
        XCTAssertEqual(mismatches, 0, "Reused MetalRayRenderer must match fresh reference across all shrink/grow cycles")
    }

    func testPrincipledAndEmptyShrinkGrowCyclesMatchFreshReference() throws {
        guard MetalRayRenderer.isSupported else { throw XCTSkip("Metal ray tracing unavailable") }
        let eye = D3(0, 1.2, 3.6)
        let d = normalized(V3(D3(0, 0.4, 0) - eye))
        let camera = Camera(position: eye, yaw: atan2f(d.x, -d.z), pitch: asinf(d.y),
                            fovY: 0.72, near: 0.05, far: 30)
        let shift = -V3(eye)
        let cube = Mesh.cube()
        let sphere = try ShapeRecipe(kind: "sphere", radius: 0.5, segments: 24).build()
        var coat = Material(color: V3(0.75, 0.12, 0.12), roughness: 0.25)
        coat.clearcoat = 1.0
        coat.clearcoatRoughness = 0.05
        let drawsAll = [
            Draw(mesh: cube, material: Material(color: V3(0.5, 0.5, 0.5), roughness: 0.8),
                 offset: shift + V3(0, -0.5, 0), scale: V3(8, 1, 8)),
            Draw(mesh: sphere, material: coat, offset: shift + V3(0, 0.5, 0)),
        ]
        let scenes: [Int: RenderScene] = [
            0: RenderScene(camera: camera, draws: [], sunDirection: normalized(V3(0.6, 0.8, 0.4)), sunColor: V3(3.5, 3.2, 2.9)),
            1: RenderScene(camera: camera, draws: Array(drawsAll.prefix(1)), sunDirection: normalized(V3(0.6, 0.8, 0.4)), sunColor: V3(3.5, 3.2, 2.9)),
            2: RenderScene(camera: camera, draws: drawsAll, sunDirection: normalized(V3(0.6, 0.8, 0.4)), sunColor: V3(3.5, 3.2, 2.9)),
        ]
        let settings = try RenderSettings(width: 160, height: 120)
        var refs = [Int: HDRFrame]()
        for (k, s) in scenes { refs[k] = try MetalRayRenderer().render(s, settings: settings, samples: 4, bounces: 2) }
        let reused = try MetalRayRenderer()
        let cycles = ProcessInfo.processInfo.environment["CI"] != nil ? 2 : 10
        for _ in 0..<cycles {
            for k in [2, 1, 0, 2, 0, 1] {
                let got = try reused.render(scenes[k]!, settings: settings, samples: 4, bounces: 2)
                XCTAssertEqual(got.pixels, refs[k]!.pixels, "Mismatch on principled/empty count=\(k)")
            }
        }
    }
    #endif
}
