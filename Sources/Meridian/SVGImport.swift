import Foundation

/// Reads the drawn geometry of an SVG document as splines: paths, rectangles
/// (with rounded corners), circles, ellipses, lines, polylines and polygons,
/// through nested groups, `use` of `defs` and `symbol` content, nested `svg`
/// viewports and their transforms, styled by attributes, `<style>` rules and
/// style attributes in SVG's order of precedence. The y axis points up.
///
/// Filled shapes become closed splines. With `colors` `unite` they are oriented
/// so that a nonzero fill of them all is the union of what each paints under its
/// own fill rule. With `parts` (the default when fills use more than one colour)
/// shapes stack in painter's order: each keeps only what later shapes leave
/// uncovered, and each colour becomes a part, in order of first appearance.
/// Strokes become `ribbon` areas filled with the rest (respecting width, joins
/// and caps), or with `tube` (default) are skipped beside fills; when nothing
/// is filled, tube strokes become splines whose point radius is half the stroke
/// width, ready to be swept.
public struct SVGImport: Sendable {
    public enum Colors: String, Codable, Sendable, CaseIterable { case unite, parts }
    public enum Strokes: String, Codable, Sendable, CaseIterable { case tube, ribbon }

    /// Meters per SVG unit (default 0.001: a pixel becomes a millimeter).
    public var scale: Double?
    /// Fit the larger side of the drawing to this many meters instead.
    public var size: Double?
    /// Move the drawing's center to the origin (default true).
    public var center: Bool?
    public var colors: Colors?
    public var strokes: Strokes?

    public init(scale: Double? = nil, size: Double? = nil, center: Bool? = nil, colors: Colors? = nil, strokes: Strokes? = nil) {
        self.scale = scale
        self.size = size
        self.center = center
        self.colors = colors
        self.strokes = strokes
    }

    /// One colour part: its sRGB colour as hex, and in linear light.
    public struct Part: Sendable, Equatable {
        public var hex: String
        public var linear: SIMD3<Double>
    }

    public struct Result: Sendable {
        public var splines: [Spline]
        /// Whether the splines outline filled areas (else they trace strokes).
        public var filled: Bool
        /// Elements that draw nothing here, such as text and images, by name and count.
        public var skipped: [String: Int]
        /// Bounds of the result in meters, in the XY plane.
        public var low, high: SIMD2<Double>
        /// The colours of the filled result: one per part with `parts`, the first colour with `unite`.
        public var parts: [Part] = []
        /// The part of each spline, with `parts`.
        public var splineParts: [Int]?
        /// What was approximated or ignored, such as gradients and clip paths.
        public var notes: [String] = []
    }

    /// One drawn shape in document units, before scaling.
    struct Drawn {
        var steps: [OutlineStep]
        var fill: PlanarFill?
        var stroke: Double?
        var color = SIMD3<Double>(0, 0, 0)
        var strokeColor = SIMD3<Double>(0, 0, 0)
        var join = "miter", cap = "butt"
        var miterLimit = 4.0
    }

    /// A painted area in document units: loops wound so a nonzero fill of them is what it paints.
    struct Painted {
        var loops: [PlanarLoop]
        var color: SIMD3<Double>
    }

