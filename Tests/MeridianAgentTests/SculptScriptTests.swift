import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs JSONL scripts of sculpt operations the way an agent sends them, one
/// line a request, and keeps every reply and picture.
struct SculptScript {
    struct Step {
        let line: Int
        let request: String
        let reply: JSON
        /// The picture the request returned inline, if any.
        let image: Data?
    }

    let session: AgentSession
    let root: URL
    var steps: [Step] = []

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
    }

    /// Run every line that is not blank and does not start with `#`. Stops at the first refusal.
    mutating func run(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
        for (number, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let request = raw.trimmingCharacters(in: .whitespaces)
            guard !request.isEmpty, !request.hasPrefix("#") else { continue }
            var image: Data?
            session.onRender = { frame, settings, _ in image = frame.png(settings: settings) }
            let response = try session.execute(Data(request.utf8))
            session.onRender = nil
            let decoded = try JSONDecoder().decode(JSON.self, from: response.response)
            guard response.ok, let reply = try decoded.at("/result") else {
                throw Fault("Line \(number + 1) was refused: \(String(decoding: response.response, as: UTF8.self))")
            }
            steps.append(Step(line: number + 1, request: request, reply: reply, image: image))
        }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

final class SculptScriptTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    /// A workbench, not a check: with MERIDIAN_SCULPT_SCRIPT set, runs that
    /// file, writes each picture to MERIDIAN_SCULPT_OUT as <line>.png and
    /// prints the replies of lines from MERIDIAN_SCULPT_FROM on.
    func testRunScriptFromEnvironment() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MERIDIAN_SCULPT_SCRIPT"] else { throw XCTSkip("Set MERIDIAN_SCULPT_SCRIPT to run a script") }
        let out = URL(fileURLWithPath: environment["MERIDIAN_SCULPT_OUT"] ?? FileManager.default.temporaryDirectory.path)
        let from = Int(environment["MERIDIAN_SCULPT_FROM"] ?? "") ?? 0
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var script = try SculptScript()
        defer { script.remove() }
        let started = Date()
        do { try script.run(String(contentsOfFile: path, encoding: .utf8)) } catch {
            print("SCRIPT FAILED: \(error)")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for step in script.steps where step.line >= from {
            if let image = step.image { try image.write(to: out.appendingPathComponent("\(step.line).png")) }
            print("LINE \(step.line): " + String(decoding: try encoder.encode(step.reply), as: UTF8.self))
        }
        print("SCRIPT TOOK \(Date().timeIntervalSince(started)) s for \(script.steps.count) requests")
    }
}
