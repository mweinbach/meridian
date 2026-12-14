#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

/// The joint panel, couplings and the joint handles in the viewport.
final class JointEditorTests: XCTestCase {
    /// The door of Docs/Joints.md: a post, and a door turned a quarter about Y.
    @MainActor private func door() throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        try editor.game.upsert(Entity(id: "post", position: D3(0, 1.1, -4), scale: V3(0.1, 2.2, 0.1), solid: true))
        try editor.game.upsert(Entity(id: "door", position: D3(0.5, 1.1, -4), scale: V3(0.9, 2, 0.05), yaw: .pi / 2,
                                      body: Meridian.Body(kind: .dynamic, mass: 12)))
        editor.game.camera = Camera(position: D3(0, 1.5, 0), yaw: 0, pitch: 0)
        editor.choose(.entity("door"))
        return editor
    }

    private func close(_ a: D3, _ b: D3, _ tolerance: Double = 1e-6, file: StaticString = #filePath, line: UInt = #line) {
        let d = a - b
        XCTAssertLessThan((d * d).sum().squareRoot(), tolerance, "\(a) is not \(b)", file: file, line: line)
    }

    @MainActor func testANewJointIsAnchoredBetweenTheTwoWithTheAxisAlongTheObjectsX() throws {
        let editor = try door()
        let steps = editor.history.undo.count
        let name = try XCTUnwrap(editor.addBodyJoint(.hinge, a: "door", b: "post"))
        XCTAssertEqual(name, "door hinge")
        XCTAssertEqual(editor.physicsTools.joint, name, "a new joint shows its handles")
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        let joint = try XCTUnwrap(editor.game.bodyJoints[name])
        let frame = try XCTUnwrap(JointAuthoring.frame(joint, side: false, in: editor.game))
        close(frame.position, D3(0.25, 1.1, -4))
        let door = try XCTUnwrap(editor.game.worldEntity("door"))
        close(frame.rotation.rotate(D3(1, 0, 0)), door.rotation.rotate(D3(1, 0, 0)))
        XCTAssertEqual(editor.game.jointState(named: name)?.error ?? 1, 0, accuracy: 1e-9, "it starts at rest")

        let world = try XCTUnwrap(editor.addBodyJoint(.ball, a: "door", b: nil))
        let held = try XCTUnwrap(editor.game.bodyJoints[world])
        XCTAssertNil(held.b)
        close(held.frameB.position, D3(0.5, 1.1, -4), 1e-6)
        XCTAssertEqual(editor.addBodyJoint(.hinge, a: "door", b: "post"), "door hinge 2", "names stay unique")
        editor.undo()
        editor.undo()
        editor.undo()
        XCTAssertTrue(editor.game.bodyJoints.isEmpty)
    }

    @MainActor func testAxisMotionMotorAndSpringStayValid() throws {
        let editor = try door()
        let name = try XCTUnwrap(editor.addBodyJoint(.hinge, a: "door", b: "post"))
        func twist() -> Joint.Axis { editor.game.bodyJoints[name]!.angular[0] }
        editor.changeBodyJoint(name) { $0.angular[0] = JointAuthoring.setting($0.angular[0], to: .limited, angular: true) }
        XCTAssertEqual(twist().limit, Joint.Limit(lower: -.pi / 4, upper: .pi / 4))
        editor.changeBodyJoint(name) { $0.angular[0].friction = 0.4 }
        editor.changeBodyJoint(name) {
            $0.angular[0].motor = Joint.Motor(velocity: 1, maxForce: 30)
            $0.angular[0].friction = nil
        }
        XCTAssertNil(editor.message, "a motor replaces friction, which the engine would refuse beside it")
        editor.changeBodyJoint(name) { $0.angular[0].spring = Joint.Spring(frequency: 2, dampingRatio: 0.7) }
        XCTAssertEqual(twist().spring?.frequency, 2)
        editor.changeBodyJoint(name) { $0.angular[0] = JointAuthoring.setting($0.angular[0], to: .locked, angular: true) }
        XCTAssertEqual(twist(), Joint.Axis(.locked), "a locked axis carries nothing")
        editor.changeBodyJoint(name) { $0.angular[1] = JointAuthoring.setting($0.angular[1], to: .free, angular: true) }
        XCTAssertEqual(editor.game.bodyJoints[name]?.angular[1].motion, .free)

        editor.changeBodyJoint(name) { $0.breakForce = 1500 }
        editor.changeBodyJoint(name) { $0.collideConnected = true }
        XCTAssertEqual(editor.game.bodyJoints[name]?.breakForce, 1500)
        XCTAssertEqual(JointAuthoring.shown(.pi, angular: true), 180, accuracy: 1e-12)
        XCTAssertEqual(JointAuthoring.stored(90, angular: true), .pi / 2, accuracy: 1e-12)
    }

    @MainActor func testRenamingAJointCarriesItsCouplingsAlong() throws {
        let editor = try door()
        try editor.game.upsert(Entity(id: "wheel", position: D3(2, 1, -4), body: Meridian.Body(kind: .dynamic, mass: 9)))
        let pin = try XCTUnwrap(editor.addBodyJoint(.hinge, a: "door", b: nil))
        let axle = try XCTUnwrap(editor.addBodyJoint(.hinge, a: "wheel", b: nil))
        let gear = try XCTUnwrap(editor.addCoupling(.gear, a: pin, b: axle, ratio: 3))
        editor.changeCoupling(gear) { $0.ratio = 2 }
        XCTAssertEqual(editor.game.couplings[gear]?.ratio, 2)
        let pulley = try XCTUnwrap(editor.addCoupling(.pulley, a: pin, b: axle))
        XCTAssertEqual(editor.game.couplings[pulley]?.length ?? 1, 0, accuracy: 1e-9, "a pulley starts taut where the joints stand")

        editor.renameBodyJoint(pin, to: "pin")
        XCTAssertNil(editor.message)
        XCTAssertNotNil(editor.game.bodyJoints["pin"])
        XCTAssertEqual(editor.game.couplings[gear]?.a, "pin")
        XCTAssertEqual(editor.game.couplings[pulley]?.a, "pin")
        editor.renameBodyJoint("pin", to: axle)
        XCTAssertNotNil(editor.message, "a name in use is refused")
        editor.message = nil
        editor.undo()
        XCTAssertEqual(editor.game.couplings[gear]?.a, pin, "undo restores the old name everywhere")

        editor.removeCoupling(gear)
        editor.removeCoupling(pulley)
        XCTAssertTrue(editor.game.couplings.isEmpty)
        editor.removeBodyJoint(pin)
        XCTAssertNil(editor.game.bodyJoints[pin])
    }

    @MainActor func testDraggingTheHandlesIsOneUndoStepEach() throws {
        let editor = try door()
        let name = try XCTUnwrap(editor.addBodyJoint(.hinge, a: "door", b: "post"))
        let view = ViewRays(camera: editor.game.camera, size: V2(1200, 800))
        let input = PhysicsInput(editor: editor)
        var handles = try XCTUnwrap(JointHandles(try XCTUnwrap(editor.game.bodyJoints[name]), in: editor.game))
        let start = try XCTUnwrap(view.project(handles.anchor)), steps = editor.history.undo.count
        XCTAssertEqual(input.grip(at: start + V2(4, 0), view: view), .anchor)
        XCTAssertNil(input.grip(at: start + V2(40, 40), view: view))

        XCTAssertTrue(input.mouseDown(start, view: view))
        for i in 1...6 { XCTAssertTrue(input.mouseDragged(start + V2(Float(i) * 10, 0), view: view)) }
        XCTAssertTrue(input.mouseUp())
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        handles = try XCTUnwrap(JointHandles(try XCTUnwrap(editor.game.bodyJoints[name]), in: editor.game))
        XCTAssertGreaterThan(handles.anchor.x, 0.25 + 0.05, "the anchor follows the pointer to the right")
        XCTAssertEqual(handles.anchor.z, -4, accuracy: 1e-6, "in the plane facing the camera")
        XCTAssertEqual(editor.game.jointState(named: name)?.error ?? 1, 0, accuracy: 1e-9, "both sides moved together")

        let tip = try XCTUnwrap(view.project(handles.tip))
        XCTAssertEqual(input.grip(at: tip, view: view), .axis)
        XCTAssertTrue(input.mouseDown(tip, view: view))
        let anchor = try XCTUnwrap(view.project(handles.anchor))
        XCTAssertTrue(input.mouseDragged(anchor - V2(0, 380), view: view))
        XCTAssertTrue(input.mouseUp())
        XCTAssertEqual(editor.history.undo.count, steps + 2)
        let turned = try XCTUnwrap(JointHandles(try XCTUnwrap(editor.game.bodyJoints[name]), in: editor.game))
        XCTAssertGreaterThan(turned.axis.y, 0.9, "dragged straight up: \(turned.axis)")
        let raised = try XCTUnwrap(view.project(turned.tip))
        XCTAssertLessThan(raised.y, anchor.y - 50, "the tip now stands above the anchor on screen")
        XCTAssertEqual(raised.x, anchor.x, accuracy: 15)
        XCTAssertEqual(editor.game.jointState(named: name)?.angularError ?? 1, 0, accuracy: 1e-9)
        editor.undo()
        close(try XCTUnwrap(JointHandles(try XCTUnwrap(editor.game.bodyJoints[name]), in: editor.game)).axis, handles.axis)
    }

    @MainActor func testHandlesDrawEachKindsLimits() throws {
        let editor = try door()
        let hinge = try XCTUnwrap(editor.addBodyJoint(.hinge, a: "door", b: "post"))
        editor.changeBodyJoint(hinge) {
            $0.angular[0] = Joint.Axis(.limited, limit: Joint.Limit(lower: 0, upper: 1.6))
        }
        var joint = try XCTUnwrap(editor.game.bodyJoints[hinge])
        let handles = try XCTUnwrap(JointHandles(joint, in: editor.game))
        let lines = handles.limits(joint)
        XCTAssertEqual(lines.count, 2, "the arc and its two spokes")
        XCTAssertEqual(lines[0].count, JointHandles.steps + 1)
        close(lines[0][0], handles.origin + handles.frame[1] * (handles.length * 0.6))

        joint.kind = .coneTwist
        (joint.linear, joint.angular) = Joint.defaults(.coneTwist)
        XCTAssertEqual(handles.limits(joint).count, 2 + 1 + 4, "twist arc, cone rim and four lines to it")
        (joint.linear, joint.angular) = Joint.defaults(.slider)
        joint.linear[0] = Joint.Axis(.limited, limit: Joint.Limit(lower: 0, upper: 1.5))
        let rail = handles.limits(joint)
        XCTAssertEqual(rail.count, 3, "the rail and a tick at each end")
        close(rail[0][1], handles.origin + handles.frame[0] * 1.5)
    }

    @MainActor func testLiveStateShowsLoadsStopsAndABrokenLatch() throws {
        let editor = try door()
        let hinge = try XCTUnwrap(editor.addBodyJoint(.hinge, a: "door", b: "post"))
        editor.changeBodyJoint(hinge) {
            $0.angular[0] = Joint.Axis(.limited, limit: Joint.Limit(lower: -0.1, upper: 0.1), friction: 0.4)
        }
        let latch = try XCTUnwrap(editor.addBodyJoint(.ball, a: "door", b: nil))
        editor.moveJointAnchor(latch, to: D3(0.95, 1.1, -4))
        editor.changeBodyJoint(latch) { $0.breakForce = 1500 }
        let memory = editor.physicsTools.memory
        memory.observe(editor.game, playing: false)

        editor.mode = .fly
        editor.togglePlay()
        let state = try XCTUnwrap(editor.game.jointState(named: latch))
        XCTAssertEqual(JointReadout(state).strain, state.strain)
        try editor.game.applyImpulse(D3(0, 0, -12), to: "door", at: D3(0.9, 1.1, -4))
        for _ in 0..<40 {
            editor.game.step(ticks: 1)
            memory.observe(editor.game, playing: true)
        }
        XCTAssertNil(editor.game.bodyJoints[latch])
        XCTAssertEqual(memory.brokenJoints(of: "door", in: editor.game, playing: true), [latch])
        let readout = JointReadout(try XCTUnwrap(editor.game.jointState(named: hinge)))
        XCTAssertEqual(readout.rows.map(\.axis), ["Twist about X"], "locked axes are left out")
        XCTAssertNotNil(readout.rows[0].stop, "the door rests against a stop: \(readout.rows[0])")
        XCTAssertTrue(readout.rows[0].value.hasSuffix("°"))

        editor.togglePlay()
        XCTAssertNotNil(editor.game.bodyJoints[latch], "stopping brings the latch back")
        XCTAssertEqual(memory.brokenJoints(of: "door", in: editor.game, playing: false), [])
        XCTAssertEqual(JointReadout.broke.broken, true)
    }
}
#endif
