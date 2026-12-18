import Foundation
#if canImport(CoreText)
import CoreText
#endif

/// One copied glyph: its character, advance and outline (SVG path data) in font units.
public struct TextGlyph: Codable, Sendable, Equatable {
    public var character: String
    public var advance: Int
    public var outline: String
    /// The family of the fallback font it came from, scaled to the main font's em; nil for the main font.
    public var font: String?

    public init(character: String, advance: Int, outline: String, font: String? = nil) {
        self.character = character
        self.advance = advance
        self.outline = outline
        self.font = font
    }
}

/// A variable font's design: a named instance and axis values.
public struct TextVariation: Codable, Sendable, Equatable {
    /// A named instance of the font, such as "Bold" or "Condensed Light".
    public var instance: String?
    /// Axis values by four-letter tag, in the axis's own units, such as "wght": 650. They override the instance's.
    public var axes: [String: Float]?

    public init(instance: String? = nil, axes: [String: Float]? = nil) {
        self.instance = instance
        self.axes = axes
    }

    func validate() throws {
        guard instance != nil || axes != nil else { throw ModelingError("Text variation needs an instance or axes") }
        if let instance, !(1...256).contains(instance.count) { throw ModelingError("Text variation instance must be 1...256 characters") }
        for (tag, value) in (axes ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard tag.unicodeScalars.count == 4, tag.unicodeScalars.allSatisfy({ $0.isASCII }) else {
                throw ModelingError("Text variation axis \"\(tag)\" must be a four-letter tag, such as wght")
            }
            guard value.isFinite, abs(value) <= 100_000 else { throw ModelingError("Text variation axis \(tag) must be within ±100000") }
        }
        guard (axes?.count ?? 0) <= 64 else { throw ModelingError("Text variation sets at most 64 axes") }
    }

    /// `font` at this design.
    func apply(_ font: FontFile) throws -> FontFile {
        try font.varied(instance: instance, axes: (axes ?? [:]).mapValues(Double.init))
    }
}

/// A kerning pair between two copied characters, in font units.
public struct TextKern: Codable, Sendable, Equatable {
    public var pair: String
    public var value: Int

    public init(pair: String, value: Int) {
        self.pair = pair
        self.value = value
    }
}

/// The glyphs a text shape uses, copied from a font whose licence allows it,
/// so the scene builds the same text on any machine without the font.
public struct TextFont: Codable, Sendable, Equatable {
    public var family: String
    /// The installed font they were copied from, when copied through `systemFont`.
    public var name: String?
    public var unitsPerEm: Int
    public var ascender, descender, lineGap: Int
    /// Sorted by character.
    public var glyphs: [TextGlyph]
    public var kerning: [TextKern]?
    /// The variable font design the glyphs were copied at.
    public var variation: TextVariation?

    public init(family: String, unitsPerEm: Int, ascender: Int, descender: Int, lineGap: Int, glyphs: [TextGlyph],
                kerning: [TextKern]? = nil) {
        self.family = family
        self.unitsPerEm = unitsPerEm
        self.ascender = ascender
        self.descender = descender
        self.lineGap = lineGap
        self.glyphs = glyphs
        self.kerning = kerning
    }

