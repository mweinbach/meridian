import Foundation

/// Display-space expedition graphics shared by the GL and software players. A stroke
/// is a segment expanded by a rectangle and rounded by a radius, all in pixels.
public struct PortableHUD: Sendable {
    @frozen public struct Stroke: Sendable {
        public let endpoints: V4   // x0, y0, x1, y1 (top-left origin)
        public let shape: V4       // inset half-size, radius, reserved
        public let color: V4       // straight sRGB + alpha
    }

    /// Both players target the scene under the center mark, not the control itself.
    public enum Action: Sendable, Equatable {
        case impact, lower, raise

        public func perform(on game: Game, aspect: Float) throws -> String {
            let center = V2(repeating: 0.5)
            switch self {
            case .impact:
                guard game.hasFractures else { return "No breakable walls" }
                let report = try game.impact(uv: center, aspect: aspect, radius: 1.12, energy: 2.5)
                guard !report.affected.isEmpty else { return "Aim at a breakable wall" }
                return report.released == 0 ? "Wall cracked" : "Wall broken"
            case .lower, .raise:
                guard game.terrainEnabled else { return "No terrain" }
                guard try game.sculpt(uv: center, aspect: aspect, delta: self == .raise ? 1 : -1) else {
                    return "Aim at terrain"
                }
                return self == .raise ? "Ground raised" : "Ground lowered"
            }
        }
    }

    var buttons: [(action: Action, min: V2, max: V2)] = []
    public internal(set) var strokes = [Stroke]()
    var scale: Float = 1
    let navy = V4(0.025, 0.085, 0.145, 0.91)
    let seafoam = V4(0.51, 0.92, 0.84, 1)
    let ivory = V4(1, 0.97, 0.89, 1)
    let gold = V4(1, 0.79, 0.38, 1)
    private let muted = V4(0.64, 0.78, 0.80, 1)

    public init() {}

    @_spi(Studio) public init(scale: Float) { self.scale = scale }

    /// Normalized window coordinates, independent of software render scale.
    public func touchAction(at uv: V2) -> Action? {
        for button in buttons where uv.x >= button.min.x && uv.x < button.max.x
            && uv.y >= button.min.y && uv.y < button.max.y {
            return button.action
        }
        return nil
    }

    @_spi(Studio) public mutating func line(_ a: V2, _ b: V2, _ thickness: Float, _ color: V4) {
        let radius = max(0.52, thickness * scale * 0.5)
        strokes.append(Stroke(endpoints: V4(a.x, a.y, b.x, b.y) * scale,
                              shape: V4(0, 0, radius, 0), color: color))
    }

    @_spi(Studio) public mutating func box(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ radius: Float, _ color: V4) {
        let center = V2(x + w / 2, y + h / 2) * scale
        strokes.append(Stroke(endpoints: V4(center.x, center.y, center.x, center.y),
                              shape: V4(w / 2 - radius, h / 2 - radius, radius, 0) * scale, color: color))
    }

    private mutating func tools(_ game: Game, size: V2, touch: Bool, gamepad: Bool) {
        let walls = game.hasFractures, terrain = game.terrainEnabled && (touch || !gamepad)
        let count: Float = (walls ? 1 : 0) + (terrain ? 2 : 0)
        guard count > 0 else { return }
        let center = size * 0.5
        line(center, center, 7, navy)
        line(center, center, 3, ivory)

        // Keep the touch rail clear of the respawn corner and bottom-center mission action.
        var x = touch ? size.x - 96 : size.x - 116 * count - 12
        var y = touch ? max(center.y - 28 * count + 4, size.x < 492 ? 160 : 0) : size.y - 54
        func button(_ action: Action, _ key: String, _ title: String) {
            let color = action == .impact ? gold : seafoam
            if touch {
                buttons.append((action, V2(x, y) / size, V2(x + 80, y + 48) / size))
                box(x, y, 80, 48, 12, navy)
                let p = V2(x + 40, y + 14)
                if action == .impact && gamepad {
                    label("RT", p.x - 10, p.y - 5, 10, color)
                } else if action == .impact {
                    line(p - V2(8, 0), p - V2(3, 0), 2, color)
                    line(p + V2(3, 0), p + V2(8, 0), 2, color)
                    line(p - V2(0, 7), p - V2(0, 3), 2, color)
                    line(p + V2(0, 3), p + V2(0, 7), 2, color)
                } else {
                    let dy: Float = action == .raise ? 4 : -4
                    line(p + V2(-7, dy), p - V2(0, dy), 2, color)
                    line(p + V2(7, dy), p - V2(0, dy), 2, color)
                }
                label(title, x + 40 - Float(title.count) * 5, y + 28, 10, ivory)
                y += 56
            } else {
                box(x, y, 108, 34, 9, navy)
                box(x + 6, y + 6, 22, 22, 5, color)
                label(key, x + (key.count == 1 ? 12 : 9), y + 12, key.count == 1 ? 10 : 8, navy)
                label(title, x + 38, y + 12, 10, ivory)
                x += 116
            }
        }
        if walls { button(.impact, gamepad ? "RT" : "G", "IMPACT") }
        if terrain {
            button(.lower, "[", "LOWER")
            button(.raise, "]", "RAISE")
        }
    }

