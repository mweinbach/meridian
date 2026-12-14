#if os(macOS)
import AppKit
import Meridian

/// The viewport's physics layer: the collider overlay, and the selected
/// joint's handles. The ring at the anchor drags the anchor; the knob at the
/// end of the axis turns it. Each drag is one undo step.
@MainActor final class PhysicsInput {
    enum Grip { case anchor, axis }
    private let editor: Editor
    private(set) var drag: (grip: Grip, joint: String, plane: D3)?
    /// Pixels from a handle that still grab it.
    static let reach: Float = 9

    init(editor: Editor) { self.editor = editor }

    /// While playing the guides are redrawn every frame only when they show something that moves.
    var drawsWhilePlaying: Bool { editor.physicsTools.showColliders || editor.physicsTools.joint != nil }

    private var handles: (name: String, joint: Joint, handles: JointHandles)? {
        guard let name = editor.physicsTools.joint, let joint = editor.game.bodyJoints[name],
              let handles = JointHandles(joint, in: editor.game) else { return nil }
        return (name, joint, handles)
    }

    func draw(view: ViewRays) {
        ColliderOverlay.draw(editor, view: view)
        guard let (name, joint, handles) = handles, let anchor = view.project(handles.anchor) else { return }
        func point(_ p: V2) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }
        func stroke(_ path: NSBezierPath, _ color: NSColor, _ width: CGFloat) {
            path.lineWidth = width + 2
            NSColor.black.withAlphaComponent(0.45).setStroke()
            path.stroke()
            path.lineWidth = width
            color.setStroke()
            path.stroke()
        }
        let limits = NSBezierPath()
        for line in handles.limits(joint) {
            var connected = false
            for p in line {
                guard let q = view.project(p) else { connected = false; continue }
                if connected { limits.line(to: point(q)) } else { limits.move(to: point(q)) }
                connected = true
            }
        }
        stroke(limits, .systemYellow, 1.2)
        if let tip = view.project(handles.tip) {
            let shaft = NSBezierPath()
            shaft.move(to: point(anchor))
            shaft.line(to: point(tip))
            stroke(shaft, .systemRed, drag?.grip == .axis ? 3 : 2)
            let knob = NSBezierPath(ovalIn: CGRect(x: CGFloat(tip.x) - 5, y: CGFloat(tip.y) - 5, width: 10, height: 10))
            NSColor.systemRed.setFill()
            knob.fill()
        }
        stroke(NSBezierPath(ovalIn: CGRect(x: CGFloat(anchor.x) - 7, y: CGFloat(anchor.y) - 7, width: 14, height: 14)),
               .white, drag?.grip == .anchor ? 2.5 : 1.6)
        NSAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white
        ]).draw(at: CGPoint(x: CGFloat(anchor.x) + 10, y: CGFloat(anchor.y) + 4))
    }

    /// Which handle is under the pointer, the axis knob first.
    func grip(at p: V2, view: ViewRays) -> Grip? {
        guard let (_, _, handles) = handles else { return nil }
        func near(_ point: D3) -> Bool {
            guard let q = view.project(point) else { return false }
            let d = q - p
            return (d.x * d.x + d.y * d.y).squareRoot() <= Self.reach
        }
        if near(handles.tip) { return .axis }
        return near(handles.anchor) ? .anchor : nil
    }

    func mouseDown(_ p: V2, view: ViewRays) -> Bool {
        guard !editor.playing, let (name, _, handles) = handles, let grip = grip(at: p, view: view) else { return false }
        editor.beginGesture()
        drag = (grip, name, grip == .axis ? handles.tip : handles.anchor)
        return true
    }

    func mouseDragged(_ p: V2, view: ViewRays) -> Bool {
        guard let drag else { return false }
        // The handle moves in the plane through where it was grabbed, facing the camera.
        let normal = D3(view.camera.forward), ray = view.ray(p)
        let denominator = (ray * normal).sum()
        guard abs(denominator) > 1e-4 else { return true }
        let t = ((drag.plane - view.camera.position) * normal).sum() / denominator
        guard t > 0 else { return true }
        let hit = view.camera.position + ray * t
        switch drag.grip {
        case .anchor: editor.moveJointAnchor(drag.joint, to: hit)
        case .axis:
            guard let anchor = editor.game.bodyJoints[drag.joint].flatMap({ JointAuthoring.frame($0, side: false, in: editor.game) })
            else { return true }
            editor.turnJointAxis(drag.joint, to: hit - anchor.position)
        }
        return true
    }

    func mouseUp() -> Bool {
        guard drag != nil else { return false }
        drag = nil
        editor.finishGesture(label: "Move joint handle")
        return true
    }
}
#endif
