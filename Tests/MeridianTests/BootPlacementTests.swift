import XCTest
@testable import Meridian

final class BootPlacementTests: XCTestCase {
    func testObliqueStepKeepsBothMaraBootsClearOfTheRiser() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_VERIFY_MARA"] == "1",
                          "Set MERIDIAN_VERIFY_MARA=1 to include the full Breakwater asset")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Breakwater/Art/Models/Mara")
        let model = try Model(data: Data(contentsOf: root.appendingPathComponent("Mara.glb"), options: .mappedIfSafe),
                              baseURL: root)
        let game = Game(terrain: false)
        game.register(model: model, as: "mara")
        let rise = 0.184
        try game.upsert(Entity(id: "keeper", mesh: "mara", position: .zero, yaw: .pi + 0.381))
        try game.upsert(Entity(id: "lower", position: D3(0, -0.25, 0), scale: V3(4, 0.5, 4), solid: true))
        try game.upsert(Entity(id: "upper", position: D3(0, rise * 0.5, -0.5),
                               scale: V3(1.744, Float(rise), 1), solid: true))
        try game.setAvatar(PlayerAvatar(entity: "keeper", idle: "On watch", walk: "Headway",
                                        leftFoot: "LeftFoot", rightFoot: "RightFoot", groundFeet: true))
        // The ankle centres are both below the lip. The left ball reaches
        // the upper step. The right toe just clips its outer corner.
        game.setView(.thirdPerson, at: D3(0.64, rise, 0.059))
        let actor = try XCTUnwrap(game.presentedEntity("keeper"))
        let part = try XCTUnwrap(model.parts.firstIndex {
            $0.materialName?.contains("vulcanised") == true && $0.mesh.vertices.contains { $0.position.y <= 0.001 }
        })
        let boot = game.draws(for: actor, eye: .zero)[part]
        var left = Double.infinity, right = Double.infinity, penetration = 0.0
        for (rest, posed) in zip(model.parts[part].mesh.vertices, boot.mesh.vertices) where rest.position.y < 0.06 {
            let p = D3(boot.transform(posed.position))
            let top = abs(p.x) < 0.872 && p.z < 0 ? rise : 0
            penetration = max(penetration, top - p.y)
            if rest.position.x > 0, top == rise { left = min(left, p.y - top) }
            if rest.position.x < 0, top == 0 { right = min(right, p.y) }
        }
        XCTAssertLessThan(penetration, 0.003)
        XCTAssertEqual(left, 0, accuracy: 0.003)
        XCTAssertEqual(right, 0, accuracy: 0.003)
    }
}
