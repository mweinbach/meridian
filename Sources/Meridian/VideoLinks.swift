import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// The path stays in SceneAsset. Keeping the original timing here lets an
/// editor reopen a cut offline without deriving trims or sound from a proxy.
public struct VideoLink: Codable, Sendable, Equatable {
    public let sourceSHA256: String
    public let info: VideoInfo
    public internal(set) var proxySHA256: String?
    public internal(set) var previewProxy = false

    static func cachePath(_ digest: String) throws -> String {
        guard digest.utf8.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw TrackError("invalid movie fingerprint")
        }
        return ".meridian-proxies/\(digest).mov"
    }

    func hasLocalProxy(in root: URL) -> Bool {
        guard let proxySHA256, let url = try? SceneAsset.resolve(Self.cachePath(proxySHA256), root: root) else { return false }
        return FileManager.default.isReadableFile(atPath: url.path)
    }

    func validate() throws {
        _ = try Self.cachePath(sourceSHA256)
        if let proxySHA256 { _ = try Self.cachePath(proxySHA256) }
        guard (1...16384).contains(info.width), (1...16384).contains(info.height), (1...5_184_000).contains(info.ticks),
              info.fps.isFinite, info.fps >= 0, !previewProxy || proxySHA256 != nil else {
            throw TrackError("invalid offline movie metadata")
        }
    }
}

/// Digest verification happens when linking or opening. Playback only checks
/// file identity, size and modification time, including replacement in place.
struct VideoStamp: Equatable, Sendable {
    let size, number: UInt64
    let modified: Date

    init(_ url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, let date = attributes[.modificationDate] as? Date else {
            throw TrackError("Expected a regular movie file at \(url.lastPathComponent)")
        }
        self.size = size.uint64Value
        modified = date
        number = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
    }

    static func digest(_ url: URL) throws -> String {
        #if canImport(CryptoKit)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        return try RenderDigest.file(url)
        #endif
    }
}

public struct VideoStatus: Equatable, Sendable {
    public enum Source: String, Sendable { case online, missing, changed }
    public enum Proxy: String, Sendable { case none, ready, missing, stale }
    public let source: Source
    public let proxy: Proxy
    public let proxyInfo: VideoInfo?
    public let previewEnabled: Bool
    public var usesProxy: Bool { previewEnabled && proxy == .ready }
}

struct VideoMedia: Sendable {
    let url: URL
    let info: VideoInfo
    let original, proxy: VideoFile?
    let link: VideoLink?
    let proxyURL: URL?

    init(_ url: URL, key: String, path: String, link: VideoLink?, root: URL, previous: VideoMedia? = nil) throws {
        self.url = url
        self.link = link
        do {
            guard let link else {
                // Old scenes retain strict import and missing-file behavior.
                guard FileManager.default.isReadableFile(atPath: url.path) else {
                    throw TrackError("Missing original. Restore the file or relink the asset.")
                }
                let file = try VideoFile(url)
                original = file
                info = file.info
                proxy = nil
                proxyURL = nil
                return
            }
            try link.validate()
            info = link.info
            // An offline or externally replaced source must not change the
            // duration of a saved edit on open. Only an explicit relink can.
            if let known = previous?.original, known.url == url, previous?.link?.sourceSHA256 == link.sourceSHA256,
               known.stamp == (try? VideoStamp(url)) {
                // Switching preview resolution must not hash a long original
                // again or stall Studio waiting for a new metadata probe.
                original = known
            } else if FileManager.default.isReadableFile(atPath: url.path), try VideoStamp.digest(url) == link.sourceSHA256 {
                let file = try VideoFile(url)
                original = file
            } else { original = nil }
            if let original {
                guard original.info.ticks == info.ticks, original.info.width == info.width, original.info.height == info.height,
                      original.info.hasAudio == info.hasAudio else { throw TrackError("inconsistent source metadata") }
            }
            if let digest = link.proxySHA256 {
                let cache = try SceneAsset.resolve(VideoLink.cachePath(digest), root: root)
                proxyURL = cache
                if let old = previous?.proxy, old.url == cache, old.stamp == (try? VideoStamp(cache)),
                   previous?.link?.sourceSHA256 == link.sourceSHA256 { proxy = old }
                else if (try? VideoStamp.digest(cache)) == digest, let file = try? VideoFile(cache),
                   file.matchesPreview(of: info) { proxy = file }
                else { proxy = nil }
            } else {
                proxyURL = nil
                proxy = nil
            }
        } catch {
            throw TrackError("Cannot open video '\(key)' at \(path): \(error)")
        }
    }

