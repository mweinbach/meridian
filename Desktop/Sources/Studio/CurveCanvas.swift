import Foundation
@_spi(Studio) import Meridian

extension StudioCanvas {
    mutating func curvePanel(_ editor: Workspace, _ x: Float) {
        let doc = editor.doc, path = editor.property
        let target = doc.members.count > 1 ? doc.selection ?? "Curve" : "Curve"
        label("\(target)   /   \(path)", x, 104, 297, Self.accent)
        guard let sequence = doc.sequence else {
            label("Choose a take or + below", x, 148, 297, Self.muted)
            return
        }
        let properties = StudioCanvas.properties
        for (i, name) in properties.enumerated() {
            button(name, x + Float((i % 3) * 100), 131 + Float((i / 3) * 32), 96, .tool(.property(name)),
                   on: path == name, size: 9)
        }
        button("Key   I", x + 100, 195, 96, .key(path))
        button("Unkey", x + 200, 195, 96, .unkey)
        guard let track = doc.track(path), !track.channels.isEmpty else {
            label("Key a value in " + sequence, x, 264, 297, Self.muted)
            label("Set another key at a later tick.", x, 290, 297, Self.muted, size: 9)
            return
        }
        if !track.channels.indices.contains(editor.tools.channel) { editor.tools.channel = 0 }
        let c = editor.tools.channel, curve = track.channels[c]
        let names = path == "rotation" ? ["Yaw", "Pitch", "Roll"] : ["X", "Y", "Z"]
        let step = 300 / Float(track.channels.count)
        for i in track.channels.indices {
            let name = names.indices.contains(i) ? names[i] : String(i)
            button(name, x + step * Float(i), 238, step - 4, .tool(.channel(i)), on: c == i)
        }
        let last = Double(max(1, doc.lastTick))
        let values = (0...96).map { time in
            let t = Double(time) / 96 * last
            return track.sample(at: t)?[c] ?? curve.value(at: t)
        }
        let all = values + curve.keys.map(\.value)
        let lo = all.min() ?? 0, hi = all.max() ?? 1
        let span = max(hi - lo, 1e-8)
        let rect = Viewport(x: x, y: 278, width: 297, height: 124)
        box(x, rect.y, rect.width, rect.height, Self.control, radius: 4)
        func point(_ t: Double, _ value: Double) -> V2 {
            let ratio = (hi - value) / span
            return V2(rect.x + 7 + Float(t / last) * 283, rect.y + 8 + Float(ratio) * 108)
        }
        for i in 1...96 {
            hud.line(point(Double(i - 1) / 96 * last, values[i - 1]),
                     point(Double(i) / 96 * last, values[i]), 1.5, Self.accent)
        }
        let cursor = point(Double(doc.tick), lo).x
        hud.line(V2(cursor, rect.y), V2(cursor, rect.y + rect.height), 1, Self.ink)
        for key in curve.keys where (0...last).contains(key.tick) {
            let p = point(key.tick, key.value)
            box(p.x - 3, p.y - 3, 6, 6, Self.gold, radius: 2)
            if let time = Int(exactly: key.tick) {
                hits.append((Viewport(x: p.x - 6, y: p.y - 6, width: 12, height: 12), .tool(.jumpToKey(time))))
            }
        }
        let limits = String(format: "%.4g ... %.4g", lo, hi)
        label(limits, x, 413, 297, Self.muted, size: 9)
        guard let key = doc.curveKey(path, channel: c) else {
            label("Click a key or scrub to it", x, 454, 297, Self.gold)
            return
        }
        button(String(format: "Value %.6g", key.value), x, 441, 164, .tool(.curve(.value)), size: 9)
        button("Move T \(doc.tick)", x + 171, 441, 126, .tool(.curve(.move)), size: 9)
        label("Outgoing segment", x, 488, 297, Self.accent)
        for (i, shape) in CurveInterpolation.allCases.enumerated() {
            button(shape.rawValue, x + Float(i * 100), 511, 96, .tool(.curve(.shape(shape))), on: key.shape == shape, size: 9)
        }
        if track.property?.kind != .rotation {
            button("In slope", x, 549, 96, .tool(.curve(.incoming)), size: 9)
            button("Out slope", x + 100, 549, 96, .tool(.curve(.outgoing)), size: 9)
            button("Auto", x + 200, 549, 96, .tool(.curve(.autoHandles)), size: 9)
        }
    }
}
