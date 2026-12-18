import Foundation

/// The binary files beside a paint document. A `.tiles` file holds a
/// flattened layer or mask: its channels and, for every tile it reached,
/// the raw 32-bit floats of that tile, little-endian. `paint.cache` holds
/// the replayed tiles of every paint layer and mask with the key of the
/// strokes they came from, so opening a document with thousands of strokes
/// reads them instead of laying every stroke again.
enum PaintTileFile {
    static let tilesMagic: [UInt8] = Array("MPTL".utf8), cacheMagic: [UInt8] = Array("MPTC".utf8)

    /// One cached plane.
    struct Entry {
        let key: UInt64
        /// How many of the layer's strokes the tiles hold.
        let strokes: Int
        let data: Data

        func plane(channels: [PaintChannel], tileCount: Int) throws -> PaintPlane {
            try PaintTileFile.read(data, channels: channels, tileCount: tileCount, place: "cache")
        }
    }

    private struct Writer {
        var data = Data()
        mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        mutating func text(_ s: String) {
            let bytes = Array(s.utf8)
            u32(UInt32(bytes.count))
            data.append(contentsOf: bytes)
        }
    }

    private struct Reader {
        let data: Data
        var at: Int
        let place: String

        init(_ data: Data, place: String) {
            self.data = data
            at = data.startIndex
            self.place = place
        }

        mutating func bytes(_ n: Int) throws -> Data {
            guard n >= 0, at + n <= data.endIndex else { throw ModelingError("\(place): the tile file is cut short") }
            defer { at += n }
            return data[at..<(at + n)]
        }

        mutating func u32() throws -> UInt32 {
            try bytes(4).enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << UInt32(8 * $1.offset) }
        }

        mutating func u64() throws -> UInt64 { UInt64(try u32()) | UInt64(try u32()) << 32 }

        mutating func text() throws -> String {
            let n = Int(try u32())
            guard n <= 4096, let s = String(data: try bytes(n), encoding: .utf8) else { throw ModelingError("\(place): a name in the tile file does not read") }
            return s
        }
    }

    /// A plane as a `.tiles` file.
    static func write(_ plane: PaintPlane) -> Data {
        var w = Writer()
        w.data.append(contentsOf: tilesMagic)
        w.u32(1)
        w.u32(UInt32(PaintAtlas.tile))
        w.u32(UInt32(plane.tiles.count))
        w.u32(UInt32(plane.channels.count))
        for channel in plane.channels { w.text(channel.rawValue) }
        let stored = plane.tiles.enumerated().filter { $0.element != nil }
        w.u32(UInt32(stored.count))
        for (t, tile) in stored {
            w.u32(UInt32(t))
            w.data.reserveCapacity(w.data.count + tile!.count * 4)
            for value in tile! { w.u32(value.bitPattern) }
        }
        return w.data
    }

    /// Read a `.tiles` file into a plane laid out for `channels`.
    static func read(_ data: Data, channels: [PaintChannel], tileCount: Int, place: String) throws -> PaintPlane {
        var r = Reader(data, place: place)
        guard Array(try r.bytes(4)) == tilesMagic, try r.u32() == 1, try r.u32() == UInt32(PaintAtlas.tile) else {
            throw ModelingError("\(place): not a paint tile file of this version")
        }
        guard Int(try r.u32()) == tileCount else { throw ModelingError("\(place): the tile file was made at another texture size") }
        let count = Int(try r.u32())
        guard count <= PaintChannel.allCases.count else { throw ModelingError("\(place): the tile file lists too many channels") }
        var stored: [PaintChannel] = []
        for _ in 0..<count {
            guard let channel = PaintChannel(rawValue: try r.text()) else { throw ModelingError("\(place): the tile file names an unknown channel") }
            stored.append(channel)
        }
        let plane = PaintPlane(channels: stored, tileCount: tileCount)
        let tiles = Int(try r.u32())
        guard tiles <= tileCount else { throw ModelingError("\(place): the tile file holds too many tiles") }
        for _ in 0..<tiles {
            let t = Int(try r.u32())
            guard t < tileCount, plane.tiles[t] == nil else { throw ModelingError("\(place): the tile file repeats or misplaces a tile") }
            let buffer = plane.ensure(t)
            let raw = try r.bytes(buffer.count * 4)
            raw.withUnsafeBytes { bytes in
                for k in 0..<buffer.count {
                    let o = 4 * k
                    let low: UInt32 = UInt32(bytes[o]) | UInt32(bytes[o + 1]) << 8
                    let high: UInt32 = UInt32(bytes[o + 2]) << 16 | UInt32(bytes[o + 3]) << 24
                    let bits = low | high
                    let v = Float(bitPattern: bits)
                    buffer[k] = v.isFinite ? v : 0
                }
            }
        }
        return stored == channels ? plane : plane.relaid(channels)
    }

    /// Cached planes by layer name, masks as "<layer>/mask".
    static func writeCache(_ entries: [(name: String, entry: Entry)]) -> Data {
        var w = Writer()
        w.data.append(contentsOf: cacheMagic)
        w.u32(1)
        w.u32(UInt32(entries.count))
        for (name, entry) in entries {
            w.text(name)
            w.u64(entry.key)
            w.u32(UInt32(entry.strokes))
            w.u32(UInt32(entry.data.count))
            w.data.append(entry.data)
        }
        return w.data
    }

    static func readCache(_ data: Data) throws -> [String: Entry] {
        var r = Reader(data, place: "paint cache")
        guard Array(try r.bytes(4)) == cacheMagic, try r.u32() == 1 else { return [:] }
        var result: [String: Entry] = [:]
        for _ in 0..<Int(try r.u32()) {
            let name = try r.text(), key = try r.u64(), strokes = Int(try r.u32()), size = Int(try r.u32())
            result[name] = Entry(key: key, strokes: strokes, data: Data(try r.bytes(size)))
        }
        return result
    }
}

