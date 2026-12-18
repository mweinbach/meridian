import Foundation

/// Reads the drawn geometry of an SVG document as splines: paths, rectangles
/// (with rounded corners), circles, ellipses, lines, polylines and polygons,
/// through nested groups and their transforms. Filled shapes become closed
/// splines oriented so that a nonzero fill of them all is the union of what
/// each shape paints under its own fill rule; when nothing is filled, stroked
/// shapes become splines whose point radius is half the stroke width, ready
/// to be swept as tubes. The y axis points up, and colours are not kept.
public struct SVGImport: Sendable {
    /// Meters per SVG unit (default 0.001: a pixel becomes a millimeter).
    public var scale: Double?
    /// Fit the larger side of the drawing to this many meters instead.
    public var size: Double?
    /// Move the drawing's center to the origin (default true).
    public var center: Bool?

    public init(scale: Double? = nil, size: Double? = nil, center: Bool? = nil) {
        self.scale = scale
        self.size = size
        self.center = center
    }

    public struct Result: Sendable {
        public var splines: [Spline]
        /// Whether the splines outline filled areas (else they trace strokes).
        public var filled: Bool
        /// Elements that draw nothing here, such as text and images, by name and count.
        public var skipped: [String: Int]
        /// Bounds of the result in meters, in the XY plane.
        public var low, high: SIMD2<Double>
    }

    /// One drawn shape in document units, before scaling.
    struct Drawn {
        var steps: [OutlineStep]
        var fill: PlanarFill?
        var stroke: Double?
    }

    public func read(_ text: String) throws -> Result {
        guard scale.map({ $0 > 0 && $0 <= 1e6 }) != false else { throw ModelingError("SVG scale must be above 0 and at most 1000000 meters per unit") }
        guard size.map({ $0 > 0 && $0 <= 1e6 }) != false else { throw ModelingError("SVG size must be above 0 and at most 1000000 meters") }
        guard scale == nil || size == nil else { throw ModelingError("Give an SVG scale or a size, not both") }
        var skipped: [String: Int] = [:]
        let drawn = try SVGReader(text).shapes(skipped: &skipped)
        let fills = drawn.filter { $0.fill != nil }
        let filled = !fills.isEmpty
        var contours: [(steps: [OutlineStep], radius: Double?)] = []
        if filled {
            for shape in fills { contours += try Self.oriented(shape).map { ($0, nil) } }
            for shape in drawn where shape.fill == nil { skipped["stroke-only shape", default: 0] += shape.stroke == nil ? 0 : 1 }
        } else {
            for shape in drawn where shape.stroke != nil {
                contours += Self.contours(shape.steps).map { ($0, shape.stroke! / 2) }
            }
        }
        skipped = skipped.filter { $0.value > 0 }
        guard !contours.isEmpty else { throw ModelingError("The SVG draws no filled or stroked shapes") }
        var low = D2(repeating: .infinity), high = D2(repeating: -.infinity)
        for contour in contours {
            for step in contour.steps {
                for p in Self.points(step) { low = pointwiseMin(low, p); high = pointwiseMax(high, p) }
            }
        }
        let extent = max(high.x - low.x, high.y - low.y)
        guard extent > 0, extent.isFinite else { throw ModelingError("The SVG drawing has no extent") }
        let factor = size.map { $0 / extent } ?? scale ?? 0.001
        let middle = (low + high) / 2, centered = center ?? true
        func place(_ p: D2) -> D2 {
            let q = centered ? p - middle : p
            return D2(q.x * factor, -q.y * factor)
        }
        var splines: [Spline] = []
        for contour in contours {
            for var spline in Outlines.splines(contour.steps, transform: place) {
                // Flipping y mirrors the drawing; reverse to keep filled areas on the left.
                spline = spline.reversed()
                if let r = contour.radius {
                    for k in spline.points.indices { spline.points[k].radius = Float(max(r * factor, 1e-6)) }
                }
                splines.append(spline)
            }
        }
        guard splines.count <= 4096 else { throw ModelingError("The SVG makes \(splines.count) splines; a curve shape holds at most 4096") }
        try Spline.validate(splines)
        var outLow = D2(repeating: .infinity), outHigh = D2(repeating: -.infinity)
        for s in splines { for p in s.points { outLow = pointwiseMin(outLow, D2(Double(p.position.x), Double(p.position.y)))
            outHigh = pointwiseMax(outHigh, D2(Double(p.position.x), Double(p.position.y))) } }
        return Result(splines: splines, filled: filled, skipped: skipped, low: outLow, high: outHigh)
    }