    /// Copy the glyphs of `characters` from `font`, refusing a font whose embedding bits forbid it.
    /// A character the font lacks comes from `fallback`, which gives a font that has it and allows copying,
    /// scaled to this font's em on the same baseline. Kerning pairs stay within one font.
    public init(copying font: FontFile, characters: Set<Unicode.Scalar>,
                fallback: (Unicode.Scalar) throws -> FontFile? = { _ in nil }) throws {
        if let refusal = font.copyRefusal { throw ModelingError(refusal) }
        let wanted = characters.filter { !TextShape.isSpace($0) || $0 == " " }.sorted { $0.value < $1.value }
        var glyphs: [TextGlyph] = [], sources: [FontFile] = [font], ids: [(Unicode.Scalar, source: Int, id: Int)] = []
        for c in wanted {
            var source = 0, found = font.glyph(for: c)
            if found == nil, c != " ", let other = try fallback(c), let id = other.glyph(for: c) {
                source = sources.firstIndex { $0.postScriptName == other.postScriptName } ?? sources.count
                if source == sources.count { sources.append(other) }
                found = id
            }
            guard let id = found else {
                if c == " " { continue }
                throw TextShape.missing(c, in: font.family)
            }
            let from = sources[source], scale = Double(font.unitsPerEm) / Double(from.unitsPerEm)
            glyphs.append(TextGlyph(character: String(Character(c)), advance: Int((Double(from.advance(id)) * scale).rounded()),
                                    outline: Outlines.pathData(Outlines.scaled(try from.outline(id), by: scale)),
                                    font: source == 0 ? nil : from.family))
            ids.append((c, source, id))
        }
        // Ligatures of the main font whose characters are all copied, keyed by their character sequence.
        var byGlyph: [Int: Unicode.Scalar] = [:]
        for (c, source, id) in ids where source == 0 && byGlyph[id] == nil { byGlyph[id] = c }
        var ligatures: [String: TextGlyph] = [:]
        for first in font.ligatures.table.keys.sorted() {
            guard let head = byGlyph[first] else { continue }
            for (rest, id) in font.ligatures.table[first]! {
                let tail = rest.compactMap { byGlyph[$0] }
                guard tail.count == rest.count else { continue }
                var key = String.UnicodeScalarView([head])
                key.append(contentsOf: tail)
                let sequence = String(key)
                guard ligatures[sequence] == nil else { continue }
                ligatures[sequence] = TextGlyph(character: sequence, advance: font.advance(id),
                                                outline: Outlines.pathData(try font.outline(id)))
            }
        }
        glyphs += ligatures.keys.sorted().map { ligatures[$0]! }
        var kerning: [TextKern] = []
        for (a, sa, left) in ids where !TextShape.isSpace(a) {
            let from = sources[sa], scale = Double(font.unitsPerEm) / Double(from.unitsPerEm)
            for (b, sb, right) in ids where !TextShape.isSpace(b) && sb == sa {
                let value = Int((Double(from.kerning(left, right)) * scale).rounded())
                if value != 0 { kerning.append(TextKern(pair: String(Character(a)) + String(Character(b)), value: value)) }
            }
        }
        self.init(family: font.family, unitsPerEm: font.unitsPerEm, ascender: font.ascender, descender: font.descender,
                  lineGap: font.lineGap, glyphs: glyphs, kerning: kerning.isEmpty ? nil : kerning)
    }

    /// The main family, then each fallback family the glyphs of `string` use, in order of first use.
    func families(for string: String) -> [String] {
        var table: [Unicode.Scalar: String] = [:]
        for g in glyphs where g.character.unicodeScalars.count == 1 { table[g.character.unicodeScalars.first!] = g.font ?? family }
        var result = [family]
        for c in string.unicodeScalars { if let f = table[c], !result.contains(f) { result.append(f) } }
        return result
    }

    func validate() throws {
        guard (16...16384).contains(unitsPerEm) else { throw ModelingError("Copied font unitsPerEm must be 16...16384") }
        guard [ascender, descender, lineGap].allSatisfy({ abs($0) <= 65536 }) else {
            throw ModelingError("Copied font ascender, descender and lineGap must be within ±65536 units")
        }
        guard glyphs.count <= 65536 else { throw ModelingError("A copied font holds at most 65536 glyphs") }
        for glyph in glyphs {
            guard (1...8).contains(glyph.character.unicodeScalars.count) else {
                throw ModelingError("Copied glyph \"\(glyph.character)\" must be one character, or 2...8 for a ligature")
            }
            guard (0...65536).contains(glyph.advance) else { throw ModelingError("Copied glyph \"\(glyph.character)\" advance must be 0...65536") }
            guard (glyph.font?.count ?? 1) <= 256 else {
                throw ModelingError("Copied glyph \"\(glyph.character)\" font name must be 1...256 characters")
            }
        }
        guard Set(glyphs.map(\.character)).count == glyphs.count else { throw ModelingError("Copied glyphs repeat a character") }
        for kern in kerning ?? [] where kern.pair.unicodeScalars.count != 2 || abs(kern.value) > 65536 {
            throw ModelingError("Kerning pair \"\(kern.pair)\" needs two characters and a value within ±65536 units")
        }
    }

