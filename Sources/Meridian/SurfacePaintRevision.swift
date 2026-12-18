import Foundation

/// The state of a paint canvas at one moment: the document and the painted
/// tiles of every layer and mask. Taking one copies no texels: the tiles
/// are shared with the canvas, and the canvas copies a shared tile before
/// it next writes it. Putting one back changes the tiles that differ and
/// composites only those, so undo never replays strokes.
public struct PaintRevision: @unchecked Sendable {
    struct Layer {
        let definition: PaintLayer
        let channels: [PaintChannel]
        let content: PaintPlane?
        let contentTiles: [PaintTile?]
        let applied: Int
        let fill: PaintFillSampler?
        let generated: PaintField?
        let maskPaint: PaintPlane?
        let maskTiles: [PaintTile?]
        let maskApplied: Int
    }

    public let document: SurfacePaint
    let layers: [String: Layer]
    /// The canvas this was taken from.
    let canvas: ObjectIdentifier

    /// Bytes of tiles this revision holds, counting tiles the canvas may share.
    public var heldBytes: Int {
        layers.values.reduce(0) { sum, layer in
            let content = layer.contentTiles.reduce(0) { $0 + ($1?.floats.count ?? 0) }
            let mask = layer.maskTiles.reduce(0) { $0 + ($1?.floats.count ?? 0) }
            return sum + (content + mask) * 4
        }
    }

    /// Bytes of tiles this revision holds that `other` does not: what keeping
    /// both costs beyond keeping `other` alone.
    public func bytes(notIn other: PaintRevision) -> Int {
        var shared = Set<ObjectIdentifier>()
        for layer in other.layers.values {
            for tile in layer.contentTiles + layer.maskTiles { if let tile { shared.insert(ObjectIdentifier(tile)) } }
        }
        var seen = Set<ObjectIdentifier>(), total = 0
        for layer in layers.values {
            for tile in layer.contentTiles + layer.maskTiles {
                guard let tile, !shared.contains(ObjectIdentifier(tile)), seen.insert(ObjectIdentifier(tile)).inserted else { continue }
                total += tile.floats.count * 4
            }
        }
        return total
    }
}

extension SurfacePaintCanvas {
    /// The canvas as it is now, to put back later with `restore`. Take it
    /// between strokes: a stroke still open is not part of it.
    public func checkpoint() -> PaintRevision {
        var layers: [String: PaintRevision.Layer] = [:]
        for (name, state) in states {
            layers[name] = PaintRevision.Layer(definition: state.definition, channels: state.channels, content: state.content,
                                               contentTiles: state.content?.owners ?? [], applied: state.applied,
                                               fill: state.fill, generated: state.generated, maskPaint: state.maskPaint,
                                               maskTiles: state.maskPaint?.owners ?? [], maskApplied: state.maskApplied)
        }
        return PaintRevision(document: document, layers: layers, canvas: ObjectIdentifier(self))
    }

    /// Put the canvas back as a revision of it found it and composite the
    /// tiles that changed, which are returned ascending and also reported
    /// by `takeChangedTiles`. Strokes are not replayed: tiles are swapped
    /// back. A change to anything but strokes, such as a layer's blend or
    /// order, composites every covered tile.
    @discardableResult
    public func restore(_ revision: PaintRevision) throws -> [Int] {
        guard revision.canvas == ObjectIdentifier(self) else { throw ModelingError("The revision belongs to another canvas") }
        var tiles = Set<Int>()
        let whole = Self.arrangement(document) != Self.arrangement(revision.document)
            || Set(states.keys) != Set(revision.layers.keys)
        if !whole {
            for (name, kept) in revision.layers {
                let state = states[name]!
                tiles.formUnion(Self.differing(state.content, now: state.content?.owners ?? [], kept.content, kept.contentTiles))
                tiles.formUnion(Self.differing(state.maskPaint, now: state.maskPaint?.owners ?? [], kept.maskPaint, kept.maskTiles))
                // A paint layer adds nothing where it holds no tile, so its channels matter only where the tiles differ.
                let channels = state.channels != kept.channels && (state.content == nil || state.content === kept.content)
                if channels || state.generated !== kept.generated {
                    tiles.formUnion(atlas.coveredTiles.map { Int($0) })
                }
            }
        }
        var restored: [String: PaintLayerState] = [:]
        for (name, kept) in revision.layers {
            let state = PaintLayerState(kept.definition, channels: kept.channels)
            kept.content?.restore(kept.contentTiles)
            state.content = kept.content
            state.applied = kept.applied
            state.fill = kept.fill
            state.generated = kept.generated
            kept.maskPaint?.restore(kept.maskTiles)
            state.maskPaint = kept.maskPaint
            state.maskApplied = kept.maskApplied
            restored[name] = state
        }
        document = revision.document
        states = restored
        compile()
        if whole { tiles = Set(atlas.coveredTiles.map { Int($0) }) }
        guard !tiles.isEmpty else { return [] }
        let changed = refresh(tiles)
        if whole { fillFar() }
        return changed
    }

    /// Tiles where two states of a plane may differ.
    private static func differing(_ plane: PaintPlane?, now: [PaintTile?], _ other: PaintPlane?, _ kept: [PaintTile?]) -> Set<Int> {
        var result = Set<Int>()
        if plane === other {
            for t in now.indices where now[t] !== (t < kept.count ? kept[t] : nil) { result.insert(t) }
            for t in kept.indices where t >= now.count && kept[t] != nil { result.insert(t) }
        } else {
            for (t, tile) in now.enumerated() where tile != nil { result.insert(t) }
            for (t, tile) in kept.enumerated() where tile != nil { result.insert(t) }
        }
        return result
    }

    /// A document without its strokes and flattened pixels: what decides
    /// how layers combine, as opposed to what they hold.
    static func arrangement(_ document: SurfacePaint) -> SurfacePaint {
        func strip(_ layers: [PaintLayer]) -> [PaintLayer] {
            layers.map { layer in
                var copy = layer
                copy.strokes = nil
                copy.pixels = nil
                copy.mask?.strokes = nil
                copy.mask?.pixels = nil
                copy.layers = layer.layers.map(strip)
                return copy
            }
        }
        var copy = document
        copy.layers = strip(document.layers)
        return copy
    }
}
