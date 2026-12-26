import Foundation

/// Unique sampled textures in the last Metal raster frame. Logical byte
/// counts use the GPU formats. Allocations include device-specific padding.
public struct TextureResidency: Encodable, Equatable, Sendable {
    public internal(set) var budgetBytes: Int?
    public internal(set) var requestedBytes = 0
    public internal(set) var residentBytes = 0
    public internal(set) var allocatedBytes = 0
    public internal(set) var pinnedBytes = 0
    public internal(set) var entries = 0
    public internal(set) var reducedEntries = 0
    public internal(set) var uploadBytes = 0
    public internal(set) var uploads = 0
    /// Subsets of the totals, reserved solely for an upcoming camera.
    public internal(set) var prefetchedBytes = 0
    public internal(set) var prefetchUploadBytes = 0
}

extension Texture2D.Level {
    var metalBytes: Int {
        switch storage {
        case .linear: count * 8     // RGBA16Float
        case .rgba8, .tiled: count * 4
        case .gray16: count * 2
        }
    }
}

/// Collect requests across views before making any allocation. A map can
/// serve many meshes, or appear both as an authored map and a pinned atlas.
struct TextureDemand {
    private struct Request {
        let asset: Texture2D
        var extent: Float
    }

    let budget: Int
    private var indices = [ObjectIdentifier: Int]()
    private var requests: [Request] = []

    init(budgetMiB: Int) {
        budget = min(16_384, max(1, budgetMiB)) * 1_048_576
    }

    mutating func pin(_ asset: Texture2D?) { request(asset, pixels: .infinity) }

    private mutating func request(_ asset: Texture2D?, pixels: Float) {
        guard let asset else { return }
        let key = ObjectIdentifier(asset)
        if let i = indices[key] {
            requests[i].extent = max(requests[i].extent, pixels)
        } else {
            indices[key] = requests.count
            requests.append(Request(asset: asset, extent: asset.levels.count == 1 ? .infinity : pixels))
        }
    }

    mutating func include(_ draws: [Draw], camera: Camera, height: Int) {
        let focal = 0.5 * Float(height) / camera.verticalExtent
        let forward = camera.forward
        for draw in draws where draw.mesh.indexCount > 0 {
            pin(draw.irradiance?.texture)
            let m = draw.material
            guard m.albedo != nil || m.normalMap != nil || m.orm != nil || m.emissionMap != nil || m.hasPrincipledMaps else { continue }
            // The sea addresses explicit mip levels and the landscape uses
            // several unrelated scales on one chart. Do not change either.
            let pixels: Float
            switch m.kind {
            case .water, .terrain, .whitewater, .rain: pixels = .infinity
            default:
                // The asset pivot may be far outside an imported mesh part.
                // Use the nearest depth of its oriented bounds. Request two
                // texels per pixel of the projected diagonal for oblique UVs.
                let b = draw.mesh.bounds
                let center = draw.transform((b.high + b.low) * 0.5)
                let size = (b.high - b.low) * draw.scale
                let span = size * draw.unrotate(forward)
                let near = dot(center, forward) - 0.5 * pointwiseMax(span, -span).sum()
                pixels = 2 * focal * length(size) / (camera.isOrthographic ? 1 : max(camera.near, near))
            }
            request(m.albedo, pixels: m.alphaCutoff > 0 ? .infinity : pixels)
            request(m.normalMap, pixels: pixels)
            request(m.orm, pixels: pixels)
            request(m.emissionMap, pixels: pixels)
            request(m.clearcoatMap, pixels: pixels)
            request(m.sheenMap, pixels: pixels)
            request(m.transmissionMap, pixels: pixels)
            request(m.opacityMap, pixels: pixels)
        }
    }

    func pinned(_ id: ObjectIdentifier) -> Bool {
        guard let i = indices[id] else { return true }
        return requests[i].extent == .infinity
    }

