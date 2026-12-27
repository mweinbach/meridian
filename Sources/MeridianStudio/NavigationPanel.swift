#if os(macOS)
import Meridian
import SwiftUI

extension Editor {
    func pickDestination(at uv: V2, aspect: Float) {
        guard pickingDestination, !playing, entity != nil else { return }
        let eye = game.camera.rayOrigin(through: uv, aspect: aspect)
        let direction = D3(game.camera.ray(through: uv, aspect: aspect))
        let collider = game.castSegment(from: eye, to: eye + direction * 512)
        var hit = collider?.point
        if let point = game.terrainPoint(uv: uv, aspect: aspect) {
            let delta = point - eye
            if (delta * delta).sum().squareRoot() < (collider?.distance ?? 512) { hit = point }
        }
        pickingDestination = false
        guard let hit else { message = "Choose terrain or a solid floor within 512 metres."; return }
        destination = hit
    }

    func planRoute(to target: D3, speed: Double, offset: Float, walk: String?, idle: String?) {
        guard let id = entity?.id else { return }
        edit { game in
            do { try game.navigate(id, to: target, speed: speed, yawOffset: offset, walkClip: walk, idleClip: idle) }
            catch NavigationError.noSupport { throw StudioError.message("Place the actor’s feet and destination on supported ground.") }
            catch NavigationError.unreachable { throw StudioError.message("No walkable route connects those points.") }
            catch NavigationError.searchLimit { throw StudioError.message("The route exceeded its search budget. Choose a closer waypoint.") }
            catch NavigationError.invalidQuery { throw StudioError.message("Choose a destination within 512 metres.") }
        }
    }
}

struct NavigationPanel: View {
    @ObservedObject var editor: Editor
    let actor: Entity
    @State private var speed: Double
    @State private var yaw: Float
    @State private var walk: String?
    @State private var idle: String?
    @State private var plan: AgentPlan

    init(editor: Editor, actor: Entity) {
        self.editor = editor
        self.actor = actor
        let route = editor.game.routes[actor.id]
        _speed = State(initialValue: route?.speed ?? 2.2)
        _yaw = State(initialValue: route?.yawOffset ?? 0)
        _walk = State(initialValue: route?.walkClip)
        _idle = State(initialValue: route?.idleClip)
        _plan = State(initialValue: route?.agent?.plan ?? AgentPlan())
    }

    var body: some View {
        let route = editor.game.routes[actor.id]
        let goal = editor.destination ?? route?.path.points.last ?? actor.position
        let clips = editor.game.model(actor.retarget?.source ?? actor.mesh)?.animations ?? []
        GroupPanel("Navigation", "point.topleft.down.to.point.bottomright.curvepath", expanded: route != nil) {
            Text("The actor’s origin should be at its feet.").foregroundStyle(Ink.muted).font(.system(size: 11))
            Button(editor.pickingDestination ? "Cancel pick" : "Pick a destination in the viewport") {
                editor.focusViewport()
                editor.pickingDestination.toggle()
            }
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    NumberField(value: goal[i], axis: i) { v in
                        var next = editor.destination ?? goal
                        next[i] = v
                        editor.destination = next
                    }
                }
            }
            number("Speed · m/s", speed) { speed = min(12, max(0.05, $0)) }
            number("Facing offset · °", Double(yaw) * 180 / .pi) { yaw = Float($0 * .pi / 180) }
            if !clips.isEmpty {
                choice("Walk", value: walk, options: clips) { walk = $0 }
                choice("Idle", value: idle, options: clips) { idle = $0 }
            }
            HStack {
                Button(route?.agent != nil ? "Use single route" : (route == nil ? "Plan route" : "Replan")) {
                    editor.focusViewport()
                    editor.pickingDestination = false
                    let target = editor.destination ?? goal
                    editor.planRoute(to: target, speed: speed, offset: yaw, walk: walk, idle: idle)
                }.disabled(editor.destination == nil && (route == nil || route?.agent != nil))
                if let route {
                    Text(String(format: "%.1f m", route.path.distance)).foregroundStyle(Ink.muted).monospacedDigit()
                    Spacer()
                    GlyphButton("trash", "Clear route") {
                        editor.edit { $0.stopNavigation(actor.id) }
                        editor.destination = nil
                    }
                }
            }
        }.controlSize(.small)
        AgentPanel(editor: editor, actor: actor, plan: $plan, speed: speed, yaw: yaw, walk: walk, idle: idle)
            .onChange(of: route?.agent?.plan) {
                plan = route?.agent?.plan ?? AgentPlan()
            }
    }
}
#endif
