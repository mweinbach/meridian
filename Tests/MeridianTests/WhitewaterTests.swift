import Foundation
import XCTest
@_spi(MeridianShaders) @testable import Meridian
#if canImport(MetalKit)
import func Metal.MTLCreateSystemDefaultDevice
#endif

final class WhitewaterTests: XCTestCase {
    private let back = V3(0.04,0.065,0.08)
    private let post = V3(0.61,0.05,0.015)

    private func panel(_ z: Float, _ material: Material, uv: V2 = .zero,
                       reverse: Bool = false, width: Float = 4, normal: V3 = V3(0,0,1), slope: Float = 0) -> Draw {
        let corners = [V2(-1,-1), V2(1,-1), V2(1,1), V2(-1,1)]
        let vertices = corners.map {
            Vertex(position: V3($0.x*width, $0.y*4, -z-slope*$0.x), normal: reverse ? -normal : normal, uv: uv)
        }
        let indices: [UInt32] = reverse ? [0,2,1,0,3,2] : [0,1,2,0,2,3]
        return Draw(mesh: Mesh(vertices: vertices, indices: indices), material: material, offset: .zero)
    }

    private func sheet(_ opacity: Float, air: Float = 1, depth: Float = 2,
                       reverse: Bool = false, tint: V3 = V3(0.73,0.83,0.86)) -> Draw {
        let material = Material(color: tint, roughness: 0.24, kind: .whitewater)
        return panel(depth,material,uv: V2(opacity,air),reverse: reverse)
    }

    private func view(_ draws: [Draw], lit: Bool = true, waterLevel: Double? = nil, fovY: Float = 0.8) throws -> RenderScene {
        let wall = panel(5,Material(color: .zero,metallic: 1,emission: back))
        var scene = RenderScene(camera: Camera(fovY: fovY), draws: draws+[wall],
                                sunColor: .zero, fogDensity: 0, waterLevel:waterLevel)
        let pixel = V4(lit ? 0.83 : 0.014, lit ? 0.88 : 0.018, lit ? 0.94 : 0.027,1)
        let map = try Texture2D(width: 2,height: 1,pixels: [pixel,pixel])
        scene.imageLighting = ImageLighting(probe: EnvironmentProbe(panorama: map),sky: SkyLight(map: "test"))
        return scene
    }

    private func verify(_ render: (RenderScene, RenderSettings) throws -> HDRFrame) throws {
        let settings = try RenderSettings(width: 33,height: 33)
        let center = 16*33+16
        func pixel(_ draws: [Draw], lit: Bool = true) throws -> V3 {
            try render(view(draws,lit:lit),settings).pixels[center]
        }
        let zero = try pixel([sheet(0)])
        XCTAssertLessThan(length(zero-back),0.003)
        let thin = try pixel([sheet(0.35)]), dense = try pixel([sheet(1)])
        XCTAssertGreaterThan(thin.y,zero.y+0.04)
        XCTAssertGreaterThan(dense.y,thin.y+0.1)
        // These layers are closer than the shadow-ray offset. Looking
        // through a clear one must still reveal the next foam filament.
        let adjacent = try pixel([sheet(0),sheet(1,depth:2.000004)])
        XCTAssertEqual(adjacent.y,dense.y,accuracy:0.003)
        let film = try pixel([sheet(0.35,air:0.05)])
        XCTAssertLessThan(film.y,thin.y)
        let mist = sheet(0.18)
        let edge = panel(2,mist.material,uv:V2(0.18,1),normal:normalized(V3(1,0,0.11)))
        let middle = try pixel([mist])
        XCTAssertLessThan(try pixel([edge]).y-zero.y,0.5*(middle.y-zero.y))
        XCTAssertLessThan(length(try pixel([sheet(1,reverse:true)])-dense),0.003)
        XCTAssertLessThan(try pixel([sheet(1)],lit:false).y,0.15*dense.y)

        // A perforation near a red post must leave the original silhouette
        // and its depth intact while the sides receive the full aerated layer.
        let rail = panel(1,Material(color:.zero,metallic:1,emission:post),width:0.074)
        let frame = try render(view([sheet(1),rail]),settings)
        XCTAssertLessThan(length(frame.pixels[center]-post),0.003)
        XCTAssertGreaterThan(frame.pixels[center+9].y,thin.y)
        let front = sheet(0.47, tint:V3(0.95,0.38,0.27))
        let rear = sheet(0.59, depth:3, tint:V3(0.08,0.68,0.83))
        let mixed = try pixel([front,rear])
        XCTAssertLessThan(length(mixed - (try pixel([rear,front]))),0.003)
        XCTAssertGreaterThan(mixed.z,try pixel([front]).z+0.025)
    }

