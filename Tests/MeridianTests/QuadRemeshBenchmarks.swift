import XCTest
@testable import Meridian

/// Timings for quad retopology of dense triangle surfaces. Run in release with
/// `MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter QuadRemeshBenchmarks`.
final class QuadRemeshBenchmarks: XCTestCase {
    private func timed<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try body()
        print(String(format: "BENCH %@: %.3f s", label, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9))
        return value
    }

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_MESH_BENCHMARK"] == "1", "Set MERIDIAN_MESH_BENCHMARK=1")
    }

    /// A ring with a rolling surface, `around` by `along` cells of two triangles each.
    private func rollingRing(_ around: Int, _ along: Int) throws -> PolyMesh {
        var positions: [V3] = [], faces: [[Int]] = []
        for i in 0..<around {
            for j in 0..<along {
                let u = Float(i) / Float(around) * 2 * .pi, v = Float(j) / Float(along) * 2 * .pi
                let tube = 0.35 + 0.05 * sin(3 * u) * cos(5 * v) + 0.03 * cos(7 * u + 2 * v)
                let ring = 1 + tube * cos(v)
                positions.append(V3(ring * cos(u), tube * sin(v), ring * sin(u)))
                let next = (i + 1) % around * along, up = (j + 1) % along
                faces += [[i * along + j, i * along + up, next + up], [i * along + j, next + up, next + j]]
            }
        }
        return try PolyMesh(positions: positions, faces: faces)
    }

    private func measure(_ label: String, _ source: PolyMesh, quads: Int, threads: Int? = nil) throws {
        let options = QuadRemeshOptions(quads: quads)
        let (mesh, report) = try timed("\(label), \(source.triangleCount) triangles to \(quads) quads" + (threads.map { ", \($0) thread" } ?? "")) {
            try threads.map { try source.quadRemeshedReporting(options, threads: $0) } ?? source.quadRemeshedReporting(options)
        }
        print("BENCH   \(report.quads) quads, \(report.triangles) triangles, \(report.irregularVertices) irregular, \(report.repairedFaces) repaired, "
            + "angle error \(report.angleErrorMean) mean \(report.angleError95) 95th, distance \(report.distance), edge \(report.edgeLengthMean)")
        XCTAssertTrue(mesh.isClosed)
        XCTAssertEqual(report.flippedFaces, 0)
        XCTAssertEqual(Double(report.quads), Double(quads), accuracy: Double(quads) * 0.1)
    }

    func testDenseRing() throws {
        let small = try rollingRing(316, 317), large = try rollingRing(708, 708)
        try measure("ring", small, quads: 5000)
        try measure("ring", small, quads: 5000, threads: 1)
        try measure("ring", large, quads: 5000)
        try measure("ring", large, quads: 20000)
    }

    func testDenseFigure() throws {
        let figure = try QuadRemeshForms.figure(levels: 6)
        try measure("figure", figure, quads: 5000)
        try measure("figure", try QuadRemeshForms.figure(levels: 5), quads: 3000)
    }
}