    static func points(_ step: OutlineStep) -> [D2] {
        switch step {
        case .move(let a), .line(let a): [a]
        case .quad(let a, let b): [a, b]
        case .cubic(let a, let b, let c): [a, b, c]
        case .close: []
        }
    }

    /// The outline split at each move, each piece starting with its move.
    static func contours(_ steps: [OutlineStep]) -> [[OutlineStep]] {
        var result: [[OutlineStep]] = [], current: [OutlineStep] = []
        var last = D2(0, 0)
        for step in steps {
            switch step {
            case .move(let p):
                if current.count > 1 { result.append(current) }
                current = [.move(p)]
                last = p
            case .close:
                if !current.isEmpty { current.append(.close); result.append(current) }
                current = [.move(last)]
            default:
                if current.isEmpty { current = [.move(last)] }
                current.append(step)
                if case .move(let p) = current[0] { last = p }
            }
        }
        if current.count > 1 { result.append(current) }
        return result
    }

    /// The closed contours of a filled shape, each turned so the painted side lies on its left.
    /// Contours that separate nothing are dropped.
    static func oriented(_ shape: Drawn) throws -> [[OutlineStep]] {
        var closed = contours(shape.steps).map { c -> [OutlineStep] in
            if case .close? = c.last { return c }
            return c + [.close]
        }
        // Flatten each contour on its own to test which side of it is painted.
        var extentLow = D2(repeating: .infinity), extentHigh = D2(repeating: -.infinity)
        for c in closed { for s in c { for p in points(s) { extentLow = pointwiseMin(extentLow, p); extentHigh = pointwiseMax(extentHigh, p) } } }
        let extent = max(extentHigh.x - extentLow.x, extentHigh.y - extentLow.y, 1e-9)
        let loops = closed.map { Outlines.loops($0, tolerance: extent * 1e-4) { $0 }.first }
        var keep: [[OutlineStep]] = []
        for (k, loop) in loops.enumerated() {
            guard let loop, abs(loop.doubledArea) > extent * extent * 1e-12 else { continue }
            // Probe across the longest edge, a hair to each side.
            var best = 0, longest = 0.0
            for i in loop.points.indices {
                let l = length2(loop.points[(i + 1) % loop.points.count] - loop.points[i])
                if l > longest { longest = l; best = i }
            }
            let a = loop.points[best], b = loop.points[(best + 1) % loop.points.count]
            let d = (b - a) / longest.squareRoot(), mid = (a + b) / 2, step = extent * 1e-6
            let left = mid + D2(-d.y, d.x) * step, right = mid - D2(-d.y, d.x) * step
            var wl = 0, wr = 0
            for other in loops { if let other { wl += other.winding(left); wr += other.winding(right) } }
            let rule = shape.fill ?? .nonzero
            let paintedLeft = rule.filled(wl), paintedRight = rule.filled(wr)
            guard paintedLeft != paintedRight else { continue }
            if paintedLeft { keep.append(closed[k]) } else { keep.append(reversed(closed[k])) }
        }
        closed = keep
        return closed
    }

    /// A closed contour traced the other way.
    static func reversed(_ contour: [OutlineStep]) -> [OutlineStep] {
        guard case .move(let start)? = contour.first else { return contour }
        var nodes: [D2] = [start], segments: [OutlineStep] = []
        for step in contour.dropFirst() {
            switch step {
            case .line(let p): segments.append(step); nodes.append(p)
            case .quad(_, let p): segments.append(step); nodes.append(p)
            case .cubic(_, _, let p): segments.append(step); nodes.append(p)
            default: break
            }
        }
        if let last = nodes.last, last != start { segments.append(.line(start)); nodes.append(start) }
        var result: [OutlineStep] = [.move(nodes.last!)]
        for k in stride(from: segments.count - 1, through: 0, by: -1) {
            let to = nodes[k]
            switch segments[k] {
            case .line: result.append(.line(to))
            case .quad(let q, _): result.append(.quad(q, to))
            case .cubic(let a, let b, _): result.append(.cubic(b, a, to))
            default: break
            }
        }
        result.append(.close)
        return result
    }
}

/// A small XML reader for the SVG subset that draws geometry.
struct SVGReader {
    struct Element {
        var name: String
        var attributes: [String: String]
        var closing: Bool
        var empty: Bool
    }

