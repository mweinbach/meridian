import Foundation

/// One step of a flat outline with y up: glyph outlines in font units, SVG paths in their own units.
public enum OutlineStep: Sendable, Equatable {
    case move(SIMD2<Double>), line(SIMD2<Double>), quad(SIMD2<Double>, SIMD2<Double>)
    case cubic(SIMD2<Double>, SIMD2<Double>, SIMD2<Double>), close
}

/// Conversions between outline steps, SVG path data and Bézier splines.
public enum Outlines {
    /// Path data in the SVG form: `M x y L x y Q ... C ... Z`, numbers to `digits` decimals.
    public static func pathData(_ steps: [OutlineStep], digits: Int = 2) -> String {
        func n(_ v: Double) -> String {
            var text = String(format: "%.\(digits)f", v)
            if text.contains(".") {
                while text.hasSuffix("0") { text.removeLast() }
                if text.hasSuffix(".") { text.removeLast() }
            }
            return text == "-0" ? "0" : text
        }
        func p(_ v: D2) -> String { n(v.x) + " " + n(v.y) }
        return steps.map {
            switch $0 {
            case .move(let a): "M" + p(a)
            case .line(let a): "L" + p(a)
            case .quad(let a, let b): "Q" + p(a) + " " + p(b)
            case .cubic(let a, let b, let c): "C" + p(a) + " " + p(b) + " " + p(c)
            case .close: "Z"
            }
        }.joined()
    }

    /// The steps with every point multiplied by `factor` about the origin.
    static func scaled(_ steps: [OutlineStep], by factor: Double) -> [OutlineStep] {
        guard factor != 1 else { return steps }
        return steps.map {
            switch $0 {
            case .move(let a): .move(a * factor)
            case .line(let a): .line(a * factor)
            case .quad(let a, let b): .quad(a * factor, b * factor)
            case .cubic(let a, let b, let c): .cubic(a * factor, b * factor, c * factor)
            case .close: .close
            }
        }
    }

    /// Read SVG path data: every command of SVG 1.1, absolute and relative,
    /// with arcs turned into cubic curves. The y axis is kept as written.
    public static func steps(pathData text: String) throws -> [OutlineStep] {
        var scanner = PathScanner(Array(text.utf8))
        var steps: [OutlineStep] = [], point = D2(0, 0), start = D2(0, 0)
        var command: UInt8 = 0, lastControl: D2?, lastQuad: D2?
        while true {
            scanner.skipSeparators()
            guard let next = scanner.peek() else { break }
            if PathScanner.isCommand(next) {
                command = next
                scanner.index += 1
            } else if command == 0 {
                throw ModelingError("SVG path data must start with a command, not \"\(Character(Unicode.Scalar(next)))\"")
            }
            if steps.isEmpty, command | 0x20 != 0x6D { throw ModelingError("SVG path data must start with a move (M or m)") }
            let relative = command >= 97, base = relative ? point : D2(0, 0)
            switch command | 0x20 {
            case 0x6D: // m
                let p = try scanner.pair() + base
                if case .move? = steps.last { steps.removeLast() }
                steps.append(.move(p))
                point = p
                start = p
                // Further pairs after a move are lines.
                command = relative ? 0x6C : 0x4C
                lastControl = nil; lastQuad = nil
                continue
            case 0x6C: // l
                point = try scanner.pair() + base
                steps.append(.line(point))
                lastControl = nil; lastQuad = nil
            case 0x68: // h
                point = D2(try scanner.number() + (relative ? point.x : 0), point.y)
                steps.append(.line(point))
                lastControl = nil; lastQuad = nil
            case 0x76: // v
                point = D2(point.x, try scanner.number() + (relative ? point.y : 0))
                steps.append(.line(point))
                lastControl = nil; lastQuad = nil
            case 0x63: // c
                let a = try scanner.pair() + base, b = try scanner.pair() + base, c = try scanner.pair() + base
                steps.append(.cubic(a, b, c))
                point = c; lastControl = b; lastQuad = nil
            case 0x73: // s
                let a = lastControl.map { 2 * point - $0 } ?? point
                let b = try scanner.pair() + base, c = try scanner.pair() + base
                steps.append(.cubic(a, b, c))
                point = c; lastControl = b; lastQuad = nil
            case 0x71: // q
                let a = try scanner.pair() + base, b = try scanner.pair() + base
                steps.append(.quad(a, b))
                point = b; lastQuad = a; lastControl = nil
            case 0x74: // t
                let a = lastQuad.map { 2 * point - $0 } ?? point
                let b = try scanner.pair() + base
                steps.append(.quad(a, b))
                point = b; lastQuad = a; lastControl = nil
            case 0x61: // a
                let rx = abs(try scanner.number()), ry = abs(try scanner.number()), angle = try scanner.number()
                let large = try scanner.flag(), sweep = try scanner.flag()
                let end = try scanner.pair() + base
                steps += arc(from: point, to: end, radii: D2(rx, ry), degrees: angle, large: large, sweep: sweep)
                point = end; lastControl = nil; lastQuad = nil
            case 0x7A: // z
                steps.append(.close)
                point = start
                lastControl = nil; lastQuad = nil
                command = 0
                continue
            default:
                throw ModelingError("SVG path data has unknown command \"\(Character(Unicode.Scalar(command)))\"")
            }
            guard steps.count <= 1_000_000 else { throw ModelingError("SVG path data has more than 1000000 steps") }
        }
        return steps
    }