extension SurfacePaintCanvas {
    /// The replay cache for every paint layer and painted mask as they stand now.
    public func replayCache() -> Data {
        var entries: [(String, PaintTileFile.Entry)] = []
        for layer in document.allLayers {
            guard let state = states[layer.name] else { continue }
            if let plane = state.content, !(layer.strokes ?? []).isEmpty {
                let strokes = layer.strokes ?? []
                entries.append((layer.name, .init(key: planeKey(strokes[...], pixels: layer.pixels, channels: plane.channels),
                                                  strokes: strokes.count, data: PaintTileFile.write(plane))))
            }
            if let plane = state.maskPaint, let strokes = layer.mask?.strokes, !strokes.isEmpty {
                entries.append((layer.name + "/mask", .init(key: planeKey(strokes[...], pixels: layer.mask?.pixels, channels: []),
                                                            strokes: strokes.count, data: PaintTileFile.write(plane))))
            }
        }
        return PaintTileFile.writeCache(entries)
    }

    /// Bake the strokes of the named layers, and of their painted masks,
    /// into `.tiles` files. The document then names those files and keeps
    /// no strokes for them; the maps do not change. Returns the files by
    /// their name beside the document.
    public func flatten(_ names: [String]) throws -> [String: Data] {
        var files: [String: Data] = [:]
        var changed = document
        var used = Set(document.allLayers.flatMap { [$0.pixels, $0.mask?.pixels] }.compactMap { $0 })
        func name(_ layer: String, _ suffix: String) -> String {
            let safe = String(layer.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
            var candidate = "layers/\(safe)\(suffix).tiles", n = 2
            while used.contains(candidate) {
                candidate = "layers/\(safe)-\(n)\(suffix).tiles"
                n += 1
            }
            used.insert(candidate)
            return candidate
        }
        for layerName in names {
            guard let layer = document.layer(layerName), let state = states[layerName] else { throw ModelingError("No layer named \(layerName)") }
            guard layer.kind == .paint || layer.mask?.painted == true else {
                throw ModelingError("layer \(layerName) has no strokes or painted mask to flatten")
            }
            var file: String?, maskFile: String?
            if layer.kind == .paint, let plane = state.content {
                let f = layer.pixels ?? name(layerName, "")
                files[f] = PaintTileFile.write(plane)
                file = f
            }
            if let plane = state.maskPaint, layer.mask?.painted == true {
                let f = layer.mask?.pixels ?? name(layerName, ".mask")
                files[f] = PaintTileFile.write(plane)
                maskFile = f
            }
            try changed.update(layerName) { l in
                if let file {
                    l.pixels = file
                    l.strokes = nil
                }
                if let maskFile {
                    l.mask?.pixels = maskFile
                    l.mask?.strokes = nil
                }
            }
        }
        document = changed
        for layerName in names {
            guard let state = states[layerName], let updated = document.layer(layerName) else { continue }
            state.definition = updated
            state.applied = 0
            state.maskApplied = 0
        }
        return files
    }

    /// Bytes of painted tiles a layer holds, and how many tiles it reached.
    public func paintedTiles(_ layer: String) -> (tiles: Int, maskTiles: Int) {
        (states[layer]?.content?.touchedTiles ?? 0, states[layer]?.maskPaint?.touchedTiles ?? 0)
    }

    /// Resident bytes of the canvas: surface layout, maps, painted tiles and generated masks.
    public var residentBytes: Int {
        let texels = atlas.tileCount * PaintAtlas.tileTexels
        var bytes = texels * (4 + 4 + 4) + texels * (4 * 4 + 2)
        for state in states.values {
            if let plane = state.content { bytes += plane.touchedTiles * plane.stride * PaintAtlas.tileTexels * 4 }
            if let plane = state.maskPaint { bytes += plane.touchedTiles * plane.stride * PaintAtlas.tileTexels * 4 }
            if state.generated != nil { bytes += texels * 4 }
        }
        return bytes
    }
}