    /// Whether every character of `string` has a copied glyph.
    func covers(_ string: String) -> Bool {
        let have = Set(glyphs.filter { $0.character.unicodeScalars.count == 1 }.compactMap { $0.character.unicodeScalars.first })
        return string.unicodeScalars.allSatisfy { have.contains($0) || TextShape.isSpace($0) || $0 == "\n" }
    }
}

/// What text layout reads from a font: metrics, glyph outlines and kerning.
struct TextGlyphSource {
    let family: String
    let unitsPerEm: Double
    let ascender, descender, lineGap: Double
    let glyph: (Unicode.Scalar) throws -> (advance: Double, outline: [OutlineStep])?
    let kerning: (Unicode.Scalar, Unicode.Scalar) -> Double
    /// The ligature that starts at `scalars[i]`: how many characters it takes, its advance and outline.
    let ligature: (_ scalars: [Unicode.Scalar], _ i: Int) throws -> (count: Int, advance: Double, outline: [OutlineStep])?

    /// A font, with `fallbacks` in order for the characters it lacks, scaled to its em. Kerning applies within one font.
    init(_ font: FontFile, fallbacks: [FontFile] = []) {
        family = font.family
        unitsPerEm = Double(font.unitsPerEm)
        ascender = Double(font.ascender)
        descender = Double(font.descender)
        lineGap = Double(font.lineGap)
        let all = [font] + fallbacks
        func find(_ c: Unicode.Scalar) -> (font: Int, id: Int, scale: Double)? {
            for (k, f) in all.enumerated() {
                if let id = f.glyph(for: c) { return (k, id, Double(font.unitsPerEm) / Double(f.unitsPerEm)) }
            }
            return nil
        }
        glyph = { c in
            guard let (k, id, scale) = find(c) else { return nil }
            return (Double(all[k].advance(id)) * scale, Outlines.scaled(try all[k].outline(id), by: scale))
        }
        kerning = { a, b in
            guard let l = find(a), let r = find(b), l.font == r.font else { return 0 }
            return Double(all[l.font].kerning(l.id, r.id)) * l.scale
        }
        ligature = { scalars, i in
            let ids = scalars[i..<min(i + 8, scalars.count)].map { font.glyph(for: $0) ?? -1 }
            guard ids[0] >= 0, let (count, id) = font.ligature(ids, at: 0) else { return nil }
            return (count, Double(font.advance(id)), try font.outline(id))
        }
    }

    init(_ font: TextFont) throws {
        try font.validate()
        family = font.family
        unitsPerEm = Double(font.unitsPerEm)
        ascender = Double(font.ascender)
        descender = Double(font.descender)
        lineGap = Double(font.lineGap)
        var table: [Unicode.Scalar: TextGlyph] = [:], ligatures: [String: TextGlyph] = [:], longest = 1
        for g in font.glyphs {
            if g.character.unicodeScalars.count == 1 { table[g.character.unicodeScalars.first!] = g }
            else { ligatures[g.character] = g; longest = max(longest, g.character.unicodeScalars.count) }
        }
        var pairs: [String: Double] = [:]
        for k in font.kerning ?? [] { pairs[k.pair] = Double(k.value) }
        glyph = { c in
            guard let g = table[c] else { return nil }
            do { return (Double(g.advance), try Outlines.steps(pathData: g.outline)) }
            catch { throw ModelingError("Copied glyph \"\(g.character)\": \(error)") }
        }
        kerning = { a, b in pairs[String(Character(a)) + String(Character(b))] ?? 0 }
        ligature = { scalars, i in
            guard longest > 1 else { return nil }
            for n in stride(from: min(longest, scalars.count - i), through: 2, by: -1) {
                var key = String.UnicodeScalarView()
                key.append(contentsOf: scalars[i..<(i + n)])
                guard let g = ligatures[String(key)] else { continue }
                do { return (n, Double(g.advance), try Outlines.steps(pathData: g.outline)) }
                catch { throw ModelingError("Copied ligature \"\(g.character)\": \(error)") }
            }
            return nil
        }
    }
}