    public func read(_ text: String) throws -> Result {
        guard scale.map({ $0 > 0 && $0 <= 1e6 }) != false else { throw ModelingError("SVG scale must be above 0 and at most 1000000 meters per unit") }
        guard size.map({ $0 > 0 && $0 <= 1e6 }) != false else { throw ModelingError("SVG size must be above 0 and at most 1000000 meters") }
        guard scale == nil || size == nil else { throw ModelingError("Give an SVG scale or a size, not both") }
        var report = SVGReader.Report()
        let drawn = try SVGReader(text).shapes(report: &report)
        let ribbons = strokes == .ribbon
        let filled = drawn.contains { $0.fill != nil || (ribbons && $0.stroke != nil) }
        // Distinct colours by their 8-bit hex, in order of first appearance.
        var palette: [String] = [], colours: [SIMD3<Double>] = []
        func index(_ c: SIMD3<Double>) -> Int {
            let key = SVGColor.hex(c)
            if let k = palette.firstIndex(of: key) { return k }
            palette.append(key)
            colours.append(c)
            return palette.count - 1
        }
        var docLow = D2(repeating: .infinity), docHigh = D2(repeating: -.infinity)
        for shape in drawn {
            for step in shape.steps { for p in Self.points(step) { docLow = pointwiseMin(docLow, p); docHigh = pointwiseMax(docHigh, p) } }
        }
        let docExtent = max(docHigh.x - docLow.x, docHigh.y - docLow.y)
        let tolerance = max(docExtent, 1e-9) * 1e-4
        for shape in drawn {
            if shape.fill != nil { _ = index(shape.color) }
            if ribbons, shape.stroke != nil { _ = index(shape.strokeColor) }
        }
        let mode = colors ?? (palette.count > 1 ? .parts : .unite)
        var contours: [(steps: [OutlineStep], radius: Double?, part: Int)] = []
        func ribbon(_ shape: SVGImport.Drawn) -> [PlanarLoop] {
            SVGStrokeOutline(width: shape.stroke!, join: shape.join, cap: shape.cap, miterLimit: shape.miterLimit, tolerance: tolerance)
                .loops(shape.steps)
        }
        if filled && mode == .parts {
            // Painter's order: each painted area keeps what later ones leave uncovered.
            var painted: [Painted] = []
            for shape in drawn {
                if let rule = shape.fill {
                    let loops = Self.contours(shape.steps).flatMap { Outlines.loops($0, tolerance: tolerance) { $0 } }
                    painted.append(Painted(loops: try PlanarLoops.resolve(loops, rule: rule).flatMap { [$0.outer] + $0.holes },
                                           color: shape.color))
                }
                if ribbons, shape.stroke != nil {
                    painted.append(Painted(loops: try PlanarLoops.resolve(ribbon(shape), rule: .nonzero).flatMap { [$0.outer] + $0.holes },
                                           color: shape.strokeColor))
                }
            }
            var covered: [PlanarLoop] = [], byPart = [[PlanarLoop]](repeating: [], count: palette.count)
            for item in painted.reversed() where !item.loops.isEmpty {
                // Inside the item has winding 1, inside what covers it 2 more: keep winding exactly 1.
                let visible = try PlanarLoops.resolve(item.loops + covered + covered) { $0 == 1 }
                byPart[index(item.color)] += visible.flatMap { [$0.outer] + $0.holes }
                covered = try PlanarLoops.resolve(item.loops + covered, rule: .nonzero).flatMap { [$0.outer] + $0.holes }
            }
            for (part, loops) in byPart.enumerated() {
                for area in try PlanarLoops.resolve(loops, rule: .nonzero) {
                    for loop in [area.outer] + area.holes {
                        contours.append(([.move(loop.points[0])] + loop.points.dropFirst().map { .line($0) } + [.close], nil, part))
                    }
                }
            }
            if !ribbons { report.skipped["stroke-only shape", default: 0] += drawn.filter { $0.fill == nil && $0.stroke != nil }.count }
        } else if filled {
            for shape in drawn where shape.fill != nil { contours += try Self.oriented(shape).map { ($0, nil, 0) } }
            if ribbons {
                for shape in drawn where shape.stroke != nil {
                    for area in try PlanarLoops.resolve(ribbon(shape), rule: .nonzero) {
                        for loop in [area.outer] + area.holes {
                            contours.append(([.move(loop.points[0])] + loop.points.dropFirst().map { .line($0) } + [.close], nil, 0))
                        }
                    }
                }
            } else {
                for shape in drawn where shape.fill == nil { report.skipped["stroke-only shape", default: 0] += shape.stroke == nil ? 0 : 1 }
            }
        } else {
            for shape in drawn where shape.stroke != nil {
                contours += Self.contours(shape.steps).map { ($0, shape.stroke! / 2, 0) }
            }
        }
        let skipped = report.skipped.filter { $0.value > 0 }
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
        var splines: [Spline] = [], parts: [Int] = []
        for contour in contours {
            for var spline in Outlines.splines(contour.steps, transform: place) {
                // Flipping y mirrors the drawing; reverse to keep filled areas on the left.
                spline = spline.reversed()
                if let r = contour.radius {
                    for k in spline.points.indices { spline.points[k].radius = Float(max(r * factor, 1e-6)) }
                }
                splines.append(spline)
                parts.append(contour.part)
            }
        }
        guard splines.count <= 4096 else { throw ModelingError("The SVG makes \(splines.count) splines; a curve shape holds at most 4096") }
        try Spline.validate(splines)
        var outLow = D2(repeating: .infinity), outHigh = D2(repeating: -.infinity)
        for s in splines { for p in s.points { outLow = pointwiseMin(outLow, D2(Double(p.position.x), Double(p.position.y)))
            outHigh = pointwiseMax(outHigh, D2(Double(p.position.x), Double(p.position.y))) } }
        var result = Result(splines: splines, filled: filled, skipped: skipped, low: outLow, high: outHigh)
        result.notes = report.notes
        if filled && mode == .parts {
            // Colours wholly covered by later shapes make no part.
            let kept = Set(parts).sorted()
            result.parts = kept.map { Part(hex: SVGColor.hex(colours[$0]), linear: SVGColor.linear(colours[$0])) }
            result.splineParts = parts.map { kept.firstIndex(of: $0)! }
        } else if filled, let first = colours.first {
            result.parts = [Part(hex: SVGColor.hex(first), linear: SVGColor.linear(first))]
        }
        return result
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

/// A small XML reader for the SVG subset that draws geometry: the element tree, `<style>` rules,
/// `use` of `defs` and `symbol` content, nested `svg` viewports, and fill and stroke paint.
struct SVGReader {
    struct Element {
        var name: String
        var attributes: [String: String]
        var closing: Bool
        var empty: Bool
        /// The text inside a `style` element.
        var text = ""
    }

    struct Node {
        var name: String
        var attributes: [String: String]
        var children: [Int] = []
        var text = ""
    }

    struct Style {
        var transform = Affine()
        var fill: PlanarFill? = .nonzero
        var fillRule: PlanarFill = .nonzero
        var fillPaint = "black"
        var stroke = false
        var strokePaint = "none"
        var strokeWidth = 1.0
        var join = "miter"
        var cap = "butt"
        var miterLimit = 4.0
        var color = "black"
        var hidden = false
        /// The size of the nearest viewport, for percentages.
        var viewport = D2(100, 100)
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
    /// Properties that may be written as attributes as well as in CSS.
    static let presentation = ["fill", "fill-rule", "fill-opacity", "stroke", "stroke-width", "stroke-linejoin", "stroke-linecap",
                               "stroke-miterlimit", "stroke-opacity", "display", "visibility", "color", "opacity", "stop-color"]

    /// What reading found besides shapes: elements skipped, and notes on what was approximated or ignored.
    struct Report {
        var skipped: [String: Int] = [:]
        var notes: [String] = []
        mutating func note(_ text: String) { if !notes.contains(text) { notes.append(text) } }
    }

    /// The element tree; node 0 holds the top-level elements.
    func tree() throws -> [Node] {
        var nodes = [Node(name: "", attributes: [:])], stack = [0]
        for element in try elements() {
            if element.closing {
                if stack.count > 1 { stack.removeLast() }
                continue
            }
            let name = element.name.split(separator: ":").last.map(String.init) ?? element.name
            nodes.append(Node(name: name, attributes: element.attributes, text: element.text))
            nodes[stack.last!].children.append(nodes.count - 1)
            if !element.empty { stack.append(nodes.count - 1) }
        }
        return nodes
    }

    func shapes(report: inout Report) throws -> [SVGImport.Drawn] {
        let nodes = try tree()
        guard nodes.contains(where: { $0.name == "svg" }) else { throw ModelingError("The file is not an SVG document: it has no svg element") }
        var sheet = SVGStyleSheet(), ids: [String: Int] = [:]
        for (k, node) in nodes.enumerated() {
            if node.name == "style" { sheet.add(node.text) }
            if let id = node.attributes["id"], ids[id] == nil { ids[id] = k }
        }
        if sheet.unsupported > 0 { report.note("\(sheet.unsupported) CSS selectors use forms other than type, class and id, and were left out") }
        var walk = Walk(nodes: nodes, ids: ids, sheet: sheet)
        for child in nodes[0].children { try walk.visit(child, parent: Style(), depth: 0, using: []) }
        for (name, count) in walk.report.skipped { report.skipped[name, default: 0] += count }
        for note in walk.report.notes { report.note(note) }
        return walk.result
    }

    /// The walk over the tree that gathers drawn shapes.
    struct Walk {
        let nodes: [Node]
        let ids: [String: Int]
        let sheet: SVGStyleSheet
        var result: [SVGImport.Drawn] = []
        var report = Report()
        var root = true

        mutating func visit(_ n: Int, parent: Style, depth: Int, using: Set<Int>, viewport given: (Double?, Double?) = (nil, nil)) throws {
            guard depth <= 64 else { throw ModelingError("The SVG nests elements or use references more than 64 deep") }
            let node = nodes[n], name = node.name
            if name == "clipPath" || node.attributes["clip-path"] != nil { report.note("Clip paths are ignored: clipped shapes are read whole") }
            if name == "mask" || node.attributes["mask"] != nil { report.note("Masks are ignored: masked shapes are read whole") }
            if SVGReader.hiddenContainers.contains(name) { return }
            var style = try SVGReader.style(properties(node), transform: node.attributes["transform"], parent: parent)
            guard !style.hidden else { return }
            switch name {
            case "svg":
                if root { root = false; style.viewport = SVGReader.viewportSize(node.attributes) }
                else { style = try SVGReader.viewport(node.attributes, style: style, width: given.0, height: given.1) }
                for child in node.children { try visit(child, parent: style, depth: depth + 1, using: using) }
            case "g", "a", "switch":
                for child in node.children { try visit(child, parent: style, depth: depth + 1, using: using) }
            case "use":
                let reference = node.attributes["href"] ?? node.attributes["xlink:href"] ?? ""
                guard reference.hasPrefix("#"), let target = ids[String(reference.dropFirst())] else {
                    report.note("A use element names \(reference.isEmpty ? "nothing" : reference), which is not in the file; it was skipped")
                    return
                }
                guard !using.contains(target) else {
                    throw ModelingError("The SVG's use elements refer to one another in a loop through \(reference)")
                }
                let x = try SVGReader.length(node.attributes["x"] ?? "0", of: style.viewport.x)
                let y = try SVGReader.length(node.attributes["y"] ?? "0", of: style.viewport.y)
                style.transform = style.transform.then(Affine(e: x, f: y))
                let width = try node.attributes["width"].map { try SVGReader.length($0, of: style.viewport.x) }
                let height = try node.attributes["height"].map { try SVGReader.length($0, of: style.viewport.y) }
                let referred = nodes[target]
                if referred.name == "symbol" {
                    var inner = try SVGReader.style(properties(referred), transform: referred.attributes["transform"], parent: style)
                    guard !inner.hidden else { return }
                    inner = try SVGReader.viewport(referred.attributes.filter { $0.key != "x" && $0.key != "y" }, style: inner,
                                                   width: width ?? 0, height: height ?? 0, symbol: true)
                    for child in referred.children { try visit(child, parent: inner, depth: depth + 1, using: using.union([target])) }
                } else {
                    try visit(target, parent: style, depth: depth + 1, using: using.union([target]), viewport: (width, height))
                }
            default:
                if SVGReader.drawn.contains(name) { try draw(node, style) }
                else { report.skipped[name, default: 0] += 1 }
            }
        }

        /// The element's properties, lowest precedence first: presentation attributes, CSS rules, its style
        /// attribute, then `!important` rules.
        func properties(_ node: Node) -> [String: String] {
            var result: [String: String] = [:]
            for key in SVGReader.presentation { if let v = node.attributes[key] { result[key] = v } }
            let classes = (node.attributes["class"] ?? "").split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).map(String.init)
            let rules = sheet.matching(node.name, id: node.attributes["id"], classes: classes)
            for (k, v) in rules.normal { result[k] = v }
            for d in SVGStyleSheet.declarations(node.attributes["style"] ?? "") { result[d.name] = d.value }
            for (k, v) in rules.important { result[k] = v }
            return result
        }

        mutating func draw(_ node: Node, _ style: Style) throws {
            let t = style.transform
            let steps = try SVGReader.outline(node.name, node.attributes, viewport: style.viewport).map { step -> OutlineStep in
                switch step {
                case .move(let p): .move(t.apply(p))
                case .line(let p): .line(t.apply(p))
                case .quad(let q, let p): .quad(t.apply(q), t.apply(p))
                case .cubic(let a, let b, let p): .cubic(t.apply(a), t.apply(b), t.apply(p))
                case .close: .close
                }
            }
            guard !steps.isEmpty else { return }
            let fill: PlanarFill? = style.fill == nil || node.name == "line" ? nil : style.fillRule
            var drawn = SVGImport.Drawn(steps: steps, fill: fill, stroke: style.stroke ? style.strokeWidth * t.scale : nil)
            if fill != nil { drawn.color = paint(style.fillPaint, style) }
            if style.stroke {
                drawn.strokeColor = paint(style.strokePaint, style)
                drawn.join = style.join
                drawn.cap = style.cap
                drawn.miterLimit = style.miterLimit
            }
            result.append(drawn)
        }

        /// The colour of a paint: a colour, currentColor, or a gradient's first stop.
        mutating func paint(_ text: String, _ style: Style) -> SIMD3<Double> {
            let value = text.trimmingCharacters(in: .whitespaces)
            if value.lowercased() == "currentcolor" { return paint(style.color, style) }
            if value.hasPrefix("url(") {
                let inside = value.dropFirst(4).prefix { $0 != ")" }.trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
                let fallback = value.drop { $0 != ")" }.dropFirst().trimmingCharacters(in: .whitespaces)
                if inside.hasPrefix("#"), let found = gradientStop(String(inside.dropFirst()), depth: 0) {
                    report.note("Gradient \(inside) is read as its first stop's colour")
                    return found
                }
                report.note("Paint \(inside) is not a gradient in the file; it is read as \(fallback.isEmpty ? "black" : fallback)")
                return fallback.isEmpty ? SIMD3(0, 0, 0) : paint(fallback, style)
            }
            if let c = SVGColor.parse(value) { return c }
            report.note("Colour \"\(value)\" is not one this reader knows; it is read as black")
            return SIMD3(0, 0, 0)
        }

        /// The first stop colour of a gradient, following its href for stops it does not hold itself.
        func gradientStop(_ id: String, depth: Int) -> SIMD3<Double>? {
            guard depth < 16, let k = ids[id], ["linearGradient", "radialGradient"].contains(nodes[k].name) else { return nil }
            if let stop = nodes[k].children.first(where: { nodes[$0].name == "stop" }) {
                let properties = self.properties(nodes[stop])
                return SVGColor.parse(properties["stop-color"] ?? "black") ?? SIMD3(0, 0, 0)
            }
            let link = nodes[k].attributes["href"] ?? nodes[k].attributes["xlink:href"] ?? ""
            return link.hasPrefix("#") ? gradientStop(String(link.dropFirst()), depth: depth + 1) : nil
        }
    }

    /// The size of the outermost viewport: its viewBox, else its width and height, else 100 by 100.
    static func viewportSize(_ a: [String: String]) -> D2 {
        if let box = a["viewBox"].flatMap({ try? numbers($0) }), box.count == 4, box[2] > 0, box[3] > 0 { return D2(box[2], box[3]) }
        let w = a["width"].flatMap { try? length($0) } ?? 100, h = a["height"].flatMap { try? length($0) } ?? 100
        return D2(w > 0 ? w : 100, h > 0 ? h : 100)
    }

    /// A nested viewport (an inner `svg`, or a `symbol` drawn by `use`): placed at x, y with its width and height,
    /// its viewBox fitted in by preserveAspectRatio. Width and height given by a `use` take the place of its own.
    static func viewport(_ a: [String: String], style: Style, width given: Double?, height givenHeight: Double?,
                         symbol: Bool = false) throws -> Style {
        var style = style
        let x = try length(a["x"] ?? "0", of: style.viewport.x), y = try length(a["y"] ?? "0", of: style.viewport.y)
        let width = try given.flatMap { $0 > 0 ? $0 : nil } ?? (try a["width"].map { try length($0, of: style.viewport.x) }) ?? style.viewport.x
        let height = try givenHeight.flatMap { $0 > 0 ? $0 : nil }
            ?? (try a["height"].map { try length($0, of: style.viewport.y) }) ?? style.viewport.y
        var map = Affine(e: x, f: y)
        if let box = try a["viewBox"].map(numbers), box.count == 4, box[2] > 0, box[3] > 0, width > 0, height > 0 {
            var sx = width / box[2], sy = height / box[3]
            let words = (a["preserveAspectRatio"] ?? "xMidYMid meet").split(separator: " ").map(String.init)
            var tx = -box[0] * sx, ty = -box[1] * sy
            if words.first != "none" {
                let align = words.first ?? "xMidYMid", slice = words.dropFirst().first == "slice"
                let s = slice ? max(sx, sy) : min(sx, sy)
                sx = s; sy = s
                func fraction(_ key: String) -> Double { align.contains(key + "Min") ? 0 : align.contains(key + "Max") ? 1 : 0.5 }
                tx = -box[0] * s + (width - box[2] * s) * fraction("x")
                ty = -box[1] * s + (height - box[3] * s) * fraction("y")
            }
            map = map.then(Affine(a: sx, d: sy, e: tx, f: ty))
            style.viewport = D2(box[2], box[3])
        } else {
            style.viewport = D2(width, height)
        }
        if !symbol || a["viewBox"] != nil || x != 0 || y != 0 { style.transform = style.transform.then(map) }
        return style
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
            var element = Element(name: name, attributes: attributes, closing: closing, empty: empty)
            if !closing, !empty, (name.split(separator: ":").last ?? "") == "style" {
                // The style sheet's text runs to the closing tag; a CDATA section only wraps it.
                var k = j
                while k < text.count && !starts("</", at: k) {
                    if starts("<![CDATA[", at: k) { k += 9; continue }
                    k += 1
                }
                element.text = String(decoding: text[j..<k], as: UTF8.self).replacingOccurrences(of: "<![CDATA[", with: "")
                    .replacingOccurrences(of: "]]>", with: "")
                j = k
            }
            result.append(element)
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

    /// The style of an element from its cascaded properties, inheriting from its parent's.
    static func style(_ properties: [String: String], transform: String?, parent: Style) throws -> Style {
        // Inherited values stay as the parent's.
        let properties = properties.filter { $0.value != "inherit" }
        var style = parent
        if let t = transform { style.transform = parent.transform.then(try self.transform(t)) }
        if let fill = properties["fill"] {
            let none = fill == "none" || fill == "transparent"
            style.fill = none ? nil : style.fillRule
            if !none { style.fillPaint = fill }
        }
        if let rule = properties["fill-rule"] {
            style.fillRule = rule == "evenodd" ? .evenOdd : .nonzero
            if style.fill != nil { style.fill = style.fillRule }
        }
        if let opacity = properties["fill-opacity"], Double(opacity) == 0 { style.fill = nil }
        if let stroke = properties["stroke"] {
            style.stroke = stroke != "none" && stroke != "transparent"
            if style.stroke { style.strokePaint = stroke }
        }
        if let opacity = properties["stroke-opacity"], Double(opacity) == 0 { style.stroke = false }
        if let width = properties["stroke-width"], let w = try? length(width, of: style.viewport.x) { style.strokeWidth = max(0, w) }
        if let join = properties["stroke-linejoin"] { style.join = join }
        if let cap = properties["stroke-linecap"] { style.cap = cap }
        if let limit = properties["stroke-miterlimit"].flatMap(Double.init), limit >= 1 { style.miterLimit = limit }
        if let color = properties["color"] { style.color = color }
        if properties["display"] == "none" || properties["visibility"] == "hidden" || properties["opacity"].flatMap(Double.init) == 0 {
            style.hidden = true
        }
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

    /// A length in user units; px and no unit are the same, physical units use 96 per inch, and a percentage
    /// is of `whole` when given.
    static func length(_ text: String, of whole: Double? = nil) throws -> Double {
        let units: [(String, Double)] = [("px", 1), ("pt", 96.0 / 72), ("pc", 16), ("mm", 96 / 25.4), ("cm", 96 / 2.54), ("in", 96)]
        var value = text.trimmingCharacters(in: .whitespaces), factor = 1.0
        if let whole, value.hasSuffix("%"), let number = Double(value.dropLast()), number.isFinite { return number / 100 * whole }
        for (suffix, f) in units where value.hasSuffix(suffix) { value.removeLast(suffix.count); factor = f; break }
        guard !value.hasSuffix("%"), let number = Double(value), number.isFinite else {
            throw ModelingError("SVG length \"\(text)\" must be a number with an optional px, pt, pc, mm, cm or in unit")
        }
        return number * factor
    }

    // MARK: Shapes

    static func outline(_ name: String, _ a: [String: String], viewport: D2 = D2(100, 100)) throws -> [OutlineStep] {
        func value(_ key: String, _ fallback: Double = 0) throws -> Double {
            guard let text = a[key] else { return fallback }
            let whole = ["x", "cx", "rx", "width", "x1", "x2"].contains(key) ? viewport.x
                : ["y", "cy", "ry", "height", "y1", "y2"].contains(key) ? viewport.y : (length2(viewport) / 2).squareRoot()
            do { return try length(text, of: whole) } catch { throw ModelingError("<\(name)> \(key): \(error)") }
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
