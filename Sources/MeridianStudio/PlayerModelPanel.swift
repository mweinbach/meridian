#if os(macOS)
import Meridian
import SwiftUI

extension Editor {
    func bindPlayer() {
        guard let actor = entity, let model = game.model(actor.mesh),
              let idle = actor.animation ?? model.animations.first else { return }
        let walk = model.animations.first { $0.localizedCaseInsensitiveContains("walk") }
            ?? model.animations.first { $0 != idle } ?? idle
        let feet = model.footJoints
        let avatar = PlayerAvatar(entity: actor.id, idle: idle, walk: walk,
                                  leftFoot: feet?.left, rightFoot: feet?.right)
        edit { try $0.setAvatar(avatar) }
    }

    func updatePlayer(_ change: (inout PlayerAvatar) -> Void) {
        guard let actor = entity, var avatar = game.avatar, avatar.entity == actor.id,
              let model = game.model(actor.mesh) else { return }
        change(&avatar)
        if avatar.groundFeet == true, !model.canGroundFeet(left: avatar.leftFoot, right: avatar.rightFoot) {
            avatar.groundFeet = nil
        }
        guard avatar != game.avatar else { return }
        edit { try $0.setAvatar(avatar) }
    }
}

struct PlayerModelPanel: View {
    @ObservedObject var editor: Editor
    let actor: Entity
    let model: Model

    var body: some View {
        GroupPanel("Player character", "figure.walk") {
            if let avatar = editor.game.avatar, avatar.entity == actor.id {
                choice("Idle", value: avatar.idle, options: model.animations, optional: false) { value in
                    if let value { editor.updatePlayer { $0.idle = value } }
                }
                choice("Walk", value: avatar.walk, options: model.animations, optional: false) { value in
                    if let value { editor.updatePlayer { $0.walk = value } }
                }
                choice("Run", value: avatar.run, options: model.animations) { value in editor.updatePlayer { $0.run = value } }
                choice("Airborne", value: avatar.air, options: model.animations) { value in editor.updatePlayer { $0.air = value } }
                choice("Left foot", value: avatar.leftFoot, options: model.jointNames) { value in editor.updatePlayer { $0.leftFoot = value } }
                choice("Right foot", value: avatar.rightFoot, options: model.jointNames) { value in editor.updatePlayer { $0.rightFoot = value } }
                let canGround = model.canGroundFeet(left: avatar.leftFoot, right: avatar.rightFoot)
                Toggle("Plant feet on ground", isOn: Binding(get: { avatar.groundFeet == true }, set: { enabled in
                    editor.updatePlayer { $0.groundFeet = enabled ? true : nil }
                })).disabled(!canGround)
                if !canGround, let feet = model.footJoints {
                    Button("Use detected ankles") {
                        editor.updatePlayer {
                            $0.leftFoot = feet.left
                            $0.rightFoot = feet.right
                        }
                    }
                } else if !canGround {
                    Text("Choose left and right ankles on separate legs below a shared pelvis.")
                        .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                }
                number("Walk stride · m", Double(avatar.walkStride)) { v in editor.updatePlayer { $0.walkStride = Float(v) } }
                number("Run stride · m", Double(avatar.runStride)) { v in editor.updatePlayer { $0.runStride = Float(v) } }
                number("Facing · °", Double(avatar.yawOffset) * 180 / .pi) { v in editor.updatePlayer { $0.yawOffset = Float(v * .pi / 180) } }
                LocomotionPanel(editor: editor, avatar: avatar, model: model).id(avatar.entity)
                Button("Unbind player") { editor.edit { try $0.setAvatar(nil) } }
            } else {
                Button("Use as player", action: editor.bindPlayer)
                    .disabled(actor.solid == true || actor.body != nil || actor.spin != 0 ||
                              actor.velocity != .zero || editor.game.routes[actor.id] != nil)
            }
        }.controlSize(.small)
    }
}
#endif