/// Text made into polygons: a string laid out in a font, with tracking, line
/// spacing, alignment and wrapping, optionally along a path, then filled and
/// extruded with a bevel like a filled curve. Text lies in the XY plane facing
/// +Z, the first baseline on y = 0, lines going down.
///
/// The font is a project font asset (`font`), or glyphs copied into the shape
/// (`glyphs`); on macOS `systemFont` names an installed font, whose glyphs the
/// scene copies into `glyphs` when the shape is built, if its licence allows.
public struct TextShape: Codable, Sendable, Equatable {
    public enum Alignment: String, Codable, Sendable, CaseIterable { case left, center, right, justify }

    public var string: String
    public var font: String?
    /// The face to use from a font collection (.ttc), default 0.
    public var face: Int?
    public var systemFont: String?
    public var glyphs: TextFont?
    /// Font assets to take characters from that `font` lacks, in order (with `font` only).
    public var fallback: [String]?
    /// A variable font's named instance and axis values (TrueType outlines; CFF2 variations are refused).
    public var variation: TextVariation?
    /// Em size in meters (default 1).
    public var size: Float?
    /// Multiplier on the font's line height (default 1).
    public var lineSpacing: Float?
    /// Extra space between characters, in ems (default 0).
    public var tracking: Float?
    public var alignment: Alignment?
    /// Wrap lines longer than this many meters at spaces.
    public var width: Float?
    public var depth: Float?
    public var bevel: PlanarBevel?
    public var caps: PlanarCaps?
    /// A curve the baseline follows; glyphs stand upright on it.
    public var path: Spline?
    /// With `path`, bend each glyph along the curve instead of standing it rigid at its centre (default false).
    public var deform: Bool?
    public var resolution: SplineResolution?
    /// Use the font's pair kerning (default true).
    public var kerning: Bool?
    /// Use the font's standard ligatures, such as fi, fl, ff, ffi and ffl (default true).
    public var ligatures: Bool?

    public init(string: String, font: String? = nil, systemFont: String? = nil, size: Float? = nil, depth: Float? = nil,
                bevel: PlanarBevel? = nil, alignment: Alignment? = nil) {
        self.string = string
        self.font = font
        self.systemFont = systemFont
        self.size = size
        self.depth = depth
        self.bevel = bevel
        self.alignment = alignment
    }

