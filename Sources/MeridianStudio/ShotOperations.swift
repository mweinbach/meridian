#if os(macOS)
import CoreGraphics
import Foundation
import Meridian

/// Edits of a sequence's shot list. Shots stay ordered and never overlap; a
/// shot's camera, look and visibility travel with it. Animation is untouched:
/// it stays on its ticks, so retiming or reordering shots recuts the
/// sequence rather than moving what happens in it.
enum ShotOperations {
    static func uniqueName(_ base: String, in shots: [Shot]) -> String {
        let names = Set(shots.map(\.name))
        var n = shots.count + 1
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// A shot from `tick` to the next shot or the end, or the whole sequence when it has none.
    static func adding(at tick: Int, camera: String?, to sequence: Cutscene) throws -> (Cutscene, String) {
        var next = sequence
        var shots = sequence.shots ?? []
        if shots.contains(where: { $0.range.contains(tick) }) { throw StudioError.message("A shot already covers tick \(tick). Split it instead.") }
        let start = shots.isEmpty ? 0 : max(0, min(tick, sequence.duration - 1))
        let end = shots.first { $0.start > start }?.start ?? sequence.duration
        let name = uniqueName("Shot", in: shots)
        shots.append(Shot(name: name, start: start, end: end, camera: camera))
        shots.sort { $0.start < $1.start }
        next.shots = shots
        return (next, name)
    }

    /// Two shots from one at `tick`; the second copies the first's camera and look.
    static func splitting(at tick: Int, in sequence: Cutscene) throws -> (Cutscene, String) {
        var shots = sequence.shots ?? []
        guard let i = shots.firstIndex(where: { $0.start < tick && tick < $0.end }) else {
            throw StudioError.message("Put the playhead inside a shot, away from its edges, to split it.")
        }
        var second = shots[i]
        second.name = uniqueName(shots[i].name.replacingOccurrences(of: #" \d+$"#, with: "", options: .regularExpression), in: shots)
        second.start = tick
        shots[i].end = tick
        shots.insert(second, at: i + 1)
        var next = sequence
        next.shots = shots
        return (next, second.name)
    }

    static func renaming(_ name: String, to proposed: String, in sequence: Cutscene) throws -> Cutscene {
        let new = proposed.trimmingCharacters(in: .whitespaces)
        guard !new.isEmpty, new.count <= 160 else { throw StudioError.message("Shot names are 1–160 characters.") }
        var shots = sequence.shots ?? []
        guard let i = shots.firstIndex(where: { $0.name == name }) else { throw StudioError.message("No shot \(name).") }
        if new != name, shots.contains(where: { $0.name == new }) { throw StudioError.message("There is already a shot named \(new).") }
        shots[i].name = new
        var next = sequence
        next.shots = shots
        return next
    }

    /// Swap a shot with its neighbour, keeping both lengths and the gap between them.
    static func moving(_ name: String, by offset: Int, in sequence: Cutscene) throws -> Cutscene {
        var shots = sequence.shots ?? []
        guard let i = shots.firstIndex(where: { $0.name == name }) else { throw StudioError.message("No shot \(name).") }
        let j = i + (offset < 0 ? -1 : 1)
        guard shots.indices.contains(j) else { return sequence }
        let (a, b) = (min(i, j), max(i, j))
        var first = shots[b], second = shots[a]
        let gap = shots[b].start - shots[a].end, origin = shots[a].start
        first.start = origin; first.end = origin + shots[b].duration
        second.start = first.end + gap; second.end = second.start + shots[a].duration
        shots[a] = first
        shots[b] = second
        var next = sequence
        next.shots = shots
        return next
    }

    /// Which shot edges sit at a tick: the end of one and the start of the next when they touch.
    enum Edge: Equatable { case start(Int), end(Int), cut(Int) }

    /// Move an edge, keeping at least one frame in every shot and never crossing a neighbour.
    /// A cut between touching shots moves both sides.
    static func moving(_ edge: Edge, to tick: Int, in sequence: Cutscene, minimum: Int = 1, rate: FrameRate? = nil) -> Cutscene {
        var shots = sequence.shots ?? []
        guard !shots.isEmpty else { return sequence }
        func following(_ t: Int) -> Int { rate?.grid.shifted(t, by: 1) ?? (t + minimum) }
        func previous(_ t: Int) -> Int { rate?.grid.shifted(t, by: -1) ?? (t - minimum) }
        switch edge {
        case .start(let i):
            let low = i > 0 ? shots[i - 1].end : 0
            shots[i].start = max(low, min(previous(shots[i].end), tick))
        case .end(let i):
            let high = i + 1 < shots.count ? shots[i + 1].start : sequence.duration
            shots[i].end = min(high, max(following(shots[i].start), tick))
        case .cut(let i):
            guard i + 1 < shots.count else { return sequence }
            let t = max(following(shots[i].start), min(previous(shots[i + 1].end), tick))
            shots[i].end = t
            shots[i + 1].start = t
        }
        var next = sequence
        next.shots = shots
        return next
    }

    static func removing(_ name: String, from sequence: Cutscene) -> Cutscene {
        var next = sequence
        next.shots = sequence.shots?.filter { $0.name != name }
        if next.shots?.isEmpty == true { next.shots = nil }
        return next
    }

    /// Ticks a dragged shot edge snaps to: shot edges and every key in the sequence.
    static func snapTicks(_ sequence: Cutscene) -> [Double] {
        var ticks = [0.0, Double(sequence.duration)]
        ticks += (sequence.shots ?? []).flatMap { [Double($0.start), Double($0.end)] }
        ticks += sequence.cameras.map { Double($0.tick) }
        ticks += (sequence.actors ?? [:]).values.flatMap { $0.map { Double($0.tick) } }
        ticks += (sequence.tracks ?? []).flatMap { $0.channels.flatMap { $0.keys.map(\.tick) } }
        return Array(Set(ticks)).sorted()
    }

    /// A dragged tick snapped to the nearest key within `radius` ticks, else to the frame grid.
    static func snap(_ tick: Double, to targets: [Double], radius: Double, rate: FrameRate) -> Int {
        if let near = targets.min(by: { abs($0 - tick) < abs($1 - tick) }), abs(near - tick) <= radius { return Int(near.rounded()) }
        return Int(rate.snap(tick))
    }
}

/// The shot lane drawn above the timeline's tracks: one block per shot and its edges.
struct ShotLaneLayout {
    static let height = 24.0
    let shots: [Shot]
    let axis: TimeAxis

    func rect(_ i: Int) -> CGRect {
        let x0 = axis.x(Double(shots[i].start)), x1 = axis.x(Double(shots[i].end))
        return CGRect(x: x0, y: 2, width: max(1, x1 - x0), height: Self.height - 4)
    }

    enum Hit: Equatable { case shot(Int), edge(ShotOperations.Edge) }

    /// Edges win within a few points; a cut between touching shots is one edge.
    func hit(_ p: CGPoint, slop: Double = 4) -> Hit? {
        guard p.y >= 0, p.y <= Self.height else { return nil }
        var best: (ShotOperations.Edge, Double)?
        for i in shots.indices {
            let r = rect(i)
            let touching = i + 1 < shots.count && shots[i].end == shots[i + 1].start
            for (edge, x) in [(ShotOperations.Edge.start(i), r.minX), (touching ? .cut(i) : .end(i), r.maxX)] {
                if case .start(let s) = edge, s > 0, shots[s - 1].end == shots[s].start { continue }
                let d = abs(Double(p.x - x))
                if d <= slop && d < (best?.1 ?? .infinity) { best = (edge, d) }
            }
        }
        if let best { return .edge(best.0) }
        return shots.indices.first { rect($0).minX <= p.x && p.x < rect($0).maxX }.map(Hit.shot)
    }
}
#endif
