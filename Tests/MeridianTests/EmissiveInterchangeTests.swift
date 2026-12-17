import XCTest
@testable import Meridian

/// Emission maps through glTF and USD: the texels, the colour and the range
/// above one all have to come back.
final class EmissiveInterchangeTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-emissive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    /// A sign whose left half glows at four times white and whose right half is dark.
    private func scene() throws -> Game {
        let game = Game(seed: 2, terrain: false)
        let pixels = (0..<64).map { i in i % 8 < 4 ? V4(4, 2, 0, 1) : V4(0, 0, 0, 1) }
        game.register(texture: try Texture2D(width: 8, height: 8, pixels: pixels), as: "Sign/emission")
        var sign = Entity(id: "Sign", position: D3(0, 1, 0), emission: V3(1, 1, 0.5))
        sign.emissionMap = "Sign/emission"
        sign.emissionStrength = 3
        try game.upsert(sign)
        return game
    }

    private func assertGlow(_ material: Material, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let lit = material.emitted(at: V2(0.25, 0.5)), dark = material.emitted(at: V2(0.75, 0.5))
        XCTAssertLessThan(length(lit - V3(12, 6, 0)), 0.1, "\(label): \(lit)", file: file, line: line)
        XCTAssertLessThan(length(dark), 0.01, "\(label): \(dark)", file: file, line: line)
    }

    func testGLBCarriesTheEmissionMapItsColourAndItsRangeAboveOne() throws {
        let game = try scene()
        assertGlow(try XCTUnwrap(game.scene().draws.first?.material), "source")
        let data = try game.exportGLB(entity: "Sign")
        let length = Int(data.subdata(in: 12..<16).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data.subdata(in: 20..<(20 + length))) as? [String: Any])
        let material = try XCTUnwrap((json["materials"] as? [[String: Any]])?.first)
        XCTAssertNotNil(material["emissiveTexture"])
        XCTAssertEqual(json["extensionsUsed"] as? [String], ["KHR_materials_emissive_strength"])
        let model = try Model(data: data, baseURL: folder)
        let imported = try XCTUnwrap(model.parts.first?.material)
        XCTAssertNotNil(imported.emissionMap)
        assertGlow(imported, "imported")
    }

    func testGLTFEmissiveTextureWithoutAFactorStaysDarkAsTheFormatSays() throws {
        let game = try scene()
        var data = try game.exportGLB(entity: "Sign")
        // Zero the factor in place: "emissiveFactor":[a,b,c] keeps its length.
        let text = try XCTUnwrap(String(data: data.subdata(in: 20..<data.count), encoding: .isoLatin1))
        let start = try XCTUnwrap(text.range(of: "\"emissiveFactor\":["))
        let end = try XCTUnwrap(text.range(of: "]", range: start.upperBound..<text.endIndex))
        let width = text.distance(from: start.upperBound, to: end.lowerBound)
        let zero = "0,0,0" + String(repeating: " ", count: width - 5)
        let offset = 20 + text.distance(from: text.startIndex, to: start.upperBound)
        data.replaceSubrange(offset..<(offset + width), with: Data(zero.utf8))
        let material = try XCTUnwrap(Model(data: data, baseURL: folder).parts.first?.material)
        XCTAssertEqual(material.emission, .zero)
        XCTAssertNil(material.emissionMap)
    }

    func testUSDRoundTripKeepsTheEmissionMapAndItsBrightness() throws {
        let game = try scene()
        let url = folder.appendingPathComponent("export/sign.usda")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let package = try game.exportUSD()
        XCTAssertTrue(package.layer.contains("inputs:emissiveColor.connect"))
        try package.write(to: url)
        let project = folder.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let fresh = Game(seed: 5, terrain: false)
        let report = try fresh.importUSD(from: url, assetRoot: project, options: USDImportOptions(name: "Shot"))
        XCTAssertTrue(report.warnings.isEmpty, "\(report.warnings)")
        XCTAssertNotNil(fresh.appearance(of: try XCTUnwrap(fresh.entities["Sign"])).emissionMap)
        assertGlow(try XCTUnwrap(fresh.scene().draws.first?.material), "imported")
        // The registered map is a file like any other: it reopens with the project.
        let reopened = Game(seed: 1, terrain: false)
        try reopened.load(try fresh.save(), assetRoot: project)
        assertGlow(try XCTUnwrap(reopened.scene().draws.first?.material), "reopened")
    }
}
