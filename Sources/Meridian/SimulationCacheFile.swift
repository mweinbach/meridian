import Foundation
#if os(Windows)
import CWindowsFiles
#endif

/// What a cache holds and how it was made. Written once, before any frame.
public struct SimulationCacheManifest: Codable, Equatable, Sendable {
    public static let format = 1
    public var format: Int
    /// SHA-256 of the start state, the source and every setting that changes frames.
    public var key: String
    public var source: SimulationCacheSource
    public var quality: SimulationQuality?
    /// Mantissa bits kept by changed Floats; nil is lossless.
    public var floatBits: Int?
    /// Every this many frames a key frame decodes on its own.
    public var keyInterval: Int
    /// Digests of each part of the start state, used to name what went stale.
    public var sections: [String: String]
    /// Absent on presentation-only and pre-event caches.
    var gameplayStart: String?
    /// Content of referenced geometry and exact starting grids, independent of sequence keys.
    /// Legacy files can still be presented, but cannot seed an edited sequence.
    var continuationKey: String? = nil
}

/// The file. A 24-byte header and the manifest come first; then one chunk
/// per frame, each with its own header and payload CRC; then, once a bake
/// session ends, an index of frame offsets and a 16-byte trailer. A file
/// cut short or damaged mid-bake has no valid trailer, so the reader walks
/// the chunks and keeps every frame before the first bad one.
enum SimulationCacheFile {
    static let magic = Array("MRDNSIMC".utf8), frameMagic = Array("FRAM".utf8), indexMagic = Array("INDX".utf8)
    static let smokeCheckpointMagic = Array("SMCK".utf8)
    static let trailerMagic = Array("MSCEND01".utf8)
    static let headerSize = 24, chunkHeaderSize = 28, trailerSize = 16

    struct Entry: Equatable {
        var offset: UInt64
        var key: Bool
    }

    struct SmokeCheckpointRef: Equatable {
        var offset: UInt64
        var frame: Int
        var codec: SimulationFrameCodec.Codec
        var stored: Int
        var raw: Int
        var crc: UInt32
    }

    static func header(_ manifest: [UInt8]) -> [UInt8] {
        var h = magic
        h.appendLE(UInt32(SimulationCacheManifest.format))
        h.appendLE(UInt32(manifest.count))
        h.appendLE(CacheCRC.of(manifest))
        h.appendLE(UInt32(0))
        return h
    }

    static func chunk(frame: Int, key: Bool, codec: SimulationFrameCodec.Codec, stored: [UInt8], raw: Int) -> [UInt8] {
        var c = frameMagic
        c.appendLE(UInt32(frame))
        c.append(key ? 0 : 1)
        c.append(codec.rawValue)
        c.appendLE(UInt16(0))
        c.appendLE(UInt32(stored.count))
        c.appendLE(UInt32(raw))
        c.appendLE(CacheCRC.of(stored))
        c.appendLE(CacheCRC.of(c))
        return c + stored
    }

    static func smokeCheckpoint(frame: Int, codec: SimulationFrameCodec.Codec, stored: [UInt8], raw: Int) -> [UInt8] {
        var c = smokeCheckpointMagic
        c.appendLE(UInt32(frame))
        c.append(0)
        c.append(codec.rawValue)
        c.appendLE(UInt16(0))
        c.appendLE(UInt32(stored.count))
        c.appendLE(UInt32(raw))
        c.appendLE(CacheCRC.of(stored))
        c.appendLE(CacheCRC.of(c))
        return c + stored
    }

    static func index(_ entries: [Entry], stats: SimulationBakeStats, at offset: UInt64) throws -> [UInt8] {
        var body = [UInt8]()
        for e in entries {
            body.appendLE(e.offset)
            body.append(e.key ? 0 : 1)
        }
        let json = Array(try JSONEncoder().encode(stats))
        var c = indexMagic
        c.appendLE(UInt32(entries.count))
        c.appendLE(UInt32(json.count))
        c.appendLE(CacheCRC.of(body + json))
        c += body + json
        c += trailerMagic
        c.appendLE(offset)
        return c
    }
}

/// Time spent baking, kept across resumed sessions.
public struct SimulationBakeStats: Codable, Equatable, Sendable {
    /// The next footstep avoids repeating the previous choice. The live mixer
    /// and event history remain host-owned. Missing on old and torn indexes.
    var lastFootfall: Footfall?
    public var seconds: Double = 0
    public var sessions: Int = 0
    public init() {}
}

