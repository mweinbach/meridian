#if os(macOS)
import Meridian
import SwiftUI

/// One of a joint's six axes: locked, limited or free, its range, and the
/// friction, motor and spring it carries. Angles are shown in degrees.
struct JointAxisFields: View {
    @ObservedObject var editor: Editor
    let joint: String
    let axis: String
    let entry: Joint.Axis

    private var angular: Bool { JointAuthoring.isAngular(axis) }
    private var unit: String { angular ? "°" : "m" }
    private var force: String { angular ? "N·m" : "N" }

    private func change(_ update: @escaping (inout Joint.Axis) -> Void) {
        editor.changeBodyJoint(joint) { joint in
            guard var next = joint[axis: axis] else { return }
            update(&next)
            joint[axis: axis] = next
        }
    }

    private func shown(_ v: Double) -> Double { JointAuthoring.shown(v, angular: angular) }
    private func stored(_ v: Double) -> Double { JointAuthoring.stored(v, angular: angular) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(JointAuthoring.axisTitle(axis)).foregroundStyle(Ink.muted)
                Spacer()
                Picker(JointAuthoring.axisTitle(axis), selection: Binding(get: { entry.motion }, set: { motion in
                    change { $0 = JointAuthoring.setting($0, to: motion, angular: angular) }
                })) {
                    Text("Locked").tag(Joint.Motion.locked)
                    Text("Limited").tag(Joint.Motion.limited)
                    Text("Free").tag(Joint.Motion.free)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 150)
            }
            if let limit = entry.limit {
                number("From · \(unit)", shown(limit.lower)) { v in change { $0.limit?.lower = stored(v) } }
                number("To · \(unit)", shown(limit.upper)) { v in change { $0.limit?.upper = stored(v) } }
            }
            if entry.motion != .locked { carried }
        }.padding(.leading, 6)
    }

    @ViewBuilder private var carried: some View {
        if entry.motor == nil {
            number("Friction · \(force)", entry.friction ?? 0) { v in change { $0.friction = v <= 0 ? nil : v } }
                .help("The most force that resists motion on this axis.")
        }
        Toggle("Motor", isOn: Binding(get: { entry.motor != nil }, set: { on in
            change {
                $0.motor = on ? Joint.Motor(velocity: 0, maxForce: angular ? 10 : 100) : nil
                if on { $0.friction = nil }
            }
        })).help("Drives the axis at a speed, pushing with no more than its strength.")
        if let motor = entry.motor {
            number("Speed · \(unit)/s", shown(motor.velocity)) { v in change { $0.motor?.velocity = stored(v) } }
            number("Strength · \(force)", motor.maxForce) { v in change { $0.motor?.maxForce = max(0, v) } }
        }
        Toggle("Spring", isOn: Binding(get: { entry.spring != nil }, set: { on in
            change { $0.spring = on ? Joint.Spring(frequency: 2, dampingRatio: 0.7) : nil }
        })).help("Pulls the axis back towards a rest value.")
        if let spring = entry.spring {
            number("Rest at · \(unit)", shown(spring.target)) { v in change { $0.spring?.target = stored(v) } }
            if spring.frequency != nil {
                number("Stiffness · Hz", spring.frequency ?? 2) { v in change { $0.spring?.frequency = v } }
                    .help("How fast it springs back, relative to the mass it moves.")
                number("Damping ratio", spring.dampingRatio ?? 1) { v in change { $0.spring?.dampingRatio = v } }
                    .help("One settles without overshoot; less rings.")
            } else {
                number("Stiffness · \(force)/\(angular ? "rad" : "m")", spring.stiffness ?? 0) { v in change { $0.spring?.stiffness = v } }
                number("Damping", spring.damping ?? 0) { v in change { $0.spring?.damping = v } }
            }
        }
    }
}
#endif
