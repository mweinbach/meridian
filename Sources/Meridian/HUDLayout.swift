import Foundation

/// Display coordinates start at the top left. Offsets move the matching
/// corner (or midpoint) of the widget relative to the safe area's anchor.
public enum HUDAnchor: String, Codable, CaseIterable, Sendable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight

    var pivot: V2 {
        switch self {
        case .topLeft: .zero
        case .top: V2(0.5, 0)
        case .topRight: V2(1, 0)
        case .left: V2(0, 0.5)
        case .center: V2(repeating: 0.5)
        case .right: V2(1, 0.5)
        case .bottomLeft: V2(0, 1)
        case .bottom: V2(0.5, 1)
        case .bottomRight: V2(repeating: 1)
        }
    }
}

public enum HUDVisibility: String, CaseIterable, Codable, Sendable {
    case always, player, mission, inProgress, canInteract, finished, hidden

    func matches(player: Bool, mission: MissionStatus?) -> Bool {
        switch self {
        case .always: true
        case .player: player
        case .mission: mission != nil
        case .inProgress: mission?.finished == false
        case .canInteract: mission?.canInteract == true
        case .finished: mission?.finished == true
        case .hidden: false
        }
    }
}

public enum HUDBinding: String, CaseIterable, Codable, Sendable {
    case none, title, objective, target, progress, distance, elapsed, viewMode, interaction, openMenu
}

public struct HUDChoice: Codable, Equatable, Sendable {
    public enum Action: String, Codable, CaseIterable, Sendable {
        case dismiss, interact, respawn, restart, firstPerson, thirdPerson, fly
    }

    public var title: String
    public var action: Action

    public init(_ title: String, action: Action) {
        self.title = title
        self.action = action
    }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, ["title", "action"], in: "HUD choice")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        action = try c.decode(Action.self, forKey: .action)
    }
}

public struct HUDWidget: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case panel, label, image, progress, prompt, menu
    }

    public var id: String
    public var kind: Kind
    public var anchor: HUDAnchor
    public var offset, size: V2
    public var visibility: HUDVisibility
    public var color: V4?
    public var text: String
    public var binding: HUDBinding
    public var texture: String?
    public var choices: [HUDChoice]

    public init(id: String, kind: Kind, anchor: HUDAnchor = .topLeft, offset: V2 = .zero, size: V2,
                visibility: HUDVisibility = .always, color: V4? = nil, text: String = "",
                binding: HUDBinding? = nil, texture: String? = nil, choices: [HUDChoice] = []) {
        self.id = id
        self.kind = kind
        self.anchor = anchor
        self.offset = offset
        self.size = size
        self.visibility = visibility
        self.color = color
        self.text = text
        self.binding = binding ?? (kind == .progress ? .progress : kind == .prompt ? .interaction : HUDBinding.none)
        self.texture = texture
        self.choices = choices
    }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, ["id", "kind", "anchor", "offset", "size", "visibility", "color",
                                      "text", "binding", "texture", "choices"], in: "HUD widget")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: c.decode(String.self, forKey: .id), kind: c.decode(Kind.self, forKey: .kind),
                      anchor: c.decodeIfPresent(HUDAnchor.self, forKey: .anchor) ?? .topLeft,
                      offset: c.decodeIfPresent(V2.self, forKey: .offset) ?? .zero,
                      size: c.decode(V2.self, forKey: .size),
                      visibility: c.decodeIfPresent(HUDVisibility.self, forKey: .visibility) ?? .always,
                      color: c.decodeIfPresent(V4.self, forKey: .color),
                      text: c.decodeIfPresent(String.self, forKey: .text) ?? "",
                      binding: c.decodeIfPresent(HUDBinding.self, forKey: .binding),
                      texture: c.decodeIfPresent(String.self, forKey: .texture),
                      choices: c.decodeIfPresent([HUDChoice].self, forKey: .choices) ?? [])
    }
}

/// Widgets are painted in array order. The one optional menu is always on top.
public struct HUDLayout: Codable, Equatable, Sendable {
    public var widgets: [HUDWidget]
    public var margin, scale: Float

    public init(widgets: [HUDWidget], margin: Float = 24, scale: Float = 1) {
        self.widgets = widgets
        self.margin = margin
        self.scale = scale
    }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, ["widgets", "margin", "scale"], in: "HUD layout")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(widgets: c.decode([HUDWidget].self, forKey: .widgets),
                      margin: c.decodeIfPresent(Float.self, forKey: .margin) ?? 24,
                      scale: c.decodeIfPresent(Float.self, forKey: .scale) ?? 1)
    }

    func validate(textures: [String: Texture2D]) throws {
        func invalid(_ reason: String) -> SceneError { .invalidSnapshot(reason: "HUD: " + reason) }
        func valid(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard (1...64).contains(widgets.count), (0...128).contains(margin), (0.5...2).contains(scale)
        else { throw invalid("Expected 1...64 widgets, margin 0...128 and scale 0.5...2.") }
        var ids = Set<String>(), menus = 0, images = 0
        for w in widgets {
            guard valid(w.id), w.id.utf8.count <= 80, ids.insert(w.id).inserted else {
                throw invalid("Widget IDs must be unique, nonblank and at most 80 UTF-8 bytes.")
            }
            guard (12...4096).contains(w.size.x), (12...4096).contains(w.size.y),
                  abs(w.offset.x) <= 4096, abs(w.offset.y) <= 4096, w.text.utf8.count <= 512 else {
                throw invalid("\(w.id) needs a size of 12...4096, offsets within ±4096 and at most 512 bytes of text.")
            }
            if let color = w.color, !(0..<4).allSatisfy({ (0...1).contains(color[$0]) }) {
                throw invalid("\(w.id) needs a straight sRGB color [r,g,b,a] in 0...1.")
            }
            if w.kind == .image {
                images += 1
                guard images <= 8 else { throw invalid("At most 8 texture images per layout.") }
                guard let name = w.texture, textures[name] != nil else {
                    throw invalid("\(w.id) requires a registered texture.")
                }
            } else if w.texture != nil { throw invalid("Only images accept a texture.") }
            if w.kind == .menu {
                menus += 1
                guard menus == 1, (1...8).contains(w.choices.count),
                      w.choices.allSatisfy({ valid($0.title) && $0.title.utf8.count <= 96 }) else {
                    throw invalid("Use one menu with 1...8 choices, each with a title of 1...96 bytes.")
                }
            } else if !w.choices.isEmpty { throw invalid("Only a menu accepts choices.") }
            if w.binding == .openMenu, w.kind != .prompt || !widgets.contains(where: { $0.kind == .menu }) {
                throw invalid("The openMenu binding needs a prompt and a menu in the layout.")
            }
            if w.kind == .progress {
                guard w.binding == .progress else { throw invalid("A progress bar needs the progress binding.") }
            } else if w.kind != .label && w.kind != .prompt && w.binding != .none {
                throw invalid("\(w.id) cannot bind text.")
            }
        }
    }
}

extension Game {
    /// Validation happens before replacing the authored layout or its transient focus.
    public func setHUD(_ layout: HUDLayout?) throws {
        try layout?.validate(textures: assets.textures)
        hud = layout
        hudFocus = HUDFocus()
    }
}