    private mutating func toast(_ feedback: String?, at y: Float) {
        guard let feedback else { return }
        let text = feedback.uppercased()
        box(20, y, Float(text.count) * 10 + 32, 32, 10, navy)
        label(text, 36, y + 11, 10, seafoam)
    }

    /// Reuse the same HUD for successive frames to retain its instance buffer.
    /// `skip` false leaves out the interactive skip prompt, as stills do.
    public mutating func layout(_ game: Game, width: Int, height: Int, touch: Bool = false,
                                gamepad: Bool = false, feedback: String? = nil, skip: Bool = true,
                                topLeft: V2 = .zero, bottomRight: V2 = .zero) {
        strokes.removeAll(keepingCapacity: true)
        buttons.removeAll(keepingCapacity: true)
        guard width > 0, height > 0 else { return }
        let w = Float(width), h = Float(height)
        scale = min(w / 416, h / 350, max(touch ? 0.8 : 0.95, min(w / 1152, h / 648)))
        if let shot = game.cutsceneStatus {
            let width = w / scale, height = h / scale
            if let text = shot.caption {
                let rows = Self.wrap(text.uppercased(), columns: min(60, Int((width - 48) / 12)))
                let span = Float(rows.map(\.count).max() ?? 0) * 12 + 28
                let top = height - 56 - Float(rows.count) * 19
                box((width - span) / 2, top - 9, span, Float(rows.count) * 19 + 12, 7, navy)
                for (i, row) in rows.enumerated() {
                    label(row, width / 2 - Float(row.count) * 6, top + Float(i) * 19, 12, ivory)
                }
            }
            if skip && shot.skippable {
                let text = gamepad ? "X  SKIP" : (touch ? "TAP TO SKIP" : "F  SKIP")
                let span = Float(text.count) * 10
                box(width - span - 38, height - 41, span + 24, 28, 12, navy)
                label(text, width - span - 26, height - 32, 10, ivory)
            }
            return
        }
        if let display = game.hudPresentation(gamepad: gamepad, touch: touch) {
            compose(display, in: HUDViewport(size: V2(w, h), topLeft: topLeft, bottomRight: bottomRight))
            return
        }
        tools(game, size: V2(w, h) / scale, touch: touch, gamepad: gamepad)
        // Keep the action rail at full touch size. On wide phone displays
        // the objective card can use less of the scene and leave the center clear.
        if touch { scale = min(scale, max(0.56, min(w / 980, h / 450))) }
        guard let status = game.missionStatus else {
            toast(feedback, at: 20)
            return
        }
        let active = status.canInteract || status.finished
        let accent = active ? gold : seafoam
        let objective = status.objective.uppercased()
        let size: Float = touch ? max(11, min(14, 340 / Float(max(1, objective.count)))) : (objective.count > 60 ? 11 : 14)
        let rows = Self.wrap(objective, columns: Int(342 / size))
        let baseline = 71 + Float(rows.count) * (size + 7)
        let bottom = baseline + 31
        box(20, 23, 376, bottom - 20, 14, V4(0, 0.025, 0.08, 0.24))
        box(20, 20, 376, bottom - 20, 14, navy)

        // A small four-point chart star, followed by title and waypoint tally.
        let star = V2(45, 41)
        line(star - V2(0, 7), star + V2(0, 7), 2, gold)
        line(star - V2(6, 0), star + V2(6, 0), 2, gold)
        let tally = "\(status.completedCount)/\(status.total)"
        let title = status.title.uppercased()
        let limit = 29 - tally.count
        label(title.count > limit ? String(title.prefix(limit - 3)) + "..." : title, 61, 36, 10, gold)
        label(tally, 378 - Float(tally.count) * 10, 36, 10, accent)
        for (i, row) in rows.enumerated() {
            label(row, 38, 59 + Float(i) * (size + 7), size, ivory)
        }
        let progress = 340 * Float(status.completedCount) / Float(status.total)
        box(38, bottom - 11, 340, 3, 1.5, V4(0.65, 0.85, 0.87, 0.24))
        if progress > 0 { box(38, bottom - 11, max(progress, 3), 3, 1.5, accent) }
        if status.total <= 16 {
            for i in 1..<status.total {
                box(36 + 340 * Float(i) / Float(status.total), bottom - 12, 4, 5, 0, navy)
            }
        }

        if let target = status.position {
            let camera = game.camera
            let delta = V3(target - (game.player?.feet ?? camera.position))
            let right = camera.right
            // Horizontal bearing stays meaningful when looking straight up or down.
            let angle = atan2f(dot(delta, right), delta.x * right.z - delta.z * right.x)
            let axis = V2(sinf(angle), -cosf(angle)), side = V2(-axis.y, axis.x)
            let p = V2(49, baseline)
            box(p.x - 13, p.y - 13, 26, 26, 13, V4(0.12, 0.25, 0.30, 1))
            line(p + axis * 8, p - axis * 4 + side * 5, 2, accent)
            line(p + axis * 8, p - axis * 4 - side * 5, 2, accent)
            line(p + axis * 6, p - axis * 2, 2, accent)
            let d = status.distance ?? Double(length(delta))
            let distance = d < 10 ? String(format: "%.1f M", d) : d < 1000 ? "\(Int(d.rounded())) M" : String(format: "%.3G KM", d / 1000)
            label(distance, 72, baseline - 5, 10, accent)
        } else if status.finished {
            let seconds = Int(Double(status.elapsedTicks) * Game.timeStep)
            let elapsed = "\(seconds / 60):" + (seconds % 60 < 10 ? "0" : "") + "\(seconds % 60)"
            label(elapsed, 38, baseline - 5, min(10, 152 / Float(elapsed.count)), accent)
        }

        let key: String, action: String
        if status.finished { (key, action) = (gamepad ? "X" : "RETURN", "RESTART") }
        else if game.viewMode == .fly { (key, action) = (gamepad ? "Y" : "2/3", "PLAY") }
        else if status.automatic { (key, action) = ("", "ENTER AREA") }
        else { (key, action) = (gamepad ? "X" : "F", status.canInteract ? "INTERACT" : "INTERACT NEARBY") }
        if touch && active {
            let text = (gamepad ? "X  " : "TAP TO ") + action
            let x = w * 0.5 / scale, y = h * 0.84 / scale
            box(x - 108, y - 21, 216, 42, 21, navy)
            label(text, x - Float(text.count) * 6, y - 6, 12, gold)
        } else {
            let hint = touch && !gamepad && game.viewMode == .fly ? "DOUBLE-TAP TOP LEFT" : action
            let x = 378 - Float(hint.count) * 9
            label(hint, x, baseline - 4.5, 9, active ? ivory : muted)
            if (!touch || gamepad) && !key.isEmpty {
                let width = 14 + Float(key.count) * 9
                box(x - width - 9, baseline - 11, width, 22, 5, active ? gold : muted)
                label(key, x - width - 2, baseline - 4.5, 9, navy)
            }
        }
        toast(feedback, at: bottom + 9)
    }

