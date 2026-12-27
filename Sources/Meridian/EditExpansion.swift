import Foundation

extension Edit {
    /// Playback, stepped output, timed output and explicit flatten all use this plan.
    /// The authored spans stay one-to-one with the user's primary clips.
    package struct Resolution {
        package let authored: EditTimeline
        package let edit: Edit
        package let timeline: EditTimeline
        let pieces: [Int: [EditClip]]
    }

    package func resolved(_ sequences: [String: Cutscene], videos: [String: VideoInfo],
                          edits: [String: Edit]) throws -> Resolution {
        var resolver = EditExpansion(sequences: sequences, videos: videos, edits: edits)
        return try resolver.resolve(self, path: [])
    }

    /// Return a new primary cut. Named children, other instances and the angle
    /// decisions in the original document remain untouched.
    public func flattening(_ index: Int, sequences: [String: Cutscene], videos: [String: VideoInfo] = [:],
                           edits: [String: Edit] = [:]) throws -> Edit {
        let result = try resolved(sequences, videos: videos, edits: edits)
        guard let pieces = result.pieces[index] else { throw TrackError("Select a nested edit or multicam clip to flatten") }
        var next = self
        next.clips.replaceSubrange(index...index, with: pieces)
        return next
    }
}

private struct EditExpansion {
    let sequences: [String: Cutscene]
    let videos: [String: VideoInfo]
    let edits: [String: Edit]
    // Bound work even for a tiny visible slice of a repeatedly referenced DAG.
    var remaining = Edit.maximumClips * 8

    mutating func resolve(_ edit: Edit, path: [String]) throws -> Edit.Resolution {
        guard path.count <= 8 else { throw TrackError("Nested edits are limited to eight levels") }
        guard edit.clips.count <= Edit.maximumClips, edit.clips.count <= remaining else {
            throw TrackError("Too many clips while expanding nested edits")
        }
        remaining -= edit.clips.count
        var durations = [Int: Int](), children = [Int: EditTimeline]()
        for (i, clip) in edit.clips.enumerated() where clip.isCompound {
            try clip.validateCompound()
            if let name = clip.nestedEdit {
                guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 160 else {
                    throw TrackError("A nested clip needs the name of a saved edit")
                }
                guard !path.contains(name) else {
                    throw TrackError("Nested edit cycle: \((path + [name]).joined(separator: " → "))")
                }
                guard let child = edits[name] else { throw TrackError("Missing nested edit '\(name)'") }
                guard child.pictureRate == edit.pictureRate else {
                    throw TrackError("Nested edit \(name) must match its parent's frame rate")
                }
                guard child.overlays?.isEmpty != false, child.audioTracks?.isEmpty != false,
                      child.videoTracks?.isEmpty != false, child.grade == nil, child.audioMix == nil else {
                    throw TrackError("Nested edit \(name) must be a primary cut. Move extra audio, mixer, titles, video lanes and the master grade to the parent.")
                }
                let childTimeline = try resolve(child, path: path + [name]).timeline
                guard childTimeline.spans.allSatisfy({ span in
                    let leaf = span.clip
                    return !span.isRetimed && leaf.dissolve == nil && leaf.fadeIn == nil && leaf.fadeOut == nil
                        && span.length == span.source.count
                }) else {
                    throw TrackError("Nested edit \(name) needs normal-speed hard cuts with matching source and record tick counts")
                }
                children[i] = childTimeline
                durations[i] = childTimeline.duration
            } else if let group = clip.multicam {
                guard group.switches.count <= remaining else { throw TrackError("Too many multicam switches in the edit graph") }
                remaining -= group.switches.count
                durations[i] = try group.duration(sequences, videos)
            }
        }
        let authored = try EditTimeline(edit, sequences: sequences, videos: videos, compoundDurations: durations)
        guard !durations.isEmpty else {
            return Edit.Resolution(authored: authored, edit: edit, timeline: authored, pieces: [:])
        }
        var output = [EditClip](), pieces = [Int: [EditClip]]()
        for span in authored.spans {
            let slice: [EditClip]
            if let child = children[span.index] {
                slice = child.spans.compactMap { leaf in
                    let intersection = span.source.clamped(to: leaf.record)
                    guard !intersection.isEmpty else { return nil }
                    let first = leaf.source.lowerBound + intersection.lowerBound - leaf.record.lowerBound
                    return leaf.clip.sliced(first..<(first + intersection.count), within: leaf.available)
                }
            } else if let group = span.clip.multicam {
                slice = try group.pictures(in: span, sequences: sequences, videos: videos)
            } else {
                output.append(span.clip)
                continue
            }
            guard !slice.isEmpty, output.count + slice.count <= Edit.maximumClips else {
                throw TrackError("Expansion must leave 1...\(Edit.maximumClips) picture clips")
            }
            pieces[span.index] = slice
            output.append(contentsOf: slice)
        }
        var flat = edit
        flat.clips = output
        let result = try EditTimeline(flat, sequences: sequences, videos: videos)
        guard result.duration == authored.duration else { throw TrackError("Expansion changed the record duration") }
        return Edit.Resolution(authored: authored, edit: flat, timeline: result, pieces: pieces)
    }
}

extension EditMulticam {
    /// Translate each visible decision once. The source range is half-open, so a switch
    /// at the in point wins immediately and a switch at the out point contributes nothing.
    fileprivate func pictures(in span: EditTimeline.Span, sequences: [String: Cutscene],
                              videos: [String: VideoInfo]) throws -> [EditClip] {
        guard let sound = angles.first(where: { $0.id == master }) else { throw TrackError("Missing audio master \(master)") }
        let soundZero = try sound.bounds(sequences, videos).lowerBound + sound.offset
        var clips = [EditClip]()
        for (index, cut) in switches.enumerated() {
            let end = index + 1 < switches.count ? switches[index + 1].tick : span.sequenceDuration
            let visible = span.source.clamped(to: cut.tick..<end)
            if visible.isEmpty { continue }
            guard let angle = angles.first(where: { $0.id == cut.angle }) else { throw TrackError("Missing angle \(cut.angle)") }
            let bounds = try angle.bounds(sequences, videos)
            let zero = bounds.lowerBound + angle.offset
            let range = (zero + visible.lowerBound)..<(zero + visible.upperBound)
            var leaf = angle.clip.sliced(range, within: bounds)
            var master = sound
            master.offset = soundZero - zero
            leaf.masterAudio = master
            leaf.gain = span.clip.gain
            leaf.name = angle.id
            clips.append(leaf)
        }
        return clips
    }
}
