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
        /// Wall time of the request, seconds.
        let seconds: Double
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
            session.onRender = { frame, settings, _ in image = frame.png(settings: settings, compress: true) }
            let started = Date()
            let response = try session.execute(Data(request.utf8))
            let seconds = Date().timeIntervalSince(started)
            session.onRender = nil
            let decoded = try JSONDecoder().decode(JSON.self, from: response.response)
            guard response.ok, let reply = try decoded.at("/result") else {
                throw Fault("Line \(number + 1) was refused: \(String(decoding: response.response, as: UTF8.self))")
            }
            steps.append(Step(line: number + 1, request: request, reply: reply, image: image, seconds: seconds))
        }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

final class SculptScriptTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    private func run(_ fixture: String) throws -> SculptScript {
        var script = try SculptScript()
        try script.run(String(contentsOf: Self.fixtures.appendingPathComponent(fixture), encoding: .utf8))
        return script
    }

    private func vector(_ value: JSON?, _ pointer: String) throws -> V3 {
        guard case .array(let items)? = try value?.at(pointer), items.count == 3 else { throw Fault("no vector at \(pointer)") }
        let numbers = try items.map { try XCTUnwrap($0.number) }
        return V3(Float(numbers[0]), Float(numbers[1]), Float(numbers[2]))
    }

    private func number(_ value: JSON?, _ pointer: String) throws -> Float {
        Float(try XCTUnwrap(try value?.at(pointer)?.number, pointer))
    }

    /// The head an agent sculpted from a sphere, replayed request by request.
    func testAgentHeadScript() throws {
        let script = try run("sculpt-agent-head.jsonl")
        defer { script.remove() }
        XCTAssertEqual(script.steps.count, 21)
        // Every request that asked for a picture got one.
        XCTAssertEqual(script.steps.filter { $0.image != nil }.count, 9)
        let info = script.steps.last?.reply
        XCTAssertEqual(try info?.at("/closed"), .bool(true))
        XCTAssertEqual(try info?.at("/symmetry/x/symmetric"), .bool(true))
        XCTAssertLessThan(try number(info, "/symmetry/x/largest"), 0.0002)
        XCTAssertEqual(Double(try number(info, "/faces")), 130_000, accuracy: 10_000)
        XCTAssertEqual(try number(info, "/meanEdge"), 0.001, accuracy: 0.0001)
        // Skull, neck, its cut, eyes, ears, nose and nostrils each in a group of its own.
        guard case .array(let groups)? = try info?.at("/groups") else { return XCTFail("no groups") }
        XCTAssertEqual(groups.count, 7)
        // Proportions: eyes about halfway down from crown to chin and one eye apart, the nose tip
        // in front of the brow, the mouth below the nose, the ears behind the eyes and level with the nose.
        let crown = try number(info, "/high/1"), chin = try vector(info, "/landmarks/chin")
        let eye = try vector(info, "/landmarks/eyeLeft"), nose = try vector(info, "/landmarks/noseTip")
        let brow = try vector(info, "/landmarks/browMiddle"), mouth = try vector(info, "/landmarks/mouthLeft")
        let ear = try vector(info, "/landmarks/earLeft")
        XCTAssertEqual((crown - eye.y) / (crown - chin.y), 0.5, accuracy: 0.05)
        XCTAssertEqual(2 * eye.x, 0.049, accuracy: 0.005)
        XCTAssertGreaterThan(nose.z, brow.z + 0.005)
        XCTAssertLessThan(mouth.y, nose.y - 0.01)
        XCTAssertLessThan(ear.z, eye.z - 0.07)
        XCTAssertEqual(ear.y, nose.y, accuracy: 0.03)
        XCTAssertEqual(try number(info, "/high/0"), -(try number(info, "/low/0")), accuracy: 0.0005)
    }

    /// The newt an agent blocked out with forms and detailed with strokes.
    func testAgentCreatureScript() throws {
        let script = try run("sculpt-agent-creature.jsonl")
        defer { script.remove() }
        XCTAssertEqual(script.steps.count, 16)
        let info = script.steps.last?.reply
        XCTAssertNotNil(script.steps.last?.image)
        XCTAssertEqual(try info?.at("/closed"), .bool(true))
        XCTAssertEqual(try info?.at("/symmetry/x/symmetric"), .bool(true))
        XCTAssertEqual(Double(try number(info, "/faces")), 66_000, accuracy: 6_000)
        guard case .array(let groups)? = try info?.at("/groups") else { return XCTFail("no groups") }
        XCTAssertEqual(groups.count, 5)
        // Snout to tail tip, the feet on the ground beside the body, the eyes on top of the head.
        let snout = try vector(info, "/landmarks/snout"), tail = try vector(info, "/landmarks/tailTip")
        let front = try vector(info, "/landmarks/frontFootLeft"), back = try vector(info, "/landmarks/backFootLeft")
        let eye = try vector(info, "/landmarks/eyeLeft")
        XCTAssertEqual(snout.z - tail.z, 0.435, accuracy: 0.01)
        XCTAssertLessThan(max(front.y, back.y), 0.02)
        XCTAssertGreaterThan(min(front.x, back.x), 0.1)
        XCTAssertGreaterThan(eye.y, 0.12)
        XCTAssertLessThan(try number(info, "/low/1"), 0.001)
        // One report for each of the ten detail strokes, each of which moved something.
        guard case .array(let strokes)? = try script.steps.first(where: { $0.request.contains("\"crease\"") })?.reply.at("/strokes") else {
            return XCTFail("no stroke reports")
        }
        XCTAssertEqual(strokes.count, 10)
        XCTAssertTrue(try strokes.allSatisfy { try XCTUnwrap($0.at("/moved")?.number) > 0 })
    }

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
            print("TIME \(step.line): \(String(format: "%.1f", step.seconds * 1000)) ms")
            print("LINE \(step.line): " + String(decoding: try encoder.encode(step.reply), as: UTF8.self))
        }
        print("SCRIPT TOOK \(Date().timeIntervalSince(started)) s for \(script.steps.count) requests")
    }
}
