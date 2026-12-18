import Foundation

/// The area an SVG stroke paints, as loops to fill: a band of the stroke's width along each
/// contour, with joins (`miter` within the miter limit, else bevel; `round`; `bevel`) and caps
/// on open ends (`butt`, `round`, `square`). Each piece is wound anticlockwise; a nonzero fill
/// of them all is the stroke.
struct SVGStrokeOutline {
    var width: Double
    var join = "miter"
    var cap = "butt"
    var miterLimit = 4.0
    /// Largest distance of a flattened curve from the true one.
    var tolerance: Double

    func loops(_ steps: [OutlineStep]) -> [PlanarLoop] {
        let h = width / 2
        guard h > 0 else { return [] }
        var result: [PlanarLoop] = []
        func add(_ points: [D2]) {
            guard points.count >= 3 else { return }
            let loop = PlanarLoop(points)
            let area = loop.doubledArea
            guard abs(area) > 1e-18 * width * width else { return }
            result.append(area > 0 ? loop : PlanarLoop(points.reversed()))
        }
        func arc(_ center: D2, from a: Double, sweep: Double) -> [D2] {
            let n = max(2, Int((abs(sweep) / acos(max(-1, 1 - tolerance / h)) / 2).rounded(.up)) * 2)
            return (0...n).map { k in
                let t = a + sweep * Double(k) / Double(n)
                return center + D2(cos(t), sin(t)) * h
            }
        }
        for (points, closed) in Self.polylines(steps, tolerance: tolerance) {
            guard let first = points.first else { continue }
            if points.count == 1 {
                // A zero-length subpath paints a dot with round or square caps.
                if cap == "round" { add(arc(first, from: 0, sweep: 2 * .pi)) }
                if cap == "square" { add([first + D2(-h, -h), first + D2(h, -h), first + D2(h, h), first + D2(-h, h)]) }
                continue
            }
            let count = closed ? points.count : points.count - 1
            func direction(_ k: Int) -> D2 {
                let d = points[(k + 1) % points.count] - points[k]
                return d / length2(d).squareRoot()
            }
            for k in 0..<count {
                let a = points[k], b = points[(k + 1) % points.count], d = direction(k), n = D2(-d.y, d.x) * h
                add([a - n, b - n, b + n, a + n])
            }
            // Joins where one piece meets the next.
            for k in (closed ? 0 : 1)..<(closed ? count : count) {
                let d1 = direction((k + count - 1) % count), d2 = direction(k), v = points[k]
                let turn = d1.x * d2.y - d1.y * d2.x, along = (d1 * d2).sum()
                guard abs(turn) > 1e-12 || along < 0 else { continue }
                // The outer side is right of a left turn and left of a right turn.
                let side = turn > 0 ? -1.0 : 1.0
                let o1 = D2(-d1.y, d1.x) * (h * side), o2 = D2(-d2.y, d2.x) * (h * side)
                switch join {
                case "round", "arcs":
                    let a1 = atan2(o1.y, o1.x)
                    var sweep = atan2(o2.y, o2.x) - a1
                    while sweep > .pi { sweep -= 2 * .pi }
                    while sweep < -.pi { sweep += 2 * .pi }
                    add([v] + arc(v, from: a1, sweep: sweep))
                case "bevel":
                    add([v, v + o1, v + o2])
                default:
                    // SVG's miter ratio is 1 / sin(θ/2) for the angle θ between the two pieces.
                    let u = o1 + o2, ul = length2(u)
                    let ratio = ul > 1e-300 ? 2 * h / ul.squareRoot() : .infinity
                    if ratio <= miterLimit { add([v, v + o1, v + u * (2 * h * h / ul), v + o2]) } else { add([v, v + o1, v + o2]) }
                }
            }
            if !closed {
                let start = points[0], end = points[points.count - 1]
                let ds = direction(0), de = direction(count - 1)
                switch cap {
                case "round":
                    add(arc(start, from: atan2(ds.x, -ds.y), sweep: .pi))
                    add(arc(end, from: atan2(-de.x, de.y), sweep: .pi))
                case "square":
                    let ns = D2(-ds.y, ds.x) * h, ne = D2(-de.y, de.x) * h
                    add([start - ds * h - ns, start - ns, start + ns, start - ds * h + ns])
                    add([end - ne, end + de * h - ne, end + de * h + ne, end + ne])
                default: break
                }
            }
        }
        return result
    }

    /// Each subpath flattened within `tolerance`, with whether it closes.
    static func polylines(_ steps: [OutlineStep], tolerance: Double) -> [(points: [D2], closed: Bool)] {
        var result: [(points: [D2], closed: Bool)] = [], points: [D2] = [], current = D2(0, 0), started = false
        func push(_ p: D2) {
            if let last = points.last, length2(last - p) <= tolerance * tolerance * 1e-6 { return }
            points.append(p)
        }
        func finish(closed: Bool) {
            if closed, points.count > 1, length2(points[points.count - 1] - points[0]) <= tolerance * tolerance * 1e-6 { points.removeLast() }
            if !points.isEmpty { result.append((points, closed && points.count >= 2)) }
            points = []
        }
        func curve(_ c: [D2], _ depth: Int) {
            let a = c.first!, b = c.last!, d = b - a, l = length2(d).squareRoot()
            var far = 0.0
            for p in c.dropFirst().dropLast() {
                let e = p - a
                far = max(far, l > 1e-300 ? abs(d.x * e.y - d.y * e.x) / l : length2(e).squareRoot())
            }
            if far <= tolerance || depth >= 16 { push(b); return }
            var left: [D2] = [], right: [D2] = [], level = c
            while !level.isEmpty {
                left.append(level.first!)
                right.insert(level.last!, at: 0)
                level = zip(level, level.dropFirst()).map { ($0 + $1) / 2 }
            }
            curve(left, depth + 1)
            curve(right, depth + 1)
        }
        var start = D2(0, 0)
        for step in steps {
            switch step {
            case .move(let p):
                if started { finish(closed: false) }
                points = [p]
                current = p
                start = p
                started = true
            case .line(let p):
                if !started { points = [current]; started = true }
                push(p)
                current = p
            case .quad(let q, let p):
                if !started { points = [current]; started = true }
                curve([current, q, p], 0)
                current = p
            case .cubic(let a, let b, let p):
                if !started { points = [current]; started = true }
                curve([current, a, b, p], 0)
                current = p
            case .close:
                finish(closed: true)
                current = start
                started = false
            }
        }
        if started { finish(closed: false) }
        return result
    }
}
