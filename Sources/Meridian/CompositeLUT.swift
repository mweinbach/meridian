import Foundation

/// A parsed Adobe/Iridas 3D `.cube` lookup table with tetrahedral interpolation.
/// Entries are stored in `.cube` order (red fastest, then green, then blue).
public struct CubeLUT: Equatable, Sendable {
    public static let sizeRange = 2...65
    public static let maximumBytes = 32 * 1024 * 1024

    public let title: String?
    public let size: Int
    public let domainMin: V3
    public let domainMax: V3
    public let entries: [V3]
    /// Canonical SHA-256 hex digest over size, domain bounds and IEEE 754 entry bits.
    public let digest: String

    private let invDomainSpan: V3
    private let scale: Float

    public init(title: String? = nil, size: Int, domainMin: V3 = .zero,
                domainMax: V3 = V3(repeating: 1), entries: [V3]) throws {
        guard Self.sizeRange.contains(size) else {
            throw CompositeError("LUT_3D_SIZE: found \(size); allowed \(Self.sizeRange.lowerBound)...\(Self.sizeRange.upperBound)")
        }
        let expected = size * size * size
        guard entries.count == expected else {
            throw CompositeError("LUT entries: found \(entries.count); expected \(expected) for size \(size)")
        }
        for (i, pair) in zip([domainMin.x, domainMin.y, domainMin.z], [domainMax.x, domainMax.y, domainMax.z]).enumerated() {
            guard pair.0.isFinite && pair.1.isFinite && pair.0 < pair.1 else {
                throw CompositeError("DOMAIN[\(i)]: min (\(pair.0)) must be finite and strictly less than max (\(pair.1))")
            }
        }
        for (i, v) in entries.enumerated() {
            guard v.x.isFinite && v.y.isFinite && v.z.isFinite else {
                throw CompositeError("LUT entry \(i): contains non-finite value")
            }
        }
        self.title = title
        self.size = size
        self.domainMin = domainMin
        self.domainMax = domainMax
        self.entries = entries
        self.invDomainSpan = V3(1 / (domainMax.x - domainMin.x),
                                1 / (domainMax.y - domainMin.y),
                                1 / (domainMax.z - domainMin.z))
        self.scale = Float(size - 1)
        self.digest = Self.computeDigest(size: size, domainMin: domainMin, domainMax: domainMax, entries: entries)
    }

    /// Parse an Adobe/Iridas 3D `.cube` file from raw UTF-8 bytes, reporting line numbers on error.
    public init(data: Data) throws {
        guard data.count <= Self.maximumBytes else {
            throw CompositeError("LUT file is \(data.count) bytes; allowed at most \(Self.maximumBytes) bytes")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw CompositeError("LUT file is not valid UTF-8 text")
        }
        try self.init(text: text)
    }

