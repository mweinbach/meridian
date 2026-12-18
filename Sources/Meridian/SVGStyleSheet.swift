import Foundation

/// CSS rules from an SVG's `<style>` elements. Selectors may be a type (`path`), a class (`.st0`),
/// an id (`#logo`), a compound of those (`path.st0`) or `*`, in comma lists; rules with other
/// selectors (descendants, pseudo-classes, attributes) are counted and left out. At-rules are skipped.
struct SVGStyleSheet {
    struct Selector {
        var type: String?
        var id: String?
        var classes: [String]
        /// Ids, then classes, then types, as CSS weighs them.
        var specificity: Int { (id == nil ? 0 : 10_000) + classes.count * 100 + (type == nil ? 0 : 1) }

        func matches(_ name: String, id other: String?, classes list: [String]) -> Bool {
            (type == nil || type == name) && (id == nil || id == other) && classes.allSatisfy(list.contains)
        }
    }

    struct Rule {
        var selectors: [Selector]
        var declarations: [(name: String, value: String, important: Bool)]
    }

    private(set) var rules: [Rule] = []
    /// Selectors left out because they use a form this reader does not follow.
    private(set) var unsupported = 0

    mutating func add(_ css: String) {
        var text = css
        while let open = text.range(of: "/*") {
            let close = text.range(of: "*/", range: open.upperBound..<text.endIndex)
            text.removeSubrange(open.lowerBound..<(close?.upperBound ?? text.endIndex))
        }
        var rest = Substring(text)
        while let brace = rest.firstIndex(of: "{") {
            let head = rest[..<brace].trimmingCharacters(in: .whitespacesAndNewlines)
            // The block, with nested braces for at-rules such as @media.
            var depth = 0, end = brace
            for k in rest[brace...].indices {
                if rest[k] == "{" { depth += 1 } else if rest[k] == "}" { depth -= 1; if depth == 0 { end = k; break } }
            }
            guard depth == 0 else { break }
            let body = rest[rest.index(after: brace)..<end]
            rest = rest[rest.index(after: end)...]
            // Statements such as @import end at a semicolon before the next block.
            let selectorText = head.split(separator: ";").last.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? head
            guard !selectorText.hasPrefix("@") else { continue }
            var selectors: [Selector] = []
            for part in selectorText.split(separator: ",") {
                if let selector = Self.selector(part.trimmingCharacters(in: .whitespacesAndNewlines)) { selectors.append(selector) }
                else { unsupported += 1 }
            }
            guard !selectors.isEmpty else { continue }
            rules.append(Rule(selectors: selectors, declarations: Self.declarations(String(body))))
        }
    }

    /// `name: value` pairs of a declaration block or a style attribute, with `!important` noted.
    static func declarations(_ text: String) -> [(name: String, value: String, important: Bool)] {
        text.split(separator: ";").compactMap { item in
            let pair = item.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard pair.count == 2, !pair[0].isEmpty else { return nil }
            var value = pair[1], important = false
            if let mark = value.range(of: "!important", options: .caseInsensitive) {
                value = value[..<mark.lowerBound].trimmingCharacters(in: .whitespaces)
                important = true
            }
            return (pair[0].lowercased(), value, important)
        }
    }

    static func selector(_ text: String) -> Selector? {
        guard !text.isEmpty, !text.contains(where: { " >+~:[()".contains($0) }) else { return nil }
        var selector = Selector(type: nil, id: nil, classes: [])
        var k = text.startIndex
        func word() -> String {
            let start = k
            while k < text.endIndex, text[k] != ".", text[k] != "#" { k = text.index(after: k) }
            return String(text[start..<k])
        }
        if text[k] != "." && text[k] != "#" {
            let type = word()
            if type != "*" { selector.type = type.split(separator: "|").last.map(String.init) ?? type }
        }
        while k < text.endIndex {
            let mark = text[k]
            k = text.index(after: k)
            let name = word()
            guard !name.isEmpty else { return nil }
            if mark == "." { selector.classes.append(name) } else { guard selector.id == nil else { return nil }; selector.id = name }
        }
        return selector
    }

