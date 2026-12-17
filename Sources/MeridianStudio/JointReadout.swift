#if os(macOS)
import Foundation
import Meridian

/// What a joint is doing while the scene plays, as the panel words it: where
/// each moving axis stands, the load on it, which stop it rests against, and
/// how close the joint is to breaking.
struct JointReadout: Equatable {
    struct Row: Equatable {
        var axis: String
        var value: String
        var load: String
        /// "at lower stop" or "at upper stop" when a stop is engaged.
        var stop: String?
    }
    var rows: [Row]
    var force, torque: String
    /// Share of the breaking load in use, 0...1 and above, when the joint can break.
    var strain: Double?
    var broken: Bool

    static func value(_ v: Double, angular: Bool) -> String {
        angular ? String(format: "%.1f°", v * 180 / .pi) : String(format: "%.3f m", v)
    }

    static func load(_ v: Double, angular: Bool) -> String {
        let unit = angular ? "N·m" : "N"
        return abs(v) >= 100 ? String(format: "%.0f %@", v, unit) : String(format: "%.3g %@", v, unit)
    }

    /// Locked axes are left out: they do not move, and their drift is in the error.
    init(_ state: JointState) {
        rows = state.axes.filter { $0.motion != .locked }.map { axis in
            let angular = JointAuthoring.isAngular(axis.name)
            return Row(axis: JointAuthoring.axisTitle(axis.name), value: Self.value(axis.value, angular: angular),
                       load: Self.load(axis.load, angular: angular),
                       stop: axis.stop == .free ? nil : "at \(axis.stop.rawValue) stop")
        }
        force = Self.load(state.force, angular: false)
        torque = Self.load(state.torque, angular: true)
        strain = state.strain
        broken = false
    }

    /// A joint that broke while playing has no state; it is shown as broken.
    static let broke = JointReadout(rows: [], force: "", torque: "", strain: nil, broken: true)

    private init(rows: [Row], force: String, torque: String, strain: Double?, broken: Bool) {
        self.rows = rows
        self.force = force
        self.torque = torque
        self.strain = strain
        self.broken = broken
    }

    /// Plain words for the strain, with a warning above 80%.
    var strainText: String? {
        guard let strain else { return nil }
        let percent = Int((strain * 100).rounded())
        return strain >= 0.8 ? "Under \(percent)% of its breaking load: close to breaking" : "Under \(percent)% of its breaking load"
    }
}
#endif
