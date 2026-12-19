#if os(macOS)
import Foundation
import Meridian

/// Pointer and keyboard grammar for bone edit mode. Forwarded from `Viewport`
/// before pose mode so `P` reparents selected joints while editing a skeleton.
extension Editor {
    func boneEditPointerDown(_ p: V2, view: ViewRays, shift: Bool, command: Bool, option: Bool) -> Bool {
        guard var mode = boneEditing, !option else { return false }
        if let session = mode.session {
            if !session.dragging { confirmBoneEditSession() }
            return true
        }
        let select = SelectMode(shift: shift, command: command)
        if let joint = boneEditRig()?.hit(p, project: view.project) {
            if select == .replace, mode.joints.contains(joint), mode.joints.count > 1 {
                mode.active = joint
                boneEdit = mode
            } else {
                clickEditJoint(joint, mode: select)
            }
            if select == .replace, var next = boneEdit {
                next.press = .joint(joint, start: p)
                boneEdit = next
            }
            return true
        }
        mode.press = .marquee(start: p, end: p)
        boneEdit = mode
        return true
    }

    func boneEditPointerDragged(_ p: V2, view: ViewRays) -> Bool {
        guard var mode = boneEditing else { return false }
        if mode.session != nil {
            driveBoneEditSession(to: p, view: view)
            return true
        }
        switch mode.press {
        case .marquee(let start, _):
            mode.press = .marquee(start: start, end: p)
            boneEdit = mode
            return true
        case .joint(_, let start):
            let d = p - start
            guard d.x * d.x + d.y * d.y >= 9 else { return true }
            if beginBoneEditMove(at: start, dragging: true) {
                driveBoneEditSession(to: p, view: view)
            } else {
                mode.press = nil
                boneEdit = mode
            }
            return true
        case nil:
            return false
        }
    }

    func boneEditPointerUp(_ p: V2, view: ViewRays, shift: Bool, command: Bool) -> Bool {
        guard var mode = boneEditing else { return false }
        if let session = mode.session {
            if session.dragging {
                let d = p - session.anchor
                if d.x * d.x + d.y * d.y >= 9 { confirmBoneEditSession() } else { cancelBoneEditSession() }
            }
            return true
        }
        guard let press = mode.press else { return false }
        mode.press = nil
        boneEdit = mode
        if case .joint(let name, _) = press, mode.joints.count > 1 {
            clickEditJoint(name, mode: .replace)
        }
        if case .marquee(let start, _) = press {
            let select = SelectMode(shift: shift, command: command)
            let d = p - start
            if abs(d.x) < 4 && abs(d.y) < 4 {
                if select == .replace { clickEditJoint(nil, mode: .replace) }
            } else if let rig = boneEditRig() {
                selectEditJoints(rig.inside(start, p, project: view.project), mode: select)
            }
        }
        return true
    }

    func boneEditPointerMoved(_ p: V2, view: ViewRays) -> Bool {
        guard var mode = boneEditing else { return false }
        if let session = mode.session, !session.dragging {
            driveBoneEditSession(to: p, view: view)
            return true
        }
        let hover = boneEditRig()?.hit(p, project: view.project)
        guard hover != mode.hover else { return false }
        mode.hover = hover
        boneEdit = mode
        return true
    }

    /// Returns true when bone edit mode consumed the key.
    func boneEditKey(code: UInt16, text: String, shift: Bool, command: Bool, option: Bool,
                     control: Bool, repeating: Bool, cursor: V2, view: ViewRays) -> Bool {
        guard let mode = boneEditing else { return false }
        if mode.session != nil, !command {
            let key = code == 53 ? "\u{1b}" : code == 36 || code == 76 ? "\r" : code == 51 ? "\u{7f}" : text
            _ = boneEditSessionKey(key, shift: shift, view: view)
            return true
        }
        if command { return false }
        guard !repeating else { return [5, 14, 15, 35, 7, 51, 117].contains(code) }
        switch code {
        case 53: // Esc
            if mode.joints.isEmpty { leaveBoneEdit() } else { clickEditJoint(nil, mode: .replace) }
        case 5: // G — move joint
            guard !mode.joints.isEmpty else { return false }
            _ = beginBoneEditMove(at: cursor)
        case 14: // E — extrude child bone
            _ = beginBoneEditExtrude(at: cursor)
        case 15: // Ctrl+R — roll bone
            guard control, !mode.joints.isEmpty else { return false }
            _ = beginBoneEditRoll(at: cursor)
        case 35: // P / Alt+P — parent / unparent
            if option { unparentEditJoints() } else if !shift && !control { reparentEditJoints() } else { return false }
        case 7, 51, 117: // X / Delete / Forward Delete
            guard !mode.joints.isEmpty else { return false }
            deleteEditJoints()
        case 3: // F — frame
            frameEditJoints()
        default:
            return false
        }
        return true
    }
}
#endif