    private func verifyWindows(_ render: (RenderScene, RenderSettings) throws -> HDRFrame) throws {
        let settings = try RenderSettings(width: 65,height: 33)
        let center = 16*65+32
        func image(_ draws: [Draw]) throws -> [V3] { try render(view(draws),settings).pixels }
        var glass = Material(color: V3(0.02,0.08,0.93),roughness: 0.82,kind: .glass)
        let pane = panel(2,glass,width:0.64), front = sheet(1,depth:1.5)
        let reference = try image([front])
        for order in [[pane,front],[front,pane]] {
            XCTAssertLessThan(length(try image(order)[center]-reference[center]),0.003)
        }
        XCTAssertLessThan(try image([pane,sheet(1,depth:3)])[center].x,0.20)
        // One slanted sheet crosses a partial pane. Test the near side,
        // the transmitted far side and the open space beside the pane.
        let sloped = panel(2,front.material,uv:V2(1,1),width:2.4,slope:1.3)
        let clear = try image([sloped])
        for order in [[pane,sloped],[sloped,pane]] {
            let pixels = try image(order)
            XCTAssertLessThan(length(pixels[center-7]-clear[center-7]),0.003)
            XCTAssertLessThan(pixels[center+7].x,0.20)
            XCTAssertLessThan(length(pixels[center+17]-clear[center+17]),0.003)
        }
        // A partial foreground contribution must be composited exactly once.
        let thin = panel(2,front.material,uv:V2(0.4,1),width:2.4,slope:1.3)
        let i = center-7
        let weight = (try image([thin])[i].x-back.x)/(clear[i].x-back.x)
        let behind = try image([pane])[i]
        let expected = behind + (clear[i]-behind)*weight
        let partial = try image([thin,pane])
        XCTAssertLessThan(length(partial[i]-expected),0.005)
        XCTAssertLessThan(length(partial[center+17] - (try image([thin])[center+17])),0.003)
        let nearer = panel(1.25,glass,width:0.3)
        for order in [[pane,front,nearer],[nearer,front,pane]] {
            XCTAssertLessThan(try image(order)[center].x,0.2)
        }
        glass.albedo = try Texture2D(width:1,height:1,pixels:[V4(1,1,1,0)])
        glass.alphaCutoff = 0.5
        let hole = try image([panel(2,glass),sloped])
        XCTAssertLessThan(length(hole[center+7]-clear[center+7]),0.003)
    }

    func testSoftwareTransparencyAndLighting() throws {
        let renderer = SoftwareRenderer()
        try verify { renderer.render($0, settings:$1) }
        try verifyWindows { renderer.render($0,settings:$1) }
        try verifyCoast { renderer.render($0,settings:$1) }
    }

    private func verifyCoast(tracing: Bool = false, _ render: (RenderScene, RenderSettings) throws -> HDRFrame) throws {
        let settings = try RenderSettings(width:129,height:65)
        let water = panel(4,Material(kind:.water))
        let stone = Material(color:.zero,metallic:1,emission:back)
        func green(_ gap: Float, includeFoam: Bool = true, pane: Bool = false,
                   ocean: Ocean? = Ocean(level:-1,height:0,reflections:false,windSpeed:8)) throws -> Float {
            var parts = [water, panel(2+gap,stone)]
            if includeFoam { parts.append(sheet(0.82)) }
            if pane { parts.append(panel(3,Material(color:V3(0.9,0.1,0.2),kind:.glass))) }
            var scene = try view(parts,waterLevel:ocean?.level)
            scene.ocean = ocean
            return try render(scene,settings).pixels[32*129+64].y
        }
        let plain = try green(0.001,includeFoam:false)
        let clear = try green(0.09)-plain
        let edge = try green(0.002)-plain
        let middle = try green(0.016)-plain
        XCTAssertGreaterThan(clear,0.2)
        XCTAssertLessThan(abs(edge),0.04*clear)
        XCTAssertEqual(middle/clear,0.5,accuracy:0.08)
        XCTAssertEqual(try green(-0.003),plain,accuracy:0.003)
        XCTAssertEqual(try green(0.002,pane:true),plain+edge,accuracy:0.003)
        // Refraction and extinction in the traced underwater medium
        // have their own tests. Here we only compare the air-side edge.
        if !tracing {
            let submerged = Ocean(level:0.1,height:0,reflections:false,windSpeed:8)
            XCTAssertGreaterThan(try green(0.002,ocean:submerged)-plain,0.8*clear)
        }
        XCTAssertGreaterThan(try green(0.002,ocean:nil)-plain,0.8*clear)
    }

    func testCPUTraceContinuesThroughTheSheet() throws {
        let renderer = RayRenderer()
        try verify { try renderer.render($0,settings:$1,samples:1,bounces:1) }
        try verifyCoast(tracing:true) { try renderer.render($0,settings:$1,samples:1,bounces:1) }
    }