    /// A Save As publishes the copies before rebinding the live library. Even
    /// a destination that disappeared during the move must shed old URLs.
    init(relocating previous: VideoMedia, key: String, asset: SceneAsset, root: URL) {
        if let destination = try? SceneAsset.resolve(asset.path, root: root),
           let reopened = try? VideoMedia(destination, key: key, path: asset.path,
                                          link: asset.videoLink, root: root, previous: previous) {
            self = reopened
            return
        }
        url = root.appendingPathComponent(asset.path)
        info = previous.info
        link = asset.videoLink
        original = nil
        proxy = nil
        proxyURL = nil
    }

    var status: VideoStatus {
        let stamp = try? VideoStamp(url)
        let source: VideoStatus.Source = stamp == nil ? .missing : (stamp == original?.stamp ? .online : .changed)
        let state: VideoStatus.Proxy
        if let proxyURL {
            if let current = try? VideoStamp(proxyURL) {
                state = source != .changed && proxy?.stamp == current ? .ready : .stale
            } else { state = .missing }
        } else { state = .none }
        return VideoStatus(source: source, proxy: state, proxyInfo: proxy?.info, previewEnabled: link?.previewProxy == true)
    }

    func file(forPreview preview: Bool, key: String) throws -> VideoFile {
        let state = status
        if preview, state.usesProxy, let proxy { return proxy }
        if state.source == .online, let original { return original }
        let issue = state.source == .missing ? "Missing original" : "Changed original"
        let detail = preview ? "Preview proxy is \(state.proxy.rawValue)\(state.previewEnabled ? "" : " (disabled)")."
                             : "Final output requires the original movie."
        throw TrackError("\(issue) '\(key)' at \(url.lastPathComponent). \(detail) Restore the file or relink the asset.")
    }
}

extension VideoFile {
    func matchesPreview(of source: VideoInfo) -> Bool {
        info.width <= source.width && info.height <= source.height &&
        (info.width < source.width || info.height < source.height) &&
        info.ticks == source.ticks && info.hasAudio == source.hasAudio &&
        (source.color?.permitsByteFallback == true || (info.color?.transfer == source.color?.transfer &&
                                                        info.color?.primaries == source.color?.primaries))
    }
}

extension SceneAsset {
    /// Explicitly identify a source by content. A byte-identical relocation
    /// preserves the proxy. A deliberate replacement invalidates it.
    public static func video(path: String, root: URL, relinking previous: SceneAsset? = nil,
                             allowReplacement: Bool = false) throws -> SceneAsset {
        let url = try resolve(path, root: root)
        let file = try VideoFile(url)
        let hash = try VideoStamp.digest(url)
        var made = SceneAsset(kind: "video", path: path)
        if let old = previous?.videoLink, old.sourceSHA256 == hash {
            made.videoLink = old
        } else {
            if let previous, !allowReplacement {
                let existing = try resolve(previous.path, root: root)
                guard previous.videoLink == nil, (try? VideoStamp.digest(existing)) == hash else {
                    throw TrackError("Different source for \(path). Choose the matching original or explicitly replace the footage.")
                }
            }
            made.videoLink = VideoLink(sourceSHA256: hash, info: file.info)
        }
        return made
    }

    public func previewingVideoProxy(_ enabled: Bool) throws -> SceneAsset {
        guard videoLink?.proxySHA256 != nil else { throw TrackError("Create a preview proxy first") }
        var next = self
        next.videoLink?.previewProxy = enabled
        return next
    }
}

extension Game {
    public func videoStatus(_ key: String) -> VideoStatus? { assets.videos[key]?.status }

    /// Call after a successful cross-root copy. Reopen both representations in
    /// the new root. Missing local caches are rebuildable from the new source.
    public func relocateCopiedVideos(to root: URL) {
        for (key, media) in assets.videos {
            guard let file = assets.files[key] else { continue }
            assets.videos[key] = VideoMedia(relocating: media, key: key, asset: file, root: root)
        }
    }

    /// Re-registering validates every existing trim before committing the link.
    public func relinkVideo(_ key: String, to path: String, root: URL, allowReplacement: Bool = false) throws {
        guard let previous = meridianAssets[key], previous.kind == "video" else { throw SceneError.missingAsset(key) }
        let next = try SceneAsset.video(path: path, root: root, relinking: previous, allowReplacement: allowReplacement)
        try register(next, as: key, assetRoot: root)
    }
}

extension EditPlayer {
    /// The viewport opts into proxies for one synchronous callback. Renders,
    /// including exports using this same player, request the originals.
    package func withVideoPreviews<T>(_ work: () throws -> T) rethrows -> T {
        let wasPreview = media.preview
        media.preview = true
        defer { media.preview = wasPreview }
        return try work()
    }
}
