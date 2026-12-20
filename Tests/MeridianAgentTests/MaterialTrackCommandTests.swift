import XCTest
import Meridian
@testable import MeridianAgent

final class MaterialTrackCommandTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private lazy var session = try! AgentSession(workspace: workspace)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    @discardableResult private func send(_ command: String, ok: Bool = true) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(800), as: UTF8.self))
        return try JSONDecoder().decode(JSON.self, from: reply.response)
    }

    func testMaterialTracksKeyInLoopsAndSequencesAndFollowRenames() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"material","action":"set","name":"Hull","base":"steel","roughness":0.5}"#)
        try send(#"{"op":"put","name":"Bow","position":[0,1,0],"visualMaterial":"Hull"}"#)
        try send(#"{"op":"put","name":"Stern","position":[3,1,0],"visualMaterial":"Hull"}"#)
        try send(#"{"op":"cutscene","name":"shot","timeline":{"duration":120,"cameras":[{"tick":0,"position":[0,2,6]}]}}"#)

        let listed = try send(#"{"op":"animatable","target":"material:Hull"}"#)
        guard case .array(let properties) = try listed.at("/result") else { return XCTFail("No property list") }
        let paths = properties.compactMap { json -> String? in
            if case .string(let path) = try? json.at("/property/path") { return path }
            return nil
        }
        XCTAssertEqual(Set(paths), [
            "color", "emission", "emissionStrength", "metallic", "roughness",
            "specular", "specularTint", "ior", "clearcoat", "clearcoatRoughness",
            "sheen", "sheenRoughness", "sheenTint", "transmission", "attenuationColor",
            "attenuationDistance", "subsurface", "subsurfaceRadius", "subsurfaceScale", "opacity",
            "anisotropy", "anisotropyRotation"
        ])
        try send(#"{"op":"animatable","target":"material:Missing"}"#, ok: false)
        try send(#"{"op":"trackKey","loop":"shine","target":"material:steel","path":"roughness","tick":0,"value":0.2,"duration":60}"#, ok: false)

        let loop = #""loop":"shine","target":"material:Hull","path":"roughness""#
        try send(#"{"op":"trackKey",\#(loop),"tick":0,"value":0.2,"duration":60,"interpolation":"linear"}"#)
        try send(#"{"op":"trackKey",\#(loop),"tick":30,"value":0.8,"interpolation":"linear"}"#)
        let sample = try send(#"{"op":"sampleTrack",\#(loop),"tick":15}"#)
        XCTAssertEqual(try XCTUnwrap(sample.at("/result/values/0/0")?.number), 0.5, accuracy: 1e-9)
        let shot = #""sequence":"shot","target":"material:Hull","path":"emission""#
        try send(#"{"op":"trackKey",\#(shot),"tick":0,"value":[0,0,0]}"#)
        try send(#"{"op":"trackKey",\#(shot),"tick":60,"value":[2,1,0]}"#)
        try send(#"{"op":"assert","path":"/visualMaterials/Hull/roughness","equals":0.5}"#)
        XCTAssertTrue(session.game.materialIsAnimated("Hull"))

        try send(#"{"op":"material","action":"rename","name":"Hull","to":"Keel"}"#)
        XCTAssertEqual(session.game.animations["shine"]?.tracks.first?.target, .material("Keel"))
        XCTAssertEqual(session.game.cutscenes["shot"]?.tracks?.first?.target, .material("Keel"))
        try send(#"{"op":"sampleTrack","loop":"shine","target":"material:Keel","path":"roughness","tick":15}"#)

        try send(#"{"op":"material","action":"assign","name":null,"entities":["Bow","Stern"]}"#)
        try send(#"{"op":"material","action":"remove","name":"Keel"}"#)
        XCTAssertNil(session.game.animations["shine"])
        XCTAssertNil(session.game.cutscenes["shot"]?.tracks)
        XCTAssertFalse(session.game.materialIsAnimated("Keel"))
    }
}
