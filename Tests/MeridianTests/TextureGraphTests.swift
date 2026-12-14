import Foundation
import XCTest
@testable import Meridian

final class TextureGraphTests: XCTestCase {
    private func graph(_ json: String, size: Int = 64, seed: UInt32 = 1) throws -> TextureGraph {
        struct Body: Decodable { let nodes: [String: TextureNode]; let outputs: [String: TextureValue] }
        let body = try JSONDecoder().decode(Body.self, from: Data(json.utf8))
        return TextureGraph(nodes: body.nodes, outputs: body.outputs, width: size, height: size, seed: seed)
    }

    private func failure(_ json: String) throws -> String {
        do {
            _ = try graph(json).compile()
        } catch let error as TextureGraphError {
            return error.message
        }
        XCTFail("Expected \(json) to be rejected")
        return ""
    }

    func testValidationNamesTheNodeAndWhatIsAllowed() throws {
        XCTAssertTrue(try failure(#"{"nodes":{"a":{"kind":"perlin"}},"outputs":{"height":"a"}}"#)
            .contains(#"node "a": unknown kind "perlin". Kinds: constant, uv"#))
        let input = try failure(#"{"nodes":{"a":{"kind":"noise","octaves":3}},"outputs":{"height":"a"}}"#)
        XCTAssertTrue(input.contains(#"unknown input "octaves". noise takes: type, scale, seed"#), input)
        let cycle = try failure(#"{"nodes":{"a":{"kind":"add","a":"b"},"b":{"kind":"invert","input":"a"}},"outputs":{"height":"a"}}"#)
        XCTAssertTrue(cycle.contains("cycle: a → b → a"), cycle)
        let hidden = try failure(#"{"nodes":{"a":{"kind":"constant"},"b":{"kind":"abs","input":"c"},"c":{"kind":"abs","input":"b"}},"outputs":{"height":"a"}}"#)
        XCTAssertTrue(hidden.contains("cycle"), hidden)
        let type = try failure(#"{"nodes":{"c":{"kind":"constant","value":[1,0,0]},"r":{"kind":"slope","input":"c"}},"outputs":{"height":"r"}}"#)
        XCTAssertTrue(type.contains(#"input "input" needs a single value but "c" gives a colour"#), type)
        XCTAssertTrue(try failure(#"{"nodes":{"a":{"kind":"abs"}},"outputs":{"height":"a"}}"#).contains(#"input "input" is required"#))
        XCTAssertTrue(try failure(#"{"nodes":{"a":{"kind":"abs","input":"zz"}},"outputs":{"height":"a"}}"#).contains(#""zz" is not a node"#))
        XCTAssertTrue(try failure(#"{"nodes":{"a":{"kind":"constant"}},"outputs":{"albedo":"a"}}"#).contains("outputs.albedo is not a map"))
        XCTAssertTrue(try failure(#"{"nodes":{"a":{"kind":"constant"}},"outputs":{"opacity":"a"}}"#).contains("give outputs.color too"))
        XCTAssertTrue(try failure(#"{"nodes":{"a":{"kind":"noise","type":"worley"}},"outputs":{"height":"a"}}"#)
            .contains("Use one of perlin, value, simplex"))
        XCTAssertTrue(try failure(#"{"nodes":{"a":{"kind":"noise","scale":2.5}},"outputs":{"height":"a"}}"#).contains("whole numbers"))
        XCTAssertTrue(try failure(#"{"nodes":{"a":{"kind":"constant","value":[1,0,0]}},"outputs":{"roughness":"a"}}"#)
            .contains("outputs.roughness needs a single value"))
        XCTAssertTrue(try failure(#"{"nodes":{"b":{"kind":"bricks","count":[4,7]}},"outputs":{"height":"b"}}"#).contains("even"))
        XCTAssertTrue(try failure(#"{"nodes":{"b":{"kind":"checker","count":[3,4]}},"outputs":{"height":"b"}}"#).contains("even counts"))
        XCTAssertTrue(try failure(#"{"nodes":{"b":{"kind":"weave","pattern":"twill","count":6}},"outputs":{"height":"b"}}"#).contains("multiple of 4"))
        XCTAssertTrue(try failure(##"{"nodes":{"r":{"kind":"ramp","input":0.5,"stops":[[0.5,"#fff"]]}},"outputs":{"color":"r"}}"##)
            .contains("each stop is"))
    }

    func testReportsSeamsAndUnusedNodes() throws {
        let program = try graph(#"{"nodes":{"n":{"kind":"noise"},"t":{"kind":"rotate","input":"n","angle":30},"q":{"kind":"rotate","input":"n","angle":-90},"m":{"kind":"max","a":"t","b":"q"},"spare":{"kind":"uv"}},"outputs":{"height":"m"}}"#).compile()
        XCTAssertEqual(program.seams, ["t: rotating by 30.0 degrees; only multiples of 90 repeat"])
        XCTAssertEqual(program.unused, ["spare"])
    }

    /// A graph that touches every kind of node, including filters.
    private let everything = #"""
    {"nodes":{
      "f":{"kind":"fractal","scale":3,"octaves":4,"basis":"simplex"},"r":{"kind":"fractal","type":"ridged","basis":"cellular","scale":2,"octaves":3},
      "v":{"kind":"noise","type":"value","scale":[4,8]},"c":{"kind":"cellular","output":"edge","scale":5},"cid":{"kind":"cellular","output":"id"},
      "ck":{"kind":"checker","count":4},"st":{"kind":"stripes","count":6,"slant":1},"b":{"kind":"bricks","output":"bevel"},
      "bid":{"kind":"bricks","output":"id"},"t":{"kind":"tiles","output":"bevel"},"hx":{"kind":"hexagons","count":5},
      "d":{"kind":"dots","jitter":0.5,"output":"dome"},"w":{"kind":"weave","pattern":"twill","count":12},"rg":{"kind":"rings"},
      "sc":{"kind":"scratches","count":40},"cr":{"kind":"cracks","scale":3},"g":{"kind":"gradient","shape":"radial"},
      "sum":{"kind":"add","a":"f","b":"r"},"p":{"kind":"power","a":"sum","b":1.5},"mx":{"kind":"max","a":"b","b":"t"},
      "warp":{"kind":"warp","input":"hx","by":"v","amount":0.03},"mir":{"kind":"mirror","input":"d"},"sh":{"kind":"offset","input":"w","by":[0.25,0.5]},
      "sca":{"kind":"scale","input":"ck","by":2},"rot":{"kind":"rotate","input":"st","angle":180},
      "m1":{"kind":"mix","a":"warp","b":"mir","t":"g"},"m2":{"kind":"smoothstep","input":"m1","low":0.2,"high":0.8},
      "h":{"kind":"remap","input":"m2","to":[0.3,0.7]},"bl":{"kind":"blur","input":"h","radius":0.02},
      "cu":{"kind":"curvature","input":"bl"},"ao":{"kind":"occlusion","input":"bl"},"sl":{"kind":"slope","input":"bl"},
      "wear":{"kind":"edgeWear","input":"cu","breakup":"v"},
      "ramp":{"kind":"ramp","input":"p","stops":[[0,"#203040"],[0.5,[0.5,0.2,0.1]],[1,"#e0e0d0"]]},
      "var":{"kind":"variation","input":"ramp","id":"bid"},"hsv":{"kind":"hsv","input":"var","hue":"cid","saturation":0.8},
      "col":{"kind":"mix","a":"hsv","b":[0.9,0.9,0.9],"t":"wear"},"cb":{"kind":"blur","input":"col","radius":0.01},
      "lum":{"kind":"channel","input":"cb"},"rough":{"kind":"clamp","input":"sl","min":0.2,"max":0.9},
      "metal":{"kind":"threshold","input":"sc","level":0.3,"softness":0.1},"op":{"kind":"step","input":"cr","edge":0.5},
      "em":{"kind":"combine","r":"rg","g":"sca","b":"rot"},"inv":{"kind":"invert","input":"op"},"ab":{"kind":"abs","input":"c"},
      "dv":{"kind":"divide","a":"ab","b":"lum"},"sub":{"kind":"subtract","a":"inv","b":"dv"},"mn":{"kind":"min","a":"sub","b":"mx"},
      "mul":{"kind":"multiply","a":"mn","b":"sh"}
    },"outputs":{"color":"cb","opacity":"mul","height":"bl","occlusion":"ao","roughness":"rough","metallic":"metal","emission":"em"}}
    """#

    func testThreadCountDoesNotChangeBytes() throws {
        var g = try graph(everything, size: 96, seed: 9)
        g.exr = ["height", "emission"]
        let one = try g.render(threads: 1), many = try g.render(threads: 7)
        XCTAssertEqual(Set(one.files.keys), ["color", "normal", "orm", "height", "emission", "height.exr", "emission.exr"])
        for (key, data) in one.files { XCTAssertEqual(data, many.files[key], key) }
        XCTAssertEqual(one.unused, [])
        g.seed = 10
        XCTAssertNotEqual(try g.render(threads: 3).files["color"], one.files["color"])
        let color = try Texture2D(data: one.files["color"]!, sRGB: true)
        XCTAssertEqual(color.levels[0].width, 96)
        let layers = try ImageLayers(exr: one.files["height.exr"]!)
        XCTAssertEqual(layers.channels["Y"]?.count, 96 * 96)
    }

    /// Above 2048 × 2048 the PNG streams are compressed; they still match.
    func testCompressedMapsMatchForAnyThreadCount() throws {
        var g = try graph(#"{"nodes":{"n":{"kind":"noise","type":"value","scale":[16,4]}},"outputs":{"height":"n","roughness":"n"}}"#)
        g.width = 2056
        g.height = 2048
        let one = try g.render(threads: 1), many = try g.render(threads: 6)
        for (key, data) in one.files { XCTAssertEqual(data, many.files[key], key) }
        XCTAssertEqual(try Texture2D(data: one.files["normal"]!, sRGB: false).levels[0].width, 2056)
    }

    /// Every source and pattern repeats: moved by whole tiles it gives the
    /// same image, and the jump across the tile edge is no larger than the
    /// jumps between neighbouring texels inside it.
    func testSourcesAndPatternsTile() throws {
        let kinds = [#"{"kind":"noise"}"#, #"{"kind":"noise","type":"value","scale":[3,5]}"#, #"{"kind":"noise","type":"simplex","scale":6}"#,
                     #"{"kind":"cellular","output":"f1"}"#, #"{"kind":"cellular","output":"edge"}"#, #"{"kind":"fractal","octaves":6,"lacunarity":1.8}"#,
                     #"{"kind":"fractal","type":"turbulence","basis":"value"}"#, #"{"kind":"fractal","type":"ridged","basis":"cellular"}"#,
                     #"{"kind":"gradient"}"#, #"{"kind":"gradient","shape":"radial","center":[0.9,0.1]}"#,
                     #"{"kind":"checker","count":[4,6]}"#, #"{"kind":"stripes","count":5,"slant":2,"softness":0.3}"#, #"{"kind":"bricks","output":"bevel","bond":"third","count":[5,9]}"#,
                     #"{"kind":"tiles","output":"bevel","count":[3,2]}"#, #"{"kind":"hexagons","count":5,"output":"bevel"}"#, #"{"kind":"dots","jitter":1,"output":"dome"}"#,
                     #"{"kind":"weave","count":8}"#, #"{"kind":"rings","count":7,"center":[0.1,0.2]}"#, #"{"kind":"scratches","count":200,"length":0.3,"width":0.01}"#,
                     #"{"kind":"cracks","scale":3,"width":0.02}"#]
        func image(_ json: String) throws -> Texture2D.Level {
            try Texture2D(data: try graph(json, size: 128).render(threads: 2).files["height"]!, sRGB: false).levels[0]
        }
        for kind in kinds {
            let plain = try image(#"{"nodes":{"p":\#(kind)},"outputs":{"height":"p"}}"#)
            let moved = try image(#"{"nodes":{"p":\#(kind),"m":{"kind":"offset","input":"p","by":[2,-3]}},"outputs":{"height":"m"}}"#)
            var shift: Float = 0, inside: Float = 0, across: Float = 0
            for y in 0..<128 {
                for x in 0..<128 {
                    shift = max(shift, abs(plain[y * 128 + x].x - moved[y * 128 + x].x))
                    if x < 127 { inside = max(inside, abs(plain[y * 128 + x + 1].x - plain[y * 128 + x].x)) }
                    if y < 127 { inside = max(inside, abs(plain[(y + 1) * 128 + x].x - plain[y * 128 + x].x)) }
                }
                across = max(across, abs(plain[y * 128].x - plain[y * 128 + 127].x), abs(plain[y].x - plain[127 * 128 + y].x))
            }
            XCTAssertLessThanOrEqual(shift, 0.002, "moving by whole tiles changes \(kind)")
            XCTAssertLessThanOrEqual(across, inside + 1e-4, "seam in \(kind)")
        }
    }

    func testHeightIsSixteenBitAndNormalsFollowTheSlope() throws {
        let flat = try graph(##"{"nodes":{},"outputs":{"height":0.5,"color":"#808080"}}"##).render()
        let height = try Texture2D(data: flat.files["height"]!, sRGB: false).levels[0]
        XCTAssertEqual(height[0].x, 32768 / 65535, accuracy: 1e-7)
        let normal = try Texture2D(data: flat.files["normal"]!, sRGB: false).levels[0]
        XCTAssertEqual(normal[100].x, 128 / 255, accuracy: 1e-6)
        XCTAssertEqual(normal[100].z, 1, accuracy: 1e-6)
        // The mirrored gradient rises towards +u in the left half: its
        // normals lean towards -u there and towards +u on the right.
        let ramp = try graph(#"{"nodes":{"g":{"kind":"gradient"}},"outputs":{"height":"g"}}"#).render()
        let tilt = try Texture2D(data: ramp.files["normal"]!, sRGB: false).levels[0]
        XCTAssertLessThan(tilt[10 * 64 + 16].x, 0.49)
        XCTAssertGreaterThan(tilt[10 * 64 + 48].x, 0.51)
        XCTAssertEqual(tilt[10 * 64 + 16].y, 128 / 255, accuracy: 1 / 255)
    }

    func testStorageEstimateMatchesTheMaps() throws {
        let g = try graph(#"{"nodes":{"n":{"kind":"noise"}},"outputs":{"color":"n","height":"n"}}"#, size: 8192)
        let estimate = try g.storageEstimate()
        XCTAssertEqual(estimate.mipLevels, 14)
        XCTAssertEqual(estimate.bytesByMap, ["color": 357_913_940, "normal": 357_913_940, "orm": 357_913_940, "height": 178_956_970])
        let wide = TextureGraph(nodes: [:], outputs: ["height": 0.25], width: 256, height: 64)
        XCTAssertEqual(try wide.storageEstimate().mipLevels, 9)
        XCTAssertEqual(try wide.maps(), ["normal", "height"])
        let maps = try wide.render().files
        XCTAssertEqual(try Texture2D(data: maps["height"]!, sRGB: false).levels[0].width, 256)
    }
}