    /// An SVG elliptical arc as cubic curves of at most 90° each.
    static func arc(from p0: D2, to p1: D2, radii: D2, degrees: Double, large: Bool, sweep: Bool) -> [OutlineStep] {
        var rx = radii.x, ry = radii.y
        guard rx > 0, ry > 0, p0 != p1 else { return p0 == p1 ? [] : [.line(p1)] }
        let phi = degrees * .pi / 180, c = cos(phi), s = sin(phi)
        let h = (p0 - p1) / 2
        let x1 = c * h.x + s * h.y, y1 = -s * h.x + c * h.y
        let scale = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry)
        if scale > 1 { rx *= scale.squareRoot(); ry *= scale.squareRoot() }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var k = (max(0, num) / max(den, 1e-300)).squareRoot()
        if large == sweep { k = -k }
        let cx1 = k * rx * y1 / ry, cy1 = -k * ry * x1 / rx
        let mid = (p0 + p1) / 2
        let center = D2(c * cx1 - s * cy1 + mid.x, s * cx1 + c * cy1 + mid.y)
        func angle(_ u: D2, _ v: D2) -> Double { atan2(u.x * v.y - u.y * v.x, u.x * v.x + u.y * v.y) }
        let u = D2((x1 - cx1) / rx, (y1 - cy1) / ry), v = D2((-x1 - cx1) / rx, (-y1 - cy1) / ry)
        let theta = angle(D2(1, 0), u)
        var delta = angle(u, v)
        if !sweep && delta > 0 { delta -= 2 * .pi } else if sweep && delta < 0 { delta += 2 * .pi }
        let pieces = max(1, Int((abs(delta) / (.pi / 2)).rounded(.up)))
        let step = delta / Double(pieces), t = 4.0 / 3 * tan(step / 4)
        func point(_ a: Double) -> D2 {
            let x = rx * cos(a), y = ry * sin(a)
            return D2(c * x - s * y + center.x, s * x + c * y + center.y)
        }
        func derivative(_ a: Double) -> D2 {
            let x = -rx * sin(a), y = ry * cos(a)
            return D2(c * x - s * y, s * x + c * y)
        }
        var result: [OutlineStep] = []
        for i in 0..<pieces {
            let a = theta + step * Double(i), b = a + step
            let end = i == pieces - 1 ? p1 : point(b)
            result.append(.cubic(point(a) + derivative(a) * t, point(b) - derivative(b) * t, end))
        }
        return result
    }

    /// Bézier splines through the outline, one per contour, in the XY plane at `z`.
    /// Closed contours give closed splines; points where a contour turns keep free handles.
    public static func splines(_ steps: [OutlineStep], z: Float = 0,
                               transform: (SIMD2<Double>) -> SIMD2<Double> = { $0 }) -> [Spline] {
        var result: [Spline] = []
        var points: [(p: D2, inside: D2?, outside: D2?)] = []
        func finish(closed: Bool) {
            defer { points = [] }
            var list = points
            if closed, list.count > 1, length2(list[list.count - 1].p - list[0].p) <= 1e-18 {
                list[0].inside = list[list.count - 1].inside
                list.removeLast()
            }
            guard list.count >= (closed ? 2 : 2) else { return }
            let made = list.map { item -> SplinePoint in
                let p = transform(item.p)
                func handle(_ h: D2?) -> V3? {
                    guard let h else { return nil }
                    let q = transform(h) - p
                    return V3(Float(q.x), Float(q.y), 0)
                }
                return SplinePoint(V3(Float(p.x), Float(p.y), z), in: handle(item.inside) ?? V3(0, 0, 0),
                                   out: handle(item.outside) ?? V3(0, 0, 0), handle: .free)
            }
            result.append(Spline(.bezier, points: made, closed: closed))
        }
        func add(_ p: D2, inside: D2?) {
            if let last = points.last, length2(last.p - p) <= 1e-18 {
                if let inside { points[points.count - 1].inside = inside }
                return
            }
            points.append((p, inside, nil))
        }
        for step in steps {
            switch step {
            case .move(let p):
                if !points.isEmpty { finish(closed: false) }
                points = [(p, nil, nil)]
            case .line(let p):
                guard let last = points.last else { points = [(p, nil, nil)]; continue }
                points[points.count - 1].outside = last.p + (p - last.p) / 3
                add(p, inside: p + (last.p - p) / 3)
            case .quad(let q, let p):
                guard let last = points.last else { points = [(p, nil, nil)]; continue }
                points[points.count - 1].outside = last.p + (q - last.p) * (2.0 / 3)
                add(p, inside: p + (q - p) * (2.0 / 3))
            case .cubic(let a, let b, let p):
                guard points.last != nil else { points = [(p, nil, nil)]; continue }
                points[points.count - 1].outside = a
                add(p, inside: b)
            case .close:
                if let first = points.first, let last = points.last, length2(last.p - first.p) > 1e-18 {
                    points[points.count - 1].outside = last.p + (first.p - last.p) / 3
                    points.append((first.p, first.p + (last.p - first.p) / 3, nil))
                }
                finish(closed: true)
            }
        }
        if !points.isEmpty { finish(closed: false) }
        return result
    }

    /// Closed contours flattened to loops within `tolerance`, with corner flags where they turn sharply.
    static func loops(_ steps: [OutlineStep], tolerance: Double, transform: (D2) -> D2) -> [PlanarLoop] {
        var loops: [PlanarLoop] = [], points: [D2] = [], corners: [Bool] = []
        var current = D2(0, 0)
        func unit(_ v: D2) -> D2? { let l = length2(v).squareRoot(); return l > 1e-300 ? v / l : nil }
        func push(_ p: D2, corner: Bool) {
            let q = transform(p)
            if let last = points.last, length2(last - q) <= tolerance * tolerance * 1e-6 { return }
            points.append(q)
            corners.append(corner)
        }
        func finish() {
            defer { points = []; corners = [] }
            if points.count > 1, length2(points[points.count - 1] - points[0]) <= tolerance * tolerance * 1e-6 {
                corners[0] = corners[points.count - 1] || corners[0]
                points.removeLast()
                corners.removeLast()
            }
            guard points.count >= 3 else { return }
            // A segment end is a corner where the directions in and out differ by more than about 10°.
            for i in points.indices where corners[i] {
                let previous = points[(i + points.count - 1) % points.count], next = points[(i + 1) % points.count]
                let a = unit(points[i] - previous), b = unit(next - points[i])
                if let a, let b, a.x * b.x + a.y * b.y > 0.985 { corners[i] = false }
            }
            loops.append(PlanarLoop(points, corners: corners))
        }
        func curve(_ c: [D2]) {
            // Recursive flattening by control polygon flatness, in source units.
            var out: [D2] = []
            func split(_ c: [D2], _ depth: Int) {
                let a = c.first!, b = c.last!, d = b - a, l = length2(d).squareRoot()
                var far = 0.0
                for p in c.dropFirst().dropLast() {
                    let e = p - a
                    far = max(far, l > 1e-300 ? abs(d.x * e.y - d.y * e.x) / l : length2(e).squareRoot())
                }
                if far <= tolerance || depth >= 16 { out.append(b); return }
                var left: [D2] = [], right: [D2] = [], level = c
                while !level.isEmpty {
                    left.append(level.first!)
                    right.insert(level.last!, at: 0)
                    level = zip(level, level.dropFirst()).map { ($0 + $1) / 2 }
                }
                split(left, depth + 1)
                split(right, depth + 1)
            }
            split(c, 0)
            for (k, p) in out.enumerated() { push(p, corner: k == out.count - 1) }
        }
        for step in steps {
            switch step {
            case .move(let p):
                finish()
                current = p
                push(p, corner: true)
            case .line(let p):
                push(p, corner: true)
                current = p
            case .quad(let q, let p):
                curve([current, q, p])
                current = p
            case .cubic(let a, let b, let p):
                curve([current, a, b, p])
                current = p
            case .close:
                finish()
            }
        }
        finish()
        return loops
    }
}

