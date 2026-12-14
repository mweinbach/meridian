import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Every fenced JSON script in Docs/GeneratedModels.md runs, so the guide
/// cannot drift from the operations it describes. Budgets and image sizes are
/// cut down to keep the run short; the requests are otherwise as written.
final class GeneratedModelsGuideTests: XCTestCase {
    private let guide = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Docs/GeneratedModels.md").standardized

    /// The ```json blocks of the guide, each split into its requests.
    private func scripts() throws -> [[String]] {
        let text = try String(contentsOf: guide, encoding: .utf8)
        var blocks = [[String]](), current: String?
        for line in text.components(separatedBy: "\n") {
            if current == nil, line == "```json" { current = ""; continue }
            if let body = current, line == "```" { blocks.append(Self.requests(body)); current = nil; continue }
            if current != nil { current! += line + "\n" }
        }
        return blocks
    }

    /// Top-level JSON objects in a block, which may span several lines.
    private static func requests(_ body: String) -> [String] {
        var found = [String](), depth = 0, quoted = false, escaped = false, start: String.Index?
        for index in body.indices {
            let c = body[index]
            if quoted {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { quoted = false }
                continue
            }
            switch c {
            case "\"": quoted = true
            case "{": if depth == 0 { start = index }; depth += 1
            case "}":
                depth -= 1
                if depth == 0, let start { found.append(String(body[start...index])) }
            default: break
            }
        }
        return found
    }

    /// The same request with budgets and sizes capped so the test stays quick.
    private static func reduced(_ request: String) throws -> Data {
        guard var object = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any] else {
            throw XCTSkip("not an object: \(request)")
        }
        func cap(_ key: String, _ most: Int) {
            if let value = object[key] as? NSNumber, value.intValue > most { object[key] = most }
        }
        cap("triangleBudget", object["op"] as? String == "generateGrowth" ? 20_000 : 12_000)
        cap("size", 128)
        if object["op"] as? String == "generateMesh", object["form"] as? String == "plane" {
            cap("segments", 64); cap("rings", 64)
        }
        if object["op"] as? String == "scatter" { cap("count", 40) }
        return try JSONSerialization.data(withJSONObject: object)
    }

    func testEveryScriptInTheGuideRuns() throws {
        let blocks = try scripts()
        XCTAssertGreaterThanOrEqual(blocks.count, 8, "expected the guide's scripts")
        for (number, block) in blocks.enumerated() {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: root) }
            let session = try AgentSession(workspace: root)
            for request in block {
                let response = try session.execute(Self.reduced(request))
                XCTAssertTrue(response.ok, "block \(number + 1): \(request.prefix(120)) → \(String(decoding: response.response, as: UTF8.self).prefix(400))")
            }
        }
    }
}
