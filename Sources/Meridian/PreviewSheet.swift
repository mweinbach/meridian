import Foundation

/// A named direction to look at an object from. The front of an object is
/// the side that faces +z, and its right the side that faces +x.
public enum InspectionSide: String, Codable, Sendable, CaseIterable {
    case front, back, left, right, top, bottom, threeQuarter

    /// The heading and tilt of an `InspectionView` that sees this side.
    /// `top` has the back of the object at the top of the picture and
    /// `bottom` its front. `threeQuarter` sees the front, right and top.
    public var angles: (yaw: Float, pitch: Float) {
        switch self {
        case .front: (0, 0)
        case .back: (.pi, 0)
        case .left: (.pi / 2, 0)
        case .right: (-.pi / 2, 0)
        case .top: (0, -.pi / 2)
        case .bottom: (0, .pi / 2)
        case .threeQuarter: (-0.7, -0.42)
        }
    }

    /// The words written on the picture.
    public var label: String { self == .threeQuarter ? "3/4" : rawValue }
}

/// One picture of a preview image: the view it was drawn with and where it
/// lies. A place in `rect` and the view give back a ray in the object's own
/// space, which is how a stroke is aimed at what a picture shows.
public struct PreviewPicture: Codable, Sendable, Equatable {
    public var name: String
    public var view: InspectionView
    /// The pixels of the image the picture fills: the left and top of its
    /// top left corner, then its width and height.
    public var rect: [Int]

    public init(name: String, view: InspectionView, rect: [Int]) {
        self.name = name
        self.view = view
        self.rect = rect
    }

    /// The place in the picture, [0, 0] top left to [1, 1] bottom right, of
    /// a pixel of the whole image. Pass it to `view.ray(through:)`.
    public func place(ofPixel pixel: V2) -> V2 {
        V2((pixel.x - Float(rect[0])) / Float(rect[2]), (pixel.y - Float(rect[1])) / Float(rect[3]))
    }

    /// Check that `rect` is `[x, y, width, height]` with positive size.
    public func validateRect(at place: String) throws {
        guard rect.count == 4, rect[2] > 0, rect[3] > 0 else {
            throw ModelingError("\(place): the picture's rect must be [x, y, width, height]")
        }
    }

    /// Pick a picture from a contact sheet by name, by the whole-image pixel it contains,
    /// or as the sole picture when `name` and `pixel` are both omitted.
    public static func resolve(in pictures: [PreviewPicture], named name: String? = nil,
                               containing pixel: V2? = nil, at place: String) throws -> PreviewPicture {
        let chosen: PreviewPicture
        if let name {
            guard let found = pictures.first(where: { $0.name == name }) else {
                let known = pictures.map(\.name).joined(separator: ", ")
                let suffix = known.isEmpty ? "" : " (available: \(known))"
                throw ModelingError("\(place): the sheet has no picture named \(name)\(suffix)")
            }
            chosen = found
        } else if let pixel {
            guard let found = pictures.first(where: {
                $0.rect.count == 4 && pixel.x >= Float($0.rect[0]) && pixel.y >= Float($0.rect[1])
                    && pixel.x < Float($0.rect[0] + $0.rect[2]) && pixel.y < Float($0.rect[1] + $0.rect[3])
            }) else {
                let known = pictures.map(\.name).joined(separator: ", ")
                let suffix = known.isEmpty ? "" : "; pass picture (one of: \(known)) to pick one"
                throw ModelingError("\(place): the first pixel lies in no picture of the sheet\(suffix)")
            }
            chosen = found
        } else if pictures.count == 1 {
            chosen = pictures[0]
        } else {
            let known = pictures.map(\.name).joined(separator: ", ")
            throw ModelingError("\(place): pass picture (one of: \(known)) to choose which picture of the sheet normalized uv coordinates refer to")
        }
        try chosen.validateRect(at: place)
        return chosen
    }
}

/// Lays several pictures out in one image and writes on them: a name for
/// each, and a ruling in tenths with numbers along the top and left.
public enum PreviewSheet {
    public static let mostPictures = 16
    /// The fewest pixels a picture of a sheet may be wide or tall.
    public static let leastSide = 48

    public struct Cell: Sendable, Equatable {
        public var x, y, width, height: Int
        public var rect: [Int] { [x, y, width, height] }

        public init(x: Int, y: Int, width: Int, height: Int) {
            (self.x, self.y, self.width, self.height) = (x, y, width, height)
        }
    }

    /// Where `count` pictures go in an image, left to right and then top to
    /// bottom. The number of columns is the one that leaves the pictures
    /// largest on their shorter side, which is what sets the size of an
    /// object framed by its diagonal; among equals the one with the fewest
    /// empty places. A thin line of background parts the pictures.
    public static func cells(_ count: Int, width: Int, height: Int) throws -> [Cell] {
        guard (1...mostPictures).contains(count) else {
            throw ModelingError("a sheet takes 1...\(mostPictures) pictures, not \(count)")
        }
        let gap = count == 1 ? 0 : max(1, min(width, height) / 320)
        var best: (columns: Int, width: Int, height: Int, empty: Int)?
        for columns in 1...count {
            let rows = (count + columns - 1) / columns
            let w = (width - gap * (columns - 1)) / columns, h = (height - gap * (rows - 1)) / rows
            let empty = columns * rows - count
            if let best, (min(w, h), -empty) <= (min(best.width, best.height), -best.empty) { continue }
            best = (columns, w, h, empty)
        }
        guard let best, best.width >= leastSide, best.height >= leastSide else {
            throw ModelingError("\(count) pictures need at least \(leastSide) pixels each way; \(width) x \(height) is too small")
        }
        let (w, h) = (best.width, best.height)
        return (0..<count).map { Cell(x: $0 % best.columns * (w + gap), y: $0 / best.columns * (h + gap), width: w, height: h) }
    }

