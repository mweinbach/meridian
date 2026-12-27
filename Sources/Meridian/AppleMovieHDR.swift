#if os(macOS)
import AVFoundation
import CoreMedia
import VideoToolbox

@available(macOS 26, *)
extension AppleMovie {
    /// Stated metadata goes to the encoder, which records it in the sample
    /// description and, for HEVC, in the stream's SEI messages.
    static func videoSettings(_ codec: MovieCodec, _ transform: DisplayTransform, _ w: Int, _ h: Int, _ rate: PictureRate,
                              hdr: MovieHDR?) -> [String: Any] {
        var settings = videoSettings(codec, transform, w, h, rate)
        var properties = settings[AVVideoCompressionPropertiesKey] as? [String: Any] ?? [:]
        if let display = hdr?.mastering {
            properties[kVTCompressionPropertyKey_MasteringDisplayColorVolume as String] = Data(display.payload)
        }
        if let light = hdr?.light { properties[kVTCompressionPropertyKey_ContentLightLevelInfo as String] = Data(light.payload) }
        if !properties.isEmpty { settings[AVVideoCompressionPropertiesKey] = properties }
        return settings
    }

    /// Measured light levels are known only after the last frame, when the
    /// encoder is done. They go into the finished file's sample description:
    /// the movie header is rewritten in place and the media is not touched.
    static func stamp(_ url: URL, light: ContentLight) async throws {
        let movie = AVMutableMovie(url: url, options: nil)
        guard let track = try await movie.loadTracks(withMediaType: .video).first,
              let format = try await track.load(.formatDescriptions).first,
              var extensions = CMFormatDescriptionGetExtensions(format) as? [String: Any] else { throw Failure.incomplete }
        extensions[kCMFormatDescriptionExtension_ContentLightLevelInfo as String] = Data(light.payload)
        // A verbatim copy of the old sample description would win over the edited extensions.
        extensions[kCMFormatDescriptionExtension_VerbatimSampleDescription as String] = nil
        extensions[kCMFormatDescriptionExtension_VerbatimISOSampleEntry as String] = nil
        let size = CMVideoFormatDescriptionGetDimensions(format)
        var stamped: CMFormatDescription?
        guard CMVideoFormatDescriptionCreate(allocator: nil, codecType: CMFormatDescriptionGetMediaSubType(format),
                                             width: size.width, height: size.height, extensions: extensions as CFDictionary,
                                             formatDescriptionOut: &stamped) == noErr, let stamped else { throw Failure.incomplete }
        track.replaceFormatDescription(format, with: stamped)
        try movie.writeHeader(to: url, fileType: url.pathExtension.lowercased() == "mov" ? .mov : .mp4,
                              options: .addMovieHeaderToDestination)
    }

    /// What a movie's video track says about its mastering display and light levels.
    public static func hdr(of url: URL) async throws -> MovieHDR {
        guard let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
              let format = try await track.load(.formatDescriptions).first else { throw Failure.incomplete }
        let extensions = CMFormatDescriptionGetExtensions(format) as? [String: Any] ?? [:]
        func bytes(_ key: CFString) -> [UInt8]? { (extensions[key as String] as? Data).map { [UInt8]($0) } }
        return MovieHDR(mastering: bytes(kCMFormatDescriptionExtension_MasteringDisplayColorVolume).flatMap(MasteringDisplay.init(payload:)),
                        light: bytes(kCMFormatDescriptionExtension_ContentLightLevelInfo).flatMap(ContentLight.init(payload:)))
    }
}
#endif