/// Number and flag reading for SVG path data.
struct PathScanner {
    let bytes: [UInt8]
    var index = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    static func isCommand(_ b: UInt8) -> Bool { "MmLlHhVvCcSsQqTtAaZz".utf8.contains(b) }

    func peek() -> UInt8? { index < bytes.count ? bytes[index] : nil }

    mutating func skipSeparators() {
        while let b = peek(), b == 0x20 || b == 0x2C || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C { index += 1 }
    }

    mutating func number() throws -> Double {
        skipSeparators()
        let start = index
        if let b = peek(), b == 0x2B || b == 0x2D { index += 1 }
        var digits = false, dot = false
        while let b = peek() {
            if b >= 0x30 && b <= 0x39 { digits = true; index += 1 }
            else if b == 0x2E && !dot { dot = true; index += 1 }
            else { break }
        }
        if digits, let b = peek(), b == 0x65 || b == 0x45 {
            var probe = index + 1
            if probe < bytes.count, bytes[probe] == 0x2B || bytes[probe] == 0x2D { probe += 1 }
            if probe < bytes.count, bytes[probe] >= 0x30 && bytes[probe] <= 0x39 {
                index = probe
                while let d = peek(), d >= 0x30 && d <= 0x39 { index += 1 }
            }
        }
        guard digits, let value = Double(String(decoding: bytes[start..<index], as: UTF8.self)), value.isFinite else {
            throw ModelingError("SVG path data has a malformed number at character \(start + 1)")
        }
        return value
    }

    mutating func pair() throws -> D2 { D2(try number(), try number()) }

    mutating func flag() throws -> Bool {
        skipSeparators()
        guard let b = peek(), b == 0x30 || b == 0x31 else { throw ModelingError("SVG arc flags must be 0 or 1, at character \(index + 1)") }
        index += 1
        return b == 0x31
    }
}
