import Darwin
import Foundation
import Meridian

@main
struct VerifyDelivery {
    static let usage = """
    From the repository root on macOS 26 or later, first build meridian-metal beside this executable.
    Usage: meridian-verify-delivery cuts|master [--keep NEW_DIRECTORY]
    cuts     105 frames at 960×540 across five cuts, including a complete caption and sound cue
    master   all 1,920 frames at 3840×2160, reserve 20 GB free on the output volume
    Movies are temporary unless --keep names a new directory. Existing paths are never replaced.
    """

    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--help"] { print(usage); return }
        let task = Task { @MainActor in
            guard let mode = args.first.flatMap(SecondCup.Mode.init(rawValue:)),
                  args.count == 1 || (args.count == 3 && args[1] == "--keep" && !args[2].isEmpty) else {
                throw DeliveryFailure(usage)
            }
            let destination = args.count == 3 ? URL(fileURLWithPath: args[2], isDirectory: true).standardizedFileURL : nil
            try await run(mode, keep: destination)
        }
        let signals = [SIGINT, SIGTERM, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { task.cancel() }
            source.resume()
            return source
        }
        do {
            defer { for source in signals { source.cancel() } }
            try await task.value
        } catch {
            let cancelled = error is CancellationError
            let message = cancelled ? "Delivery cancelled" : "Delivery failed: \(error.localizedDescription)"
            FileHandle.standardError.write(Data((message + "\n").utf8))
            exit(cancelled ? 130 : 1)
        }
    }

    @MainActor static func run(_ mode: SecondCup.Mode, keep: URL?) async throws {
        guard #available(macOS 26, *) else { throw DeliveryFailure("Metal movie delivery requires macOS 26 or later") }
        let files = FileManager.default
        guard let executable = Bundle.main.executableURL else { throw DeliveryFailure("Cannot locate the running verifier") }
        let binary = executable.resolvingSymlinksInPath().deletingLastPathComponent()
            .appendingPathComponent("meridian-metal")
        guard files.isExecutableFile(atPath: binary.path) else {
            throw DeliveryFailure("Missing \(binary.path). Build the meridian-metal product in the same configuration first.")
        }
        let parent = keep?.deletingLastPathComponent() ?? files.temporaryDirectory
        if let keep, files.fileExists(atPath: keep.path) { throw DeliveryFailure("Refusing to replace \(keep.path). Choose a new directory.") }
        let attributes = try files.attributesOfFileSystem(forPath: parent.path)
        let required = mode == .master ? 20_000_000_000 : 500_000_000
        if let free = attributes[.systemFreeSize] as? NSNumber, free.int64Value < required {
            throw DeliveryFailure("Only \(free) bytes free in \(parent.path), budget \(required) for \(mode.rawValue). Choose another volume with --keep.")
        }
        let workspace = parent.appendingPathComponent("meridian-delivery-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer {
            do { try files.removeItem(at: workspace) }
            catch { print("Could not remove scratch directory \(workspace.path): \(error.localizedDescription)") }
        }
        print("Private delivery workspace \(workspace.path)")
        let started = Date()
        defer { reportCost(started) }
        let examples = URL(fileURLWithPath: files.currentDirectoryPath).appendingPathComponent("Examples")
        let project = try SecondCup.create(in: workspace, examples: examples)
        let master = project.appendingPathComponent(SecondCup.master)
        let job = try SecondCup.jobs(try RenderJob.decode(Data(contentsOf: master)), mode: mode)
        var source = master
        if mode == .cuts {
            source = project.appendingPathComponent("Cuts.job.json")
            try JSONEncoder().encode(job).write(to: source, options: .withoutOverwriting)
        }
        let plans = try job.plans()
        let contracts = try expectations(project: project, plans: plans)
        print("Rendering \(contracts.map(\.frames.count).reduce(0, +)) frames with \(binary.path) --job \(source.path)")
        let log = workspace.appendingPathComponent("metal.jsonl")
        try await render(binary, job: source, log: log)
        try report(log: log, contracts: contracts)

        var total = 0
        for (plan, contract) in zip(plans, contracts) {
            try Task.checkCancellation()
            let movie = project.appendingPathComponent(plan.output)
            let bytes = try movie.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let start = Date()
            do { try await MovieReader.verify(movie, against: contract) }
            catch is CancellationError { throw CancellationError() }
            catch { throw DeliveryFailure("\(plan.output): \(error.localizedDescription)") }
            print(String(format: "  Verified %lld bytes in %.2f s", Int64(bytes), Date().timeIntervalSince(start)))
            total += bytes
        }
        try Task.checkCancellation()
        if let keep {
            // Same volume, and moveItem refuses to replace even if the destination appeared while rendering.
            try files.moveItem(at: project.appendingPathComponent("Renders"), to: keep)
            print("Kept verified movies in \(keep.path)")
        }
        print("PASS \(mode.rawValue), \(plans.count) MOV(s), \(total) bytes, \(keep == nil ? "temporary" : "retained")")
    }

    /// Release the recipe session, scene and simulation before starting the GPU child.
    private static func expectations(project: URL, plans: [RenderJobPlan]) throws -> [MovieContract] {
        let game = Game(terrain: false)
        try game.openScene(at: GameProject(opening: project).sceneURL)
        return try plans.map { try SecondCup.contract(for: $0, game: game) }
    }

    private static func render(_ binary: URL, job: URL, log: URL) async throws {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = binary
        process.currentDirectoryURL = job.deletingLastPathComponent()
        process.arguments = ["--job", job.path]
        process.standardInput = FileHandle.nullDevice
        try Data().write(to: log, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        try process.run()
        defer {
            // The CLI runs directly without a shell or a nested agent process.
            // Ignored terminal signals can be inherited across exec. Stop our
            // own writer and reap it before removing its private work area.
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }
        var nextUpdate = Date().addingTimeInterval(30)
        while process.isRunning {
            try await Task.sleep(for: .milliseconds(200))
            if Date() >= nextUpdate {
                if let last = try Data(contentsOf: log).split(separator: 10).last,
                   let progress = try? JSONDecoder().decode(Event.self, from: Data(last)).progress {
                    print("\(progress.name) · \(progress.frame + 1)/\(progress.frames) written")
                } else {
                    print("Metal CLI preparing the edit or finishing the mux")
                }
                nextUpdate = Date().addingTimeInterval(30)
            }
        }
        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
            let tail = try Data(contentsOf: log).suffix(600)
            throw DeliveryFailure("meridian-metal exited \(process.terminationStatus). Check encoder availability, free space and CLI stderr. Last progress: \(String(decoding: tail, as: UTF8.self))")
        }
    }

    private struct Event: Decodable {
        let progress: RenderProgress?
        let report: RenderJobReport?
    }

    /// The writer identifies the backend and measures cost. All content checks use the MOV.
    private static func report(log: URL, contracts: [MovieContract]) throws {
        let decoder = JSONDecoder()
        var peak: RenderProgress?
        var summary: RenderJobReport?
        for line in try Data(contentsOf: log).split(separator: 10) {
            guard let event = try? decoder.decode(Event.self, from: Data(line)) else { continue }
            if let report = event.report { summary = report }
            guard let p = event.progress, contracts.indices.contains(p.item) else { continue }
            if p.seconds > (peak?.seconds ?? -1) { peak = p }
        }
        guard let summary, summary.items.count == contracts.count else {
            throw DeliveryFailure("Missing final Metal CLI report for \(contracts.count) movies. Rebuild meridian-metal and this tool together.")
        }
        for (item, contract) in zip(summary.items, contracts) {
            guard item.renderer.hasPrefix("Metal"), item.written == contract.frames.count else {
                throw DeliveryFailure("\(item.name) reported \(item.renderer), \(item.written) frames written. Expected Metal and \(contract.frames.count) frames.")
            }
            print(String(format: "%@: %@, %d frames in %.2f s", item.name, item.renderer, Int32(item.written), item.seconds))
        }
        if let peak {
            let frame = contracts[peak.item].frames.lowerBound + peak.frame + 1
            print(String(format: "Slowest CLI frame interval %.3f s at record frame %d (includes preroll)", peak.seconds, frame))
        }
    }

    private static func reportCost(_ started: Date) {
        print(String(format: "Wall time %.2f s", Date().timeIntervalSince(started)))
        var usage = rusage()
        for (who, name) in [(RUSAGE_CHILDREN, "Metal CLI"), (RUSAGE_SELF, "Verifier")] {
            if getrusage(Int32(who), &usage) == 0 {
                print(String(format: "%@ peak resident %.1f MiB", name, Double(usage.ru_maxrss) / 1_048_576))
            }
        }
    }
}
