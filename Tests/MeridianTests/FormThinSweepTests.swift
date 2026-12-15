import XCTest
@testable import Meridian

/// The thin features again at many places on the grid and many tilts. Where a form falls on the
/// cells is an accident of its size and of whatever else is in the recipe, so every place must do.
final class FormThinSweepTests: XCTestCase {
    /// The angles swept: square to the grid, nearly so, the tilt the other tests use, halfway between two axes,
    /// halfway between three, and one steep on every axis.
    static let poses: [(name: String, turn: String)] = [
        ("straight", ""), ("slight", #""yaw":0.05,"pitch":0.03,"roll":0.02"#), ("tilted", FormThinCase.tilt),
        ("half", #""yaw":0.785398"#), ("diagonal", #""yaw":0.785398,"pitch":0.615480"#), ("steep", #""yaw":1.1,"pitch":-0.4,"roll":0.9"#),
    ]

    struct Row {
        var item: FormThinCase, ratio: Float, shift: V3, outcome: FormThinCase.Outcome
        var unstitched: Bool { outcome.build?.unstitched ?? false }
    }

    /// Build every case at every shift, sharing the cores out between builds.
    static func sweep(_ cases: [(item: FormThinCase, ratio: Float)], shifts: [V3]) -> [Row] {
        let jobs = cases.flatMap { one in shifts.map { (one, $0) } }
        return formParallelMap(jobs.count, threads: ProcessInfo.processInfo.activeProcessorCount) { i in
            let ((item, ratio), shift) = jobs[i]
            var outcome = item.measure(threads: 1, shift: shift)
            // Only the figures are read; thousands of meshes would fill the memory.
            outcome.build?.parts = []
            return Row(item: item, ratio: ratio, shift: shift, outcome: outcome)
        }
    }

    private static func list(_ name: String, _ standard: [Float]) -> [Float] {
        ProcessInfo.processInfo.environment[name].map { $0.split(separator: ",").compactMap { Float($0) } } ?? standard
    }

    /// The furthest any point of a mesh may lie from the true surface: a twentieth of a cell, and a little for rounding.
    static let tolerance: Float = FormBlockMesher.settled + 0.005

    private func check(_ rows: [Row], file: StaticString = #filePath, line: UInt = #line) {
        for row in rows {
            let name = "\(row.item.name), \(row.ratio) of a cell, grid moved \(row.shift)", o = row.outcome
            XCTAssertNil(o.failure, name, file: file, line: line)
            XCTAssertFalse(row.unstitched, "\(name): the sizes did not stitch", file: file, line: line)
            XCTAssertEqual(o.boundary + o.nonManifold, 0, "\(name): not closed and manifold", file: file, line: line)
            XCTAssertEqual(o.shells, row.item.shells, "\(name): pieces", file: file, line: line)
            XCTAssertEqual(o.euler, row.item.euler, "\(name): holes", file: file, line: line)
            XCTAssertEqual(o.build?.thin?.lostPlaces, 0, "\(name): reports a loss", file: file, line: line)
            XCTAssertLessThanOrEqual(o.offSurface, Self.tolerance, "\(name): off the surface", file: file, line: line)
        }
    }

    /// Placements that once went wrong, each in its own way.
    func testPlacementsThatOnceWentWrong() {
        let sixth: Float = 1.0 / 6
        let places: [(name: String, ratio: Float, shift: V3)] = [
            // Two strips of surface ran between one pair of vertices beside a finer block, so the sizes would not stitch.
            ("gap tilted", 0.5, V3(4, 0, 0) * sixth), ("gap tilted", 0.5, V3(5, 0, 0) * sixth), ("gap diagonal", 0.5, V3(4, 2, 0) * sixth),
            ("slot diagonal", 0.5, V3(4, 2, 0) * sixth), ("gap steep", 0.5, V3(2, 0, 2) * sixth),
            // A coarse cell at the rim of the gap bridged it, and nothing was reported.
            ("gap steep", 0.5, V3(1, 2, 1) * sixth), ("gap tilted", 0.5, V3(5, 4, 1) * sixth),
            // Every lattice point in the feature lay on its middle, where the slope cancels, so it was not found.
            ("slot half", 1, V3(1, 0, 0) * sixth), ("gap half", 0.5, V3(1, 1, 0) * sixth), ("plate diagonal", 0.5, V3(1, 0, 0) * sixth),
            ("rod diagonal", 1, V3(5, 5, 4) * sixth), ("rod diagonal", 0.5, V3(0, 2, 1) * sixth),
            // A vertex stood half a cell or more from the form.
            ("slot tilted", 1, .zero), ("gap tilted", 1, .zero), ("rod steep", 2, V3(5, 5, 0) * sixth), ("gap slight", 2, V3(3, 0, 1) * sixth),
            ("bowl straight", 2, V3(4, 0, 3) * sixth),
        ]
        let rows = formParallelMap(places.count, threads: 8) { i -> Row in
            let place = places[i], item = FormThinCase.all(place.ratio * FormThinCase.cell, poses: Self.poses).first { $0.name == place.name }!
            return Row(item: item, ratio: place.ratio, shift: place.shift, outcome: item.measure(threads: 1, shift: place.shift))
        }
        check(rows)
    }

    /// Two places found at random, where the form is closed the wrong way unless the middle of an ambiguous face is asked.
    func testASharpCornerSplitsOffNoCrumb() {
        let places: [(kind: String, ratio: Float, turn: String, shift: V3)] = [
            ("slot", 1.005034, #""yaw":1.1384759,"pitch":-0.97033864,"roll":1.1984277"#, V3(0.27838743, 0.37775755, 0.25878304)),
            ("gap", 0.8523651, #""yaw":2.0002427,"pitch":-1.4712696,"roll":-1.4479516"#, V3(0.4624359, 0.5644763, 0.69173926)),
            ("slot", 1.7651942, #""yaw":1.9466584,"pitch":1.2236643,"roll":0.13406289"#, V3(0.30831075, 0.99269646, 0.81178355)),
        ]
        check(places.map { place in
            let item = FormThinCase.all(place.ratio * FormThinCase.cell, poses: [("random", place.turn)]).first { $0.name.hasPrefix(place.kind) }!
            return Row(item: item, ratio: place.ratio, shift: place.shift, outcome: item.measure(shift: place.shift))
        })
    }

    /// A short sweep: every case one cell thick, at four places on the grid and four angles.
    func testOneCellFeaturesStitchWhereverTheyFall() {
        let shifts = [V3(1, 3, 5), V3(4, 2, 0), V3(2, 5, 3), V3(5, 0, 2)].map { $0 / 6 }
        let cases = FormThinCase.all(FormThinCase.cell, poses: Array(Self.poses[1..<5])).map { (item: $0, ratio: Float(1)) }
        check(Self.sweep(cases, shifts: shifts))
    }

    /// Features far under the limit come out in pieces, but the pieces are closed and the loss is always listed.
    func testFeaturesUnderTheLimitAreListedWhereverTheyFall() {
        let cases = FormThinCase.all(0.04 * FormThinCase.cell, poses: [Self.poses[2]]).filter { !$0.name.hasPrefix("bowl") }.map { (item: $0, ratio: Float(0.04)) }
        for row in Self.sweep(cases, shifts: [V3(1, 3, 5) / 6, V3(4, 2, 0) / 6]) {
            XCTAssertNil(row.outcome.failure, row.item.name)
            XCTAssertFalse(row.unstitched, row.item.name)
            XCTAssertEqual(row.outcome.boundary + row.outcome.nonManifold, 0, row.item.name)
            XCTAssertGreaterThan(row.outcome.build?.thin?.lostPlaces ?? 0, 0, row.item.name)
        }
    }

    /// The long sweep: every case, thickness and pose at sixths of a cell on each axis. Run with
    /// MERIDIAN_THIN_SWEEP=1, in a release build; it prints a table and the placements that came out wrong.
    /// MERIDIAN_THIN_RATIOS and MERIDIAN_THIN_STEPS cut it down.
    func testEveryPlacementStitches() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_THIN_SWEEP"] == "1", "Set MERIDIAN_THIN_SWEEP=1")
        let steps = Int(Self.list("MERIDIAN_THIN_STEPS", [6])[0])
        let shifts = (0..<steps * steps * steps).map { V3(Float($0 % steps), Float($0 / steps % steps), Float($0 / (steps * steps))) / Float(steps) }
        print("case | t/cell | placements | fell back | not closed | wrong pieces | lost | furthest off, cells | volume | area")
        for ratio in Self.list("MERIDIAN_THIN_RATIOS", [2, 1, 0.5, 0.25]) {
            for item in FormThinCase.all(ratio * FormThinCase.cell, poses: Self.poses) {
                let rows = Self.sweep([(item, ratio)], shifts: shifts)
                let open = rows.filter { $0.outcome.failure != nil || $0.outcome.boundary + $0.outcome.nonManifold > 0 }
                let pieces = rows.filter { $0.outcome.shells != item.shells || $0.outcome.euler != item.euler }
                let lost = rows.filter { ($0.outcome.build?.thin?.lostPlaces ?? 0) > 0 }
                let off = rows.max { $0.outcome.offSurface < $1.outcome.offSurface }!
                let volume = rows.map { Swift.abs($0.outcome.volume / item.volume - 1) }.max()!, area = rows.map { Swift.abs($0.outcome.area / item.area - 1) }.max()!
                print(String(format: "%@ | %.2f | %d | %d | %d | %d | %d | %.3f | %.4f | %.4f", item.name, ratio, rows.count, rows.filter(\.unstitched).count,
                             open.count, pieces.count, lost.count, off.outcome.offSurface, volume, area))
                for row in rows.filter({ $0.unstitched || $0.outcome.failure != nil }).prefix(3) + pieces.filter({ !$0.unstitched }).prefix(2) {
                    print("    \(row.unstitched ? "fell back" : "wrong") at \(row.shift): \(row.outcome.failure ?? "\(row.outcome.shells) shells, euler \(row.outcome.euler)")")
                }
                if off.outcome.offSurface > 0.05 { print("    furthest at \(off.shift)") }
                fflush(stdout)
                XCTAssertTrue(open.isEmpty && pieces.isEmpty && lost.isEmpty && !rows.contains(where: \.unstitched), "\(item.name) at \(ratio)")
                XCTAssertLessThanOrEqual(off.outcome.offSurface, Self.tolerance, "\(item.name) at \(ratio)")
            }
        }
    }
}