    struct Style {
        var transform = Affine()
        var fill: PlanarFill? = .nonzero
        var fillRule: PlanarFill = .nonzero
        var stroke = false
        var strokeWidth = 1.0
        var hidden = false
    }

    /// A 2D affine map: x' = a x + c y + e, y' = b x + d y + f.
    struct Affine {
        var a = 1.0, b = 0.0, c = 0.0, d = 1.0, e = 0.0, f = 0.0
        func apply(_ p: D2) -> D2 { D2(a * p.x + c * p.y + e, b * p.x + d * p.y + f) }
        func then(_ m: Affine) -> Affine {
            // self applied after m: self ∘ m
            Affine(a: a * m.a + c * m.b, b: b * m.a + d * m.b, c: a * m.c + c * m.d, d: b * m.c + d * m.d,
                   e: a * m.e + c * m.f + e, f: b * m.e + d * m.f + f)
        }
        /// The mean scale, for stroke widths.
        var scale: Double { abs(a * d - b * c).squareRoot() }
    }

    let text: [UInt8]
    init(_ text: String) { self.text = Array(text.utf8) }

    static let drawn: Set<String> = ["path", "rect", "circle", "ellipse", "line", "polyline", "polygon"]
    static let hiddenContainers: Set<String> = ["defs", "clipPath", "mask", "symbol", "pattern", "marker", "style", "title",
                                                "desc", "metadata", "linearGradient", "radialGradient", "filter"]

    func shapes(skipped: inout [String: Int]) throws -> [SVGImport.Drawn] {
        var result: [SVGImport.Drawn] = [], stack: [(name: String, style: Style)] = [("", Style())], hiddenDepth = 0
        var sawRoot = false
        for element in try elements() {
            if element.closing {
                if stack.count > 1 { stack.removeLast() }
                if hiddenDepth > 0 { hiddenDepth -= 1 }
                continue
            }
            let name = element.name.split(separator: ":").last.map(String.init) ?? element.name
            if name == "svg" { sawRoot = true }
            let style = try Self.style(element.attributes, parent: stack.last!.style)
            let hidden = hiddenDepth > 0 || Self.hiddenContainers.contains(name)
            if !element.empty {
                stack.append((name, style))
                if hidden { hiddenDepth += 1 }
            }
            guard !hidden, !style.hidden else { continue }
            if Self.drawn.contains(name) {
                let steps = try Self.outline(name, element.attributes).map { step -> OutlineStep in
                    switch step {
                    case .move(let p): .move(style.transform.apply(p))
                    case .line(let p): .line(style.transform.apply(p))
                    case .quad(let q, let p): .quad(style.transform.apply(q), style.transform.apply(p))
                    case .cubic(let a, let b, let p): .cubic(style.transform.apply(a), style.transform.apply(b), style.transform.apply(p))
                    case .close: .close
                    }
                }
                guard !steps.isEmpty else { continue }
                let fill: PlanarFill? = style.fill == nil || name == "line" ? nil : style.fillRule
                result.append(SVGImport.Drawn(steps: steps, fill: fill,
                                              stroke: style.stroke ? style.strokeWidth * style.transform.scale : nil))
            } else if !["svg", "g", "a", "switch"].contains(name) {
                skipped[name, default: 0] += 1
            }
        }
        guard sawRoot else { throw ModelingError("The file is not an SVG document: it has no svg element") }
        return result
    }

    // MARK: Elements