    /// Parse an Adobe/Iridas 3D `.cube` file from text, reporting 1-based line numbers on error.
    public init(text: String) throws {
        var title: String?
        var size: Int?
        var domainMin = V3.zero
        var domainMax = V3(repeating: 1)
        var hasDomainMin = false
        var hasDomainMax = false
        var entries = [V3]()
        var seenData = false
        var lineNumber = 0

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            lineNumber += 1
            var line = rawLine
            if line.last == "\r" { line = line.dropLast() }
            if let hash = line.firstIndex(of: "#") { line = line[..<hash] }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = parts.first else { continue }

            if first == "TITLE" {
                guard !seenData else { throw CompositeError("line \(lineNumber): TITLE must appear before LUT data") }
                guard title == nil else { throw CompositeError("line \(lineNumber): duplicate TITLE") }
                let rest = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if rest.count >= 2 && rest.first == "\"" && rest.last == "\"" {
                    title = String(rest.dropFirst().dropLast())
                } else {
                    title = rest
                }
                continue
            }
            if first == "LUT_1D_SIZE" {
                throw CompositeError("line \(lineNumber): 1D LUTs (LUT_1D_SIZE) are not supported; provide a 3D .cube LUT")
            }
            if first == "LUT_3D_SIZE" {
                guard !seenData else { throw CompositeError("line \(lineNumber): LUT_3D_SIZE must appear before LUT data") }
                guard size == nil else { throw CompositeError("line \(lineNumber): duplicate LUT_3D_SIZE") }
                guard parts.count == 2, let parsed = Int(parts[1]) else {
                    throw CompositeError("line \(lineNumber): LUT_3D_SIZE expects one integer in \(Self.sizeRange.lowerBound)...\(Self.sizeRange.upperBound)")
                }
                guard Self.sizeRange.contains(parsed) else {
                    throw CompositeError("line \(lineNumber): LUT_3D_SIZE \(parsed) out of range; allowed \(Self.sizeRange.lowerBound)...\(Self.sizeRange.upperBound)")
                }
                size = parsed
                entries.reserveCapacity(parsed * parsed * parsed)
                continue
            }
            if first == "DOMAIN_MIN" || first == "DOMAIN_MAX" {
                guard !seenData else { throw CompositeError("line \(lineNumber): \(first) must appear before LUT data") }
                let isMin = first == "DOMAIN_MIN"
                if isMin { guard !hasDomainMin else { throw CompositeError("line \(lineNumber): duplicate DOMAIN_MIN") } }
                else { guard !hasDomainMax else { throw CompositeError("line \(lineNumber): duplicate DOMAIN_MAX") } }
                guard parts.count == 4,
                      let r = Float(parts[1]), let g = Float(parts[2]), let b = Float(parts[3]),
                      r.isFinite, g.isFinite, b.isFinite else {
                    throw CompositeError("line \(lineNumber): \(first) expects three finite numbers")
                }
                if isMin { domainMin = V3(r, g, b); hasDomainMin = true }
                else { domainMax = V3(r, g, b); hasDomainMax = true }
                continue
            }
            // Resolve-style OCIO bakes can give a common range instead of
            // per-channel DOMAIN_MIN/MAX. A shaper plus a cube is a different processor.
            if first == "LUT_3D_INPUT_RANGE" {
                guard !seenData, !hasDomainMin, !hasDomainMax,
                      parts.count == 3, let low = Float(parts[1]), let high = Float(parts[2]),
                      low.isFinite, high.isFinite, low < high else {
                    throw CompositeError("line \(lineNumber): LUT_3D_INPUT_RANGE needs one finite low/high pair before the data, without DOMAIN_MIN/MAX")
                }
                domainMin = V3(repeating: low)
                domainMax = V3(repeating: high)
                hasDomainMin = true
                hasDomainMax = true
                continue
            }
            if first == "LUT_1D_INPUT_RANGE" || first.first?.isLetter == true {
                throw CompositeError("line \(lineNumber): unsupported or unknown keyword \"\(first)\"")
            }

            guard let currentSize = size else {
                throw CompositeError("line \(lineNumber): LUT data found before LUT_3D_SIZE")
            }
            seenData = true
            let expected = currentSize * currentSize * currentSize
            guard entries.count < expected else {
                throw CompositeError("line \(lineNumber): too many LUT entries; expected \(expected) for size \(currentSize)")
            }
            guard parts.count == 3,
                  let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]),
                  r.isFinite, g.isFinite, b.isFinite else {
                throw CompositeError("line \(lineNumber): expected three finite RGB numbers")
            }
            entries.append(V3(r, g, b))
        }

        guard let finalSize = size else {
            throw CompositeError("line \(lineNumber): missing LUT_3D_SIZE header")
        }
        let expected = finalSize * finalSize * finalSize
        guard entries.count == expected else {
            throw CompositeError("line \(lineNumber): truncated LUT; found \(entries.count) of \(expected) entries")
        }
        try self.init(title: title, size: finalSize, domainMin: domainMin, domainMax: domainMax, entries: entries)
    }

    /// Evaluate the 3D LUT using exact 6-tetrahedra interpolation.
    @inline(__always) public func sample(_ color: V3) -> V3 {
        let nr: Float = color.x.isFinite ? min(1, max(0, (color.x - domainMin.x) * invDomainSpan.x)) : 0
        let ng: Float = color.y.isFinite ? min(1, max(0, (color.y - domainMin.y) * invDomainSpan.y)) : 0
        let nb: Float = color.z.isFinite ? min(1, max(0, (color.z - domainMin.z) * invDomainSpan.z)) : 0
        let ur: Float = nr * scale
        let ug: Float = ng * scale
        let ub: Float = nb * scale
        let maxIdx = size - 2
        let i0 = min(maxIdx, Int(ur))
        let j0 = min(maxIdx, Int(ug))
        let k0 = min(maxIdx, Int(ub))
        let fx: Float = ur - Float(i0)
        let fy: Float = ug - Float(j0)
        let fz: Float = ub - Float(k0)
        let s = size
        let s2 = s * s
        let base = i0 + j0 * s + k0 * s2
        let c000 = entries[base]
        let c111 = entries[base + 1 + s + s2]
        if fx > fy {
            if fy > fz {
                let c100 = entries[base + 1]
                let c110 = entries[base + 1 + s]
                let d1 = (c100 - c000) * fx
                let d2 = (c110 - c100) * fy
                let d3 = (c111 - c110) * fz
                return c000 + d1 + d2 + d3
            } else if fx > fz {
                let c100 = entries[base + 1]
                let c101 = entries[base + 1 + s2]
                let d1 = (c100 - c000) * fx
                let d2 = (c111 - c101) * fy
                let d3 = (c101 - c100) * fz
                return c000 + d1 + d2 + d3
            } else {
                let c001 = entries[base + s2]
                let c101 = entries[base + 1 + s2]
                let d1 = (c101 - c001) * fx
                let d2 = (c111 - c101) * fy
                let d3 = (c001 - c000) * fz
                return c000 + d1 + d2 + d3
            }
        } else {
            if fz > fy {
                let c001 = entries[base + s2]
                let c011 = entries[base + s + s2]
                let d1 = (c111 - c011) * fx
                let d2 = (c011 - c001) * fy
                let d3 = (c001 - c000) * fz
                return c000 + d1 + d2 + d3
            } else if fz > fx {
                let c010 = entries[base + s]
                let c011 = entries[base + s + s2]
                let d1 = (c111 - c011) * fx
                let d2 = (c010 - c000) * fy
                let d3 = (c011 - c010) * fz
                return c000 + d1 + d2 + d3
            } else {
                let c010 = entries[base + s]
                let c110 = entries[base + 1 + s]
                let d1 = (c110 - c010) * fx
                let d2 = (c010 - c000) * fy
                let d3 = (c111 - c110) * fz
                return c000 + d1 + d2 + d3
            }
        }
    }

    private static func computeDigest(size: Int, domainMin: V3, domainMax: V3, entries: [V3]) -> String {
        var sha = SHA256Digest()
        var words = [UInt32]()
        words.reserveCapacity(7 + entries.count * 3)
        words.append(UInt32(size).littleEndian)
        for v in [domainMin, domainMax] {
            words.append(v.x.bitPattern.littleEndian)
            words.append(v.y.bitPattern.littleEndian)
            words.append(v.z.bitPattern.littleEndian)
        }
        for v in entries {
            words.append(v.x.bitPattern.littleEndian)
            words.append(v.y.bitPattern.littleEndian)
            words.append(v.z.bitPattern.littleEndian)
        }
        sha.update(values: words)
        return sha.finish()
    }
}
