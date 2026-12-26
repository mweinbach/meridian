import Foundation
import Meridian

extension AgentSession {
    /// Export caller-supplied samples. A resolved render cannot recover the
    /// individual distances and coverages this operation needs.
    func writeDeepEXR(_ a: Arguments) throws -> any Encodable {
        let path = try expanded(a.string("path"))
        guard path.lowercased().hasSuffix(".exr") else { throw Fault("Use an .exr path") }
        let counts: [Int] = try a.array("sampleCounts").map { entry in
            guard case .integer(let count) = entry, count >= 0 else { throw Fault("sampleCounts must be nonnegative integers") }
            return count
        }
        guard case .object(let fields) = a.fields["channels"] else { throw Fault("channels must be a map of sample arrays") }
        let channels = try fields.mapValues { plane -> [Float] in
            guard case .array(let samples) = plane else { throw Fault("each channel must be an array") }
            return try samples.map { sample in
                guard let n = sample.number, Float(n).isFinite else { throw Fault("each sample must be a finite float") }
                return Float(n)
            }
        }
        let half = try Set((a.fields["half"] == nil ? [] : a.array("half")).map { value -> String in
            guard case .string(let key) = value else { throw Fault("half must list channel names") }
            return key
        })
        let part = try EXRPart(width: a.integer("width", default: 0), height: a.integer("height", default: 0),
                               sampleCounts: counts, channels: channels, half: half, tiles: a.bool("tiled", default: false) ? EXRTileSize() : nil)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".exr")
        defer { try? FileManager.default.removeItem(at: temp) }
        try OpenEXR.write([part], to: temp)
        let data = try Data(contentsOf: temp)
        try writeOutputs([path: data], overwrite: a.bool("overwrite", default: false))
        return ["path": JSON.string(path), "samples": .integer(counts.reduce(0, +)), "bytes": .integer(data.count)]
    }
}
