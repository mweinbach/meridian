#if os(macOS)
import AppKit
import Meridian

/// The viewport's physics layer: the collider overlay, and the selected
/// joint's handles. The ring at the anchor drags the anchor; the knob at the
/// end of the axis turns it. Each drag is one undo step.
@MainActor final class PhysicsInput {
    enum Grip { case anchor, axis }
    private let editor: Editor
    /// `plane` is where the anchor was grabbed. `front` says whether the axis
    /// tip was nearer the camera than the anchor, so a turn keeps it on that side.
    private(set) var drag: (grip: Grip, joint: String, plane: D3, front: Bool)?
    /// Pixels from a handle that still grab it.
    static let reach: Float = 9
    /// Pin picking and rope path points; see DeformableInput.swift.
    private(set) lazy var deformables = DeformableInput(editor: editor)
    /// The view of the last press, for a click that picks on release.
    private var pressed: ViewRays?

    init(editor: Editor) { self.editor = editor }

    /// While playing the guides are redrawn every frame only when they show something that moves.
    var drawsWhilePlaying: Bool {
        editor.physicsTools.showColliders || editor.physicsTools.joint != nil ||
            editor.selectedIDs.contains {
                let e = editor.game.entities[$0]
                return e?.forceField != nil || e?.smokeVolume != nil || e?.smokeEmitter != nil || e?.areaLight != nil || e?.particles != nil
            }
    }

    private var handles: (name: String, joint: Joint, handles: JointHandles)? {
        guard let name = editor.physicsTools.joint, let joint = editor.game.bodyJoints[name],
              let handles = JointHandles(joint, in: editor.game) else { return nil }
        return (name, joint, handles)
    }

    func draw(view: ViewRays) {
        ColliderOverlay.draw(editor, view: view)
        ForceFieldOverlay.draw(editor, view: view)
        SmokeVolumeOverlay.draw(editor, view: view)
        ParticleOverlay.draw(editor, view: view)
        AreaLightOverlay.draw(editor, view: view)
        deformables.draw(view: view)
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
        let flags = NSEvent.modifierFlags
        pressed = view
        if !editor.playing, deformables.mouseDown(p, view: view, mode: SelectMode(shift: flags.contains(.shift),
                                                                              command: flags.contains(.command))) {
            return true
        }
        guard !editor.playing, let (name, _, handles) = handles, let grip = grip(at: p, view: view) else { return false }
        editor.beginGesture()
        let eye = view.camera.position
        func distance(_ p: D3) -> Double { ((p - eye) * (p - eye)).sum().squareRoot() }
        drag = (grip, name, handles.anchor, distance(handles.tip) < distance(handles.anchor))
        return true
    }

    func mouseDragged(_ p: V2, view: ViewRays) -> Bool {
        if deformables.mouseDragged(p, view: view) { return true }
        guard let drag else { return false }
        let eye = view.camera.position, ray = view.ray(p)
        switch drag.grip {
        case .anchor:
            // The anchor moves in the plane through where it was grabbed, facing the camera.
            let normal = D3(view.camera.forward), denominator = (ray * normal).sum()
            guard abs(denominator) > 1e-4 else { return true }
            let t = ((drag.plane - eye) * normal).sum() / denominator
            if t > 0 { editor.moveJointAnchor(drag.joint, to: eye + ray * t) }
        case .axis:
            // The tip slides on a sphere about the anchor, as a trackball does:
            // the pointer's ray meets it on the side the tip started, and past
            // its edge the axis lies across the view towards the pointer.
            guard let joint = editor.game.bodyJoints[drag.joint],
                  let handles = JointHandles(joint, in: editor.game) else { return true }
            let d = ray / (ray * ray).sum().squareRoot(), m = eye - handles.anchor
            let b = (m * d).sum(), disc = b * b - ((m * m).sum() - handles.length * handles.length)
            let t = disc >= 0 ? -b + (drag.front ? -1 : 1) * disc.squareRoot() : -b
            editor.turnJointAxis(drag.joint, to: eye + d * t - handles.anchor)
        }
        return true
    }

    func mouseUp() -> Bool {
        if let view = pressed, deformables.mouseUp(view: view) { return true }
        guard drag != nil else { return false }
        drag = nil
        editor.finishGesture(label: "Move joint handle")
        return true
    }
}
#endif