/// Random access to frames, reading only what a frame needs.
final class SimulationCacheReader {
    let url: URL
    let manifest: SimulationCacheManifest
    private(set) var entries: [SimulationCacheFile.Entry] = []
    private(set) var stats = SimulationBakeStats()
    /// Bytes of frames that a reader can use; a trailing checkpoint or torn tail is past this.
    private(set) var validEnd: UInt64 = 0
    private(set) var smokeCheckpoint: SimulationCacheFile.SmokeCheckpointRef?
    private(set) var finalized = false
    let limits: SimulationCacheLimits
    private let handle: FileHandle
    let fileSize: UInt64
    /// The last few decoded frames; sub-tick blends read pairs in turn.
    private var recent: [(frame: Int, columns: SimulationColumns)] = []

    var frameCount: Int { entries.count }

    init(url: URL, limits: SimulationCacheLimits = SimulationCacheLimits()) throws {
        self.url = url
        self.limits = limits
        #if os(Windows)
        let fd = meridian_open_cache_reader(Array(url.path.utf16) + [0])
        guard fd >= 0 else { throw SimulationCacheError.invalid("No simulation cache at \(url.path)") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        #else
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw SimulationCacheError.invalid("No simulation cache at \(url.path)")
        }
        #endif
        self.handle = handle
        let size = try handle.seekToEnd()
        fileSize = size
        let read = { (offset: UInt64, count: Int) throws -> [UInt8] in
            guard offset + UInt64(count) <= size else { throw SimulationCacheError.corrupt("the file ends early") }
            try handle.seek(toOffset: offset)
            let data = try handle.read(upToCount: count) ?? Data()
            guard data.count == count else { throw SimulationCacheError.corrupt("the file ends early") }
            return Array(data)
        }
        let header = try read(0, SimulationCacheFile.headerSize)
        guard Array(header[0..<8]) == SimulationCacheFile.magic else {
            throw SimulationCacheError.corrupt("\(url.lastPathComponent) is not a Meridian simulation cache")
        }
        let version = header.readLE(UInt32.self, at: 8)
        guard version == SimulationCacheManifest.format else {
            throw SimulationCacheError.unsupported("cache format \(version) is not supported; this build reads format \(SimulationCacheManifest.format)")
        }
        let length = Int(header.readLE(UInt32.self, at: 12))
        guard length <= limits.maximumManifest else { throw SimulationCacheError.limit("the manifest is \(length) bytes") }
        let json = try read(UInt64(SimulationCacheFile.headerSize), length)
        guard CacheCRC.of(json) == header.readLE(UInt32.self, at: 16) else { throw SimulationCacheError.corrupt("manifest checksum") }
        let manifest: SimulationCacheManifest
        do { manifest = try JSONDecoder().decode(SimulationCacheManifest.self, from: Data(json)) }
        catch { throw SimulationCacheError.corrupt("the manifest does not decode: \(error)") }
        self.manifest = manifest
        guard manifest.keyInterval >= 1, manifest.keyInterval <= 10_000, (manifest.floatBits ?? 23) <= 23,
              (manifest.floatBits ?? 8) >= 4 else { throw SimulationCacheError.corrupt("manifest settings out of range") }
        let first = UInt64(SimulationCacheFile.headerSize + length)
        if try !readIndex(first: first, read: read) { try scan(from: first, read: read) }
    }

    deinit { try? handle.close() }