    func elements() throws -> [Element] {
        var result: [Element] = [], i = 0
        func starts(_ s: String, at k: Int) -> Bool {
            let u = Array(s.utf8)
            return k + u.count <= text.count && Array(text[k..<(k + u.count)]) == u
        }
        func skip(to end: String, from k: Int) throws -> Int {
            var j = k
            while j < text.count && !starts(end, at: j) { j += 1 }
            guard j < text.count else { throw ModelingError("The SVG ends inside a comment or declaration") }
            return j + end.utf8.count
        }
        while i < text.count {
            guard text[i] == 0x3C else { i += 1; continue }
            if starts("<!--", at: i) { i = try skip(to: "-->", from: i + 4); continue }
            if starts("<![CDATA[", at: i) { i = try skip(to: "]]>", from: i + 9); continue }
            if starts("<?", at: i) { i = try skip(to: "?>", from: i + 2); continue }
            if starts("<!", at: i) { i = try skip(to: ">", from: i + 2); continue }
            var j = i + 1, closing = false
            if j < text.count && text[j] == 0x2F { closing = true; j += 1 }
            let nameStart = j
            while j < text.count, !Self.isSpace(text[j]), text[j] != 0x3E, text[j] != 0x2F { j += 1 }
            let name = String(decoding: text[nameStart..<j], as: UTF8.self)
            var attributes: [String: String] = [:], empty = false
            while j < text.count {
                while j < text.count && Self.isSpace(text[j]) { j += 1 }
                guard j < text.count else { break }
                if text[j] == 0x3E { j += 1; break }
                if text[j] == 0x2F { empty = true; j += 1; continue }
                let keyStart = j
                while j < text.count, text[j] != 0x3D, !Self.isSpace(text[j]), text[j] != 0x3E, text[j] != 0x2F { j += 1 }
                let key = String(decoding: text[keyStart..<j], as: UTF8.self)
                while j < text.count && Self.isSpace(text[j]) { j += 1 }
                guard j < text.count, text[j] == 0x3D else { continue }
                j += 1
                while j < text.count && Self.isSpace(text[j]) { j += 1 }
                guard j < text.count, text[j] == 0x22 || text[j] == 0x27 else { throw ModelingError("SVG attribute \(key) of <\(name)> needs a quoted value") }
                let quote = text[j]
                let valueStart = j + 1
                j = valueStart
                while j < text.count && text[j] != quote { j += 1 }
                guard j < text.count else { throw ModelingError("SVG attribute \(key) of <\(name)> is not closed") }
                attributes[key] = Self.unescape(String(decoding: text[valueStart..<j], as: UTF8.self))
                j += 1
            }
            guard !name.isEmpty else { throw ModelingError("The SVG has an element with no name") }
            result.append(Element(name: name, attributes: attributes, closing: closing, empty: empty))
            guard result.count <= 1_000_000 else { throw ModelingError("The SVG has more than 1000000 elements") }
            i = j
        }
        return result
    }