    static func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c == "\u{A0}" || c == "\r" }

    static func missing(_ c: Unicode.Scalar, in family: String) -> ModelingError {
        let code = String(c.value, radix: 16, uppercase: true)
        return ModelingError("The font \(family) has no glyph for \"\(Character(c))\" (U+\(String(repeating: "0", count: max(0, 4 - code.count)) + code))")
    }

    var em: Double { Double(size ?? 1) }

    func validate() throws {
        guard !string.isEmpty, string.unicodeScalars.count <= 100_000 else { throw ModelingError("Text string must have 1...100000 characters") }
        guard [font != nil, systemFont != nil || glyphs != nil].filter({ $0 }).count == 1 else {
            throw ModelingError("Text needs one font: a font asset in font, or systemFont (macOS) with its copied glyphs")
        }
        guard (0...255).contains(face ?? 0) else { throw ModelingError("Text face must be 0...255") }
        try variation?.validate()
        if let fallback {
            guard font != nil else { throw ModelingError("Text fallback lists font assets, so it needs font; systemFont falls back by itself") }
            guard (1...16).contains(fallback.count), Set(fallback).count == fallback.count, !fallback.contains(font!) else {
                throw ModelingError("Text fallback must name 1...16 different font assets other than font")
            }
        }
        guard (0.0001...1_000_000).contains(size ?? 1) else { throw ModelingError("Text size must be 0.0001...1000000 meters") }
        guard (0.1...10).contains(lineSpacing ?? 1) else { throw ModelingError("Text lineSpacing must be 0.1...10") }
        guard (-1...10).contains(tracking ?? 0) else { throw ModelingError("Text tracking must be -1...10 ems") }
        guard width.map({ (0.0001...1_000_000).contains($0) }) != false else { throw ModelingError("Text width must be 0.0001...1000000 meters") }
        guard (0...1_000_000).contains(depth ?? 0) else { throw ModelingError("Text depth must be 0...1000000 meters") }
        try bevel?.validate()
        if let bevel, bevel.width > 0, (depth ?? 0) == 0 { throw ModelingError("A bevelled text needs depth") }
        if deform == true, path == nil { throw ModelingError("Text deform bends glyphs along path, so it needs path") }
        if let path {
            guard path.points.count >= 2 else { throw ModelingError("Text path needs at least 2 points") }
            try path.validate("Text path")
        }
    }

    /// Characters the layout needs glyphs for.
    var characters: Set<Unicode.Scalar> {
        var set = Set(string.unicodeScalars.filter { $0 != "\n" && !Self.isSpace($0) })
        set.insert(" ")
        return set
    }

    /// The copy of this shape that a scene saves: a system font's glyphs copied in when they are missing.
    /// Characters the font lacks come from the system's fallback fonts for it, where their licences allow.
    public func copyingSystemFont() throws -> TextShape {
        guard let name = systemFont, glyphs?.covers(string) != true || glyphs?.name != name || glyphs?.variation != variation else {
            return self
        }
        var copy = self
        let cascade = Self.systemCascade(name)
        var main = try Self.systemFont(name)
        if let variation { main = try variation.apply(main) }
        copy.glyphs = try TextFont(copying: main, characters: characters, fallback: cascade)
        copy.glyphs?.name = name
        copy.glyphs?.variation = variation
        return copy
    }

    /// The fonts the glyphs of this text come from, in order of use: family names for copied glyphs,
    /// asset names for font assets.
    public func fontsUsed(fonts: [String: FontFile] = [:]) -> [String] {
        if let key = font {
            var used = [key]
            guard let main = fonts[key] else { return used }
            let others = (fallback ?? []).compactMap { k in fonts[k].map { (k, $0) } }
            for c in string.unicodeScalars where c != "\n" && !Self.isSpace(c) && main.glyph(for: c) == nil {
                if let (k, _) = others.first(where: { $0.1.glyph(for: c) != nil }), !used.contains(k) { used.append(k) }
            }
            return used
        }
        return glyphs?.families(for: string) ?? systemFont.map { [$0] } ?? []
    }

    #if canImport(CoreText)
    /// The tables of an installed font, read into a font file.
    static func installed(_ font: CTFont) throws -> FontFile {
        var tables: [String: [UInt8]] = [:]
        for tag in ["head", "hhea", "maxp", "hmtx", "cmap", "OS/2", "name", "glyf", "loca", "CFF ", "CFF2", "kern", "GPOS", "GSUB",
                    "fvar", "avar", "gvar"] {
            let code = tag.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            if let data = CTFontCopyTable(font, CTFontTableTag(code), []) { tables[tag] = [UInt8](data as Data) }
        }
        return try FontFile(tables: tables)
    }
    #endif

    /// An installed font by PostScript, full or family name.
    public static func systemFont(_ name: String) throws -> FontFile {
        #if canImport(CoreText)
        let font = CTFontCreateWithName(name as CFString, 12, nil)
        let names = [CTFontCopyPostScriptName(font) as String, CTFontCopyFullName(font) as String, CTFontCopyFamilyName(font) as String]
        guard names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw ModelingError("No installed font is named \(name)")
        }
        return try installed(font)
        #else
        throw ModelingError("Installed fonts are read through CoreText on macOS; add the font file to the project as a font asset instead")
        #endif
    }

    /// For a character installed font `name` lacks: the first font of the system's fallback list for it
    /// (CoreText's cascade) that has the character and allows its outlines to be copied. Nil off macOS.
    static func systemCascade(_ name: String) -> (Unicode.Scalar) throws -> FontFile? {
        #if canImport(CoreText)
        let main = CTFontCreateWithName(name as CFString, 12, nil)
        let list = (CTFontCopyDefaultCascadeListForLanguages(main, nil) as? [CTFontDescriptor]) ?? []
        var read: [Int: FontFile?] = [:]
        return { c in
            for (k, descriptor) in list.enumerated() {
                if read[k] == nil {
                    let font = CTFontCreateWithFontDescriptor(descriptor, 12, nil)
                    let file = try? installed(font)
                    read[k] = file?.copyRefusal == nil && (CTFontCopyPostScriptName(font) as String) != "LastResort" ? file : nil
                }
                if let file = read[k] ?? nil, file.glyph(for: c) != nil { return file }
            }
            return nil
        }
        #else
        return { _ in nil }
        #endif
    }

    func source(fonts: [String: FontFile]) throws -> TextGlyphSource {
        if let key = font {
            guard var file = fonts[key] else { throw ModelingError("No font asset named \(key)") }
            if let variation { file = try variation.apply(file) }
            let others = try (fallback ?? []).map { k in
                guard let other = fonts[k] else { throw ModelingError("No font asset named \(k) (text fallback)") }
                return other
            }
            return TextGlyphSource(file, fallbacks: others)
        }
        guard let glyphs else {
            throw ModelingError("Text with systemFont \(systemFont ?? "") has no copied glyphs; build it through the scene on macOS to copy them")
        }
        if !glyphs.covers(string), let c = string.unicodeScalars.first(where: { $0 != "\n" && !glyphs.covers(String(Character($0))) }) {
            throw ModelingError("\(Self.missing(c, in: glyphs.family).description) among its copied glyphs; on macOS the scene copies them again from \(systemFont ?? "the font")")
        }
        return try TextGlyphSource(glyphs)
    }

    // MARK: Layout

    /// One placed glyph: its outline and where its origin sits, in meters along the line.
    struct Placed {
        var outline: [OutlineStep]
        var x: Double
        var line: Int
        var advance: Double
    }

    /// Lay the string out in meters: glyphs on baselines, lines `lineHeight` apart.
    func layout(_ font: TextGlyphSource) throws -> (glyphs: [Placed], lineWidths: [Double], lineHeight: Double) {
        let scale = em / font.unitsPerEm, track = Double(tracking ?? 0) * em, kern = kerning ?? true
        // A font without a space glyph spaces words by a quarter em.
        let spaceAdvance = try font.glyph(" ")?.advance ?? font.unitsPerEm / 4
        struct Word { var glyphs: [Placed]; var width: Double }
        let joining = ligatures ?? true
        func word(_ scalars: [Unicode.Scalar]) throws -> Word {
            // Kerning applies between two single glyphs, not into or out of a ligature.
            var result: [Placed] = [], x = 0.0, i = 0, previous: Unicode.Scalar?
            while i < scalars.count {
                let c = scalars[i]
                if joining, let (count, advance, outline) = try font.ligature(scalars, i) {
                    if i > 0 { x += track }
                    result.append(Placed(outline: outline, x: x, line: 0, advance: advance * scale))
                    x += advance * scale
                    i += count
                    previous = nil
                    continue
                }
                guard let g = try font.glyph(c) else { throw Self.missing(c, in: font.family) }
                if i > 0 { x += track + (kern ? previous.map { font.kerning($0, c) * scale } ?? 0 : 0) }
                result.append(Placed(outline: g.outline, x: x, line: 0, advance: g.advance * scale))
                x += g.advance * scale
                previous = c
                i += 1
            }
            return Word(glyphs: result, width: x)
        }
        let spaceWidth = spaceAdvance * scale + track
        var placed: [Placed] = [], widths: [Double] = [], line = 0
        var justify: [(line: Int, gaps: [Int], width: Double)] = []
        for paragraph in string.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false) {
            // Words keep their spacing; runs of spaces and tabs count as that many spaces.
            var words: [(gap: Int, word: Word)] = [], gap = 0, current: [Unicode.Scalar] = []
            for c in paragraph {
                if Self.isSpace(c) {
                    if !current.isEmpty { words.append((gap, try word(current))); current = []; gap = 0 }
                    gap += c == "\t" ? 4 : (c == "\r" ? 0 : 1)
                } else {
                    current.append(c)
                }
            }
            words.append((gap, try word(current)))
            var x = 0.0, lineStart = placed.count, gaps: [Int] = []
            for item in words {
                let lead = item.word.glyphs.isEmpty ? 0 : Double(item.gap) * spaceWidth
                if let width, placed.count > lineStart, x + lead + item.word.width > Double(width) {
                    // Wrap at this gap; the spaces themselves are dropped.
                    widths.append(x)
                    justify.append((line, gaps, x))
                    line += 1
                    x = 0
                    lineStart = placed.count
                    gaps = []
                } else {
                    x += lead
                    if lead > 0 && placed.count > lineStart { gaps.append(placed.count - lineStart) }
                }
                for var g in item.word.glyphs {
                    g.x += x
                    g.line = line
                    placed.append(g)
                }
                x += item.word.width
            }
            widths.append(x)
            line += 1
        }
        if alignment == .justify, let width {
            // Stretch the spaces of every wrapped line but the last of each paragraph.
            for entry in justify where !entry.gaps.isEmpty {
                let extra = (Double(width) - entry.width) / Double(entry.gaps.count)
                let first = placed.firstIndex { $0.line == entry.line }!
                var shift = 0.0, next = 0
                for i in first..<placed.count where placed[i].line == entry.line {
                    while next < entry.gaps.count && i - first >= entry.gaps[next] { shift += extra; next += 1 }
                    placed[i].x += shift
                }
                widths[entry.line] = Double(width)
            }
        }
        let height = (font.ascender - font.descender + font.lineGap) * scale * Double(lineSpacing ?? 1)
        return (placed, widths, height)
    }

    /// The polygons this text makes, reading font assets from `fonts`.
    public func polygons(fonts: [String: FontFile] = [:]) throws -> PolyMesh {
        let em = em
        var builder = PolyBuilder(positions: [])
        try solids(fonts: fonts) { solid, areas in try solid.build(areas, into: &builder, uvScale: 1 / em) }
        guard builder.faceCount > 0 else { throw ModelingError("The text has no visible characters") }
        return try builder.build()
    }

    /// The narrowest the bevel becomes where strokes are too thin for its full width, or nil when it keeps its width.
    public func bevelNarrowest(fonts: [String: FontFile] = [:]) throws -> Double? {
        var result: Double?
        try solids(fonts: fonts) { solid, areas in
            if let n = try solid.narrowest(areas) { result = min(result ?? n, n) }
        }
        return result
    }

    /// The loop with points added so that no edge is longer than `step`.
    static func subdivided(_ loop: PlanarLoop, step: Double) -> PlanarLoop {
        var points: [D2] = [], corners: [Bool] = []
        let n = loop.points.count
        for i in 0..<n {
            let a = loop.points[i], b = loop.points[(i + 1) % n]
            let pieces = max(1, Int((length2(b - a).squareRoot() / step).rounded(.up)))
            for k in 0..<pieces {
                points.append(a + (b - a) * (Double(k) / Double(pieces)))
                corners.append(k == 0 ? loop.corners[i] : false)
            }
        }
        return PlanarLoop(points, corners: corners)
    }

    /// The text's areas, each with the solid that places them: one call for straight text, one per glyph along a path.
    private func solids(fonts: [String: FontFile], _ body: (PlanarSolid, [PlanarArea]) throws -> Void) throws {
        try validate()
        let font = try source(fonts: fonts)
        let (glyphs, widths, lineHeight) = try layout(font)
        let scale = em / font.unitsPerEm
        let tolerance = (resolution?.error.map(Double.init) ?? em / 1000) / scale
        let shift: (Int) -> Double = { line in
            switch alignment ?? .left {
            case .left, .justify: 0
            case .center: -widths[line] / 2
            case .right: -widths[line]
            }
        }
        let solid = { (place: @escaping (D2, Double) -> V3) in
            PlanarSolid(depth: Double(depth ?? 0), bevel: bevel, caps: caps ?? .ngons, place: place)
        }
        if let path {
            let along = try PathPlacement(path)
            for g in glyphs {
                var loops = Outlines.loops(g.outline, tolerance: tolerance) { p in D2(p.x * scale, p.y * scale) }
                guard !loops.isEmpty else { continue }
                let centre = g.advance / 2
                for k in loops.indices { loops[k].points = loops[k].points.map { D2($0.x - centre, $0.y - Double(g.line) * lineHeight) } }
                var s = g.x + centre + shift(g.line)
                switch alignment ?? .left {
                case .left, .justify: break
                case .center: s += along.length / 2
                case .right: s += along.length
                }
                let frame = along.frame(at: s)
                if deform == true {
                    // Bent glyphs need short edges to follow the curve: none longer than a fortieth of an em.
                    let step = em / 40
                    for k in loops.indices { loops[k] = Self.subdivided(loops[k], step: step) }
                }
                let areas = try PlanarLoops.resolve(loops, rule: .nonzero)
                if deform == true {
                    try body(solid { p, h in
                        let f = along.frame(at: s + p.x)
                        let q = f.origin + f.up * p.y + f.normal * h
                        return V3(Float(q.x), Float(q.y), Float(q.z))
                    }, areas)
                } else {
                    try body(solid { p, h in
                        let q = frame.origin + frame.tangent * p.x + frame.up * p.y + frame.normal * h
                        return V3(Float(q.x), Float(q.y), Float(q.z))
                    }, areas)
                }
            }
        } else {
            var loops: [PlanarLoop] = []
            for g in glyphs {
                let dx = g.x + shift(g.line), dy = -Double(g.line) * lineHeight
                loops += Outlines.loops(g.outline, tolerance: tolerance) { p in D2(p.x * scale + dx, p.y * scale + dy) }
            }
            let areas = try PlanarLoops.resolve(loops, rule: .nonzero)
            try body(solid { p, h in V3(Float(p.x), Float(p.y), Float(h)) }, areas)
        }
    }
}