    /// Reserve all tails and explicit pins first. Rank expansions by the
    /// ratio between required and available texels. A retained level gets
    /// 25 percent headroom to keep small camera motions from reuploading it.
    func choose(previous: (ObjectIdentifier) -> Int?) -> [ObjectIdentifier: Int] {
        struct Upgrade {
            let index, level: Int
            let priority: Float
        }
        var available = budget
        var result = [ObjectIdentifier: Int]()
        var upgrades = [Upgrade]()
        var upgradeCost = 0
        result.reserveCapacity(requests.count)
        for (i, request) in requests.enumerated() {
            let levels = request.asset.levels
            let id = ObjectIdentifier(request.asset)
            if request.extent == .infinity {
                result[id] = 0
                for level in levels { available -= level.metalBytes }
                continue
            }
            let last = levels.count - 1
            result[id] = last
            available -= levels[last].metalBytes
            let prior = previous(id) ?? last
            for level in (0..<last).reversed() {
                let coarse = levels[level + 1]
                let demand = max(64, request.extent * (level >= prior ? 1.25 : 1))
                let priority = demand / Float(max(coarse.width, coarse.height))
                if priority <= 1 { break }
                upgrades.append(Upgrade(index: i, level: level, priority: priority))
                upgradeCost += levels[level].metalBytes
            }
        }
        // Requests are already coarse-to-fine. Sorting is only needed if
        // multiple expansions have to compete for the remaining space.
        if upgradeCost > available {
            upgrades.sort {
                if $0.priority != $1.priority { return $0.priority > $1.priority }
                if $0.index != $1.index { return $0.index < $1.index }
                return $0.level > $1.level
            }
        }
        for item in upgrades {
            let map = requests[item.index].asset, id = ObjectIdentifier(map)
            let cost = map.levels[item.level].metalBytes
            if cost <= available && result[id] == item.level + 1 {
                result[id] = item.level
                available -= cost
            }
        }
        return result
    }
}

#if canImport(MetalKit)
import MetalKit

extension RenderScene {
    /// Test the existing draw bounds in the incoming camera's coordinate
    /// system, without posing the scene or advancing any of its clocks.
    func upcomingTextures(aspect: Float) -> [Texture2D] {
        guard textureBudgetMiB == nil, let eye = upcomingCamera else { return [] }
        var result = [Texture2D]()
        var seen = Set<ObjectIdentifier>()
        func gather(_ view: Camera) {
            let y = view.verticalExtent, x = y * aspect
            let nx = view.isOrthographic ? 1 : sqrtf(1+x*x), ny = view.isOrthographic ? 1 : sqrtf(1+y*y)
            let delta = V3(camera.position - view.position)
            let forward = view.forward, right = view.right, up = view.up
            for draw in allDraws {
                let m = draw.material
                guard m.albedo != nil || m.normalMap != nil || m.orm != nil || m.emissionMap != nil || m.hasPrincipledMaps else { continue }
                let p = draw.offset + delta, r = draw.radius, z = dot(p,forward)
                guard z + r >= view.near, z - r <= view.far,
                      abs(dot(p,right)) <= x*(view.isOrthographic ? 1 : z) + r*nx, abs(dot(p,up)) <= y*(view.isOrthographic ? 1 : z) + r*ny else { continue }
                for map in [m.albedo, m.normalMap, m.orm, m.emissionMap,
                            m.clearcoatMap, m.sheenMap, m.transmissionMap, m.opacityMap] {
                    if let map, seen.insert(ObjectIdentifier(map)).inserted { result.append(map) }
                }
            }
        }
        func include(_ eye: Camera) {
            gather(eye)
            guard let level = waterLevel, eye.position.y > level, ocean?.reflections != false else { return }
            var mirror = eye
            mirror.position.y = 2 * level - eye.position.y
            mirror.pitch = -eye.pitch
            gather(mirror)
        }
        include(eye)
        if let returnCamera { include(returnCamera) }
        return result
    }
}

/// A tail upload has a new immutable Metal texture. Classic command buffers
/// and the three direct submission slots retain old allocations in flight.
struct MetalTextureCache {
    private final class Entry {
        var upload: MetalTextureUpload
        var level: Int { upload.baseMip }
        let requested, resident: Int
        var used = false

