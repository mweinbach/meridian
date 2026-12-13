import Foundation

/// Signed integer of unbounded size. Exact predicates on rational
/// intersection points multiply input coordinates up to twenty times over,
/// which no portable fixed-width type holds. Only ring operations and the
/// sign are needed; nothing here divides.
struct MeshBooleanInteger: Equatable, Sendable {
    /// Magnitude, least significant limb first, with no zero limb on top.
    private var limbs: [UInt64]
    private var negative: Bool

    static let zero = MeshBooleanInteger(limbs: [], negative: false)

    private init(limbs: [UInt64], negative: Bool) {
        self.limbs = limbs
        self.negative = negative && !limbs.isEmpty
    }

    init(_ value: Int) {
        self.init(limbs: value == 0 ? [] : [value.magnitude].map(UInt64.init), negative: value < 0)
    }

    /// `significand` · 2^`shift` for a nonnegative shift.
    init(_ significand: Int64, shiftedLeft shift: Int) {
        precondition(shift >= 0)
        let magnitude = significand.magnitude
        guard magnitude != 0 else { self = .zero; return }
        let words = shift / 64, bits = shift % 64
        var limbs = [UInt64](repeating: 0, count: words)
        limbs.append(magnitude << UInt64(bits))
        if bits > 0, magnitude >> UInt64(64 - bits) != 0 { limbs.append(magnitude >> UInt64(64 - bits)) }
        self.init(limbs: limbs, negative: significand < 0)
    }

    /// The exact value of a finite double times 2^`shift`, which must be an integer.
    init(_ value: Double, shiftedLeft shift: Int) {
        guard value != 0 else { self = .zero; return }
        // value = significand · 2^(exponent − 52) with a 53-bit integer significand.
        let significand = Int64(value.significandBitPattern | (value.isNormal ? 1 << 52 : 0))
        let exponent = (value.isNormal ? Int(value.exponent) : -1022) - 52
        let zeros = significand.trailingZeroBitCount
        self.init((value < 0 ? -significand : significand) >> Int64(zeros), shiftedLeft: exponent + zeros + shift)
    }

    var isZero: Bool { limbs.isEmpty }
    var signum: Int { limbs.isEmpty ? 0 : negative ? -1 : 1 }

    static prefix func - (a: Self) -> Self { Self(limbs: a.limbs, negative: !a.negative) }

    private static func compare(_ a: [UInt64], _ b: [UInt64]) -> Int {
        if a.count != b.count { return a.count < b.count ? -1 : 1 }
        var i = a.count - 1
        while i >= 0 {
            if a[i] != b[i] { return a[i] < b[i] ? -1 : 1 }
            i -= 1
        }
        return 0
    }

    private static func sum(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        let (long, short) = a.count >= b.count ? (a, b) : (b, a)
        var result = long, carry = false
        for i in long.indices {
            if i >= short.count && !carry { break }
            let (partial, first) = long[i].addingReportingOverflow(i < short.count ? short[i] : 0)
            let (total, second) = partial.addingReportingOverflow(carry ? 1 : 0)
            result[i] = total
            carry = first || second
        }
        if carry { result.append(1) }
        return result
    }

    /// `a − b` for magnitudes with a ≥ b.
    private static func difference(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        var result = a, borrow = false
        for i in a.indices {
            if i >= b.count && !borrow { break }
            let (partial, first) = a[i].subtractingReportingOverflow(i < b.count ? b[i] : 0)
            let (total, second) = partial.subtractingReportingOverflow(borrow ? 1 : 0)
            result[i] = total
            borrow = first || second
        }
        while result.last == 0 { result.removeLast() }
        return result
    }

    static func + (a: Self, b: Self) -> Self {
        if a.negative == b.negative { return Self(limbs: sum(a.limbs, b.limbs), negative: a.negative) }
        switch compare(a.limbs, b.limbs) {
        case 0: return .zero
        case 1: return Self(limbs: difference(a.limbs, b.limbs), negative: a.negative)
        default: return Self(limbs: difference(b.limbs, a.limbs), negative: b.negative)
        }
    }

    static func - (a: Self, b: Self) -> Self { a + -b }

    static func * (a: Self, b: Self) -> Self {
        guard !a.limbs.isEmpty, !b.limbs.isEmpty else { return .zero }
        let n = a.limbs.count, m = b.limbs.count
        var result = [UInt64](repeating: 0, count: n + m)
        a.limbs.withUnsafeBufferPointer { x in
            b.limbs.withUnsafeBufferPointer { y in
                result.withUnsafeMutableBufferPointer { r in
                    for i in 0..<n {
                        var carry: UInt64 = 0
                        for j in 0..<m {
                            // high ≤ 2^64 − 2, so absorbing both carries cannot overflow.
                            let (high, low) = x[i].multipliedFullWidth(by: y[j])
                            let (partial, first) = r[i + j].addingReportingOverflow(low)
                            let (total, second) = partial.addingReportingOverflow(carry)
                            r[i + j] = total
                            carry = high &+ (first ? 1 : 0) &+ (second ? 1 : 0)
                        }
                        r[i + m] = carry
                    }
                }
            }
        }
        if result.last == 0 { result.removeLast() }
        return Self(limbs: result, negative: a.negative != b.negative)
    }

    static func * (a: Self, b: Int) -> Self { a * Self(b) }

    /// Sign of `a − b` without forming the difference.
    static func order(_ a: Self, _ b: Self) -> Int {
        if a.signum != b.signum { return a.signum < b.signum ? -1 : 1 }
        let magnitude = compare(a.limbs, b.limbs)
        return a.negative ? -magnitude : magnitude
    }

    /// Fraction in ±[0.5, 1] and a binary exponent, within one part in 2^52.
    /// The value can exceed the range of a double, so the two stay separate.
    var scientific: (fraction: Double, exponent: Int) {
        guard let top = limbs.last else { return (0, 0) }
        let zeros = top.leadingZeroBitCount
        var leading = top << UInt64(zeros)
        if zeros > 0, limbs.count > 1 { leading |= limbs[limbs.count - 2] >> UInt64(64 - zeros) }
        let fraction = Double(leading) * 0x1p-64
        return (negative ? -fraction : fraction, 64 * limbs.count - zeros)
    }

    /// The nearest double to `self / divisor`, to a few units in the last place.
    func ratio(to divisor: Self) -> Double {
        let a = scientific, b = divisor.scientific
        return Double(sign: .plus, exponent: a.exponent - b.exponent, significand: a.fraction / b.fraction)
    }
}
