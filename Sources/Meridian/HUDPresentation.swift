import Foundation

public struct HUDRect: Equatable, Sendable {
    public let origin, size: V2
    public var center: V2 { origin + size * 0.5 }

    public func contains(_ p: V2) -> Bool {
        p.x >= origin.x && p.y >= origin.y && p.x < origin.x + size.x && p.y < origin.y + size.y
    }
}

/// All geometry, including platform insets, uses the same top-left display space
/// as PortableHUD. There is no dependency on the scene's internal resolution.
public struct HUDViewport: Sendable {
    public let size, leading, trailing: V2

    public init(size: V2, topLeft: V2 = .zero, bottomRight: V2 = .zero) {
        self.size = size
        leading = topLeft
        trailing = bottomRight
    }

    public func safeArea(for layout: HUDLayout) -> (rect: HUDRect, scale: Float)? {
        let extent = size - leading - trailing
        guard extent.x > 0, extent.y > 0, extent.x.isFinite, extent.y.isFinite,
              leading.x >= 0, leading.y >= 0, trailing.x >= 0, trailing.y >= 0 else { return nil }
        // Limit shrinkage on phones. Portrait and unusually narrow windows
        // constrain individual widgets instead of letterboxing the whole HUD.
        let fit = min(extent.x / 1152, extent.y / 648)
        let scale = min(extent.x / 400, extent.y / 300, max(0.65, fit)) * layout.scale
        let pad = min(layout.margin * scale, min(extent.x, extent.y) * 0.2)
        let inset = V2(repeating: pad)
        return (HUDRect(origin: leading + inset, size: extent - 2 * inset), scale)
    }

    public func rect(for widget: HUDWidget, in layout: HUDLayout) -> HUDRect? {
        guard let (area, scale) = safeArea(for: layout) else { return nil }
        let desired = widget.size * scale
        let size = desired * min(1, area.size.x / desired.x, area.size.y / desired.y)
        let room = area.size - size
        let p = widget.anchor.pivot * room + widget.offset * scale
        let offset = V2(max(0, min(room.x, p.x)), max(0, min(room.y, p.y)))
        return HUDRect(origin: area.origin + offset, size: size)
    }
}

/// Immutable values for one frame, also used for shutter-open movie snapshots.
/// No retained Game, simulation callbacks, AppKit objects or expression evaluation.
public struct HUDPresentation: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let widget: HUDWidget
        public let text: String
        public let fraction: Float
        let image: Texture2D?

        public static func == (a: Self, b: Self) -> Bool {
            a.widget == b.widget && a.text == b.text && a.fraction == b.fraction && a.image === b.image
        }
    }

    public let layout: HUDLayout
    public let items: [Item]
    public let focus: Int?

    public func frames(in viewport: HUDViewport) -> [HUDFrame] {
        items.compactMap { item in
            guard let rect = viewport.rect(for: item.widget, in: layout) else { return nil }
            return HUDFrame(item: item, rect: rect)
        }
    }
}

public struct HUDFrame: Sendable {
    public let item: HUDPresentation.Item
    public let rect: HUDRect

    /// Hit tests and painting use the same half-open rows, including the
    /// optional title band. The title consumes a click without choosing.
    func row(_ index: Int) -> HUDRect {
        let header = item.text.isEmpty ? 0 : 1
        let height = rect.size.y / Float(item.widget.choices.count + header)
        return HUDRect(origin: rect.origin + V2(0, Float(index + header) * height),
                       size: V2(rect.size.x, height))
    }
}

extension Game {
    /// Preview reveals conditional layers for editing without opening a menu
    /// or executing an action. Play and capture sample only live values.
    public func hudPresentation(preview: Bool = false, gamepad: Bool = false, touch: Bool = false) -> HUDPresentation? {
        hudPresentation(preview: preview, layout: hud, gamepad: gamepad, touch: touch)
    }

    @_spi(Studio) public func hudPresentation(preview: Bool, layout: HUDLayout?, gamepad: Bool = false,
                                              touch: Bool = false) -> HUDPresentation? {
        guard let hud = layout, preview || playback == nil else { return nil }
        let status = missionStatus
        let progress = status.map { Float($0.completedCount) / Float($0.total) } ?? 0
        func value(_ binding: HUDBinding) -> String {
            switch binding {
            case .none: return ""
            case .title: return status?.title ?? ""
            case .objective: return status?.objective ?? ""
            case .target: return status?.target ?? ""
            case .progress: return status.map { "\($0.completedCount)/\($0.total)" } ?? ""
            case .distance: return status?.distance.map { String(format: "%.1f M", $0) } ?? ""
            case .elapsed:
                guard let status else { return "" }
                let seconds = Int(Double(status.elapsedTicks) * Game.timeStep)
                return String(format: "%02ld:%02ld", seconds / 60, seconds % 60)
            case .viewMode: return viewMode.rawValue
            case .openMenu: return gamepad ? "Start  Menu" : touch ? "Tap  Menu" : "Tab  Menu"
            case .interaction:
                guard let status else { return "" }
                if status.automatic { return "Enter area" }
                if !status.canInteract && !status.finished { return "Move closer" }
                let key = gamepad ? "X" : touch ? "Tap" : status.finished ? "Return" : "F"
                return key + (status.finished ? "  Restart" : "  Interact")
            }
        }
        var items = [HUDPresentation.Item]()
        for widget in hud.widgets {
            if !preview {
                guard widget.visibility.matches(player: player != nil, mission: status) else { continue }
                if widget.kind == .menu && !hudMenuVisible(status) { continue }
                if widget.binding == .openMenu {
                    guard let menu = hud.widgets.first(where: { $0.kind == .menu }),
                          menu.visibility.matches(player: player != nil, mission: status) else { continue }
                }
            }
            let bound = value(widget.binding)
            let text = [widget.text, bound].filter { !$0.isEmpty }.joined(separator: " ")
            if !preview, widget.kind == .prompt, text.isEmpty { continue }
            items.append(.init(widget: widget, text: text, fraction: progress, image: widget.texture.flatMap(texture)))
        }
        var focus: Int?
        if let i = items.firstIndex(where: { $0.widget.kind == .menu }) {
            let menu = items.remove(at: i)
            items.append(menu)
            focus = preview ? 0 : hudFocus.index
        }
        return HUDPresentation(layout: hud, items: items, focus: focus)
    }
}
