import XCTest
@testable import Meridian
#if canImport(MetalKit)
import MetalKit
#endif

final class TextureResidencyTests: XCTestCase {
    private let camera = Camera(fovY: .pi / 2)

    private func map(_ side: Int = 512) -> Texture2D {
        let rgba = SIMD4<UInt8>(184, 136, 84, 255)
        let storage = Texture2D.Level.Storage.rgba8(Array(repeating: rgba, count: side * side), sRGB: true)
        return Texture2D(base: .init(validatedWidth: side, height: side, storage: storage))
    }

    private func panel(_ asset: Texture2D, depth: Float, pivot: Float = 0, cutoff: Float = 0) -> Draw {
        let vertices = [V2(-0.5, -0.5), V2(0.5, -0.5), V2(0, 0.5)].map {
            Vertex(position: V3($0.x, $0.y, pivot), normal: V3(0, 0, 1), uv: $0 + 0.5)
        }
        return Draw(mesh: Mesh(vertices: vertices, indices: [0, 1, 2]),
                    material: Material(albedo: asset, alphaCutoff: cutoff), offset: V3(0, 0, -depth - pivot))
    }

    func testProjectedBoundsUseFinestViewAndIgnoreRemotePivot() {
        let source = map(), id = ObjectIdentifier(source)
        var demand = TextureDemand(budgetMiB: 3)
        demand.include([panel(source, depth: 25, pivot: -500)], camera: camera, height: 256)
        XCTAssertEqual(demand.choose { _ in nil }[id], 3)
        demand.include([panel(source, depth: 1)], camera: camera, height: 256)
        let result = demand.choose { _ in nil }
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[id], 0)
    }

    func testMissionPredictsOnlyANearbyViewWithoutMovingThePlayer() throws {
        let game = Game(terrain: false)
        let eye = D3(5,1,3)
        try game.upsert(Entity(id: "valve", position: D3(0,1,-3)))
        try game.setCutscene(Cutscene(duration: 60, cameras: [.init(tick: 0, position: eye)]), named: "Pump")
        try game.setMission(title: "Water", steps: [MissionStep(target: "valve", title: "Open", radius: 1, cutscene: "Pump")])
        game.setView(.firstPerson, at: D3(0,0,10))
        XCTAssertNil(game.scene().upcomingCamera)
        game.setView(.firstPerson, at: .zero)
        let before = try game.save()
        XCTAssertEqual(game.scene().upcomingCamera?.position, eye)
        XCTAssertFalse(try XCTUnwrap(game.missionStatus).canInteract)
        XCTAssertNil(game.scene(from: camera).upcomingCamera)
        XCTAssertEqual(before, try game.save())
        game.environment.textureBudgetMiB = 32
        XCTAssertNil(game.scene().upcomingCamera)
        game.environment.textureBudgetMiB = nil
        try game.playCutscene("Pump")
        XCTAssertEqual(game.scene().upcomingCamera?.position, eye)
        game.pauseCutscene()
        XCTAssertNil(game.scene().upcomingCamera)
    }

    func testDirectorPreparesTheReturnViewWithoutLosingAnApproachingCut() throws {
        let game = Game(terrain:false)
        game.camera = Camera(position:D3(1,2,3))
        let p = D3(0,0,-12)
        try game.setCutscene(Cutscene(duration:120,cameras:[
            CameraKey(tick:0,position:D3(5,3,-7),interpolation:.cut),CameraKey(tick:60,position:p)
        ]),named:"Ocean")
        try game.playCutscene("Ocean")
        XCTAssertNil(game.scene().returnCamera)
        game.step(ticks:24)
        let frame = game.scene()
        XCTAssertEqual(frame.upcomingCamera?.position,p)
        XCTAssertEqual(frame.returnCamera,game.camera)
        XCTAssertNil(game.scene(from:camera).returnCamera)
        game.environment.textureBudgetMiB = 64
        XCTAssertNil(game.scene().returnCamera)
        game.environment.textureBudgetMiB = nil
        game.step(ticks:48)
        XCTAssertEqual(game.scene().upcomingCamera,game.camera)
        XCTAssertNil(game.scene().returnCamera)
    }

    func testBudgetPrefersCloserInstanceRegardlessOfEnumerationOrder() {
        let a = map(), b = map()
        let near = panel(a, depth: 0.5), far = panel(b, depth: 1.1)
        for order in [[near, far], [far, near]] {
            var demand = TextureDemand(budgetMiB: 2)
            demand.include(order, camera: camera, height: 256)
            let result = demand.choose { _ in nil }
            XCTAssertEqual(result[ObjectIdentifier(a)], 0)
            XCTAssertEqual(result[ObjectIdentifier(b)], 1)
            let bytes = a.storageByteCount + b.levels.dropFirst().reduce(0) { $0 + $1.metalBytes }
            XCTAssertLessThanOrEqual(bytes, demand.budget)
        }
    }

    func testHysteresisRetainsFineTailButCannotOverrideBudget() {
        let source = map(), id = ObjectIdentifier(source)
        func selection(_ depth: Float, _ previous: Int?, limit: Int = 3) -> Int? {
            var demand = TextureDemand(budgetMiB: limit)
            demand.include([panel(source, depth: depth)], camera: camera, height: 256)
            return demand.choose { _ in previous }[id]
        }
        XCTAssertEqual(selection(1.5, nil), 1)
        XCTAssertEqual(selection(1.5, 0), 0)
        XCTAssertEqual(selection(2.0, 0), 1)
        XCTAssertEqual(selection(1.5, 0, limit: 1), 1)
    }

    func testCoverageAndSharedAuxiliaryMapsRetainFullChainEvenOverBudget() {
        let mask = map(), atlas = map(128)
        var demand = TextureDemand(budgetMiB: 1)
        demand.include([panel(mask, depth: 20), panel(mask, depth: 20, cutoff: 0.4),
                        panel(atlas, depth: 20)], camera: camera, height: 256)
        demand.pin(atlas)
        let result = demand.choose { _ in 2 }
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[ObjectIdentifier(mask)], 0)
        XCTAssertEqual(result[ObjectIdentifier(atlas)], 0)
    }

    #if canImport(MetalKit)
    func testIncrementalUploadMatchesEveryMipAndResumesBetweenRows() throws {
        let gpu = try requireDevice()
        let size = 37 * 21
        let rgb = (0..<size).map { SIMD4<UInt8>(UInt8($0 % 233),UInt8($0 % 107),6,255) }
        let heights = (0..<size).map { UInt16($0*51) }
        let hdr = (0..<size).map { V4(Float($0)/27,0.21,1,0.49) }
        let storage: [Texture2D.Level.Storage] = [.rgba8(rgb,sRGB:true),.gray16(heights),.linear(hdr)]
        for data in storage {
            let texture = Texture2D(base:.init(validatedWidth:37,height:21,storage:data))
            for base in [0,1] {
                let reference = try metalTexture(texture,device:gpu,baseMip:base)
                var job = try MetalTextureUpload(texture,device:gpu,baseMip:base)
                XCTAssertEqual(try job.advance(limit:1),0)
                var bytes = 0
                while !job.complete {
                    let sent = try job.advance(limit:397)
                    XCTAssertLessThanOrEqual(sent,397)
                    guard sent > 0 else { return XCTFail("The next row should fit") }
                    bytes += sent
                }
                XCTAssertEqual(try job.advance(),0)
                XCTAssertEqual(bytes,texture.levels[base...].reduce(0) { $0+$1.metalBytes })
                for (mip,level) in texture.levels[base...].enumerated() {
                    func read(_ map: any MTLTexture) -> Data {
                        var result = Data(count:level.metalBytes)
                        result.withUnsafeMutableBytes {
                            map.getBytes($0.baseAddress!,bytesPerRow:level.metalBytes/level.height,
                                         from:MTLRegionMake2D(0,0,level.width,level.height),mipmapLevel:mip)
                        }
                        return result
                    }
                    XCTAssertEqual(read(job.texture),read(reference))
                }
            }
        }
    }

    func testEarlyCutCompletesTheUnpublishedTailAndAbandonedWorkIsReleased() throws {
        let device = try requireDevice()
        let pixel = SIMD4<UInt8>(35,66,99,255)
        let values = Array(repeating:pixel,count:2048*2750)
        let large = Texture2D(singleLevel:.init(validatedWidth:2048,height:2750,storage:.rgba8(values,sRGB:false)))
        var cache = MetalTextureCache(), prepared = 0
        func firstBatch() {
            cache.beginFrame(nil)
            cache.prefetch([large],device:device) { _ in prepared += 1 }
            XCTAssertEqual(cache.metrics.prefetchUploadBytes,20 << 20)
            XCTAssertEqual(prepared,0)
            cache.endFrame()
        }
        firstBatch()
        cache.beginFrame(nil)
        cache.endFrame()
        firstBatch()
        cache.beginFrame(nil)
        let visible = try cache.resource(for:large,device:device)
        XCTAssertEqual(cache.metrics.uploadBytes,large.storageByteCount-(20 << 20))
        XCTAssertEqual(cache.metrics.prefetchUploadBytes,0)
        var last = SIMD4<UInt8>.zero
        visible.getBytes(&last,bytesPerRow:4,from:MTLRegionMake2D(2047,2749,1,1),mipmapLevel:0)
        XCTAssertEqual(last,pixel)
        cache.endFrame()
        cache.beginFrame(nil)
        cache.endFrame()
        firstBatch()
        cache.beginFrame(nil)
        cache.prefetch([large],device:device) { _ in prepared += 1 }
        XCTAssertEqual(prepared,1)
        cache.endFrame()
        cache.beginFrame(nil)
        _ = try cache.resource(for:large,device:device)
        XCTAssertEqual(cache.metrics.uploadBytes,0)
    }

    func testTailUploadRetainsMipsFormatAndSRGBTransfer() throws {
        let device = try requireDevice()
        let values = (0..<(17 * 7)).map { UInt16($0 * 499) }
        let heights = Texture2D(base: .init(validatedWidth: 17, height: 7, storage: .gray16(values)))
        let float = try Texture2D(width: 9, height: 19, pixels: Array(repeating: V4(4, 3, 2, 1), count: 9 * 19))
        let maps: [(Texture2D, MTLPixelFormat, Int)] = [(map(127), .rgba8Unorm_srgb, 4),
                                                     (heights, .r16Unorm, 2), (float, .rgba16Float, 8)]
        for (asset, format, stride) in maps {
            for base in [1, asset.levels.count - 1] {
                let gpu = try metalTexture(asset, device: device, baseMip: base)
                XCTAssertEqual(gpu.width, asset.levels[base].width)
                XCTAssertEqual(gpu.height, asset.levels[base].height)
                XCTAssertEqual(gpu.mipmapLevelCount, asset.levels.count - base)
                XCTAssertEqual(gpu.pixelFormat, format)
                XCTAssertEqual(asset.levels[base].metalBytes, gpu.width * gpu.height * stride)
                for (gpuLevel, source) in asset.levels[base...].enumerated() {
                    guard case let .gray16(expected) = source.storage else { continue }
                    var actual = [UInt16](repeating: 0, count: source.count)
                    actual.withUnsafeMutableBytes { buffer in
                        gpu.getBytes(buffer.baseAddress!, bytesPerRow: source.width * 2,
                                     from: MTLRegionMake2D(0, 0, source.width, source.height), mipmapLevel: gpuLevel)
                    }
                    XCTAssertEqual(actual, expected)
                }
            }
        }
    }

    @MainActor func testCameraLookaheadSpreadsTransfersAndRetiresAbandonedViews() throws {
        _ = try requireDevice()
        let a = map(64), b = map(32), outOfFrame = map(128)
        let settings = try RenderSettings(width: 128, height: 128)
        let draws = [panel(a, depth: -4), panel(a, depth: -4), panel(b, depth: -6), panel(outOfFrame, depth: -90)]
        var next = camera
        next.yaw = .pi
        next.far = 20
        var approach = RenderScene(camera: camera, draws: draws, sunColor: .zero)
        let cut = RenderScene(camera: next, draws: draws, sunColor: .zero)
        for backend in [AppleRenderer.Backend.classic, .automatic] {
            let renderer = try AppleRenderer(backend: backend)
            approach.upcomingCamera = nil
            let reference = try renderer.render(approach, settings: settings)
            approach.upcomingCamera = next
            XCTAssertEqual(approach.upcomingTextures(aspect: 1).count, 2)
            let held = try renderer.render(approach, settings: settings)
            XCTAssertEqual(held.pixels, reference.pixels)
            XCTAssertEqual(renderer.textureResidency.prefetchedBytes, a.storageByteCount)
            _ = try renderer.render(approach, settings: settings)
            XCTAssertEqual(renderer.textureResidency.prefetchUploadBytes, b.storageByteCount)
            XCTAssertEqual(renderer.textureResidency.prefetchedBytes, a.storageByteCount + b.storageByteCount)
            _ = try renderer.render(cut, settings: settings)
            XCTAssertEqual(renderer.textureResidency.uploads, 0)
            XCTAssertEqual(renderer.textureResidency.prefetchedBytes, 0)
            _ = try renderer.render(approach, settings: settings)
            XCTAssertEqual(renderer.textureResidency.prefetchUploadBytes, 0)
            approach.textureBudgetMiB = 1
            _ = try renderer.render(approach, settings: settings)
            XCTAssertEqual(renderer.textureResidency.entries, 0)
            approach.textureBudgetMiB = nil
            _ = try renderer.render(approach, settings: settings)
            XCTAssertEqual(renderer.textureResidency.uploads, 1)
            approach.upcomingCamera = nil
            _ = try renderer.render(approach, settings: settings)
            XCTAssertEqual(renderer.textureResidency.entries, 0)
        }
    }

    @MainActor func testBothMetalPathsReuseTailsPromoteAndEvict() throws {
        _ = try requireDevice()
        let asset = map(), settings = try RenderSettings(width: 128, height: 128)
        for backend in [AppleRenderer.Backend.classic, .automatic] {
            let renderer = try AppleRenderer(backend: backend)
            let draw = panel(asset, depth: 5)
            var scene = RenderScene(camera: camera, draws: [draw, draw], sunColor: .zero, fogDensity: 0)
            let original = try renderer.render(scene, settings: settings)
            let full = renderer.textureResidency
            XCTAssertEqual(full.entries, 1)
            XCTAssertNil(full.budgetBytes)
            XCTAssertEqual(full.residentBytes, asset.storageByteCount)
            scene.textureBudgetMiB = 1
            let scaled = try renderer.render(scene, settings: settings)
            let tail = renderer.textureResidency
            XCTAssertEqual(tail.requestedBytes, full.requestedBytes)
            XCTAssertEqual(tail.entries, 1)
            XCTAssertEqual(tail.reducedEntries, 1)
            XCTAssertEqual(tail.uploads, 1)
            XCTAssertEqual(tail.uploadBytes, tail.residentBytes)
            XCTAssertEqual(tail.budgetBytes, 1_048_576)
            XCTAssertLessThan(tail.allocatedBytes, full.allocatedBytes)
            XCTAssertLessThan(tail.residentBytes, full.residentBytes / 10)
            let mid = (settings.height / 2) * settings.width + settings.width / 2
            XCTAssertLessThan(Meridian.length(original.pixels[mid] - scaled.pixels[mid]), 0.002)
            _ = try renderer.render(scene, settings: settings)
            XCTAssertEqual(renderer.textureResidency.uploadBytes, 0)
            scene.residentTextures = [asset]
            _ = try renderer.render(scene, settings: settings)
            XCTAssertEqual(renderer.textureResidency.pinnedBytes, full.residentBytes)
            XCTAssertEqual(renderer.textureResidency.uploadBytes, full.residentBytes)
            _ = try renderer.render(RenderScene(camera: camera, draws: []), settings: settings)
            XCTAssertEqual(renderer.textureResidency.entries, 0)
            _ = try renderer.render(scene, settings: settings)
            XCTAssertEqual(renderer.textureResidency.uploads, 1)
        }
    }

    private func requireDevice() throws -> any MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        return device
    }
    #endif
}
