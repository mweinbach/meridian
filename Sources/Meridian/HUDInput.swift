import Foundation

public enum HUDInput: String, Codable, Sendable, CaseIterable {
    case previous, next, accept, cancel, toggle
}

/// Presentation state is local to the host. A completed objective can show
/// the same menu again, but a draw or a resize can never reopen it.
struct HUDFocus {
    var index = 0
    var dismissedAt: Int?
}

extension Game {
    func hudMenuVisible(_ status: MissionStatus?) -> Bool {
        guard replay == nil, playback == nil, let menu = hud?.widgets.first(where: { $0.kind == .menu }) else { return false }
        return menu.visibility.matches(player: player != nil, mission: status)
            && hudFocus.dismissedAt != (status?.completedCount ?? -1)
    }

    public var hudCapturesInput: Bool {
        guard hud?.widgets.contains(where: { $0.kind == .menu }) == true else { return false }
        return hudMenuVisible(missionStatus)
    }

    public var focusedHUDChoice: Int? { hudCapturesInput ? hudFocus.index : nil }

    /// True means the host must stop routing this entire event, including
    /// when the chosen action fails or causes a cutscene to start.
    @discardableResult public func handleHUD(_ input: HUDInput) -> Bool {
        guard playback == nil, replay == nil,
              let menu = hud?.widgets.first(where: { $0.kind == .menu }) else { return false }
        let status = missionStatus
        guard menu.visibility.matches(player: player != nil, mission: status) else { return false }
        if !hudMenuVisible(status) {
            guard input == .toggle else { return false }
            hudFocus = HUDFocus()
            return true
        }
        let count = menu.choices.count
        switch input {
        case .previous: hudFocus.index = (hudFocus.index + count - 1) % count
        case .next: hudFocus.index = (hudFocus.index + 1) % count
        case .accept: chooseHUD(menu.choices[hudFocus.index].action)
        case .toggle, .cancel: chooseHUD(.dismiss)
        }
        return true
    }

    private func chooseHUD(_ action: HUDChoice.Action) {
        let step = mission?.completedCount ?? -1
        switch action {
        case .dismiss: break
        case .interact: guard interact() else { return }
        case .respawn: guard respawn() else { return }
        case .restart: guard playAgain() else { return }
        case .firstPerson: setView(.firstPerson)
        case .thirdPerson: setView(.thirdPerson)
        case .fly: setView(.fly)
        }
        hudFocus = HUDFocus(index: 0, dismissedAt: step)
    }

    /// Hover sets focus. A touch or primary click activates exactly once, on
    /// press. Even a miss belongs to the menu. Decoration never owns input.
    @discardableResult public func handleHUDPointer(at point: V2, in viewport: HUDViewport, press: Bool = true) -> Bool {
        guard replay == nil, let display = hudPresentation() else { return false }
        guard viewport.safeArea(for: display.layout) != nil else { return hudCapturesInput }
        for frame in display.frames(in: viewport).reversed() {
            let widget = frame.item.widget
            if widget.kind == .menu {
                if let i = widget.choices.indices.first(where: { frame.row($0).contains(point) }) {
                    hudFocus.index = i
                    if press { chooseHUD(widget.choices[i].action) }
                }
                return true
            }
            if press, widget.kind == .prompt && frame.rect.contains(point) {
                if widget.binding == .openMenu { return handleHUD(.toggle) }
                if mission?.finished == true { playAgain() }
                else { interact() }
                return true
            }
        }
        return hudCapturesInput
    }
}