    #if canImport(MetalKit)
    @MainActor func testSixMillimeterFoamGapStaysSmoothAcrossSlopingStone() throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil)
        let settings = try RenderSettings(width:480,height:264)
        let fov: Float = 0.08, slope: Float = 0.42, gap: Float = 0.006
        let base: Float = 4.55
        let foam = panel(base,sheet(1).material,uv:V2(0.82,1),slope:slope)
        let water = panel(7,Material(kind:.water))
        let stone = Material(color:.zero,metallic:1,emission:back)
        for backend in [AppleRenderer.Backend.classic,.automatic] {
            let renderer = try AppleRenderer(backend:backend)
            func sample(_ distance: Float) throws -> [V3] {
                let wall = panel(base+distance,stone,slope:slope)
                var scene = try view([foam,wall,water],waterLevel:-1,fovY:fov)
                scene.effects = SceneEffects(occlusion:0,vignette:0,bloom:false)
                scene.ocean = Ocean(level:-1,height:0,reflections:false,windSpeed:8)
                return try renderer.render(scene,settings:settings).pixels
            }
            let front = try sample(-0.006), contact = try sample(gap), clear = try sample(0.07)
            let pixel = 2*tanf(fov/2)/Float(settings.height)
            var worst: Float = 0
            for x in 9..<(settings.width-9) {
                let i = (settings.height/2)*settings.width+x
                let rayX = (Float(x)+0.5-Float(settings.width)*0.5)*pixel
                let scale = 1/(1-slope*rayX/4)
                let expected = softwareSmooth(0,0.008+2.5*pixel*base*scale,gap*scale)
                let contrast = clear[i].y-front[i].y
                XCTAssertGreaterThan(contrast,0.08)
                let coverage = (contact[i].y-front[i].y)/contrast
                worst = max(worst,abs(expected-coverage))
            }
            XCTAssertLessThan(worst,0.005)
        }
    }

    func testClassicMetalTransparencyAndLighting() throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil)
        let renderer = try MetalRenderer()
        try verify { try renderer.render($0,settings:$1) }
        try verifyWindows { try renderer.render($0,settings:$1) }
        try verifyCoast { try renderer.render($0,settings:$1) }
    }

    func testWhitewaterIsNotRecordedAsAnOpaqueOrShadowCaster() throws {
        let scene = try view([sheet(0.8)])
        var sunny = scene
        sunny.sunColor = V3(repeating:1)
        let plan = MetalFrame(sunny,width:33,height:33)
        XCTAssertEqual(plan.whitewater.count,1)
        XCTAssertFalse(plan.casters.contains { $0.material.kind == .whitewater })
        XCTAssertFalse(plan.draws.contains { $0.material.kind == .whitewater })
        XCTAssertTrue(plan.overlays.isEmpty)
        XCTAssertTrue(MetalFrame(try view([]),width:33,height:33).whitewater.isEmpty)
        let window = panel(2,Material(kind:.glass),width:0.23)
        func order(_ draws: [Draw]) throws -> WhitewaterOrder {
            MetalFrame(try view(draws),width:33,height:33).foamOrder
        }
        XCTAssertEqual(try order([window,sheet(1,depth:1)]),.afterGlass)
        XCTAssertEqual(try order([window,sheet(1,depth:3)]),.beforeGlass)
        XCTAssertEqual(try order([window,sheet(1,depth:1),sheet(1,depth:3)]),.crossing)
        let side = panel(2,sheet(1).material,width:0.1,slope:0.08)
        let separate = Draw(mesh:side.mesh,material:side.material,offset:V3(0.6,0,0))
        XCTAssertEqual(try order([window,separate]),.beforeGlass)
    }

    #if compiler(>=6.4) && canImport(MetalFX)
    func testDirectMetalTransparencyAndLighting() throws {
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let renderer = try DirectMetalRenderer()
            try verify { try renderer.render($0,settings:$1) }
            try verifyWindows { try renderer.render($0,settings:$1) }
            try verifyCoast { try renderer.render($0,settings:$1) }
        } else { throw XCTSkip("Direct Metal not available") }
    }
    #endif

    #if os(macOS)
    func testHardwareTraceContinuesThroughTheSheet() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        try XCTSkipUnless(device.supportsRaytracing && device.argumentBuffersSupport == .tier2
                          && device.readWriteTextureSupport == .tier2)
        let renderer = try MetalRayRenderer()
        try verify { try renderer.render($0,settings:$1,samples:1,bounces:1) }
        try verifyCoast(tracing:true) { try renderer.render($0,settings:$1,samples:1,bounces:1) }
    }
    #endif
    #endif
}
