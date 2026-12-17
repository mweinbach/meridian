import Foundation
import XCTest
@testable import Meridian

final class TextureErosionTests: XCTestCase {
    private let mountain = #"""
    {"nodes":{"bumps":{"kind":"fractal","scale":4,"octaves":5,"seed":2},"dome":{"kind":"gradient","shape":"radial","radius":0.5},
     "land":{"kind":"multiply","a":"bumps","b":"dome"},
     "worn":{"kind":"erode","input":"land","iterations":20},
     "height":{"kind":"channel","input":"worn","channel":"r"},"flow":{"kind":"channel","input":"worn","channel":"g"},
     "laid":{"kind":"channel","input":"worn","channel":"b"},"steep":{"kind":"slope","input":"height","scale":0.1}},
     "outputs":{"height":"height","flow":"flow","deposition":"laid","slope":"steep"}}
    """#

    private func graph(_ json: String, size: Int = 96) throws -> TextureGraph {
        struct Body: Decodable { let nodes: [String: TextureNode]; let outputs: [String: TextureValue] }
        let body = try JSONDecoder().decode(Body.self, from: Data(json.utf8))
        return TextureGraph(nodes: body.nodes, outputs: body.outputs, width: size, height: size, seed: 3)
    }

    /// A cone with a ripple, so water gathers into gullies.
    private func cone(_ size: Int) -> TexturePlane {
        let plane = TexturePlane(width: size, height: size, channels: 1)
        for y in 0..<size {
            for x in 0..<size {
                let u = Float(x) / Float(size) - 0.5, v = Float(y) / Float(size) - 0.5
                let r = (u * u + v * v).squareRoot(), angle = atan2f(v, u)
                plane.channels[0][y * size + x] = max(0, 0.8 - 1.6 * r) * (1 + 0.08 * sinf(7 * angle))
            }
        }
        return plane
    }

    func testErosionWritesMasksTheSameForAnyThreadCount() throws {
        let g = try graph(mountain)
        XCTAssertEqual(try g.maps(), ["normal", "height", "flow", "deposition", "slope"])
        let one = try g.render(threads: 1), many = try g.render(threads: 6)
        XCTAssertEqual(one.files, many.files)
        XCTAssertTrue(one.seams.contains { $0.hasPrefix("worn: erosion drains") }, "\(one.seams)")
        let estimate = try g.storageEstimate()
        XCTAssertEqual(estimate.bytesByMap["flow"], estimate.bytesByMap["height"])
    }

    func testWaterCarvesGulliesAndLaysSedimentDown() {
        let size = 96, input = cone(size)
        let erosion = TextureErosion(iterations: 30, strength: 2, deposition: 0.5, talus: 35, thermal: 0, relief: 0.25)
        let out = erosion.run(input, threads: 4)
        let n = size * size
        var removed: Float = 0, added: Float = 0
        for i in 0..<n {
            let change = out.channels[0][i] - input.channels[0][i]
            if change < 0 { removed -= change } else { added += change }
        }
        XCTAssertGreaterThan(removed, 0.5, "water should cut into the slopes")
        XCTAssertGreaterThan(added, 0, "some sediment should be laid down")
        XCTAssertLessThan(added, removed, "water and sediment leave at the edges")
        // Flow gathers: a few texels carry far more water than a rain drop.
        let flow = (0..<n).map { out.channels[1][$0] }
        XCTAssertGreaterThan(flow.max()!, 0.4)
        XCTAssertLessThan(flow.sorted()[n / 2], flow.max()! * 0.85)
        let laid = (0..<n).map { out.channels[2][$0] }
        XCTAssertEqual(laid.max()!, 1, accuracy: 1e-6)
        XCTAssertGreaterThan(laid.filter { $0 >= 1 }.count, n / 200, "the heaviest hundredth reads 1")
        XCTAssertGreaterThanOrEqual(laid.min()!, 0)
    }

    func testFocusGathersWaterIntoChannels() {
        let size = 96, input = cone(size), n = size * size
        var erosion = TextureErosion(iterations: 30, strength: 2, deposition: 0.5, talus: 35, thermal: 0, relief: 0.25)
        let spread = erosion.run(input, threads: 2)
        erosion.focus = 8
        let gathered = erosion.run(input, threads: 2)
        // The same rain runs in fewer texels: the wettest fiftieth carry a larger share of all the water passing.
        func share(_ plane: TexturePlane) -> Float {
            let water = (0..<n).map { expf(plane.channels[1][$0] * logf(Float(n))) }.sorted()
            return water[(n * 49 / 50)...].reduce(0, +) / water.reduce(0, +)
        }
        XCTAssertGreaterThan(share(gathered), share(spread) * 1.15)
        XCTAssertGreaterThan(gathered.channels[1].max()!, spread.channels[1].max()! + 0.03, "and the wettest texel carries more")
        // Left at 1, focus changes nothing.
        erosion.focus = 1
        let again = erosion.run(input, threads: 5)
        for c in 0..<3 { XCTAssertEqual(Array(again.channels[c]), Array(spread.channels[c])) }
    }

    func testTheFloodFillsHollowsAndOrdersTexelsByHeight() {
        // Bumps with hollows between them, on a slope.
        let w = 48, h = 40, n = w * h
        var ground = [Float](repeating: 0, count: n)
        for y in 0..<h { for x in 0..<w { ground[y * w + x] = 0.3 + 0.2 * sinf(Float(x) * 0.7) * cosf(Float(y) * 0.9) + 0.004 * Float(x) } }
        var flood = TextureFlood(width: w, height: h), surface = [Float](repeating: -1, count: 2 * n)
        flood.fill(ground, into: &surface, stride: 2)
        let filled = (0..<n).map { surface[2 * $0] }
        // Every texel once, lowest first, ties by index.
        XCTAssertEqual(Set(flood.order).count, n)
        for k in 1..<n {
            let a = Int(flood.order[k - 1]), b = Int(flood.order[k])
            XCTAssertTrue(filled[a] < filled[b] || (filled[a] == filled[b] && a < b), "out of order at \(k)")
        }
        // Edges keep their height; inside, a texel is its own height, or a step above its lowest neighbour when that is higher.
        var raised = 0
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                guard x > 0, y > 0, x < w - 1, y < h - 1 else { XCTAssertEqual(filled[i], ground[i]); continue }
                var lowest = Float.infinity
                for dy in -1...1 { for dx in -1...1 where dx != 0 || dy != 0 { lowest = min(lowest, filled[i + dy * w + dx]) } }
                XCTAssertEqual(filled[i], max(ground[i], lowest + TextureFlood.step))
                if filled[i] > ground[i] { raised += 1 }
            }
        }
        XCTAssertGreaterThan(raised, 20, "the hollows were filled")
    }

    func testSteepSlopesSlumpToTheTalusAngle() {
        let size = 32, plane = TexturePlane(width: size, height: size, channels: 1)
        plane.channels[0][16 * size + 16] = 1
        let erosion = TextureErosion(iterations: 200, strength: 0, deposition: 0, talus: 30, thermal: 1, relief: 0.25)
        let out = erosion.run(plane, threads: 3)
        let total = (0..<(size * size)).reduce(Float(0)) { $0 + out.channels[0][$1] }
        XCTAssertEqual(total, 1, accuracy: 1e-3, "slumping moves material without losing it")
        let peak = out.channels[0][16 * size + 16], beside = out.channels[0][16 * size + 17]
        let slope = (peak - beside) * 0.25 * Float(size)
        XCTAssertLessThan(slope, tanf(30 * .pi / 180) * 1.5)
        XCTAssertLessThan(peak, 0.2)
    }
}
