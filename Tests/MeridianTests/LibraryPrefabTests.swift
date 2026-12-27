import Foundation
@testable import Meridian
import XCTest

final class LibraryPrefabTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let source = "Door.scene.json"

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testSingleObjectWithoutPrefabMetadataStaysSingleAfterReopenAndRefresh() throws {
        let library = Game(terrain: false)
        try library.upsert(Entity(id: "Post", position: .zero))
        let file = root.appendingPathComponent(source)
        try library.save().write(to: file)
        let game = Game(terrain: false)
        let first = try game.linkAsset(source: source, entity: "Post", as: "North", assetRoot: root, scope: .entity)
        // Explicit single-object links with no bindings use the original wire shape.
        XCTAssertNil(first.prefab)
        let copy = Game(terrain: false)
        try copy.load(game.save(), assetRoot: root)
        try library.upsert(Entity(id: "Post", mesh: "sphere", position: .zero))
        try library.upsert(Entity(id: "NewChild", position: .zero, parent: "Post"))
        try library.save().write(to: file, options: .atomic)
        let next = try copy.refreshAsset("North", assetRoot: root)
        XCTAssertEqual(next.id, first.id)
        XCTAssertEqual(next.members, ["Post": "North"])
        XCTAssertEqual(copy.entities["North"]?.mesh, "sphere")
        XCTAssertEqual(copy.entities.count, 1)
    }

    func testRigPoseClipBoneAttachmentConstraintAndDriverStayInsideEachCopy() throws {
        let library = try RigFixture.game()
        try library.setPoseClip(RigFixture.bend(), named: "Bend")
        var hero = try XCTUnwrap(library.entities["hero"])
        hero.animation = "Bend"
        try library.upsert(hero)
        var cuff = Entity(id: "Cuff", position: D3(0, 0.2, 0), parent: "hero")
        cuff.joint = "lower"
        try library.upsert(cuff)
        var prop = Entity(id: "Prop", position: D3(2, 0, 0))
        prop.poseStack = PoseStack(constraints: [
            PoseConstraint(kind: .copyTransform, target: PoseTarget(entity: "hero", joint: "lower"))
        ])
        try library.upsert(prop)
        try library.upsert(Entity(id: "Control", position: .zero))
        try library.setDriver(PropertyDriver(name: "lift",
            target: .property(target: .entity("Control"), path: "position", channel: 1),
            variables: [.property("x", target: .entity("hero"), path: "position", channel: 0)],
            expression: "x"))
        try library.setCollection(SceneCollection(name: "Actor", entities: ["hero", "Prop", "Control"]))
        try library.save().write(to: root.appendingPathComponent(source))
        let game = Game(terrain: false)
        for name in ["Lead", "Double"] {
            let link = try game.linkAsset(source: source, entity: "Actor", as: name, assetRoot: root, scope: .collection)
            let actor = try XCTUnwrap(link.members["hero"])
            let attachment = try XCTUnwrap(game.entities[try XCTUnwrap(link.members["Cuff"])])
            let copy = try XCTUnwrap(game.entities[try XCTUnwrap(link.members["Prop"])])
            let mesh = try XCTUnwrap(game.entities[actor]?.mesh)
            let clip = try XCTUnwrap(game.entities[actor]?.animation)
            XCTAssertTrue(mesh.hasPrefix(link.id.uuidString + "/"))
            XCTAssertEqual(game.poseClips[clip]?.model, mesh)
            XCTAssertNotNil(game.model(mesh))
            XCTAssertEqual(attachment.parent, actor)
            XCTAssertEqual(attachment.joint, "lower")
            XCTAssertEqual(copy.poseStack?.constraints?.first?.target?.entity, actor)
            XCTAssertEqual(copy.poseStack?.constraints?.first?.target?.joint, "lower")
            let driver = try XCTUnwrap(game.drivers?.first(where: { $0.name.hasPrefix(link.id.uuidString + "/") }))
            XCTAssertEqual(driver.variables.first?.target, .entity(actor))
            XCTAssertEqual(driver.target.entityID, link.members["Control"])
            XCTAssertEqual(try game.assetLinkStatus(name, assetRoot: root).state, .current)
        }
    }

    func testMultiRootJointEndpointsHavePrivateNamesAndLocalEditsBlockRefresh() throws {
        let library = Game(terrain: false)
        try library.upsert(Entity(id: "A", position: D3(0, 2, 0), body: Body()))
        try library.upsert(Entity(id: "B", position: D3(2, 2, 0), body: Body()))
        try library.setJoint(DistanceJoint(a: "A", b: "B", length: 2), named: "Bar")
        try library.setCollection(SceneCollection(name: "Pieces", entities: ["A", "B"]))
        try library.save().write(to: root.appendingPathComponent(source))
        let game = Game(terrain: false)
        let left = try game.linkAsset(source: source, entity: "Pieces", as: "Left", assetRoot: root, scope: .collection)
        let right = try game.linkAsset(source: source, entity: "Pieces", as: "Right", assetRoot: root, scope: .collection)
        let key = left.id.uuidString + "/Bar"
        var bar = try XCTUnwrap(game.joints[key])
        XCTAssertEqual(bar.a, left.members["A"])
        XCTAssertEqual(bar.b, left.members["B"])
        XCTAssertEqual(game.joints[right.id.uuidString + "/Bar"]?.b, right.members["B"])
        bar.length = 3
        try game.setJoint(bar, named: key)
        let before = try game.save()
        XCTAssertEqual(try game.assetLinkStatus("Left", assetRoot: root).state, .conflict)
        XCTAssertThrowsError(try game.refreshAsset("Left", assetRoot: root))
        XCTAssertEqual(try game.save(), before)
        XCTAssertEqual(try game.assetLinkStatus("Right", assetRoot: root).state, .current)
    }

    private func writeDoor(width: Float = 1, knob: Bool = true, latch: Bool = false) throws {
        let library = Game(terrain: false)
        var paint = VisualMaterial()
        paint.roughness = width == 1 ? 0.4 : 0.8
        try library.setVisualMaterial(paint, named: "Paint")
        try library.upsert(Entity(id: "Frame", position: D3(1, 0, 0)))
        var door = Entity(id: "Panel", position: D3(0, 0, 0.25), scale: V3(width, 2, 0.1), parent: "Frame")
        door.visualMaterial = "Paint"
        try library.upsert(door)
        if knob {
            try library.upsert(Entity(id: "Knob", mesh: "sphere", position: D3(0.4, 0, 0), parent: "Panel"))
        }
        if latch {
            try library.upsert(Entity(id: "Latch", position: D3(-0.4, 0, 0), parent: "Panel"))
        }
        var camera = Entity(id: "Lens", position: D3(0, 2, 4), parent: "Frame")
        camera.camera = CameraRig(focusTarget: "Panel")
        try library.upsert(camera)
        try library.upsert(Entity(id: "Unrelated", position: .zero))
        try library.setCollection(SceneCollection(name: "Doors", entities: ["Frame"]))
        try library.setCollection(SceneCollection(name: "Details", entities: ["Lens"], parent: "Doors"))
        try library.save().write(to: root.appendingPathComponent(source), options: .atomic)
    }

    func testTwoCopiesRefreshRemovedOverrideRelinkDetachAndOfflinePackage() throws {
        try writeDoor()
        let game = Game(terrain: false)
        let a = try game.linkAsset(source: source, entity: "Frame", as: "Left", assetRoot: root)
        let b = try game.linkAsset(source: source, entity: "Frame", as: "Right", assetRoot: root)
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertEqual(a.revision, b.revision)
        XCTAssertEqual(a.members.count, 4)
        XCTAssertTrue(Set(a.members.values).isDisjoint(with: b.members.values))
        XCTAssertNil(game.entities["Unrelated"])
        let panel = try XCTUnwrap(a.members["Panel"])
        let otherPanel = try XCTUnwrap(b.members["Panel"])
        let knob = try XCTUnwrap(a.members["Knob"])
        let camera = try XCTUnwrap(a.members["Lens"])
        XCTAssertEqual(game.entities[knob]?.parent, panel)
        XCTAssertEqual(game.entities[knob]?.position, D3(0.4, 0, 0))
        XCTAssertEqual(game.entities[camera]?.camera?.focusTarget, panel)
        XCTAssertEqual(game.entities[panel]?.parent, "Left")
        let look = try XCTUnwrap(game.entities[panel]?.visualMaterial)
        XCTAssertNotEqual(game.entities[otherPanel]?.visualMaterial, look)
        var local = try XCTUnwrap(game.entities[panel])
        local.yaw = 0.4
        try game.upsert(local)
        var handle = try XCTUnwrap(game.entities[knob])
        handle.position = D3(1, 0, 0)
        try game.upsert(handle)

        try writeDoor(width: 2, knob: false, latch: true)
        let before = try game.save()
        let report = try game.assetLinkStatus("Left", assetRoot: root)
        XCTAssertEqual(report.state, .conflict)
        XCTAssertEqual(report.removedOverrides, ["Knob"])
        XCTAssertTrue(report.overrides.contains("Panel/yaw"))
        XCTAssertThrowsError(try game.refreshAsset("Left", assetRoot: root))
        XCTAssertEqual(try game.save(), before)
        let refreshed = try game.refreshAsset("Left", assetRoot: root, discardRemoved: ["Knob"])
        XCTAssertEqual(refreshed.id, a.id)
        XCTAssertEqual(refreshed.members["Panel"], panel)
        XCTAssertNil(game.entities[knob])
        XCTAssertEqual(game.entities[try XCTUnwrap(refreshed.members["Latch"])]?.parent, panel)
        XCTAssertEqual(game.entities[panel]?.yaw, local.yaw)
        XCTAssertEqual(game.entities[panel]?.scale.x, 2)
        XCTAssertEqual(game.visualMaterials[look]?.roughness, 0.8)
        XCTAssertEqual(game.entities[otherPanel]?.scale.x, 1)
        XCTAssertNotNil(game.entities[try XCTUnwrap(b.members["Knob"])])
        XCTAssertNil(game.assetLinks["Right"]?.members["Latch"])
        XCTAssertEqual(try game.assetLinkStatus("Left", assetRoot: root).state, .current)
        let moved = "Replacement.scene.json"
        try FileManager.default.moveItem(at: root.appendingPathComponent(source), to: root.appendingPathComponent(moved))
        let relinked = try game.relinkAsset("Left", source: moved, assetRoot: root)
        XCTAssertEqual(relinked.members, refreshed.members)
        XCTAssertEqual(relinked.id, a.id)
        try FileManager.default.removeItem(at: root.appendingPathComponent(moved))
        try game.makeAssetUnique("Right")
        let offline = Game(terrain: false)
        try offline.load(game.save(), assetRoot: root)
        XCTAssertEqual(offline.assetLinks["Left"], relinked)
        XCTAssertNil(offline.assetLinks["Right"])
        XCTAssertEqual(offline.entities[panel]?.yaw, local.yaw)
        XCTAssertEqual(offline.entities[otherPanel]?.parent, "Right")
        let output = root.appendingPathComponent("Build")
        try offline.bundle(assetRoot: root, to: output)
        let portable = Game(terrain: false)
        try portable.openScene(at: output.appendingPathComponent("main.scene.json"))
        XCTAssertTrue(portable.assetLinks.isEmpty)
        XCTAssertEqual(portable.entities[camera]?.camera?.focusTarget, panel)
        XCTAssertEqual(offline.assetLinks["Left"]?.id, a.id)
    }

    func testCollectionBringsNestedGroupsAndExternalTargetsRequireBinding() throws {
        try writeDoor()
        let game = Game(terrain: false)
        let first = try game.linkAsset(source: source, entity: "Doors", as: "East", assetRoot: root, scope: .collection)
        let second = try game.linkAsset(source: source, entity: "Doors", as: "West", assetRoot: root, scope: .collection)
        XCTAssertEqual(first.revision, second.revision)
        XCTAssertEqual(first.members["Frame"], "East")
        XCTAssertEqual(game.collections?.first(where: { $0.name == "East" })?.entities, ["East"])
        let details = try XCTUnwrap(game.collections?.first(where: { $0.parent == "East" }))
        XCTAssertEqual(details.entities, [try XCTUnwrap(first.members["Lens"])])
        XCTAssertNil(game.entities["Unrelated"])
        try game.upsert(Entity(id: "Panel", position: .zero))
        let before = try game.save()
        XCTAssertThrowsError(try game.linkAsset(source: source, entity: "Lens", as: "Camera", assetRoot: root, scope: .entity))
        XCTAssertEqual(try game.save(), before)
        let binding = ["Panel": "West"]
        try game.linkAsset(source: source, entity: "Lens", as: "Camera", assetRoot: root, scope: .entity, bindings: binding)
        XCTAssertEqual(game.entities["Camera"]?.camera?.focusTarget, "West")
        XCTAssertNil(game.entities["Camera"]?.parent)
        try game.relinkAsset("Camera", source: source, assetRoot: root, bindings: ["Panel": "East"])
        XCTAssertEqual(game.entities["Camera"]?.camera?.focusTarget, "East")
        let rebound = try game.save()
        XCTAssertThrowsError(try game.relinkAsset("Camera", source: source, assetRoot: root, bindings: ["Panel": "NoSuchObject"]))
        XCTAssertEqual(try game.save(), rebound)
    }

    func testNestedHierarchyRefreshUsesCurrentLeafAndRejectsDescendantCycleAtomically() throws {
        try writeDoor()
        let middle = Game(terrain: false)
        try middle.upsert(Entity(id: "Wall", position: .zero))
        let inner = try middle.linkAsset(source: source, entity: "Frame", as: "Door", assetRoot: root)
        var placement = try XCTUnwrap(middle.entities["Door"])
        placement.parent = "Wall"
        placement.position = D3(5, 0, 2)
        try middle.upsert(placement)
        let intermediate = root.appendingPathComponent("Wall.scene.json")
        let saved = try middle.save()
        try saved.write(to: intermediate)
        let game = Game(terrain: false)
        let first = try game.linkAsset(source: intermediate.lastPathComponent, entity: "Wall", as: "Set", assetRoot: root)
        let leaf = try XCTUnwrap(first.members[try XCTUnwrap(inner.members["Panel"])])
        let door = try XCTUnwrap(first.members["Door"])
        XCTAssertEqual(game.entities[leaf]?.parent, door)
        try writeDoor(width: 3, latch: true)
        XCTAssertEqual(try game.assetLinkStatus("Set", assetRoot: root).state, .changed)
        let updated = try game.refreshAsset("Set", assetRoot: root)
        XCTAssertEqual(updated.id, first.id)
        XCTAssertEqual(game.entities[leaf]?.scale.x, 3)
        XCTAssertEqual(game.entities[door]?.position, placement.position)
        XCTAssertEqual(updated.members.count, first.members.count + 1)
        XCTAssertEqual(try Data(contentsOf: intermediate), saved)
        let cycle = Game(terrain: false)
        try cycle.linkAsset(source: intermediate.lastPathComponent, entity: "Wall", as: "Frame", assetRoot: root)
        try cycle.save().write(to: root.appendingPathComponent(source), options: .atomic)
        let before = try game.save()
        XCTAssertEqual(try game.assetLinkStatus("Set", assetRoot: root).state, .cycle)
        XCTAssertThrowsError(try game.refreshAsset("Set", assetRoot: root))
        XCTAssertEqual(try game.save(), before)
    }
}