    /// The declarations that apply to an element, lowest precedence first: normal ones by specificity then
    /// order, then `!important` ones the same way. The caller puts the style attribute between the two.
    func matching(_ name: String, id: String?, classes: [String]) -> (normal: [(String, String)], important: [(String, String)]) {
        var found: [(specificity: Int, order: Int, name: String, value: String, important: Bool)] = []
        var order = 0
        for rule in rules {
            let best = rule.selectors.filter { $0.matches(name, id: id, classes: classes) }.map(\.specificity).max()
            for d in rule.declarations {
                if let best { found.append((best, order, d.name, d.value, d.important)) }
                order += 1
            }
        }
        found.sort { ($0.specificity, $0.order) < ($1.specificity, $1.order) }
        return (found.filter { !$0.important }.map { ($0.name, $0.value) }, found.filter(\.important).map { ($0.name, $0.value) })
    }
}

/// SVG colours as sRGB components 0...1.
enum SVGColor {
    /// A colour from `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, `rgb()`, `rgba()`, `hsl()`, `hsla()` or a CSS name.
    static func parse(_ text: String) -> SIMD3<Double>? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.hasPrefix("#") {
            let hex = Array(t.dropFirst())
            guard hex.allSatisfy(\.isHexDigit) else { return nil }
            func value(_ s: [Character]) -> Double { Double(Int(String(s), radix: 16) ?? 0) }
            switch hex.count {
            case 3, 4: return SIMD3(value([hex[0], hex[0]]), value([hex[1], hex[1]]), value([hex[2], hex[2]])) / 255
            case 6, 8: return SIMD3(value(Array(hex[0...1])), value(Array(hex[2...3])), value(Array(hex[4...5]))) / 255
            default: return nil
            }
        }
        for prefix in ["rgba(", "rgb(", "hsla(", "hsl("] where t.hasPrefix(prefix) && t.hasSuffix(")") {
            let inside = t.dropFirst(prefix.count).dropLast()
            let items = inside.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).map(String.init)
            guard items.count >= 3 else { return nil }
            func number(_ s: String, percentOf full: Double) -> Double? {
                if s.hasSuffix("%") { return Double(s.dropLast()).map { $0 / 100 * full } }
                return Double(s.replacingOccurrences(of: "deg", with: ""))
            }
            if prefix.hasPrefix("rgb") {
                guard let r = number(items[0], percentOf: 255), let g = number(items[1], percentOf: 255),
                      let b = number(items[2], percentOf: 255) else { return nil }
                return SIMD3(min(max(r, 0), 255), min(max(g, 0), 255), min(max(b, 0), 255)) / 255
            }
            guard let h = number(items[0], percentOf: 360), let s = number(items[1], percentOf: 1), let l = number(items[2], percentOf: 1) else {
                return nil
            }
            return hsl(h, min(max(s, 0), 1), min(max(l, 0), 1))
        }
        return named[t].map { parse("#" + $0)! }
    }

    static func hsl(_ hue: Double, _ s: Double, _ l: Double) -> SIMD3<Double> {
        let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 360
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q
        func channel(_ t0: Double) -> Double {
            var t = t0
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        return SIMD3(channel(h + 1.0 / 3), channel(h), channel(h - 1.0 / 3))
    }

    /// `#rrggbb` of a colour, each channel rounded to 8 bits.
    static func hex(_ c: SIMD3<Double>) -> String {
        [c.x, c.y, c.z].reduce("#") { text, v in
            let byte = Int((min(max(v, 0), 1) * 255).rounded())
            return text + String(byte, radix: 16).leftPadded(to: 2)
        }
    }

    /// Linear-light components of an sRGB colour.
    static func linear(_ c: SIMD3<Double>) -> SIMD3<Double> {
        func channel(_ v: Double) -> Double { v <= 0.04045 ? max(v, 0) / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return SIMD3(channel(c.x), channel(c.y), channel(c.z))
    }

    /// The CSS colour keywords.
    static let named: [String: String] = {
        let table = """
        aliceblue f0f8ff antiquewhite faebd7 aqua 00ffff aquamarine 7fffd4 azure f0ffff beige f5f5dc bisque ffe4c4 black 000000
        blanchedalmond ffebcd blue 0000ff blueviolet 8a2be2 brown a52a2a burlywood deb887 cadetblue 5f9ea0 chartreuse 7fff00
        chocolate d2691e coral ff7f50 cornflowerblue 6495ed cornsilk fff8dc crimson dc143c cyan 00ffff darkblue 00008b
        darkcyan 008b8b darkgoldenrod b8860b darkgray a9a9a9 darkgreen 006400 darkgrey a9a9a9 darkkhaki bdb76b darkmagenta 8b008b
        darkolivegreen 556b2f darkorange ff8c00 darkorchid 9932cc darkred 8b0000 darksalmon e9967a darkseagreen 8fbc8f
        darkslateblue 483d8b darkslategray 2f4f4f darkslategrey 2f4f4f darkturquoise 00ced1 darkviolet 9400d3 deeppink ff1493
        deepskyblue 00bfff dimgray 696969 dimgrey 696969 dodgerblue 1e90ff firebrick b22222 floralwhite fffaf0 forestgreen 228b22
        fuchsia ff00ff gainsboro dcdcdc ghostwhite f8f8ff gold ffd700 goldenrod daa520 gray 808080 grey 808080 green 008000
        greenyellow adff2f honeydew f0fff0 hotpink ff69b4 indianred cd5c5c indigo 4b0082 ivory fffff0 khaki f0e68c lavender e6e6fa
        lavenderblush fff0f5 lawngreen 7cfc00 lemonchiffon fffacd lightblue add8e6 lightcoral f08080 lightcyan e0ffff
        lightgoldenrodyellow fafad2 lightgray d3d3d3 lightgreen 90ee90 lightgrey d3d3d3 lightpink ffb6c1 lightsalmon ffa07a
        lightseagreen 20b2aa lightskyblue 87cefa lightslategray 778899 lightslategrey 778899 lightsteelblue b0c4de lightyellow ffffe0
        lime 00ff00 limegreen 32cd32 linen faf0e6 magenta ff00ff maroon 800000 mediumaquamarine 66cdaa mediumblue 0000cd
        mediumorchid ba55d3 mediumpurple 9370db mediumseagreen 3cb371 mediumslateblue 7b68ee mediumspringgreen 00fa9a
        mediumturquoise 48d1cc mediumvioletred c71585 midnightblue 191970 mintcream f5fffa mistyrose ffe4e1 moccasin ffe4b5
        navajowhite ffdead navy 000080 oldlace fdf5e6 olive 808000 olivedrab 6b8e23 orange ffa500 orangered ff4500 orchid da70d6
        palegoldenrod eee8aa palegreen 98fb98 paleturquoise afeeee palevioletred db7093 papayawhip ffefd5 peachpuff ffdab9
        peru cd853f pink ffc0cb plum dda0dd powderblue b0e0e6 purple 800080 rebeccapurple 663399 red ff0000 rosybrown bc8f8f
        royalblue 4169e1 saddlebrown 8b4513 salmon fa8072 sandybrown f4a460 seagreen 2e8b57 seashell fff5ee sienna a0522d
        silver c0c0c0 skyblue 87ceeb slateblue 6a5acd slategray 708090 slategrey 708090 snow fffafa springgreen 00ff7f
        steelblue 4682b4 tan d2b48c teal 008080 thistle d8bfd8 tomato ff6347 turquoise 40e0d0 violet ee82ee wheat f5deb3
        white ffffff whitesmoke f5f5f5 yellow ffff00 yellowgreen 9acd32
        """
        let words = table.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        var result: [String: String] = [:]
        for k in stride(from: 0, to: words.count - 1, by: 2) { result[words[k]] = words[k + 1] }
        return result
    }()
}

private extension String {
    func leftPadded(to width: Int) -> String { String(repeating: "0", count: max(0, width - count)) + self }
}