    /// One image with each tile copied into its cell and `backdrop`, a
    /// scene-linear colour, everywhere else. A tile must be the size of its cell.
    public static func assemble(_ tiles: [HDRFrame], in cells: [Cell], width: Int, height: Int, backdrop: V3) -> HDRFrame {
        precondition(tiles.count == cells.count)
        var pixels = [V3](repeating: backdrop, count: width * height)
        for (tile, cell) in zip(tiles, cells) {
            precondition(tile.width == cell.width && tile.height == cell.height
                         && cell.x >= 0 && cell.y >= 0 && cell.x + cell.width <= width && cell.y + cell.height <= height)
            for row in 0..<cell.height {
                let from = row * cell.width, to = (cell.y + row) * width + cell.x
                pixels.replaceSubrange(to..<to + cell.width, with: tile.pixels[from..<from + cell.width])
            }
        }
        return HDRFrame(width: width, height: height, pixels: pixels)
    }

    /// Writes `label` in the bottom left corner of each cell that has one
    /// and, where `grid` is set, rules the cell in tenths with the numbers
    /// 1 to 9 along its top and left. `exposure` is the one the image will
    /// be shown with, so the marks come out the same at any exposure.
    /// Pixels no mark touches are returned as they were.
    public static func marked(_ image: HDRFrame, cells: [Cell], labels: [String?], grid: Bool, exposure: Float) -> HDRFrame {
        precondition(labels.count == cells.count)
        var pixels = image.pixels
        let gain = exp2f(exposure)
        func blend(_ x: Int, _ y: Int, in cell: Cell, _ change: (V3) -> V3) {
            guard x >= cell.x, y >= cell.y, x < cell.x + cell.width, y < cell.y + cell.height else { return }
            let at = y * image.width + x
            pixels[at] = ModelingTone.light(change(ModelingTone.display(pixels[at] * gain))) / gain
        }
        func write(_ text: String, at corner: V2, size: Float, in cell: Cell) {
            let strokes = StrokeText.strokes(text, at: corner, size: size)
            let pen = max(0.45, size / 18), reach = Int(pen + 3)
            let x0 = Int(corner.x) - reach, x1 = Int(corner.x + size * Float(text.count)) + reach
            let y0 = Int(corner.y) - reach, y1 = Int(corner.y + size) + reach
            for y in y0...y1 {
                for x in x0...x1 {
                    let p = V2(Float(x) + 0.5, Float(y) + 0.5)
                    let ink = StrokeText.coverage(at: p, of: strokes, halfWidth: pen)
                    let halo = StrokeText.coverage(at: p, of: strokes, halfWidth: pen + 1.4)
                    guard halo > 0 else { continue }
                    blend(x, y, in: cell) { mix(mix($0, V3(repeating: 0.04), 0.75 * halo), V3(repeating: 0.94), ink) }
                }
            }
        }
        for (cell, label) in zip(cells, labels) {
            let letter = min(18, max(7, Float(cell.height) / 30))
            if grid {
                let line = max(1, Float(cell.height) / 700)
                // How strongly the nearest tenth along one side marks a pixel `at` pixels along it.
                func ruled(_ at: Float, of side: Int) -> Float {
                    let nearest = (at / Float(side) * 10).rounded()
                    guard (1...9).contains(nearest) else { return 0 }
                    // The middle of the pixel the tenth falls in, so a thin line is one sharp row.
                    let middle = (Float(side) * nearest / 10).rounded(.down) + 0.5
                    let cover = saturate(line * 0.5 + 0.5 - abs(at - middle))
                    return cover * (nearest == 5 ? 0.5 : 0.28)
                }
                for y in cell.y..<cell.y + cell.height {
                    let down = ruled(Float(y - cell.y) + 0.5, of: cell.height)
                    for x in cell.x..<cell.x + cell.width {
                        let mark = max(down, ruled(Float(x - cell.x) + 0.5, of: cell.width))
                        guard mark > 0 else { continue }
                        // Light over dark and dark over light, so a line shows on any surface.
                        blend(x, y, in: cell) { mix($0, V3(repeating: ModelingTone.luminance($0) > 0.3 ? 0 : 1), mark) }
                    }
                }
                let digit = letter * 0.85
                for tenth in 1...9 {
                    let across = Float(cell.x) + Float(cell.width) * Float(tenth) / 10
                    let down = Float(cell.y) + Float(cell.height) * Float(tenth) / 10
                    write(String(tenth), at: V2(across + 2, Float(cell.y) + 2), size: digit, in: cell)
                    write(String(tenth), at: V2(Float(cell.x) + 2, down + 2), size: digit, in: cell)
                }
            }
            if let label {
                write(label, at: V2(Float(cell.x) + letter * 0.6, Float(cell.y + cell.height) - letter * 1.6), size: letter, in: cell)
            }
        }
        return HDRFrame(width: image.width, height: image.height, pixels: pixels)
    }
}
