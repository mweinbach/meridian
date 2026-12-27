#if os(macOS)
import Foundation
import Meridian
import SwiftUI

/// Stage the plan until Apply. Playback updates only telemetry, never the draft.
struct AgentPanel: View {
    @ObservedObject var editor: Editor
    let actor: Entity
    @Binding var plan: AgentPlan
    let speed: Double
    let yaw: Float
    let walk, idle: String?

    var body: some View {
        let route = editor.game.routes[actor.id]
        let goal = editor.destination ?? actor.position
        GroupPanel("Behavior", "figure.walk.motion", expanded: route?.agent != nil) {
            if let route, let state = route.agent {
                telemetry(state, route: route)
                Toggle("Show sight and path during play", isOn: $editor.agentGuides)
                Divider()
            }
            Text("Pick a destination in Navigation. Add stops in walking order, or leave the list empty to stand watch.")
                .foregroundStyle(Ink.muted).font(.system(size: 11))
            HStack {
                Button("Add patrol stop") { plan.patrol.append(goal) }
                    .disabled(plan.patrol.count >= 64)
                Button("Look here") { plan.lookAt = goal }
                if plan.lookAt != nil { Button("Clear gaze") { plan.lookAt = nil } }
            }
            stops(goal)
            number("Wait · s", Double(plan.waitTicks) / 60) { plan.waitTicks = ticks($0) }
            perception
            Toggle("Use built-in traveler", isOn: $plan.traveler)
            Text(plan.traveler ? "The traveler replaces the root mesh and uses its own gait."
                               : "Speed, facing and clips come from Navigation.")
                .foregroundStyle(Ink.muted).font(.system(size: 11))
            HStack {
                Button(route?.agent == nil ? "Start behavior" : "Apply & restart") {
                    editor.pickingDestination = false
                    editor.edit("Set actor behavior") { game in
                        try game.setAgent(plan, on: actor.id, speed: speed, yawOffset: yaw,
                                          walkClip: plan.traveler ? nil : walk, idleClip: plan.traveler ? nil : idle)
                    }
                }
                if route?.agent != nil {
                    Button("Stop") { editor.edit("Stop behavior") { $0.stopNavigation(actor.id) } }
                }
            }
            Button("Signal within 12 m of destination") {
                editor.edit("Signal crowd") { _ = try $0.signalAgents(at: goal, radius: 12) }
            }.disabled(editor.destination == nil)
        }.controlSize(.small)
    }

    private func ticks(_ seconds: Double) -> Int { Int((min(600, max(0, seconds)) * 60).rounded()) }

    @ViewBuilder private func stops(_ goal: D3) -> some View {
        ForEach(plan.patrol.indices, id: \.self) { i in
            let p = plan.patrol[i]
            HStack {
                Text(String(format: "%ld   %.2f, %.2f, %.2f", i + 1, p.x, p.y, p.z)).monospacedDigit()
                Spacer()
                GlyphButton("scope", "Select stop") { editor.destination = p }
                GlyphButton("arrow.triangle.2.circlepath", "Replace with picked destination") {
                    plan.patrol[i] = goal
                }
                GlyphButton("trash", "Remove stop") { plan.patrol.remove(at: i) }
            }
        }
    }

    private var perception: some View {
        VStack {
            choice("On sight", value: plan.reaction.rawValue, options: AgentPlan.Reaction.allCases.map(\.rawValue),
                   optional: false) { value in
                if let value, let reaction = AgentPlan.Reaction(rawValue: value) { plan.reaction = reaction }
            }
            if plan.reaction != .ignore {
                choice("Target", value: plan.target, options: editor.game.entities.keys.filter { $0 != actor.id }.sorted(),
                       fallback: "Player") { plan.target = $0 }
                number("Sight · m", plan.sightRange) { plan.sightRange = min(100, max(0.1, $0)) }
                number("Cone · °", plan.fieldOfView) { plan.fieldOfView = min(360, max(1, $0)) }
                if plan.reaction == .follow {
                    number("Gap · m", plan.followDistance) { plan.followDistance = min(50, max(0.7, $0)) }
                }
            }
            number("Memory · s", Double(plan.memoryTicks) / 60) { plan.memoryTicks = ticks($0) }
        }
    }

    private func telemetry(_ state: AgentState, route: ActorRoute) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(state.action.rawValue.capitalized)
                Spacer()
                Text(state.yielding ? "Yielding" : route.status.rawValue.capitalized)
            }
            if route.status == .blocked {
                Text("\(state.blockage?.rawValue ?? "Blocked") · retry in \(state.retryTicks) ticks").foregroundStyle(.orange)
            }
            Text(state.visible ? "Target visible" : (state.lastKnown == nil ? "No target" : "Memory · \(state.memoryRemaining) ticks"))
            Text("Path nodes expanded · \(route.path.expanded)")
        }.monospacedDigit()
    }
}
#endif