    static func wrap(_ text: String, columns: Int) -> [String] {
        var rows = [String]()
        var tail = text[...]
        while tail.count > columns {
            let prefix = tail.prefix(columns + 1)
            let end = prefix.lastIndex(where: \.isWhitespace) ?? prefix.index(before: prefix.endIndex)
            if end > tail.startIndex { rows.append(String(tail[..<end])) }
            tail = tail[end...].drop(while: \.isWhitespace)
        }
        if !tail.isEmpty { rows.append(String(tail)) }
        return rows
    }

    /// Opaque, packed RGBA8 in top-to-bottom order, after display transfer.
    public static func draw(_ game: Game, width: Int, height: Int, pixels: inout [UInt8], touch: Bool = false, skip: Bool = true) {
        var hud = PortableHUD()
        hud.layout(game, width: width, height: height, touch: touch, skip: skip)
        hud.draw(width: width, height: height, pixels: &pixels)
    }

    /// A still with captions and objectives, without the skip prompt it could not answer.
    public static func capture(_ game: Game, frame: HDRFrame, settings: RenderSettings) -> Data {
        var rgba = frame.rgba8(settings: settings)
        draw(game, width: settings.width, height: settings.height, pixels: &rgba, skip: false)
        let count = settings.width * settings.height
        for i in 0..<count {
            rgba[3 * i] = rgba[4 * i]
            rgba[3 * i + 1] = rgba[4 * i + 1]
            rgba[3 * i + 2] = rgba[4 * i + 2]
        }
        rgba.removeLast(count)
        return HDRFrame.png(width: settings.width, height: settings.height, rgb: rgba)
    }