    static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D }

    static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: Style and transforms

    static func style(_ attributes: [String: String], parent: Style) throws -> Style {
        var style = parent
        var properties = attributes
        if let css = attributes["style"] {
            for item in css.split(separator: ";") {
                let pair = item.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if pair.count == 2 { properties[pair[0]] = pair[1] }
            }
        }
        if let t = attributes["transform"] { style.transform = parent.transform.then(try transform(t)) }
        if let fill = properties["fill"] { style.fill = fill == "none" || fill == "transparent" ? nil : style.fillRule }
        if let rule = properties["fill-rule"] {
            style.fillRule = rule == "evenodd" ? .evenOdd : .nonzero
            if style.fill != nil { style.fill = style.fillRule }
        }
        if let opacity = properties["fill-opacity"], Double(opacity) == 0 { style.fill = nil }
        if let stroke = properties["stroke"] { style.stroke = stroke != "none" && stroke != "transparent" }
        if let width = properties["stroke-width"], let w = try? length(width) { style.strokeWidth = max(0, w) }
        if properties["display"] == "none" || properties["visibility"] == "hidden" { style.hidden = true }
        if properties["visibility"] == "visible" { style.hidden = parent.hidden && properties["display"] == "none" }
        return style
    }

    static func transform(_ text: String) throws -> Affine {
        var result = Affine()
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "(") {
            let name = rest[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " ,\t\n\r"))
            guard let close = rest[open...].firstIndex(of: ")") else { throw ModelingError("SVG transform \"\(text)\" is not closed") }
            let v = try numbers(String(rest[rest.index(after: open)..<close]))
            var m = Affine()
            switch (name, v.count) {
            case ("matrix", 6): m = Affine(a: v[0], b: v[1], c: v[2], d: v[3], e: v[4], f: v[5])
            case ("translate", 1), ("translate", 2): m = Affine(e: v[0], f: v.count == 2 ? v[1] : 0)
            case ("scale", 1), ("scale", 2): m = Affine(a: v[0], d: v.count == 2 ? v[1] : v[0])
            case ("rotate", 1), ("rotate", 3):
                let r = v[0] * .pi / 180
                m = Affine(a: cos(r), b: sin(r), c: -sin(r), d: cos(r))
                if v.count == 3 { m = Affine(e: v[1], f: v[2]).then(m).then(Affine(e: -v[1], f: -v[2])) }
            case ("skewX", 1): m = Affine(c: tan(v[0] * .pi / 180))
            case ("skewY", 1): m = Affine(b: tan(v[0] * .pi / 180))
            default: throw ModelingError("SVG transform \(name) with \(v.count) numbers is not one SVG defines")
            }
            result = result.then(m)
            rest = rest[rest.index(after: close)...]
        }
        return result
    }

    static func numbers(_ text: String) throws -> [Double] {
        var scanner = PathScanner(Array(text.utf8)), result: [Double] = []
        while true {
            scanner.skipSeparators()
            guard scanner.peek() != nil else { break }
            result.append(try scanner.number())
        }
        return result
    }

    /// A length in user units; px and no unit are the same, physical units use 96 per inch.
    static func length(_ text: String) throws -> Double {
        let units: [(String, Double)] = [("px", 1), ("pt", 96.0 / 72), ("pc", 16), ("mm", 96 / 25.4), ("cm", 96 / 2.54), ("in", 96)]
        var value = text.trimmingCharacters(in: .whitespaces), factor = 1.0
        for (suffix, f) in units where value.hasSuffix(suffix) { value.removeLast(suffix.count); factor = f; break }
        guard !value.hasSuffix("%"), let number = Double(value), number.isFinite else {
            throw ModelingError("SVG length \"\(text)\" must be a number with an optional px, pt, pc, mm, cm or in unit")
        }
        return number * factor
    }

    // MARK: Shapes

    static func outline(_ name: String, _ a: [String: String]) throws -> [OutlineStep] {
        func value(_ key: String, _ fallback: Double = 0) throws -> Double {
            guard let text = a[key] else { return fallback }
            do { return try length(text) } catch { throw ModelingError("<\(name)> \(key): \(error)") }
        }
        switch name {
        case "path":
            do { return try Outlines.steps(pathData: a["d"] ?? "") } catch { throw ModelingError("<path> d: \(error)") }
        case "rect":
            let x = try value("x"), y = try value("y"), w = try value("width"), h = try value("height")
            guard w > 0, h > 0 else { return [] }
            var rx = try value("rx", -1), ry = try value("ry", -1)
            if rx < 0 { rx = max(ry, 0) }
            if ry < 0 { ry = rx }
            rx = min(rx, w / 2); ry = min(ry, h / 2)
            if rx <= 0 || ry <= 0 {
                return [.move(D2(x, y)), .line(D2(x + w, y)), .line(D2(x + w, y + h)), .line(D2(x, y + h)), .close]
            }
            let k = 0.5522847498
            return [.move(D2(x + rx, y)), .line(D2(x + w - rx, y)),
                    .cubic(D2(x + w - rx + k * rx, y), D2(x + w, y + ry - k * ry), D2(x + w, y + ry)),
                    .line(D2(x + w, y + h - ry)),
                    .cubic(D2(x + w, y + h - ry + k * ry), D2(x + w - rx + k * rx, y + h), D2(x + w - rx, y + h)),
                    .line(D2(x + rx, y + h)),
                    .cubic(D2(x + rx - k * rx, y + h), D2(x, y + h - ry + k * ry), D2(x, y + h - ry)),
                    .line(D2(x, y + ry)),
                    .cubic(D2(x, y + ry - k * ry), D2(x + rx - k * rx, y), D2(x + rx, y)), .close]
        case "circle", "ellipse":
            let cx = try value("cx"), cy = try value("cy")
            let rx = name == "circle" ? try value("r") : try value("rx"), ry = name == "circle" ? rx : try value("ry")
            guard rx > 0, ry > 0 else { return [] }
            let k = 0.5522847498
            return [.move(D2(cx + rx, cy)),
                    .cubic(D2(cx + rx, cy + k * ry), D2(cx + k * rx, cy + ry), D2(cx, cy + ry)),
                    .cubic(D2(cx - k * rx, cy + ry), D2(cx - rx, cy + k * ry), D2(cx - rx, cy)),
                    .cubic(D2(cx - rx, cy - k * ry), D2(cx - k * rx, cy - ry), D2(cx, cy - ry)),
                    .cubic(D2(cx + k * rx, cy - ry), D2(cx + rx, cy - k * ry), D2(cx + rx, cy)), .close]
        case "line":
            return [.move(D2(try value("x1"), try value("y1"))), .line(D2(try value("x2"), try value("y2")))]
        case "polyline", "polygon":
            let v = try numbers(a["points"] ?? "")
            guard v.count >= 4 else { return [] }
            var steps: [OutlineStep] = [.move(D2(v[0], v[1]))]
            for k in stride(from: 2, to: v.count - 1, by: 2) { steps.append(.line(D2(v[k], v[k + 1]))) }
            if name == "polygon" { steps.append(.close) }
            return steps
        default:
            return []
        }
    }
}
