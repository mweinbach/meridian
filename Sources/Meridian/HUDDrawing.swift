import Foundation

extension PortableHUD {
    /// The authoring canvas, AppKit view, GL instance stream and CPU compositor
    /// all use these strokes. Input is resolved independently of painting.
    public mutating func compose(_ display: HUDPresentation, in viewport: HUDViewport) {
        strokes.removeAll(keepingCapacity: true)
        buttons.removeAll(keepingCapacity: true)
        guard let (_, factor) = viewport.safeArea(for: display.layout) else { return }
        scale = 1
        for frame in display.frames(in: viewport) {
            let item = frame.item, widget = item.widget
            let rect = frame.rect, p = rect.origin, size = rect.size
            let accent = widget.color ?? seafoam
            let radius = min(9 * factor, min(size.x, size.y) / 2)
            switch widget.kind {
            case .panel:
                box(p.x, p.y, size.x, size.y, radius, widget.color ?? navy)
            case .label:
                lettering(item.text, in: rect, scale: factor, color: widget.color ?? ivory)
            case .image:
                if let image = item.image { icon(image, rect: rect, tint: widget.color ?? V4(repeating: 1)) }
            case .progress:
                box(p.x, p.y, size.x, size.y, radius, navy)
                let span = size.x * item.fraction
                if span > 0 { box(p.x, p.y, span, size.y, min(radius, span / 2), accent) }
            case .prompt:
                box(p.x, p.y, size.x, size.y, radius, navy)
                lettering(item.text, in: rect, scale: factor, color: widget.color ?? gold, centered: true)
            case .menu:
                box(p.x, p.y, size.x, size.y, radius, navy)
                if !item.text.isEmpty { lettering(item.text, in: frame.row(-1), scale: factor, color: gold, centered: true) }
                for (index, choice) in widget.choices.enumerated() {
                    let row = frame.row(index)
                    let selected = display.focus == index
                    if selected {
                        let pad = min(factor * 4, min(row.size.x, row.size.y) / 8)
                        box(row.origin.x + pad, row.origin.y + pad, row.size.x - 2 * pad, row.size.y - 2 * pad,
                            pad, accent)
                    }
                    lettering(choice.title, in: row, scale: factor, color: selected ? navy : ivory, centered: true)
                }
            }
        }
    }

    private mutating func lettering(_ source: String, in rect: HUDRect, scale: Float, color: V4, centered: Bool = false) {
        guard !source.isEmpty else { return }
        let padding = min(12 * scale, rect.size.x * 0.1)
        let width = rect.size.x - padding * 2
        let font = min(14 * scale, rect.size.y * 0.5, width)
        guard font > 0 else { return }
        let columns = max(1, Int(width / font))
        let limit = max(1, Int(rect.size.y / (font * 1.45)))
        let rows = Self.wrap(source.uppercased(), columns: columns)
        let count = min(rows.count, limit)
        let top = rect.center.y - (Float(count - 1) * 1.45 + 1) * font / 2
        for (i, row) in rows.prefix(count).enumerated() {
            let text = i == count - 1 && count < rows.count ? String(row.prefix(columns - 1)) + "…" : row
            let x = centered ? rect.center.x - Float(text.count) * font / 2 : rect.origin.x + padding
            label(text, x, top + Float(i) * font * 1.45, font, color)
        }
    }

    /// Sample the project's actual sRGB icon at a bounded mip. A full-size
    /// photograph must never turn into millions of instances per frame.
    private mutating func icon(_ image: Texture2D, rect: HUDRect, tint: V4) {
        let level = image.levels.first { max($0.width, $0.height) <= 32 } ?? image.levels[0]
        let size = V2(Float(level.width), Float(level.height))
        let unit = min(rect.size.x / size.x, rect.size.y / size.y)
        let p = rect.center - 0.5 * unit * size
        for y in 0..<level.height {
            for x in 0..<level.width {
                let texel = level[y * level.width + x]
                guard texel.w > 0 else { continue }
                let bytes = Texture2D.Level.encoded(texel, sRGB: true)
                let color = V4(bytes) / 255 * tint
                // The GL and software signed-distance box reserves half a
                // pixel for edge coverage. A zero radius would halve opacity.
                box(p.x + Float(x) * unit, p.y + Float(y) * unit, unit, unit, min(0.5, unit / 2), color)
            }
        }
    }
}
