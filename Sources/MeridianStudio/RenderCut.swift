#if os(macOS)
import Foundation
import Meridian

/// What a render job covers beyond a tick range: one shot, every shot of the
/// sequence, an edit, or every shot an edit uses; as moving pictures, an
/// animatic of held stills, or a contact sheet. Maps onto the core job fields.
struct RenderCut: Equatable {
    enum Source: Equatable { case range, shot(String), everyShot, edit(String), editShots(String) }
    var source = Source.range
    /// Extra frames before and after each shot.
    var handles = 0
    var animatic = false
    var contactSheet = false

    var edit: String? {
        switch source { case .edit(let name), .editShots(let name): name; default: nil }
    }
    var everyShot: Bool { switch source { case .everyShot, .editShots: true; default: false } }
    var shot: String? { if case .shot(let name) = source { name } else { nil } }
    var takesHandles: Bool { shot != nil || everyShot }
    /// Animatics and contact sheets cover a whole sequence or edit.
    var whole: Bool { switch source { case .range, .edit: true; default: false } }

    /// The output file's stem: every-shot renders name each file by its shot.
    func stem(_ name: String) -> String { everyShot ? "\(name)_{shot}" : name }

    func apply(to item: inout RenderJobItem, rate: FrameRate) {
        switch source {
        case .range: break
        case .shot(let name): item.shot = name
        case .everyShot: item.shot = "*"
        case .edit(let name): item.edit = name; item.sequence = nil
        case .editShots(let name): item.edit = name; item.sequence = nil; item.shot = "*"
        }
        if source != .range { item.startTick = nil; item.ticks = nil }
        if takesHandles && handles > 0 { item.handles = Int(rate.tick(frame: Double(handles))) }
        if whole && (animatic || contactSheet) {
            item.startTick = nil
            item.ticks = nil
            item.shutter = nil
            if contactSheet {
                item.contactSheet = true
                item.fps = nil
                item.codec = nil; item.audio = nil; item.hud = nil; item.compression = nil; item.passes = nil
                item.transform = item.transform == .linear ? nil : item.transform
            } else {
                item.animatic = true
                item.passes = nil
            }
        }
    }

    /// Ticks the job covers for one shot, a sequence, or an edit; nil when the core decides.
    func ticks(sequence name: String?, in game: Game, rate: FrameRate) -> Int? {
        if let edit, !everyShot { return game.edits[edit].flatMap { try? $0.timeline(game.cutscenes).duration } }
        guard let name, let sequence = game.cutscenes[name] else { return nil }
        if let shot, let take = sequence.shot(named: shot) {
            let pad = Int(rate.tick(frame: Double(handles)))
            return min(sequence.duration, take.end + pad) - max(0, take.start - pad)
        }
        return nil
    }
}

extension RenderJobPlan {
    /// Ticks an item renders, from its own range, its shot with handles, its edit, or its sequence.
    func length(in game: Game) throws -> Int {
        if contactSheet { return 1 }
        if RenderEdit.handles(self) {
            do { return try RenderEdit.edit(for: self, in: game).timeline(game.cutscenes).duration }
            catch let error as TrackError { throw RenderJobError("\(name): \(error.message)") }
        }
        if let name = item.sequence, let sequence = game.cutscenes[name] {
            if let shot = item.shot {
                guard let take = sequence.shot(named: shot) else { throw RenderJobError("\(name) has no shot \(shot)") }
                return range(of: take, in: sequence).count
            }
            return ticks ?? sequence.duration - startTick
        }
        if let ticks { return ticks }
        throw RenderJobError("Give the shot a length, or render a sequence")
    }
}
#endif
