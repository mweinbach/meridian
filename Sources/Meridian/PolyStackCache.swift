import Foundation

/// Thread-safe, write-once box holding the cached `StackDigest` of an immutable asset.
final class DigestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: StackDigest?

    func get(_ compute: () -> StackDigest) -> StackDigest {
        lock.lock()
        if let value { lock.unlock(); return value }
        lock.unlock()
        let computed = compute()
        lock.lock()
        if let existing = value { lock.unlock(); return existing }
        value = computed
        lock.unlock()
        return computed
    }
}

/// A 128-bit content hash. Two independent 64-bit multiply-xorshift lanes;
/// keys are exact inputs reduced to this, so a stale hit would need a
/// collision of both lanes at once.
struct StackDigest: Hashable, Sendable {
    var a: UInt64 = 0x9E37_79B9_7F4A_7C15
    var b: UInt64 = 0xC2B2_AE3D_27D4_EB4F

    mutating func mix(_ x: UInt64) {
        a = (a ^ x) &* 0x100_0000_01B3
        a ^= a >> 29
        b = (b &+ x &* 0xFF51_AFD7_ED55_8CCD) ^ (b >> 31)
        b = b &* 0x94D0_49BB_1331_11EB
    }

    mutating func mix(_ x: Int) { mix(UInt64(bitPattern: Int64(x))) }
    mutating func mix(_ x: Float) { mix(UInt64(x.bitPattern)) }
    mutating func mix(_ v: V3) { mix(UInt64(v.x.bitPattern) << 32 | UInt64(v.y.bitPattern)); mix(v.z) }
    mutating func mix(_ v: V2) { mix(UInt64(v.x.bitPattern) << 32 | UInt64(v.y.bitPattern)) }
    mutating func mix(_ d: Data) {
        mix(d.count)
        var word: UInt64 = 0, n = 0
        for byte in d {
            word = word << 8 | UInt64(byte)
            n += 1
            if n == 8 { mix(word); word = 0; n = 0 }
        }
        mix(word)
    }
    mutating func mix(_ other: StackDigest) { mix(other.a); mix(other.b) }

    init() {}

    init(_ mesh: Mesh) {
        self = mesh.digestBox.get {
            var digest = StackDigest()
            digest.mix(mesh.vertices.count)
            for v in mesh.vertices { digest.mix(v.position); digest.mix(v.normal); digest.mix(v.uv) }
            for i in mesh.indices { digest.mix(UInt64(i)) }
            return digest
        }
    }

    init(_ mesh: PolyMesh) {
        self = mesh.digestBox.get {
            var digest = StackDigest()
            digest.mix(mesh.vertexCount)
            for p in mesh.positions { digest.mix(p) }
            for s in mesh.faceStart { digest.mix(s) }
            for c in mesh.corners { digest.mix(c) }
            for uv in mesh.uvs { digest.mix(uv) }
            for p in mesh.parts { digest.mix(p) }
            for e in 0..<mesh.edgeCount { digest.mix(mesh.creases[e]); digest.mix(mesh.sharp[e] ? 1 : 0) }
            for e in 0..<mesh.edgeCount where mesh.seams[e] { digest.mix(e) }
            for group in mesh.groups {
                digest.mix(Data(group.name.utf8))
                digest.mix(PolyElement.allCases.firstIndex(of: group.element)!)
                for (v, on) in group.vertices.enumerated() where on { digest.mix(v) }
                digest.mix(-1)
                for (f, on) in (group.faces ?? []).enumerated() where on { digest.mix(f) }
            }
            if let weighting = mesh.normalWeighting { digest.mix(Data(weighting.mode.utf8)); digest.mix(weighting.weight) }
            return digest
        }
    }

    init(_ texture: Texture2D) {
        self = texture.digestBox.get {
            var digest = StackDigest()
            let level = texture.levels[0]
            digest.mix(level.width)
            digest.mix(level.height)
            for p in level.pixels { digest.mix(V2(p.x, p.y)); digest.mix(V2(p.z, p.w)) }
            return digest
        }
    }
}

/// Process-wide cache of rebuilt stack prefixes. Every entry is keyed by the
/// exact base, the encoded edits up to that step and the content of every
/// input they read, so a hit returns the mesh the step would have built.
/// Changing a late edit therefore reruns only from the first changed step.
public final class PolyStackCache: @unchecked Sendable {
    public static let shared = PolyStackCache()

    private struct Entry {
        let mesh: PolyMesh
        let cost: Int
        var used: UInt64
    }

