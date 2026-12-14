#if os(macOS)
import AppKit
import Meridian

/// Viewport wireframe of the collision shapes of the selected bodies, and of
/// the bodies of a selected ragdoll. It reads where each body is this frame,
/// so it follows the simulation while playing.
@MainActor enum ColliderOverlay {
    /// Edges projected per frame across every body, and per body.
    static let frameBudget = 12_000, bodyBudget = 4_096
    /// Tints by convex part, so the pieces of a decomposition read apart.
    static let tints: [NSColor] = [.systemOrange, .systemTeal, .systemPink, .systemYellow, .systemPurple,
                                   .systemGreen, .systemBlue, .systemRed]

    /// Bodies to outline: the selection, with each selected actor's ragdoll.
    static func bodies(_ editor: Editor) -> [String] {
        var ids = [String]()
        for id in editor.selectedIDs {
            ids.append(id)
            if let ragdoll = editor.game.ragdolls[id] { ids += ragdoll.bones.map(\.body) }
        }
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    /// Screen segments by tint. Bodies without a collider are skipped, and
    /// drawing stops at the frame budget.
    static func lines(_ editor: Editor, view: ViewRays) -> [Int: [(CGPoint, CGPoint)]] {
        var result = [Int: [(CGPoint, CGPoint)]](), spent = 0
        let memory = editor.physicsTools.memory
        for id in bodies(editor) {
            guard spent < frameBudget, let world = editor.game.worldEntity(id),
                  let wire = memory.wires.wire(for: world, in: editor.game, budget: bodyBudget) else { continue }
            let turn = world.rotation, origin = world.position
            for edge in wire.edges.prefix(frameBudget - spent) {
                spent += 1
                guard let p = view.project(origin + turn.rotate(edge.a)), let q = view.project(origin + turn.rotate(edge.b))
                else { continue }
                result[edge.piece % tints.count, default: []].append((CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)),
                                                                      CGPoint(x: CGFloat(q.x), y: CGFloat(q.y))))
            }
        }
        return result
    }

    static func draw(_ editor: Editor, view: ViewRays) {
        editor.physicsTools.memory.observe(editor.game, playing: editor.playing)
        guard editor.physicsTools.showColliders else { return }
        for (tint, segments) in lines(editor, view: view) {
            let path = NSBezierPath()
            for (a, b) in segments { path.move(to: a); path.line(to: b) }
            path.lineWidth = 1
            tints[tint].withAlphaComponent(0.9).setStroke()
            path.stroke()
        }
    }
}
#endif
