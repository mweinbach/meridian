#if os(macOS)
import Meridian

extension Editor {
    func addObjectiveHUD() {
        guard game.hud == nil else { return }
        editHUD("Add objective HUD") {
            let left = V2(14, 7)
            $0.widgets = [
                HUDWidget(id: "card", kind: .panel, size: V2(336, 120), visibility: .mission),
                HUDWidget(id: "title", kind: .label, offset: left, size: V2(236, 30), visibility: .mission,
                          color: V4(1, 0.8, 0.4, 1), binding: .title),
                HUDWidget(id: "count", kind: .label, offset: V2(255, 7), size: V2(72, 30), visibility: .mission,
                          binding: .progress),
                HUDWidget(id: "objective", kind: .label, offset: V2(14, 36), size: V2(308, 54), visibility: .mission,
                          binding: .objective),
                HUDWidget(id: "bar", kind: .progress, offset: V2(14, 96), size: V2(308, 12), visibility: .mission),
                HUDWidget(id: "use", kind: .prompt, anchor: .bottom, size: V2(260, 56), visibility: .canInteract),
                HUDWidget(id: "again", kind: .prompt, anchor: .bottom, size: V2(260, 56), visibility: .finished)
            ]
        }
    }

    /// Always edit the live document. A missing layout means that Play uses
    /// the built-in objectives. No preview focus can reach the undo history.
    func editHUD(_ label: String, _ update: (inout HUDLayout) -> Void) {
        guard !playing else { return }
        var next = game.hud ?? HUDLayout(widgets: [])
        update(&next)
        let result: HUDLayout? = next.widgets.isEmpty ? nil : next
        guard result != game.hud else { return }
        edit(label) { try $0.setHUD(result) }
    }

    func editHUDWidget(_ id: String, _ update: (inout HUDWidget) -> Void) {
        editHUD("Edit HUD · " + id) { layout in
            guard let i = layout.widgets.firstIndex(where: { $0.id == id }) else { return }
            update(&layout.widgets[i])
        }
    }

    func addHUDWidget(_ kind: HUDWidget.Kind) -> String? {
        guard !playing else { return nil }
        let ids = Set(game.hud?.widgets.map(\.id) ?? [])
        var number = 1
        while ids.contains(kind.rawValue + String(number)) { number += 1 }
        let id = kind.rawValue + String(number)
        let widget: HUDWidget
        switch kind {
        case .panel:
            widget = HUDWidget(id: id, kind: kind, size: V2(332, 94))
        case .label:
            widget = HUDWidget(id: id, kind: kind, size: V2(310, 40), text: "New label")
        case .image:
            guard let texture = game.textureNames.first else {
                message = "Import a texture before adding a HUD image."
                return nil
            }
            widget = HUDWidget(id: id, kind: kind, anchor: .topRight, size: V2(72, 72), texture: texture)
        case .progress:
            widget = HUDWidget(id: id, kind: kind, offset: V2(14, 65), size: V2(304, 14), visibility: .mission)
        case .prompt:
            widget = HUDWidget(id: id, kind: kind, anchor: .bottom, size: V2(252, 54), visibility: .canInteract)
        case .menu:
            widget = HUDWidget(id: id, kind: kind, anchor: .center, size: V2(320, 184), text: "Choose a view",
                               choices: [HUDChoice("First person", action: .firstPerson),
                                         HUDChoice("Third person", action: .thirdPerson),
                                         HUDChoice("Continue", action: .dismiss)])
        }
        editHUD("Add HUD " + kind.rawValue) { $0.widgets.append(widget) }
        return game.hud?.widgets.last?.id == id ? id : nil
    }
}
#endif
