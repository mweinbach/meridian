import Foundation

/// Portable, bounded-memory WAV bounce. Float stems retain headroom above
/// unity. The full mix uses the same blocks and final partial block as movie export.
public enum EditAudioExport {
    /// A nil stem selects the master. The half-open range counts 48 kHz
    /// stereo sample frames. Mix preroll before trimming, including on a
    /// range whose endpoints fall between ticks.
    @discardableResult
    public static func write(_ edit: Edit, game: Game, to url: URL, stem: String? = nil,
                             frames: Range<Int>? = nil, cancelled: () -> Bool = { false }) throws -> Int {
        let player = try EditPlayer(game, edit: edit)
        if let stem, edit.audioMix?.buses.contains(where: { $0.name == stem }) != true {
            throw TrackError("No stem named \(stem) in this edit")
        }
        let length = EditFrameGrid(player.edit.pictureRate).sample(at: player.duration)
        let range = frames ?? 0..<length
        guard url.isFileURL, !range.isEmpty, range.lowerBound >= 0, range.upperBound <= length else {
            throw TrackError("WAV needs a file URL and a nonempty sample range inside the edit")
        }
        guard UInt64(range.count) * 8 + 50 <= UInt64(UInt32.max) else {
            throw TrackError("This mix exceeds the RIFF size limit. Export shorter sample ranges.")
        }

        let files = FileManager.default
        let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".wav")
        try header(frames: range.count).write(to: temp, options: .withoutOverwriting)
        defer { try? files.removeItem(at: temp) }
        try append(player, to: temp, range: range, stem: stem, cancelled: cancelled)
        guard !cancelled() else { throw CancellationError() }
        if files.fileExists(atPath: url.path) { _ = try files.replaceItemAt(url, withItemAt: temp) }
        else { try files.moveItem(at: temp, to: url) }
        return range.count
    }

    private static func append(_ player: EditPlayer, to url: URL, range: Range<Int>, stem: String?,
                               cancelled: () -> Bool) throws {
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        _ = try file.seekToEnd()
        let block = EditAudioMixer.framesPerTick
        var data = Data(capacity: 64 * 1024)
        for offset in stride(from: 0, to: range.upperBound, by: block) {
            guard !cancelled() else { throw CancellationError() }
            let master = player.finished ? player.soundtrackTail() : try player.sound()
            if offset + block > range.lowerBound {
                let samples: [Float]
                if let stem {
                    guard let isolated = player.stem(stem) else { throw TrackError("Missing rendered stem \(stem)") }
                    samples = isolated
                } else {
                    samples = master
                }
                let lo = max(0, range.lowerBound - offset) * 2
                let hi = min(block, range.upperBound - offset) * 2
                #if _endian(little)
                samples.withUnsafeBytes { data.append(contentsOf: $0[(lo * 4)..<(hi * 4)]) }
                #else
                for value in samples[lo..<hi] {
                    withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
                }
                #endif
                if data.count >= 64 * 1024 {
                    try file.write(contentsOf: data)
                    data.removeAll(keepingCapacity: true)
                }
            }
            if offset + block < range.upperBound { try player.step() }
        }
        if !data.isEmpty { try file.write(contentsOf: data) }
        try file.synchronize()
    }

    private static func header(frames: Int) -> Data {
        let bytes = UInt32(frames * 8)
        var data = Data(capacity: 58)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(50 + bytes)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(18))
        append(UInt16(3)) // IEEE float
        append(UInt16(2))
        append(UInt32(EditAudioMixer.sampleRate))
        append(UInt32(EditAudioMixer.sampleRate) * 8)
        append(UInt16(8))
        append(UInt16(32))
        append(UInt16(0))
        data.append(contentsOf: "fact".utf8)
        append(UInt32(4))
        append(UInt32(frames))
        data.append(contentsOf: "data".utf8)
        append(bytes)
        return data
    }
}
