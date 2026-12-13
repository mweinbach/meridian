import Foundation

/// One time-sampled channel of a few numbers. Without a tolerance it records
/// each change, as the original exporter did. With one it keeps every sample
/// and drops those a straight line between the kept neighbours reproduces to
/// within `tolerance × max(1, |value|)` per component, so a static channel
/// ends as one value, linear motion as its two ends, and a held value keeps
/// its last frame before the jump: USD interpolates samples linearly.
struct USDCurve {
    let tolerance: Double?
    private(set) var keys: [(time: Int, value: [Double])] = []
    private var pending: [(time: Int, value: [Double])] = []
    /// Every pending sample equals the anchor, so only the last one matters.
    private var flat = true
    /// Runs this long are cut so the check stays linear in the sample count.
    static let window = 512

    init(tolerance: Double?) { self.tolerance = tolerance }

    var isEmpty: Bool { keys.isEmpty }
    var last: [Double]? { pending.last?.value ?? keys.last?.value }

    mutating func add(_ time: Int, _ value: [Double]) {
        guard let tolerance else {
            if keys.last?.value != value { keys.append((time, value)) }
            return
        }
        guard let anchor = keys.last else { keys.append((time, value)); return }
        if flat && value == anchor.value {
            pending = [(time, value)]
            return
        }
        if pending.count < Self.window && Self.fits(pending, from: anchor, to: (time, value), tolerance: tolerance) {
            pending.append((time, value))
            flat = false
            return
        }
        if let kept = pending.last { keys.append(kept) }
        let anchorValue = keys.last!.value
        pending = [(time, value)]
        flat = value == anchorValue
    }

    static func fits(_ samples: [(time: Int, value: [Double])], from a: (time: Int, value: [Double]),
                     to b: (time: Int, value: [Double]), tolerance: Double) -> Bool {
        let span = Double(b.time - a.time)
        guard span > 0 else { return false }
        for s in samples {
            let u = Double(s.time - a.time) / span
            for c in s.value.indices {
                let line = a.value[c] + (b.value[c] - a.value[c]) * u
                if !(abs(line - s.value[c]) <= tolerance * max(1, abs(s.value[c]))) { return false }
            }
        }
        return true
    }

    /// The kept samples. A value held before the first or after the last
    /// sample is implied, so repeated end values are dropped.
    var finished: [(time: Int, value: [Double])] {
        guard tolerance != nil else { return keys }
        var out = keys
        if let tail = pending.last { out.append(tail) }
        while out.count > 1 && out[out.count - 1].value == out[out.count - 2].value { out.removeLast() }
        while out.count > 1 && out[0].value == out[1].value { out.removeFirst() }
        return out
    }
}

extension USDText {
    /// A curve as a default value when it has one key, else time samples.
    /// Legacy curves keep the original rule: a lone key only at time 0 is a default.
    mutating func curve(_ declaration: String, _ curve: USDCurve, metadata: String? = nil, format: ([Double]) -> String) {
        var keys = curve.finished.map { ($0.time, format($0.value)) }
        if curve.tolerance != nil && keys.count == 1 { keys[0].0 = 0 }
        samples(declaration, keys, metadata: metadata)
    }
}

enum USDFormat {
    static func float(_ v: [Double]) -> String { USDNumber.text(Float(v[0])) }
    static func float3(_ v: [Double]) -> String { USDNumber.tuple(V3(Float(v[0]), Float(v[1]), Float(v[2]))) }
    static func float2(_ v: [Double]) -> String { "(\(USDNumber.text(Float(v[0]))), \(USDNumber.text(Float(v[1]))))" }
    static func matrix(_ v: [Double]) -> String { USDAffine(values: v).text }
}

extension USDAffine {
    var values: [Double] { [x.x, x.y, x.z, y.x, y.y, y.z, z.x, z.y, z.z, t.x, t.y, t.z] }
    init(values v: [Double]) {
        self.init(x: D3(v[0], v[1], v[2]), y: D3(v[3], v[4], v[5]), z: D3(v[6], v[7], v[8]), t: D3(v[9], v[10], v[11]))
    }
}
