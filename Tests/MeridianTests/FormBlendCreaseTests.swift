import XCTest
@testable import Meridian

/// A blended union must not crease halfway between its children: where the
/// nearer child changes over, the field keeps one slope, so the surface is
/// smooth there and its normals do not jump. A crease there showed in every
/// fork of a growth as a jagged, stepped patch wherever the sun fell on it.
final class FormBlendCreaseTests: XCTestCase {
    /// Angle in degrees between the field's normals just either side of
    /// the plane halfway between two spheres.
    private func turnAcrossTheMiddle(blend: Float) -> Float {
        let left = FormCapsule(from: V3(-0.25, 0, 0), to: V3(-0.25, 0, 0), radius: 0.2, radius2: 0.2)
        let right = FormCapsule(from: V3(0.25, 0, 0), to: V3(0.25, 0, 0), radius: 0.2, radius2: 0.2)
        let field = FormCombine(.union, [left, right], blend: blend)
        let gap = blend * 0.002
        let a = formGradient(field, V3(-gap, 0.3, 0.05), gap * 0.01), b = formGradient(field, V3(gap, 0.3, 0.05), gap * 0.01)
        return acosf(min(1, dot(a, b))) * 180 / .pi
    }

    func testTwoBlendedShapesMeetWithoutACrease() {
        for blend: Float in [0.05, 0.2, 0.6] {
            XCTAssertLessThan(turnAcrossTheMiddle(blend: blend), 0.5, "blend \(blend)")
        }
        // Many children together still deepen the blend by at most three quarters of it.
        let values = UnsafeMutableBufferPointer<Float>.allocate(capacity: 64)
        defer { values.deallocate() }
        values.initialize(repeating: 0)
        XCTAssertEqual(formBlend(values, count: 2, blend: 1), -0.25, accuracy: 1e-6)
        XCTAssertGreaterThanOrEqual(formBlend(values, count: 64, blend: 1), -0.75)
        XCTAssertLessThan(formBlend(values, count: 3, blend: 1), formBlend(values, count: 2, blend: 1))
    }

    /// Across the middle of every fork's fillet, where the branch and its
    /// parent are equally near, the wood's normal turns smoothly.
    func testTheWoodHasNoCreaseHalfwayAcrossAFork() throws {
        let json = #"{"seed":5,"trunk":{"length":3,"radius":0.2,"taper":0.5,"randomness":0.05},"levels":[{"count":4,"start":0.45,"length":0.55,"angle":0.9,"randomness":0.1}]}"#
        let branches = try JSONDecoder().decode(GrowthRecipe.self, from: Data(json.utf8)).skeleton()
        let root = try XCTUnwrap(GrowthWood.field(branches, floor: 0.005, junction: 0.6) as? FormCombine)
        let trunk = root.children[0], forks = branches.filter { $0.parent == 0 }
        XCTAssertEqual(root.children.count - 1, forks.count)
        var worst: Float = 0, ties = 0
        for (fork, child) in zip(forks, root.children.dropFirst()) {
            let r = fork.radii[0], step = r / 5, reach = 0.2 + 2 * r, span = Int(reach / step)
            for i in -span...span { for j in -span...span { for k in -span...span {
                let p = fork.points[0] + V3(Float(i), Float(j), Float(k)) * step
                guard abs(root.distance(p)) < step else { continue }
                let gap = { (q: V3) in trunk.distance(q) - child.distance(q) }
                guard abs(gap(p)) < step else { continue }
                let across = normalized(formGradient(trunk, p, 1e-4) - formGradient(child, p, 1e-4))
                var low: Float = -2 * step, high: Float = 2 * step
                guard gap(p + across * low) < 0, gap(p + across * high) > 0 else { continue }
                for _ in 0..<40 {
                    let mid = (low + high) / 2
                    if gap(p + across * mid) < 0 { low = mid } else { high = mid }
                }
                let tie = p + across * low, e: Float = 2e-4
                let a = formGradient(root, tie - across * e, e / 10), b = formGradient(root, tie + across * e, e / 10)
                worst = max(worst, acosf(min(1, dot(a, b))) * 180 / .pi)
                ties += 1
            } } }
        }
        print("fork middles \(ties), worst turn of the normal across one \(worst) degrees")
        XCTAssertGreaterThan(ties, 100)
        XCTAssertLessThan(worst, 5)
    }
}
