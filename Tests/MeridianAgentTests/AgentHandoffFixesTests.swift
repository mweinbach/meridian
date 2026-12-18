import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class AgentHandoffFixesTests: XCTestCase {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func makeProjectSession() throws -> (root: URL, session: AgentSession) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let session = try AgentSession(workspace: root)
        let created = try session.execute(Data(#"{"op":"createProject","path":"Demo"}"#.utf8))
        XCTAssertTrue(created.ok, String(decoding: created.response, as: UTF8.self))
        return (root, session)
    }

    @discardableResult
    private func send(_ session: AgentSession, _ line: String, ok: Bool = true, file: StaticString = #filePath, number: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(line.utf8))
        let text = String(decoding: response.response, as: UTF8.self)
        XCTAssertEqual(response.ok, ok, text, file: file, line: number)
        let body = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(body.at(ok ? "/result" : "/error"), file: file, line: number)
    }

    private func encodeJSON(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value)
        return String(decoding: data, as: UTF8.self)
    }

    private func num(_ value: JSON, _ path: String, file: StaticString = #filePath, number: UInt = #line) throws -> Double {
        try XCTUnwrap(try value.at(path)?.number, "missing \(path)", file: file, line: number)
    }

    // MARK: - Item 4: Comments & blank lines in JSONL scripts

    func testReadAndRunScriptSkipCommentsAndPreserveLineNumbers() throws {
        let (root, session) = try makeProjectSession()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("Demo")

        let good = """
        # leading comment

          # indented comment
        {"op":"put","name":"BoxA","position":[0,0,0]}\r
        \t
        # comment between ops
        {"op":"put","name":"BoxB","position":[1,0,0]}
        """
        try Data(good.utf8).write(to: project.appendingPathComponent("good.jsonl"))
        let readGood = try send(session, #"{"op":"readScript","path":"good.jsonl"}"#)
        XCTAssertEqual(try readGood.at("/total"), .integer(2))
        XCTAssertEqual(try readGood.at("/lines/0/line"), .integer(4))
        XCTAssertEqual(try readGood.at("/lines/1/line"), .integer(7))
        _ = try send(session, #"{"op":"runScript","path":"good.jsonl"}"#)
        _ = try send(session, #"{"op":"inspect","path":"/entities/BoxA"}"#)
        _ = try send(session, #"{"op":"inspect","path":"/entities/BoxB"}"#)

        let bad = """
        # line 1 comment

        # line 3 comment
        {"op":"put","name":"Ok"}
        # line 5 comment
        {"op":"noSuchOperation"}
        """
        try Data(bad.utf8).write(to: project.appendingPathComponent("bad.jsonl"))
        let err = try send(session, #"{"op":"runScript","path":"bad.jsonl"}"#, ok: false)
        let message = String(describing: try XCTUnwrap(try err.at("/message")))
        XCTAssertTrue(message.contains("6"), "expected line 6 in error: \(message)")

        let badJson = "# 1\n\n{not json}\n"
        try Data(badJson.utf8).write(to: project.appendingPathComponent("badjson.jsonl"))
        let jsonErr = try send(session, #"{"op":"runScript","path":"badjson.jsonl"}"#, ok: false)
        let jsonMsg = String(describing: try XCTUnwrap(try jsonErr.at("/message")))
        XCTAssertTrue(jsonMsg.contains("3"), "expected line 3 in error: \(jsonMsg)")

        let onlyComments = "# just a comment\n   \n# and another\n"
        try Data(onlyComments.utf8).write(to: project.appendingPathComponent("empty.jsonl"))
        let readEmpty = try send(session, #"{"op":"readScript","path":"empty.jsonl"}"#)
        XCTAssertEqual(try readEmpty.at("/total"), .integer(0))

        #if os(macOS) || os(Linux)
        let binary = Self.repoRoot.appendingPathComponent(".build/release/meridian")
        if FileManager.default.isExecutableFile(atPath: binary.path) {
            func runCLI(_ script: URL) throws -> (status: Int32, out: String, err: String) {
                let p = Process()
                p.executableURL = binary
                p.arguments = ["run", script.path, "--workspace", root.path, "--project", "Demo"]
                let outPipe = Pipe(), errPipe = Pipe()
                p.standardOutput = outPipe
                p.standardError = errPipe
                try p.run()
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                return (p.terminationStatus, String(decoding: outData, as: UTF8.self), String(decoding: errData, as: UTF8.self))
            }
            let okRes = try runCLI(project.appendingPathComponent("good.jsonl"))
            XCTAssertEqual(okRes.status, 0, okRes.err)
            let failRes = try runCLI(project.appendingPathComponent("bad.jsonl"))
            XCTAssertNotEqual(failRes.status, 0)
            XCTAssertTrue(failRes.err.contains("6") || failRes.out.contains("6"), "CLI should report line 6: out=\(failRes.out) err=\(failRes.err)")
            let emptyRes = try runCLI(project.appendingPathComponent("empty.jsonl"))
            XCTAssertNotEqual(emptyRes.status, 0)
        }
        #endif
    }

    // MARK: - Item 2: Unified picture-aiming conventions

    func testUnifiedPictureAimingParityOnSculptAndPaint() throws {
        let (root, session) = try makeProjectSession()
        defer { try? FileManager.default.removeItem(at: root) }

        // Create a sphere sculpt and capture a 2-panel contact sheet (front + right, 800x400).
        let created = try send(session, #"{"op":"sculptCreate","name":"ball","form":{"kind":"sphere","radius":0.3},"resolution":28,"preview":{"views":["front","right"],"width":800,"height":400}}"#)
        let rawCreated = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(created)) as! [String: Any]
        let previewObj = rawCreated["preview"] as! [String: Any]
        let pictures = previewObj["pictures"] as! [[String: Any]]
        let rightPic = pictures.first { ($0["name"] as? String) == "right" }!
        let rightView = rightPic["view"] as! [String: Any]
        let rect = rightPic["rect"] as! [Double] // [x, y, w, h]
        let vw = rightView["width"] as! Double, vh = rightView["height"] as! Double

        // Choose normalized [0.5, 0.5] in the right panel (pixel center = [rect.x + rect.w/2, rect.y + rect.h/2]).
        let u = 0.5, v = 0.5
        let sheetX = rect[0] + u * rect[2], sheetY = rect[1] + v * rect[3]
        let viewX = u * vw, viewY = v * vh
        let sheetJSON = try encodeJSON(pictures)
        let viewJSON = try encodeJSON(rightView)

        // Landmarks given in all coordinate forms land on the same 3D point.
        let landmarkReq = """
        {"op":"sculptLandmarks","name":"ball","set":{
            "uvView":{"uv":[\(u),\(v)],"view":\(viewJSON)},
            "uvPreview":{"uv":[\(u),\(v)],"preview":"right"},
            "uvSheet":{"uv":[\(u),\(v)],"sheet":\(sheetJSON),"picture":"right"},
            "imgView":{"imagePixel":[\(viewX),\(viewY)],"view":\(viewJSON)},
            "imgSheet":{"imagePixel":[\(sheetX),\(sheetY)],"sheet":\(sheetJSON)},
            "imgSheetPic":{"imagePixel":[\(sheetX),\(sheetY)],"sheet":\(sheetJSON),"picture":"right"},
            "imgPreview":{"imagePixel":[\(sheetX),\(sheetY)],"preview":"right"},
            "pixSheet":{"pixel":[\(sheetX),\(sheetY)],"sheet":\(sheetJSON)},
            "pixPreview":{"pixel":[\(u),\(v)],"preview":"right"}
        }}
        """
        let lm = try send(session, landmarkReq)
        let ref = [try num(lm, "/landmarks/pixPreview/0"), try num(lm, "/landmarks/pixPreview/1"), try num(lm, "/landmarks/pixPreview/2")]
        XCTAssertEqual(ref[0], 0.3, accuracy: 0.01)
        for key in ["uvView", "uvPreview", "uvSheet", "imgView", "imgSheet", "imgSheetPic", "imgPreview", "pixSheet"] {
            let p = [try num(lm, "/landmarks/\(key)/0"), try num(lm, "/landmarks/\(key)/1"), try num(lm, "/landmarks/\(key)/2")]
            for k in 0..<3 { XCTAssertEqual(p[k], ref[k], accuracy: 1e-4, "landmark \(key)[\(k)]") }
        }

        // sculptProbe with top-level sheet + imagePixel.
        let probed = try send(session, #"{"op":"sculptProbe","name":"ball","sheet":\#(sheetJSON),"points":[{"imagePixel":[\#(sheetX),\#(sheetY)]}]}"#)
        XCTAssertEqual(try num(probed, "/points/0/position/0"), ref[0], accuracy: 1e-4)

        // sculptStrokes parity across all forms (using previewOnly or checkpoint/undo).
        _ = try send(session, #"{"op":"sculptCheckpoint","name":"ball","checkpoint":"base"}"#)
        let strokePaths: [(String, String)] = [
            ("pixPreview", #"{"pixels":[[0.48,0.5],[0.52,0.5]],"preview":"right"}"#),
            ("uvView", #"{"uv":[[0.48,0.5],[0.52,0.5]],"view":\#(viewJSON)}"#),
            ("uvSheet", #"{"uv":[[0.48,0.5],[0.52,0.5]],"sheet":\#(sheetJSON),"picture":"right"}"#),
            ("imgSheet", #"{"imagePixels":[[\#(rect[0] + 0.48 * rect[2]),\#(sheetY)],[\#(rect[0] + 0.52 * rect[2]),\#(sheetY)]],"sheet":\#(sheetJSON)}"#),
            ("pixSheet", #"{"pixels":[[\#(rect[0] + 0.48 * rect[2]),\#(sheetY)],[\#(rect[0] + 0.52 * rect[2]),\#(sheetY)]],"sheet":\#(sheetJSON)}"#),
        ]
        var refMoved: Double?
        var refHighX: Double?
        for (label, path) in strokePaths {
            let res = try send(session, #"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.08,"strength":0.8},"path":\#(path)}]}"#)
            let moved = try num(res, "/moved")
            let info = try send(session, #"{"op":"sculptInfo","name":"ball"}"#)
            let highX = try num(info, "/high/0")
            if let rm = refMoved, let rx = refHighX {
                XCTAssertEqual(moved, rm, accuracy: 0, "sculptStrokes \(label) moved")
                XCTAssertEqual(highX, rx, accuracy: 1e-6, "sculptStrokes \(label) high.x")
            } else {
                refMoved = moved; refHighX = highX
                XCTAssertGreaterThan(highX, 0.305)
            }
            _ = try send(session, #"{"op":"sculptUndo","name":"ball","to":"base"}"#)
        }

        // sculptMask lasso parity across outline, uv, imagePixels, pixels+sheet.
        let lassoForms: [(String, String)] = [
            ("outline", #"{"kind":"lasso","outline":[[0.4,0.4],[0.6,0.4],[0.6,0.6],[0.4,0.6]],"view":"right"}"#),
            ("uvSheet", #"{"kind":"lasso","uv":[[0.4,0.4],[0.6,0.4],[0.6,0.6],[0.4,0.6]],"sheet":\#(sheetJSON),"picture":"right"}"#),
            ("imgSheet", #"{"kind":"lasso","imagePixels":[[\#(rect[0] + 0.4 * rect[2]),\#(rect[1] + 0.4 * rect[3])],[\#(rect[0] + 0.6 * rect[2]),\#(rect[1] + 0.4 * rect[3])],[\#(rect[0] + 0.6 * rect[2]),\#(rect[1] + 0.6 * rect[3])],[\#(rect[0] + 0.4 * rect[2]),\#(rect[1] + 0.6 * rect[3])]],"sheet":\#(sheetJSON)}"#),
            ("pixSheet", #"{"kind":"lasso","pixels":[[\#(rect[0] + 0.4 * rect[2]),\#(rect[1] + 0.4 * rect[3])],[\#(rect[0] + 0.6 * rect[2]),\#(rect[1] + 0.4 * rect[3])],[\#(rect[0] + 0.6 * rect[2]),\#(rect[1] + 0.6 * rect[3])],[\#(rect[0] + 0.4 * rect[2]),\#(rect[1] + 0.6 * rect[3])]],"sheet":\#(sheetJSON)}"#),
        ]
        var refMasked: Double?
        for (label, mask) in lassoForms {
            _ = try send(session, #"{"op":"sculptMask","name":"ball","mask":\#(mask)}"#)
            let info = try send(session, #"{"op":"sculptInfo","name":"ball"}"#)
            let masked = try num(info, "/masked")
            if let rm = refMasked { XCTAssertEqual(masked, rm, "lasso \(label)") }
            else { refMasked = masked; XCTAssertGreaterThan(masked, 10) }
            _ = try send(session, #"{"op":"sculptMask","name":"ball","mask":{"kind":"clear"}}"#)
        }

        // sculptTrim parity: box+view vs boxUV+sheet vs boxPixels+sheet.
        let bx0 = rect[0] + 0.0 * rect[2], by0 = rect[1] + 0.7 * rect[3]
        let bx1 = rect[0] + 1.0 * rect[2], by1 = rect[1] + 1.0 * rect[3]
        let trimA = try send(session, #"{"op":"sculptTrim","name":"ball","box":[[0,0.7],[1,1]],"view":"right","orthographic":true,"previewOnly":true}"#)
        let trimB = try send(session, #"{"op":"sculptTrim","name":"ball","boxUV":[[0,0.7],[1,1]],"sheet":\#(sheetJSON),"picture":"right","orthographic":true,"previewOnly":true}"#)
        let trimC = try send(session, #"{"op":"sculptTrim","name":"ball","boxPixels":[[\#(bx0),\#(by0)],[\#(bx1),\#(by1)]],"sheet":\#(sheetJSON),"orthographic":true,"previewOnly":true}"#)
        XCTAssertEqual(try num(trimA, "/faces"), try num(trimB, "/faces"))
        XCTAssertEqual(try num(trimA, "/faces"), try num(trimC, "/faces"))

        // drawFace parity on retopology shape using uv, imagePixels, pixels+sheet, and pixels+view.
        _ = try send(session, #"{"op":"retopologyTarget","name":"cage","target":"ball"}"#)
        let triUV = "[[0.45,0.45],[0.55,0.45],[0.5,0.55]]"
        let triPx = "[[\(rect[0] + 0.45 * rect[2]),\(rect[1] + 0.45 * rect[3])],[\(rect[0] + 0.55 * rect[2]),\(rect[1] + 0.45 * rect[3])],[\(rect[0] + 0.5 * rect[2]),\(rect[1] + 0.55 * rect[3])]]"
        let drawForms = [
            #"{"kind":"drawFace","pixels":\#(triUV),"view":\#(viewJSON)}"#,
            #"{"kind":"drawFace","uv":\#(triUV),"sheet":\#(sheetJSON),"picture":"right"}"#,
            #"{"kind":"drawFace","imagePixels":\#(triPx),"sheet":\#(sheetJSON)}"#,
            #"{"kind":"drawFace","pixels":\#(triPx),"sheet":\#(sheetJSON)}"#,
        ]
        var refPos: [[Double]]?
        for edit in drawForms {
            _ = try send(session, #"{"op":"shapeEdits","name":"cage","action":"set","edits":[\#(edit)]}"#)
            let topo = try send(session, #"{"op":"shapeTopology","name":"cage","select":{"kind":"all","element":"vertex"}}"#)
            guard case .array(let rows)? = try topo.at("/selection/positions") else {
                return XCTFail("missing drawFace positions")
            }
            let pos = try rows.map { row -> [Double] in
                guard case .array(let coords) = row else { throw XCTSkip("invalid row") }
                return coords.compactMap(\.number)
            }
            if let rp = refPos {
                XCTAssertEqual(pos.count, rp.count)
                for (a, b) in zip(pos, rp) {
                    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: 1e-5) }
                }
            } else { refPos = pos }
        }

        // Error messages name accepted forms and reject conflicting or pixel-scale `pixels` with `view`.
        let conflict = try send(session, #"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.05},"path":{"uv":[[0.5,0.5]],"pixels":[[0.5,0.5]],"view":\#(viewJSON)}}]}"#, ok: false)
        let cMsg = String(describing: try XCTUnwrap(try conflict.at("/message")))
        XCTAssertTrue(cMsg.contains("uv") && cMsg.contains("imagePixels") && cMsg.contains("pixels"), cMsg)
        let hugePix = try send(session, #"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.05},"path":{"pixels":[[400,200]],"view":\#(viewJSON)}}]}"#, ok: false)
        let hMsg = String(describing: try XCTUnwrap(try hugePix.at("/message")))
        XCTAssertTrue(hMsg.contains("imagePixels"), hMsg)

        // Paint document parity across all coordinate forms.
        _ = try send(session, #"{"op":"shape","name":"pBox","kind":"box","radius":0.5,"height":1,"edits":[{"kind":"uvUnwrap"}]}"#)
        let pCreated = try send(session, ##"{"op":"paintSurface","name":"P","source":"pBox","width":256,"base":{"color":"#000000"},"layers":[{"name":"L","kind":"paint"}],"show":{"views":["front","right"],"width":800,"height":400}}"##)
        let pRaw = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(pCreated)) as! [String: Any]
        let pPics = pRaw["pictures"] as! [[String: Any]]
        let pRight = pPics.first { ($0["name"] as? String) == "right" }!
        let pView = pRight["view"] as! [String: Any]
        let pRect = pRight["rect"] as! [Double]
        let pSheetJSON = try encodeJSON(pPics)
        let pViewJSON = try encodeJSON(pView)
        let px = pRect[0] + 0.5 * pRect[2], py = pRect[1] + 0.5 * pRect[3]
        let pvw = pView["width"] as! Double, pvh = pView["height"] as! Double

        let paintPaths: [(String, String)] = [
            ("pixView", #"{"pixels":[[0.5,0.5]],"view":\#(pViewJSON)}"#),
            ("uvView", #"{"uv":[[0.5,0.5]],"view":\#(pViewJSON)}"#),
            ("uvSheet", #"{"uv":[[0.5,0.5]],"sheet":\#(pSheetJSON),"picture":"right"}"#),
            ("imgView", #"{"imagePixels":[[\#(0.5 * pvw),\#(0.5 * pvh)]],"view":\#(pViewJSON)}"#),
            ("imgSheet", #"{"imagePixels":[[\#(px),\#(py)]],"sheet":\#(pSheetJSON)}"#),
            ("pixSheet", #"{"pixels":[[\#(px),\#(py)]],"sheet":\#(pSheetJSON)}"#),
        ]
        var refPaintColor: Data?
        for (i, (label, path)) in paintPaths.enumerated() {
            let docName = "P\(i)"
            _ = try send(session, ##"{"op":"paintSurface","name":"\##(docName)","source":"pBox","width":256,"base":{"color":"#000000"},"layers":[{"name":"L","kind":"paint"}]}"##)
            _ = try send(session, ##"{"op":"paintStrokes","name":"\##(docName)","layer":"L","strokes":[{"path":\##(path),"brush":{"radius":0.15,"strength":1,"hardness":0.9},"values":{"color":"#ff0000"}}]}"##)
            let flat = try send(session, #"{"op":"flattenPaint","name":"\#(docName)"}"#)
            guard case .string(let relColor)? = try flat.at("/maps/\(docName)~1color") else {
                return XCTFail("missing flattened color map for \(label)")
            }
            let colorBytes = try Data(contentsOf: root.appendingPathComponent("Demo").appendingPathComponent(relColor.replacingOccurrences(of: "@textures/", with: "Textures/")))
            if let ref = refPaintColor { XCTAssertEqual(colorBytes, ref, "paintStrokes \(label) color PNG differs") }
            else { refPaintColor = colorBytes }
        }

        // Paint dots + curved rejected; depth without paintThrough rejected.
        _ = try send(session, ##"{"op":"paintStrokes","name":"P","layer":"L","strokes":[{"dots":true,"path":{"points":[[0,0,0.5],[0.1,0,0.5]],"curved":true},"brush":{"radius":0.05,"strength":1},"values":{"color":"#ff0000"}}]}"##, ok: false)
        _ = try send(session, ##"{"op":"paintStrokes","name":"P","layer":"L","strokes":[{"depth":0.02,"path":{"points":[[0,0,0.5]]},"brush":{"radius":0.05,"strength":1},"values":{"color":"#ff0000"}}]}"##, ok: false)
    }

    // MARK: - Items 1 & 5: Fenling retopo sweep & organic UV unwrap

    func testFenlingRetopoClosedAcrossQuadCountsAndOrganicUV() throws {
        let (root, session) = try makeProjectSession()
        defer { try? FileManager.default.removeItem(at: root) }

        let scriptURL = Self.repoRoot.appendingPathComponent("Examples/Models/SculptedCreature.jsonl")
        let raw = try String(contentsOf: scriptURL, encoding: .utf8)
        for line in raw.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            _ = try send(session, line)
            if trimmed.contains(#""op":"sculptProbe""#) { break }
        }

        var cage2400First: JSON?
        for quads in stride(from: 2000, through: 3000, by: 100) {
            let name = "cage\(quads)"
            let r = try send(session, #"{"op":"retopologizeMesh","name":"\#(name)","source":"fenlingSculpt","quads":\#(quads),"symmetry":"x","as":"shape","target":true}"#)
            XCTAssertEqual(try r.at("/closed"), .bool(true), "quads \(quads) must be closed")
            XCTAssertEqual(try num(r, "/unclosedEdges"), 0, "quads \(quads) unclosedEdges")
            XCTAssertNil(try r.at("/warning"), "quads \(quads) unexpected warning")
            XCTAssertEqual(try num(r, "/triangles"), 0, "quads \(quads) triangles")
            let info = try send(session, #"{"op":"retopologyInfo","name":"\#(name)"}"#)
            XCTAssertEqual(try info.at("/allQuads"), .bool(true), "quads \(quads) allQuads")
            XCTAssertEqual(try num(info, "/openEdges"), 0, "quads \(quads) openEdges")
            let topo = try send(session, #"{"op":"shapeTopology","name":"\#(name)"}"#)
            XCTAssertEqual(try topo.at("/topology/closed"), .bool(true), "quads \(quads) topology.closed")
            XCTAssertEqual(try num(topo, "/topology/boundaryEdges"), 0, "quads \(quads) boundaryEdges")
            XCTAssertEqual(try num(topo, "/topology/euler"), 2, "quads \(quads) Euler characteristic")
            if quads == 2400 { cage2400First = r }
        }

        // Determinism on 2400.
        let r2 = try send(session, #"{"op":"retopologizeMesh","name":"cage2400b","source":"fenlingSculpt","quads":2400,"symmetry":"x","as":"shape"}"#)
        XCTAssertEqual(try r2.at("/quads"), try cage2400First?.at("/quads"))
        XCTAssertEqual(try r2.at("/vertices"), try cage2400First?.at("/vertices"))
        XCTAssertEqual(try r2.at("/distance"), try cage2400First?.at("/distance"))

        // Organic UV unwrap on the 2500-quad cage.
        let editReply = try send(session, #"{"op":"shapeEdits","name":"cage2500","action":"append","edits":[{"kind":"uvUnwrap","mode":"organic"}]}"#)
        let islands = try num(editReply, "/uv/islands")
        let stretch = try num(editReply, "/uv/stretch")
        let coverage = try num(editReply, "/uv/coverage")
        XCTAssertLessThanOrEqual(islands, 30, "Fenling organic islands")
        XCTAssertLessThan(stretch, 1.1, "Fenling organic stretch")
        XCTAssertGreaterThan(coverage, 0.35, "Fenling organic coverage")
        XCTAssertEqual(try num(editReply, "/uv/overlap"), 0, accuracy: 1e-6)
        XCTAssertEqual(try num(editReply, "/uv/flipped"), 0)
        XCTAssertEqual(try num(editReply, "/uv/outside"), 0)

        let infoAfter = try send(session, #"{"op":"retopologyInfo","name":"cage2500"}"#)
        XCTAssertEqual(try infoAfter.at("/allQuads"), .bool(true), "organic unwrap must keep all quads")
    }
}