    /// Composite the last layout, keeping its stroke buffer and touch bounds for reuse.
    public func draw(width: Int, height: Int, pixels: inout [UInt8]) {
        guard !strokes.isEmpty else { return }
        precondition(RenderSettings.validSize(width, height) && pixels.count == width * height * 4)
        pixels.withUnsafeMutableBufferPointer { buffer in
            for stroke in strokes {
                let e = stroke.endpoints, s = stroke.shape
                let x0 = max(0, Int(floorf(min(e.x, e.z) - s.x - s.z - 0.5)))
                let y0 = max(0, Int(floorf(min(e.y, e.w) - s.y - s.z - 0.5)))
                let x1 = min(width, Int(ceilf(max(e.x, e.z) + s.x + s.z + 0.5)))
                let y1 = min(height, Int(ceilf(max(e.y, e.w) + s.y + s.z + 0.5)))
                guard x0 < x1, y0 < y1 else { continue }
                let dx = e.z - e.x, dy = e.w - e.y
                let inverse = 1 / max(0.0001, dx * dx + dy * dy)
                let rgb = stroke.color * 255
                for y in y0..<y1 {
                    let py = Float(y) + 0.5 - e.y
                    for x in x0..<x1 {
                        let px = Float(x) + 0.5 - e.x
                        let t = saturate((px * dx + py * dy) * inverse)
                        let u = max(0, abs(px - dx * t) - s.x), v = max(0, abs(py - dy * t) - s.y)
                        let coverage = saturate(s.z + 0.5 - (u * u + v * v).squareRoot())
                        if coverage == 0 { continue }
                        let alpha = stroke.color.w * coverage
                        let base = (y * width + x) * 4
                        for c in 0..<3 {
                            let src = Float(buffer[base + c])
                            buffer[base + c] = UInt8(src + (rgb[c] - src) * alpha + 0.5)
                        }
                    }
                }
            }
        }
    }
}

extension PortableHUD {
    /// The pen path of a character of the single-line lettering: pairs of
    /// digits on a 6 x 8 grid, with a space where the pen lifts.
    static func penPath(_ character: Character) -> String { glyphs[character] ?? glyphs["?"]! }
}

extension PortableHUD {
    // Single-line lettering on a 6 x 8 grid. Each pair is an x,y coordinate;
    // spaces lift the pen. These strokes scale continuously on both renderers.
    private static let glyphs: [Character: String] = [
        "A":"083068 1555", "B":"08005061534404 445465675808", "C":"6150100107185867",
        "D":"08004062664808", "E":"60000868 0454", "F":"600008 0454", "G":"61501001071858676434",
        "H":"0008 6068 0464", "I":"1050 3038 1858", "J":"10606758280706", "K":"0008 0660 2468",
        "L":"000868", "M":"0800346068", "N":"08006860", "O":"105061675818070110",
        "P":"08005061635404", "Q":"105061675818070110 4568", "R":"08005061635404 3468",
        "S":"615010010213536567581807", "T":"0060 3038", "U":"000718586760", "V":"003860",
        "W":"0018345860", "X":"0068 0860", "Y":"003460 3438", "Z":"00600868",
        "0":"105061675818070110 0761", "1":"123038 1858", "2":"01105061630868", "3":"006023536467581807",
        "4":"5058 500565", "5":"600003536467581807", "6":"60100207185867655404", "7":"006028",
        "8":"14546361501001031405071858676554", "9":"18586661501001031464", "?":"01105061623435 3838",
        "!":"3035 3838", ".":"3838", ",":"3729", ":":"3232 3636", ";":"3232 3628", "'":"3032",
        "-":"1464", "+":"0464 3137", "/":"0860", "(":"50222658", ")":"10424618", "&":"68120110405103185865",
        "[":"50101858", "]":"10505818",
        "\"":"1012 5052", "_":"0868", "#":"2028 4048 0262 0666", "%":"0860 1111 5757",
        "’":"3032", "‘":"3032", "–":"0464", "—":"0464", "…":"0808 3838 6868",
    ]

    @_spi(Studio) public mutating func label(_ text: String, _ x: Float, _ y: Float, _ size: Float, _ color: V4) {
        let unit = size / 8
        var origin = V2(x + unit, y)
        for char in text {
            defer { origin.x += size }
            if char.isWhitespace { continue }
            var key = char
            if !char.isASCII, Self.glyphs[char] == nil,
               let base = String(char).decomposedStringWithCanonicalMapping.unicodeScalars.first {
                key = Character(String(base))
            }
            let path = Self.glyphs[key] ?? Self.glyphs["?"]!
            var pen: V2?
            var digits = path.utf8.makeIterator()
            while let a = digits.next() {
                if a == 32 { pen = nil; continue }
                guard let b = digits.next() else { break }
                let next = origin + V2(Float(a - 48), Float(b - 48)) * unit
                if let pen { line(pen, next, max(1.4, unit * 1.1), color) }
                pen = next
            }
        }
    }
}
