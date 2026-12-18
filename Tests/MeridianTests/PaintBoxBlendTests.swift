import Foundation
import XCTest
@testable import Meridian

final class PaintBoxBlendTests: XCTestCase {
    func testBlendValidationAndEncoding() throws {
        let base = PaintValues(color: V3(0.5, 0.4, 0.3))
        for good: Float in [0, 0.15, 0.5] {
            let fill = PaintFill(values: base, projection: .box, blend: good)
            XCTAssertNoThrow(try fill.validate("layer"))
            let data = try JSONEncoder().encode(fill)
            let decoded = try JSONDecoder().decode(PaintFill.self, from: data)
            XCTAssertEqual(decoded.blend, good)
        }
        // Omitted when unused (nil).
        let plain = PaintFill(values: base, projection: .box)
        let plainJSON = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        XCTAssertFalse(plainJSON.contains("\"blend\""), plainJSON)
        XCTAssertNil(try JSONDecoder().decode(PaintFill.self, from: Data(plainJSON.utf8)).blend)

        // Out-of-range values are refused.
        for bad: Float in [-0.01, 0.51, 1.0, .nan, .infinity] {
            XCTAssertThrowsError(try PaintFill(values: base, projection: .box, blend: bad).validate("layer"))
        }
        // Non-box projections are refused.
        for proj: PaintFill.Projection? in [nil, .uv, .plane] {
            XCTAssertThrowsError(try PaintFill(values: base, projection: proj, blend: 0.2).validate("layer"))
        }
    }

    func testBlendFadesSmoothlyWithoutSignFlipAndIsDeterministic() throws {
        // Horizontal gradient: u = 0 -> 0, u = 0.5 -> 1, u = 1 -> 0 (distinct on +Y vs +Z).
        let size = 64
        var pixels: [V4] = []
        pixels.reserveCapacity(size * size)
        for y in 0..<size {
            let v = Float(y) / Float(size)
            for x in 0..<size {
                let u = Float(x) / Float(size)
                pixels.append(V4(u, v, 0, 1))
            }
        }
        let tex = try Texture2D(width: size, height: size, pixels: pixels)
        let mesh = try Mesh.cube().uvUnwrapped(MeshUnwrapOptions(method: .angle, resolution: 256, margin: 4)).mesh
        let surface = try PaintSurface(parts: [(0, mesh)])
        let doc = SurfacePaint(name: "t", source: "m", width: 256, height: 256, layers: [])
        let canvas = try SurfacePaintCanvas(document: doc, surface: surface, textures: { $0 == "mat/color" ? tex : nil })

        func sample(blend: Float?, sharpness: Float? = nil, p: V3, n: V3) throws -> Float {
            let fill = PaintFill(material: "mat", projection: .box, scale: 1, sharpness: sharpness, blend: blend)
            let sampler = try PaintFillSampler(fill, channels: [.color], canvas: canvas, place: "t")
            return sampler.sample((position: p, normal: n, uv: .zero, triangle: 0), meters: 0.001, docSize: 64)[1]
        }

        // Sweep from +Y to +Z at a point where the two projections read distinct v values
        // (+Y reads +p.z = 0.15; +Z reads -p.y = -0.20, wrapping to 0.80).
        let p = V3(0.2, 0.2, 0.15)
        var hardJump: Float = 0, softJump: Float = 0
        var prevHard: Float?, prevSoft: Float?
        for i in 0...40 {
            let a = Float(i) / 40 * (Float.pi * 0.5)
            let n = V3(0, cosf(a), sinf(a))
            let h = try sample(blend: 0, p: p, n: n)
            let s = try sample(blend: 0.35, p: p, n: n)
            XCTAssertTrue(h.isFinite && s.isFinite)
            if let ph = prevHard { hardJump = max(hardJump, abs(h - ph)) }
            if let ps = prevSoft { softJump = max(softJump, abs(s - ps)) }
            prevHard = h; prevSoft = s
        }
        XCTAssertGreaterThan(hardJump, 0.4, "blend 0 should switch sharply")
        XCTAssertLessThan(softJump, hardJump * 0.25, "blend 0.35 should fade smoothly (hard=\(hardJump), soft=\(softJump))")

        // Crossing n.x = 0 at maximum blend (0.5) shows zero sign-flip seam.
        let neg = try sample(blend: 0.5, p: V3(0.2, 0.3, 0.4), n: normalized(V3(-0.001, 0, 1)))
        let pos = try sample(blend: 0.5, p: V3(0.2, 0.3, 0.4), n: normalized(V3(0.001, 0, 1)))
        XCTAssertEqual(neg, pos, accuracy: 1e-6)

        // When blend is nil, sharpness still works as before.
        let s1 = try sample(blend: nil, sharpness: 1, p: p, n: normalized(V3(0, 0.8, 0.6)))
        let s32 = try sample(blend: nil, sharpness: 32, p: p, n: normalized(V3(0, 0.8, 0.6)))
        XCTAssertNotEqual(s1, s32)

        // Deterministic across thread counts.
        let blendedDoc = SurfacePaint(name: "t", source: "m", width: 256, height: 256, layers: [
            PaintLayer(name: "f", kind: .fill, fill: PaintFill(material: "mat", projection: .box, blend: 0.25))
        ])
        let c1 = try SurfacePaintCanvas(document: blendedDoc, surface: surface, textures: { $0 == "mat/color" ? tex : nil }, threads: 1)
        let c4 = try SurfacePaintCanvas(document: blendedDoc, surface: surface, textures: { $0 == "mat/color" ? tex : nil }, threads: 4)
        XCTAssertEqual(c1.maps()["color"], c4.maps()["color"])
    }

    func testRingsStretchElongatesWobbleAndTiles() throws {
        struct Body: Decodable { let nodes: [String: TextureNode]; let outputs: [String: TextureValue] }
        let json = #"{"nodes":{"r":{"kind":"rings","count":12,"center":[0.17,0.31],"stretch":12,"distortion":0.5,"sharpness":0.55}},"outputs":{"height":"r"}}"#
        let body = try JSONDecoder().decode(Body.self, from: Data(json.utf8))
        let g = TextureGraph(nodes: body.nodes, outputs: body.outputs, width: 128, height: 128, seed: 5)
        let level = try Texture2D(data: XCTUnwrap(g.render(threads: 2).files["height"]), sRGB: false).levels[0]
        var du: Float = 0, dv: Float = 0, across: Float = 0, inside: Float = 0
        for y in 0..<128 {
            for x in 0..<128 {
                let c = level[y * 128 + x].x
                let rx = level[y * 128 + ((x + 1) & 127)].x
                let dy = level[((y + 1) & 127) * 128 + x].x
                du += abs(rx - c)
                dv += abs(dy - c)
                if x < 127 { inside = max(inside, abs(rx - c)) }
                if y < 127 { inside = max(inside, abs(dy - c)) }
            }
            across = max(across, abs(level[y * 128].x - level[y * 128 + 127].x), abs(level[y].x - level[127 * 128 + y].x))
        }
        // Grain runs vertically along v: variation along v must stay much smaller than across u.
        XCTAssertLessThan(dv * 4, du, "rings wobble is still too wavy along v (dv=\(dv), du=\(du))")
        XCTAssertLessThanOrEqual(across, inside + 1e-4, "stretched rings seam across tile edge")
    }
}
