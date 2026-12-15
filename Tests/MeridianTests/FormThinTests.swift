import XCTest
@testable import Meridian

/// Features thinner than the mesher's cell: what comes out, and that it is right.
final class FormThinTests: XCTestCase {
    static let ratios: [Float] = ProcessInfo.processInfo.environment["MERIDIAN_THIN_RATIOS"].map { $0.split(separator: ",").compactMap { Float($0) } } ?? [2, 1, 0.5, 0.25]

    /// Prints the table of what each thin case comes out as. Run with
    /// MERIDIAN_THIN_TABLE=1 to see it, or MERIDIAN_THIN_TABLE=old for the
    /// mesh without thin handling.
    func testPrintTheMeasurementTable() throws {
        guard let mode = ProcessInfo.processInfo.environment["MERIDIAN_THIN_TABLE"] else { throw XCTSkip("set MERIDIAN_THIN_TABLE to print") }
        let extra = mode == "old" ? #","thin":false"# : ""
        print("case | t/cell | triangles | shells (want) | euler (want) | open edges | non-manifold | volume | area | off surface, cells | right")
        for ratio in Self.ratios {
            for item in FormThinCase.all(ratio * FormThinCase.cell) {
                let o = item.measure(extra)
                if let failure = o.failure { print("\(item.name) | \(ratio) | refused: \(failure)"); continue }
                print(String(format: "%@ | %.2f | %d | %d (%d) | %d (%d) | %d | %d | %.3f | %.3f | %.3f | %@", item.name, ratio, o.triangles,
                             o.shells, item.shells, o.euler, item.euler, o.boundary, o.nonManifold, o.volume / item.volume, o.area / item.area,
                             o.offSurface, o.isRight(item, tolerance: item.tolerance) ? "yes" : "NO"))
            }
        }
    }

    /// Every case at a thickness: closed, manifold, the right pieces and holes, and the right size.
    private func check(_ ratio: Float, skipping skipped: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        for item in FormThinCase.all(ratio * FormThinCase.cell) where skipped.map({ !item.name.hasPrefix($0) }) ?? true {
            let o = item.measure()
            XCTAssertNil(o.failure, item.name, file: file, line: line)
            XCTAssertEqual(o.boundary, 0, "\(item.name) is open", file: file, line: line)
            XCTAssertEqual(o.nonManifold, 0, "\(item.name) is not manifold", file: file, line: line)
            XCTAssertEqual(o.shells, item.shells, "\(item.name) pieces", file: file, line: line)
            XCTAssertEqual(o.euler, item.euler, "\(item.name) holes", file: file, line: line)
            XCTAssertEqual(o.volume / item.volume, 1, accuracy: item.tolerance, "\(item.name) volume", file: file, line: line)
            XCTAssertEqual(o.area / item.area, 1, accuracy: item.tolerance, "\(item.name) area", file: file, line: line)
            XCTAssertEqual(o.build?.thin?.lostPlaces, 0, "\(item.name) reports a loss", file: file, line: line)
            XCTAssertGreaterThan(o.build?.thin?.levels ?? 0, 0, "\(item.name) was not cut finer", file: file, line: line)
            let thickness = ratio * FormThinCase.cell
            // The thinnest place found is the feature's own thickness, or a little more where it was measured on a slant.
            let thinnest = o.build?.thin?.thinnest ?? 0
            XCTAssertGreaterThan(thinnest, 0, "\(item.name): nothing thin was reported", file: file, line: line)
            XCTAssertLessThan(thinnest, thickness * 1.25, "\(item.name): the thinnest found", file: file, line: line)
        }
    }

    func testFeaturesOneCellThickComeOutRight() { check(1) }

    func testFeaturesHalfACellThickComeOutRight() { check(0.5) }

    /// The limit: a quarter of a cell. The bowl is left to the table, being half a million triangles.
    func testFeaturesAQuarterCellThickComeOutRight() { check(0.25, skipping: "bowl") }