    private let lock = NSLock()
    private var entries: [StackDigest: Entry] = [:]
    private var cost = 0, clock: UInt64 = 0
    /// Bytes of meshes kept, roughly. Least recently used entries go first.
    public var budget = 384 << 20
    public var isEnabled = true
    public private(set) var hits = 0, misses = 0

    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        cost = 0
        hits = 0
        misses = 0
    }

    static func cost(_ mesh: PolyMesh) -> Int { mesh.vertexCount * 12 + mesh.cornerCount * 44 + mesh.faceCount * 16 + mesh.edgeCount * 8 }

    func lookup(_ key: StackDigest) -> PolyMesh? {
        lock.lock()
        defer { lock.unlock() }
        guard isEnabled, var entry = entries[key] else { return nil }
        clock += 1
        entry.used = clock
        entries[key] = entry
        hits += 1
        return entry.mesh
    }

    func store(_ mesh: PolyMesh, for key: StackDigest) {
        lock.lock()
        defer { lock.unlock() }
        guard isEnabled else { return }
        misses += 1
        let size = Self.cost(mesh)
        guard size <= budget / 4, entries[key] == nil else { return }
        clock += 1
        entries[key] = Entry(mesh: mesh, cost: size, used: clock)
        cost += size
        while cost > budget, let oldest = entries.min(by: { $0.value.used < $1.value.used }) {
            cost -= oldest.value.cost
            entries[oldest.key] = nil
        }
    }
}

extension ShapeRecipe {
    /// Run `edits[0..<upTo]` over `start`, resuming from the longest cached prefix.
    func runStack(_ start: () throws -> PolyMesh, base: StackDigest, upTo: Int, inputs: PolyModifierInputs,
                  digests: [String: StackDigest], first: Int = 0) throws -> PolyMesh {
        let stack = edits ?? [], cache = PolyStackCache.shared
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var keys = [base]
        for i in first..<upTo {
            var key = keys[keys.count - 1]
            // A disabled entry changes nothing, so it shares the key of the step before it.
            // It is still checked here, since a cache hit would never reach it.
            guard !stack[i].disabled else {
                do { try stack[i].validate() } catch { throw ModelingError("Edit \(i) (\(stack[i].kind)): \(error)") }
                keys.append(key)
                continue
            }
            key.mix(try encoder.encode(stack[i]))
            if stack[i].kind == "multires" { key.mix(inputs.forRender ? 1 : 0) }
            for reference in ShapeRecipe(kind: kind, edits: [stack[i]]).references {
                let name: String
                switch reference.kind {
                case .operand: name = PolyModifierInputs.key(reference.name, reference.part)
                case .texture: name = "t:" + reference.name
                case .multires: name = "m:" + reference.name
                case .curve: name = "c:" + reference.name
                }
                key.mix(digests[name] ?? StackDigest())
            }
            keys.append(key)
        }
        var done = keys.count - 1, mesh: PolyMesh?
        while done >= 0 {
            if let hit = cache.lookup(keys[done]) { mesh = hit; break }
            done -= 1
        }
        if mesh == nil {
            mesh = try start().settledStart(inputs)
            done = 0
            cache.store(mesh!, for: keys[0])
        }
        for k in done..<(keys.count - 1) {
            let i = first + k, edit = stack[i]
            do { mesh = try mesh!.applying(edit, inputs: inputs) }
            catch { throw ModelingError("Edit \(i) (\(edit.kind)): \(error)") }
            cache.store(mesh!, for: keys[k + 1])
        }
        return mesh!
    }
}

extension ShapeRecipe {
    /// Weld `start` into polygons, or take it as it is, and run the stack through
    /// the prefix cache. A leading `repair` mends a triangle mesh before welding,
    /// so a source whose winding or duplicate faces would stop the weld still loads.
    func modeled(_ start: ShapeStart, inputs: PolyModifierInputs, upTo: Int) throws -> PolyMesh {
        var plain = self
        plain.edits = nil
        plain.base = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var base = StackDigest()
        base.mix(try encoder.encode(plain))
        var digests: [String: StackDigest] = [:]
        for (key, mesh) in inputs.operands { digests[key] = StackDigest(mesh) }
        for (key, map) in inputs.textures { digests["t:" + key] = StackDigest(map) }
        for (key, m) in inputs.multires {
            var d = StackDigest()
            d.mix(Data(m.key.utf8))
            digests["m:" + key] = d
        }
        for (key, curve) in inputs.curves {
            var d = StackDigest()
            d.mix(try encoder.encode(curve))
            digests["c:" + key] = d
        }
        // Under a retopology target every step lands on its surface, so its content keys them all.
        if let target = retopology { base.mix(digests[PolyModifierInputs.key(target.target, target.part)] ?? StackDigest()) }
        switch start {
        case .polygons(let polygons):
            base.mix(0x706F_6C79)
            base.mix(StackDigest(polygons))
            return try runStack({ polygons }, base: base, upTo: upTo, inputs: inputs, digests: digests)
        case .mesh(let mesh):
            if kind == "mesh" { base.mix(StackDigest(mesh)) }
            if let lead = edits?.first, lead.kind == "repair", !lead.disabled, upTo > 0 {
                base.mix(try encoder.encode(lead))
                return try runStack({
                    do {
                        try lead.validate()
                        return try PolyMesh(try mesh.repaired(lead.repairOptions).mesh)
                    } catch { throw ModelingError("Edit 0 (repair): \(error)") }
                }, base: base, upTo: upTo, inputs: inputs, digests: digests, first: 1)
            }
            return try runStack({ try PolyMesh(mesh) }, base: base, upTo: upTo, inputs: inputs, digests: digests)
        }
    }
}