        init(_ source: Texture2D, level: Int, device: any MTLDevice) throws {
            upload = try MetalTextureUpload(source, device: device, baseMip: level)
            requested = source.levels.reduce(0) { $0 + $1.metalBytes }
            resident = source.levels[level...].reduce(0) { $0 + $1.metalBytes }
        }
    }

    private var entries = [ObjectIdentifier: Entry]()
    private var levels = [ObjectIdentifier: Int]()
    private var demand: TextureDemand?
    private(set) var metrics = TextureResidency()

    mutating func beginFrame(_ request: TextureDemand?) {
        metrics = TextureResidency(budgetBytes: request?.budget)
        demand = request
        if let request {
            levels = request.choose { entries[$0]?.level }
            // Free demoted or invisible textures before any promotions.
            for (id, entry) in entries where levels[id] != entry.level { entries[id] = nil }
        } else {
            levels.removeAll(keepingCapacity: true)
        }
    }

    private mutating func transfer(_ asset: Texture2D, device: any MTLDevice, limit: Int) throws -> Entry {
        let id = ObjectIdentifier(asset)
        let level = levels[id] ?? 0
        let entry: Entry
        if let cached = entries[id], cached.level == level {
            entry = cached
        } else {
            entry = try Entry(asset, level: level, device: device)
            entries[id] = entry
        }
        if !entry.upload.complete, limit > 0 {
            let bytes = try entry.upload.advance(limit: limit)
            metrics.uploads += 1
            metrics.uploadBytes += bytes
        }
        if !entry.used {
            entry.used = true
            metrics.entries += 1
            metrics.requestedBytes += entry.requested
            metrics.residentBytes += entry.resident
            metrics.allocatedBytes += entry.upload.texture.allocatedSize
            if level > 0 { metrics.reducedEntries += 1 }
            if demand?.pinned(id) == true { metrics.pinnedBytes += entry.resident }
        }
        return entry
    }

    mutating func touch(_ asset: Texture2D) {
        guard !asset.isLive else { return }
        entries[ObjectIdentifier(asset)]?.used = true
    }

    mutating func resource(for asset: Texture2D, device: any MTLDevice) throws -> any MTLTexture {
        // An early cut finishes the outstanding rows before the first sample.
        try transfer(asset, device: device, limit: .max).upload.texture
    }

    /// One extra chain per frame ordinarily. A dense incoming view can
    /// span several small chains within the same bounded row transfer.
    /// An explicit project budget disables speculation altogether.
    mutating func prefetch(_ assets: [Texture2D], device: any MTLDevice,
                           prepare: (any MTLTexture) -> Void = { _ in }) {
        guard demand == nil, !assets.isEmpty else { return }
        let dense = assets.contains { $0.levels[0].metalBytes > 24 << 20 }
        let limit = min((dense ? 768 : 192) << 20, Int(ProcessInfo.processInfo.physicalMemory / 64))
        let slice = (dense ? 10 : 20) << 20
        for asset in assets where !asset.isLive {
            let cached = entries[ObjectIdentifier(asset)]
            if cached?.used == true { continue }
            let bytes = cached?.requested ?? asset.levels.reduce(0) { $0 + $1.metalBytes }
            guard metrics.prefetchedBytes + bytes <= limit else { continue }
            let available = slice - metrics.prefetchUploadBytes
            let canStart = available >= asset.levels[0].metalBytes / asset.levels[0].height &&
                (dense || metrics.prefetchUploadBytes == 0)
            if !canStart, cached?.level != 0 { continue }
            let before = metrics.uploadBytes
            guard let entry = try? transfer(asset, device:device, limit:canStart ? available : 0) else { continue }
            if entry.upload.complete { prepare(entry.upload.texture) }
            metrics.prefetchedBytes += bytes
            metrics.prefetchUploadBytes += metrics.uploadBytes-before
        }
    }

    mutating func endFrame() {
        demand = nil
        for (key, entry) in entries {
            if entry.used { entry.used = false }
            else { entries[key] = nil }
        }
    }
}
#endif
