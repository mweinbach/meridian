import Foundation
import XCTest
@testable import Meridian

final class SurfaceCookTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let game = Game(terrain: false)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func add(_ name: String, _ kind: String, _ bytes: Data) throws {
        try bytes.write(to: folder.appendingPathComponent(name))
        try game.register(SceneAsset(kind: kind, path: name), as: name, assetRoot: folder)
    }

    func testCookUsesMaterialTransferAndKeepsMaskedEdgesAndHDR() throws {
        let gradient = Data("P3\n4 1\n255\n0 0 0 255 255 255 0 0 0 255 255 255\n".utf8)
        try add("paint.ppm", "texture", gradient)
        try add("packed.ppm", "orm", gradient)
        let blue = V4(0, 0, 1, 1), clearRed = V4(1, 0, 0, 0)
        let row = [blue, clearRed, clearRed, clearRed]
        let mask = try Texture2D(width: 4, height: 2, pixels: row + row).png()
        try add("hair.png", "texture", mask)
        try game.upsert(Entity(id: "hair", position: .zero, texture: "hair.png", alphaCutoff: 0.6))
        for height in [3, 4] {
            let sky = HDRFrame(width: height * 2, height: height,
                               pixels: Array(repeating: V3(8, 2, 1), count: 2 * height * height))
            try add("sky\(height).hdr", "environment", sky.radiance())
        }
        let scene = folder.appendingPathComponent("demo.scene.json")
        try game.save().write(to: scene)
        let output = folder.appendingPathComponent("mobile")
        try Game.bundle(scene: scene, to: output, maxTexture: 2)
        let cooked = Game(terrain: false)
        try cooked.openScene(at: output.appendingPathComponent("main.scene.json"))
        XCTAssertEqual(cooked.meridianAssets, game.meridianAssets)
        for name in ["paint.ppm", "packed.ppm"] {
            let mip = try XCTUnwrap(cooked.texture(name)?.levels.first)
            XCTAssertEqual(mip.width, 2)
            XCTAssertEqual(mip.height, 1)
            XCTAssertEqual(mip.pixels[0].x, 0.5, accuracy: 0.004)
            let data = try Data(contentsOf: output.appendingPathComponent(name))
            XCTAssertEqual(data.last, name == "paint.ppm" ? 188 : 128)
            XCTAssertTrue(data.starts(with: "P6".utf8))
        }
        let pixels = try XCTUnwrap(cooked.texture("hair.png")?.levels.first?.pixels)
        XCTAssertEqual(pixels.count, 2)
        XCTAssertEqual(pixels[0].x, 0)
        XCTAssertEqual(pixels[0].z, 1)
        XCTAssertGreaterThanOrEqual(pixels[0].w, 0.6)
        XCTAssertEqual(pixels[1].w, 0)
        for height in [3, 4] {
            let sky = try XCTUnwrap(cooked.environmentProbe("sky\(height).hdr")?.panorama.levels.first)
            XCTAssertEqual(sky.height, height / 2)
            XCTAssertEqual(sky.width, sky.height * 2)
            XCTAssertEqual(sky.pixels[0], V4(8, 2, 1, 1))
        }
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("hair.png")), mask)
        XCTAssertEqual(game.texture("hair.png")?.levels[0].width, 4)
    }

    func testNoCapAndFittingOrAmbiguousMapsKeepOriginalBytes() throws {
        let source = Data("P3\n# Keep this original header\n2 1\n10\n5 1 0 9 9 2\n".utf8)
        try add("shared.ppm", "texture", source)
        for (path, limit) in [("lossless", nil), ("fits", 2), ("shared", 1)] as [(String, Int?)] {
            if path == "shared" {
                try game.register(SceneAsset(kind: "normal", path: "shared.ppm"), as: "linear", assetRoot: folder)
            }
            let output = folder.appendingPathComponent(path)
            try game.bundle(assetRoot: folder, to: output, maxTexture: limit)
            XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("shared.ppm")), source)
            let resources = try Data(contentsOf: output.appendingPathComponent("resources.json"))
            XCTAssertEqual(try JSONDecoder().decode([String].self, from: resources), ["shared.ppm"])
        }
        let invalid = folder.appendingPathComponent("invalid")
        XCTAssertThrowsError(try game.bundle(assetRoot: folder, to: invalid, maxTexture: 0))
        XCTAssertFalse(FileManager.default.fileExists(atPath: invalid.path))
    }
}