    private func readIndex(first: UInt64, read: (UInt64, Int) throws -> [UInt8]) throws -> Bool {
        let size = UInt64(SimulationCacheFile.trailerSize)
        guard fileSize >= first + size else { return false }
        let trailer = try read(fileSize - size, SimulationCacheFile.trailerSize)
        guard Array(trailer[0..<8]) == SimulationCacheFile.trailerMagic else { return false }
        let offset = trailer.readLE(UInt64.self, at: 8)
        guard offset >= first, offset + 16 <= fileSize - size else { return false }
        let head = try read(offset, 16)
        guard Array(head[0..<4]) == SimulationCacheFile.indexMagic else { return false }
        let count = Int(head.readLE(UInt32.self, at: 4)), statsLength = Int(head.readLE(UInt32.self, at: 8))
        guard count <= limits.maximumFrames, statsLength <= 65_536,
              offset + 16 + UInt64(count * 9 + statsLength) == fileSize - size else { return false }
        let body = try read(offset + 16, count * 9 + statsLength)
        guard CacheCRC.of(body) == head.readLE(UInt32.self, at: 12) else { return false }
        var list = [SimulationCacheFile.Entry]()
        var previous = first
        for i in 0..<count {
            let entry = SimulationCacheFile.Entry(offset: body.readLE(UInt64.self, at: i * 9), key: body[i * 9 + 8] == 0)
            guard entry.offset >= previous, entry.offset < offset, i > 0 || (entry.key && entry.offset == first) else { return false }
            previous = entry.offset + UInt64(SimulationCacheFile.chunkHeaderSize)
            list.append(entry)
        }
        var end = offset
        var checkpoint: SimulationCacheFile.SmokeCheckpointRef?
        let chunkHeader = UInt64(SimulationCacheFile.chunkHeaderSize)
        if let last = list.last {
            if let lastHead = try? read(last.offset, SimulationCacheFile.chunkHeaderSize),
               let (lastStored, _, lastKey) = try? checkHeader(lastHead, frame: list.count - 1),
               lastKey == last.key {
                let (frameEnd, overflow) = last.offset.addingReportingOverflow(chunkHeader + UInt64(lastStored))
                if !overflow, frameEnd < offset {
                    guard offset - frameEnd >= chunkHeader,
                          let cpHead = try? read(frameEnd, SimulationCacheFile.chunkHeaderSize),
                          Array(cpHead[0..<4]) == SimulationCacheFile.smokeCheckpointMagic,
                          CacheCRC.of(cpHead[0..<24]) == cpHead.readLE(UInt32.self, at: 24),
                          cpHead[8] == 0,
                          cpHead.readLE(UInt16.self, at: 10) == 0,
                          let codec = SimulationFrameCodec.Codec(rawValue: cpHead[9]),
                          let cpFrame = Int(exactly: cpHead.readLE(UInt32.self, at: 4)),
                          let cpStored = Int(exactly: cpHead.readLE(UInt32.self, at: 12)),
                          let cpRaw = Int(exactly: cpHead.readLE(UInt32.self, at: 16)),
                          list.indices.contains(cpFrame),
                          cpStored <= limits.maximumFrameBytes,
                          cpRaw <= limits.maximumFrameBytes else { return false }
                    let (cpEnd, cpOverflow) = frameEnd.addingReportingOverflow(chunkHeader + UInt64(cpStored))
                    guard !cpOverflow, cpEnd == offset else { return false }
                    checkpoint = SimulationCacheFile.SmokeCheckpointRef(
                        offset: frameEnd, frame: cpFrame, codec: codec,
                        stored: cpStored, raw: cpRaw, crc: cpHead.readLE(UInt32.self, at: 20)
                    )
                    end = frameEnd
                }
            }
        } else if first != offset {
            return false
        }
        stats = (try? JSONDecoder().decode(SimulationBakeStats.self, from: Data(body[(count * 9)...]))) ?? SimulationBakeStats()
        entries = list
        validEnd = end
        smokeCheckpoint = checkpoint
        finalized = true
        return true
    }

    /// Walk chunks from the start, keeping every one whose header and payload check out.
    private func scan(from first: UInt64, read: (UInt64, Int) throws -> [UInt8]) throws {
        var offset = first
        var list = [SimulationCacheFile.Entry]()
        while offset + UInt64(SimulationCacheFile.chunkHeaderSize) <= fileSize, list.count < limits.maximumFrames {
            guard let head = try? read(offset, SimulationCacheFile.chunkHeaderSize),
                  let (stored, _, key) = try? checkHeader(head, frame: list.count),
                  offset + UInt64(SimulationCacheFile.chunkHeaderSize + stored) <= fileSize,
                  let payload = try? read(offset + UInt64(SimulationCacheFile.chunkHeaderSize), stored),
                  CacheCRC.of(payload) == head.readLE(UInt32.self, at: 20), list.count > 0 || key else { break }
            list.append(.init(offset: offset, key: key))
            offset += UInt64(SimulationCacheFile.chunkHeaderSize + stored)
        }
        entries = list
        validEnd = offset
    }