/// Positions and upright frames along a path by distance, for placing glyphs.
struct PathPlacement {
    struct Frame { var origin, tangent, up, normal: D3 }
    let samples: [SplineSample]
    let sides: [D3]
    let distances: [Double]
    var length: Double { distances.last ?? 0 }

    init(_ path: Spline) throws {
        let curve = SplineCurve(path)
        samples = curve.samples(SplineResolution(segments: 64))
        guard samples.count >= 2 else { throw ModelingError("Text path is too short") }
        sides = CurveShape.frames(samples, closed: path.isClosed)
        var d = [0.0]
        for k in 1..<samples.count {
            let v = samples[k].position - samples[k - 1].position
            d.append(d[k - 1] + (v * v).sum().squareRoot())
        }
        distances = d
        guard length > 0 else { throw ModelingError("Text path has no length") }
    }

    /// The frame `s` meters along; beyond the ends the path continues straight.
    func frame(at s: Double) -> Frame {
        var k = 0
        if s >= length { k = samples.count - 2 }
        else if s > 0 {
            var lo = 0, hi = distances.count - 1
            while hi - lo > 1 { let mid = (lo + hi) / 2; if distances[mid] <= s { lo = mid } else { hi = mid } }
            k = lo
        }
        let span = max(distances[k + 1] - distances[k], 1e-300), f = (s - distances[k]) / span
        func unit(_ v: D3) -> D3 { let l = (v * v).sum().squareRoot(); return l > 0 ? v / l : v }
        func cross(_ a: D3, _ b: D3) -> D3 { D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
        let a = samples[k], b = samples[k + 1]
        let tangent = unit(a.tangent * (1 - min(max(f, 0), 1)) + b.tangent * min(max(f, 0), 1))
        let origin = a.position + (b.position - a.position) * f
        var up = sides[k] * (1 - min(max(f, 0), 1)) + sides[k + 1] * min(max(f, 0), 1)
        up = unit(up - tangent * (up * tangent).sum())
        let tilt = a.tilt + (b.tilt - a.tilt) * min(max(f, 0), 1)
        if tilt != 0 { up = up * cos(tilt) + cross(tangent, up) * sin(tilt) }
        return Frame(origin: origin, tangent: tangent, up: up, normal: cross(tangent, up))
    }
}
