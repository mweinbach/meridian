import Foundation

/// Shared by the portable executable and the windowless Metal job path.
package enum RenderFarmCommand {
    package static let usage = """
      farm create DIR [--chunk FRAMES] [--workers LIMIT] [--lease SECONDS]
      farm worker DIR --id NAME [--once]
      farm status|pause|resume|cancel|verify DIR
    DIR contains job.json, shared scenes and assets. Use frames/<name>.####.png or .exr.
    """

    package static func run(_ arguments: [String],
                            renderer: (RenderJobPlan) throws -> FrameRenderer = { try FrameRenderer.portable($0) }) throws {
        var args = arguments[...]
        guard let action = args.popFirst(), let path = args.popFirst() else { throw RenderJobError(usage) }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        func emit(_ key: String, _ value: some Encodable) throws {
            let line = try encoder.encode([key: value])
            FileHandle.standardOutput.write(line + Data("\n".utf8))
        }

        let farm: RenderFarm
        if action == "create" {
            var chunk = 8, workers = 2, lease = 120
            while let flag = args.popFirst() {
                guard let raw = args.popFirst(), let value = Int(raw) else { throw RenderJobError(usage) }
                switch flag {
                case "--chunk": chunk = value
                case "--workers": workers = value
                case "--lease": lease = value
                default: throw RenderJobError(usage)
                }
            }
            farm = try RenderFarm.create(in: directory, framesPerChunk: chunk, workerLimit: workers,
                                         leaseSeconds: lease, renderer: renderer)
        } else {
            farm = try RenderFarm(directory: directory)
            if action == "worker" {
                guard args.popFirst() == "--id", let worker = args.popFirst(),
                      args.isEmpty || Array(args) == ["--once"] else { throw RenderJobError(usage) }
                let once = !args.isEmpty
                repeat {
                    let next: RenderItemReport?
                    do {
                        next = try farm.work(worker: worker, renderer: renderer) { progress in
                            try? emit("progress", progress)
                        }
                    } catch {
                        if try farm.status().mode != .running { break }
                        throw error
                    }
                    if let report = next {
                        try emit("chunk", report)
                    } else {
                        let status = try farm.status()
                        guard !once, status.mode == .running, status.completedFrames < status.totalFrames else { break }
                        // Keep an idle worker available to reclaim a crashed peer's final chunk.
                        Thread.sleep(forTimeInterval: 2)
                    }
                } while !once
            } else {
                guard args.isEmpty else { throw RenderJobError(usage) }
                switch action {
                case "status": break
                case "pause": try farm.setMode(.paused)
                case "resume": try farm.setMode(.running)
                case "cancel": try farm.setMode(.cancelled)
                case "verify": try farm.verify()
                default: throw RenderJobError(usage)
                }
            }
        }
        try emit("status", farm.status())
    }
}
