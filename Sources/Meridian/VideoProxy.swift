import Foundation
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
import CoreMedia
#endif

extension SceneAsset {
    /// Stream a smaller, independently decodable movie to a project-local
    /// cache. Only publish the new link after validating the complete file.
    /// Register the result under the same game key as one undoable operation.
    @concurrent public func makingVideoProxy(root: URL, maximumDimension: Int = 960) async throws -> SceneAsset {
        #if canImport(AVFoundation)
        guard kind == "video", (16...2048).contains(maximumDimension) else {
            throw TrackError("Choose a movie and a preview size from 16 to 2048 pixels")
        }
        let original = try SceneAsset.resolve(path, root: root)
        let stamp = try VideoStamp(original)
        var next = videoLink == nil ? try Self.video(path: path, root: root) : self
        guard var link = next.videoLink, try VideoStamp.digest(original) == link.sourceSHA256 else {
            throw TrackError("Original changed at \(path). Relink before making a preview.")
        }
        let info = link.info
        let factor = min(0.5, Double(maximumDimension) / Double(max(info.width, info.height)))
        let width = 2 * Int((Double(info.width) * factor / 2).rounded(.down))
        let height = 2 * Int((Double(info.height) * factor / 2).rounded(.down))
        guard min(width, height) >= 2 else { throw TrackError("Movie is too small for a reduced preview.") }
        let temporary = try SceneAsset.resolve(".meridian-proxies/\(UUID().uuidString).mov", root: root)
        let files = FileManager.default
        try files.createDirectory(at: temporary.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: temporary) }
        try await Self.transcode(original, to: temporary, width: width, height: height,
                                 wide: info.color?.permitsByteFallback == false)
        try Task.checkCancellation()
        let preview = try VideoFile(temporary)
        guard preview.matchesPreview(of: info), stamp == (try VideoStamp(original)) else {
            throw TrackError("Proxy failed source timing, sound, size or color checks. Original link unchanged.")
        }
        let digest = try VideoStamp.digest(temporary)
        let cache = try SceneAsset.resolve(VideoLink.cachePath(digest), root: root)
        if files.fileExists(atPath: cache.path) {
            if (try? VideoStamp.digest(cache)) != digest {
                _ = try files.replaceItemAt(cache, withItemAt: temporary)
            }
        } else { try files.moveItem(at: temporary, to: cache) }
        link.proxySHA256 = digest
        link.previewProxy = true
        next.videoLink = link
        return next
        #else
        throw TrackError("Movie proxies require AVFoundation on an Apple platform")
        #endif
    }

    #if canImport(AVFoundation)
    /// AVFoundation streams through the compositor/encoder, including linked
    /// sound. The original track drives composition times even for VFR movies.
    private static func transcode(_ source: URL, to destination: URL, width: Int, height: Int, wide: Bool) async throws {
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw TrackError("No video stream") }
        let (size, transform, range, interval) = try await video.load(.naturalSize, .preferredTransform, .timeRange, .minFrameDuration)
        let rect = CGRect(origin: .zero, size: size).applying(transform)
        let move = CGAffineTransform(translationX: -rect.minX, y: -rect.minY)
        let scale = CGAffineTransform(scaleX: CGFloat(width) / rect.width, y: CGFloat(height) / rect.height)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, end: range.end)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
        layer.setTransform(transform.concatenating(move).concatenating(scale), at: .zero)
        instruction.layerInstructions = [layer]
        let composition = AVMutableVideoComposition()
        composition.instructions = [instruction]
        composition.renderSize = CGSize(width: width, height: height)
        composition.sourceTrackIDForFrameTiming = video.trackID
        composition.frameDuration = interval.isNumeric && interval > .zero ? interval : CMTime(value: 1, timescale: 60)
        let preset = wide ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
        guard let export = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw TrackError("This Mac or device has no compatible movie proxy encoder.")
        }
        export.videoComposition = composition
        export.timeRange = range
        if #available(macOS 15, iOS 18, *) {
            try await export.export(to: destination, as: .mov)
        } else {
            export.outputURL = destination
            export.outputFileType = .mov
            await export.export()
            guard export.status == .completed else { throw export.error ?? TrackError("Incomplete preview movie") }
        }
    }
    #endif
}