    private func checkHeader(_ head: [UInt8], frame: Int) throws -> (stored: Int, raw: Int, key: Bool) {
        guard Array(head[0..<4]) == SimulationCacheFile.frameMagic,
              CacheCRC.of(head[0..<24]) == head.readLE(UInt32.self, at: 24) else {
            throw SimulationCacheError.corrupt("frame \(frame) has a damaged header")
        }
        guard Int(head.readLE(UInt32.self, at: 4)) == frame, head[8] <= 1,
              SimulationFrameCodec.Codec(rawValue: head[9]) != nil else {
            throw SimulationCacheError.corrupt("frame \(frame) is out of order")
        }
        let stored = Int(head.readLE(UInt32.self, at: 12)), raw = Int(head.readLE(UInt32.self, at: 16))
        guard stored <= limits.maximumFrameBytes, raw <= limits.maximumFrameBytes else {
            throw SimulationCacheError.limit("frame \(frame) is larger than \(limits.maximumFrameBytes) bytes")
        }
        return (stored, raw, head[8] == 0)
    }

    private func payload(_ frame: Int) throws -> (key: Bool, raw: [UInt8]) {
        let entry = entries[frame]
        try handle.seek(toOffset: entry.offset)
        let headData = try handle.read(upToCount: SimulationCacheFile.chunkHeaderSize) ?? Data()
        guard headData.count == SimulationCacheFile.chunkHeaderSize else { throw SimulationCacheError.corrupt("frame \(frame) is cut short") }
        let head = Array(headData)
        let (stored, raw, key) = try checkHeader(head, frame: frame)
        guard key == entry.key, entry.offset + UInt64(SimulationCacheFile.chunkHeaderSize + stored) <= validEnd else {
            throw SimulationCacheError.corrupt("frame \(frame) disagrees with the index")
        }
        let bytes = Array(try handle.read(upToCount: stored) ?? Data())
        guard bytes.count == stored, CacheCRC.of(bytes) == head.readLE(UInt32.self, at: 20) else {
            throw SimulationCacheError.corrupt("frame \(frame) fails its checksum")
        }
        let codec = SimulationFrameCodec.Codec(rawValue: head[9])!
        return (key, try SimulationFrameCodec.decompress(bytes, codec: codec, size: raw))
    }

    /// The columns of one frame, decoded forward from its key frame.
    func columns(at frame: Int) throws -> SimulationColumns {
        guard entries.indices.contains(frame) else {
            throw SimulationCacheError.range("frame \(frame) is not in the cache; it holds 0...\(entries.count - 1)")
        }
        if let hit = recent.first(where: { $0.frame == frame }) { return hit.columns }
        var start = frame
        while !entries[start].key { start -= 1 }
        var previous: SimulationColumns?
        if let near = recent.filter({ $0.frame >= start && $0.frame < frame }).max(by: { $0.frame < $1.frame }) {
            start = near.frame + 1
            previous = near.columns
        }
        for f in start...frame {
            let (key, raw) = try payload(f)
            previous = try SimulationFrameCodec.decode(raw, previous: key ? nil : previous, limits: limits)
        }
        recent.append((frame, previous!))
        if recent.count > 3 { recent.removeFirst() }
        return previous!
    }

    /// Decode the optional trailing exact `Float32` smoke checkpoint when it matches `frame`
    /// and passes CRC, decompression, layout, and scene entity bounds checks.
    func readSmokeCheckpoint(for frame: Int, matching game: Game) -> [String: SmokeGridState]? {
        guard let cp = smokeCheckpoint, cp.frame == frame,
              cp.raw >= ExactSmokeCheckpoint.headerSize,
              cp.stored <= limits.maximumFrameBytes,
              cp.raw <= limits.maximumFrameBytes else { return nil }
        let dataOffset = cp.offset + UInt64(SimulationCacheFile.chunkHeaderSize)
        guard dataOffset <= fileSize, fileSize - dataOffset >= UInt64(cp.stored) else { return nil }
        do {
            try handle.seek(toOffset: dataOffset)
            let data = try handle.read(upToCount: cp.stored) ?? Data()
            guard data.count == cp.stored else { return nil }
            let bytes = Array(data)
            guard CacheCRC.of(bytes) == cp.crc else { return nil }
            let raw = try SimulationFrameCodec.decompress(bytes, codec: cp.codec, size: cp.raw)
            return ExactSmokeCheckpoint.decode(raw, matching: game)
        } catch {
            return nil
        }
    }

    /// Bytes of the frames themselves, without header, manifest, checkpoint or index.
    var frameBytes: UInt64 { (entries.first?.offset).map { validEnd - $0 } ?? 0 }
}