    func testWithoutThinHandlingTheSameFormsBreak() {
        let cases = FormThinCase.all(0.5 * FormThinCase.cell)
        for name in ["plate straight", "plate tilted", "bowl tilted", "slot tilted", "gap tilted"] {
            let item = cases.first { $0.name == name }!
            XCTAssertFalse(item.measure(#","thin":false"#).isRight(item, tolerance: item.tolerance), "\(name) was right all along")
        }
    }

    func testFeaturesUnderAQuarterCellAreReported() throws {
        for (name, kind) in [("plate tilted", "solid"), ("slot tilted", "gap")] {
            let thickness = 0.1 * FormThinCase.cell
            let item = FormThinCase.all(thickness).first { $0.name == name }!
            let recipe = try FormTesting.recipe(item.recipe()), report = try XCTUnwrap(try recipe.build(threads: 8).thin)
            XCTAssertGreaterThan(report.lostPlaces, 100, name)
            XCTAssertEqual(report.limit, 0.25 * FormThinCase.cell, accuracy: 1e-6)
            XCTAssertEqual(report.thinnest, thickness, accuracy: thickness * 0.25, name)
            XCTAssertEqual(report.lost.count, 8, name)
            let field = try recipe.prepared({ _ in nil }, threads: 1).field
            for lost in report.lost {
                XCTAssertEqual(lost.kind, kind, name)
                XCTAssertEqual(lost.thickness, thickness, accuracy: thickness * 0.25, name)
                XCTAssertLessThan(Swift.abs(field.distance(lost.at)), thickness, "\(name): the place named is not on the feature")
            }
        }
    }

    /// A form with nothing thin, smooth or rough, gets the mesh it always got.
    func testAFormWithNothingThinIsMeshedAsBefore() throws {
        let forms = [
            #"{"kind":"union","blend":0.05,"children":[{"kind":"sphere","radius":0.4},{"kind":"box","size":[0.9,0.2,0.3],"yaw":0.4,"roll":0.2}]}"#,
            #"{"kind":"displace","noise":"ridged","amplitude":0.12,"frequency":2.5,"octaves":5,"seed":4,"children":[{"kind":"ellipsoid","radii":[0.7,0.45,0.6]}]}"#,
            #"{"kind":"strata","thickness":0.12,"amplitude":0.04,"children":[{"kind":"box","size":[0.8,0.9,0.5],"round":0.05}]}"#,
        ]
        for form in forms {
            var recipe = try FormTesting.recipe(#"{"resolution":56,"form":\#(form)}"#)
            let with = try recipe.build(threads: 4)
            recipe.thin = false
            let without = try recipe.build(threads: 4)
            XCTAssertEqual(try FormTesting.whole(with).vertices.map(\.position), try FormTesting.whole(without).vertices.map(\.position), form)
            XCTAssertEqual(try FormTesting.whole(with).indices, try FormTesting.whole(without).indices, form)
            XCTAssertEqual(with.thin, FormThinReport(limit: with.detail * 0.25), form)
            XCTAssertNil(without.thin)
        }
    }

    /// Relief is not a thin feature, but a thin plate under relief still is.
    /// A slab a little over a cell thick has its cells halved, and its faces and square edges stay
    /// exactly where the form puts them. The first grid sits half a cell off the sides of the form's
    /// box, so halved cells once had walls along the slab's edges and drew them bevelled.
    func testASlabWithItsCellsHalvedKeepsSquareEdges() throws {
        for resolution in [24, 25] {
            let build = try FormTesting.recipe(#"{"resolution":\#(resolution),"form":{"kind":"box","size":[8,0.4,8]}}"#).build(threads: 4)
            XCTAssertEqual(build.thin?.levels, 1, "resolution \(resolution)")
            let mesh = try FormTesting.whole(build), half = V3(4, 0.2, 4)
            var area = 0.0, stray = 0
            for t in stride(from: 0, to: mesh.indices.count, by: 3) {
                let p = (0..<3).map { mesh.vertices[Int(mesh.indices[t + $0])].position }
                area += Double(length(cross(p[1] - p[0], p[2] - p[0]))) / 2
                // Every triangle lies in one of the six faces.
                let flat = (0..<3).contains { axis in p.allSatisfy { Swift.abs(Swift.abs($0[axis]) - half[axis]) < 1e-4 } }
                if !flat { stray += 1 }
            }
            XCTAssertEqual(stray, 0, "resolution \(resolution)")
            XCTAssertEqual(area, 2 * 64 + 4 * 3.2, accuracy: 0.002, "resolution \(resolution)")
        }
    }

    func testAThinPlateUnderReliefIsStillHeld() throws {
        let rough = #"{"detail":0.02,"form":{"kind":"displace","amplitude":0.002,"frequency":9,"children":[{"kind":"box","size":[0.5,0.01,0.3],"yaw":0.3,"pitch":0.2,"roll":0.5}]}}"#
        let (build, report) = try FormTesting.solid(rough, threads: 8)
        XCTAssertEqual(report.shells, 1)
        XCTAssertEqual(report.eulerCharacteristic, 2)
        XCTAssertGreaterThanOrEqual(build.thin?.levels ?? 0, 2)
        XCTAssertEqual(build.thin?.lostPlaces, 0)
        XCTAssertEqual(report.volume, 0.5 * 0.01 * 0.3, accuracy: 0.5 * 0.01 * 0.3 * 0.08)
    }

    func testAThinMeshIsTheSameForAnyThreadCount() throws {
        let item = FormThinCase.all(0.5 * FormThinCase.cell).first { $0.name == "slot tilted" }!
        let recipe = try FormTesting.recipe(item.recipe())
        let one = try FormTesting.whole(try recipe.build(threads: 1))
        for threads in [3, 8] {
            let many = try FormTesting.whole(try recipe.build(threads: threads))
            XCTAssertEqual(one.vertices.map(\.position), many.vertices.map(\.position))
            XCTAssertEqual(one.indices, many.indices)
        }
    }

    /// A budget the finest cells would break has the features cut less finely, and the report says what that cost.
    func testATightBudgetHalvesLessAndSaysSo() throws {
        let item = FormThinCase.all(0.25 * FormThinCase.cell).first { $0.name == "slot straight" }!
        let (build, report) = try FormTesting.solid(item.recipe(#","triangleBudget":40000"#), threads: 8)
        XCTAssertLessThanOrEqual(build.triangles, 40000)
        XCTAssertEqual(build.thin?.levels, 2)
        XCTAssertEqual(build.thin?.limit ?? 0, 0.5 * FormThinCase.cell, accuracy: 1e-6)
        XCTAssertGreaterThan(build.thin?.lostPlaces ?? 0, 0)
        XCTAssertEqual(report.shells, 1)
        // With no room at all the request is refused, and told why.
        let plate = FormThinCase.all(0.25 * FormThinCase.cell).first { $0.name == "plate straight" }!
        XCTAssertThrowsError(try FormTesting.recipe(plate.recipe(#","triangleBudget":3000"#)).build(threads: 8)) {
            XCTAssertTrue("\($0)".contains("over the budget of 3000"), "\($0)")
        }
    }
}
