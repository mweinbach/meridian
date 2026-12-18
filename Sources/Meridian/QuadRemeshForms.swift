import Foundation

/// A whole-number combination of whole-number unknowns, plus a constant.
/// Terms are ascending by unknown and never zero.
struct QuadForm: Equatable {
    struct Term: Equatable { var unknown: Int32, factor: Int }
    var terms: [Term] = []
    var constant = 0

    init() {}
    init(constant: Int) { self.constant = constant }
    init(unknown: Int) { terms = [Term(unknown: Int32(unknown), factor: 1)] }

    var isZero: Bool { terms.isEmpty && constant == 0 }

    static prefix func - (a: QuadForm) -> QuadForm { a.scaled(-1) }
    static func + (a: QuadForm, b: QuadForm) -> QuadForm { a.adding(b, times: 1) }
    static func - (a: QuadForm, b: QuadForm) -> QuadForm { a.adding(b, times: -1) }

    func scaled(_ k: Int) -> QuadForm {
        var copy = self
        if k == 0 { return QuadForm() }
        for i in copy.terms.indices { copy.terms[i].factor *= k }
        copy.constant *= k
        return copy
    }

    func adding(_ other: QuadForm, times k: Int) -> QuadForm {
        if other.isZero || k == 0 { return self }
        var result = QuadForm(constant: constant + k * other.constant)
        result.terms.reserveCapacity(terms.count + other.terms.count)
        var i = 0, j = 0
        while i < terms.count || j < other.terms.count {
            if j == other.terms.count || (i < terms.count && terms[i].unknown < other.terms[j].unknown) {
                result.terms.append(terms[i])
                i += 1
            } else if i == terms.count || other.terms[j].unknown < terms[i].unknown {
                result.terms.append(Term(unknown: other.terms[j].unknown, factor: k * other.terms[j].factor))
                j += 1
            } else {
                let sum = terms[i].factor + k * other.terms[j].factor
                if sum != 0 { result.terms.append(Term(unknown: terms[i].unknown, factor: sum)) }
                i += 1
                j += 1
            }
        }
        return result
    }

    func factor(of unknown: Int32) -> Int {
        var low = 0, high = terms.count
        while low < high {
            let middle = (low + high) / 2
            if terms[middle].unknown < unknown { low = middle + 1 } else { high = middle }
        }
        return low < terms.count && terms[low].unknown == unknown ? terms[low].factor : 0
    }

    func value(_ x: [Double]) -> Double { terms.reduce(Double(constant)) { $0 + Double($1.factor) * x[Int($1.unknown)] } }
    func value(_ x: [Int]) -> Int { terms.reduce(constant) { $0 + $1.factor * x[Int($1.unknown)] } }
}

/// A pair of forms: a whole-number shift in the plane.
struct QuadShift: Equatable {
    var u = QuadForm(), v = QuadForm()

    subscript(_ i: Int) -> QuadForm { i == 0 ? u : v }
    static func + (a: QuadShift, b: QuadShift) -> QuadShift { QuadShift(u: a.u + b.u, v: a.v + b.v) }
    static func - (a: QuadShift, b: QuadShift) -> QuadShift { QuadShift(u: a.u - b.u, v: a.v - b.v) }

    /// Turned counterclockwise by quarter turns.
    func turned(_ quarters: Int) -> QuadShift {
        switch ((quarters % 4) + 4) % 4 {
        case 0: self
        case 1: QuadShift(u: -v, v: u)
        case 2: QuadShift(u: -u, v: -v)
        default: QuadShift(u: v, v: -u)
        }
    }
}

/// Solves linear equations over the whole numbers exactly. Every equation
/// removes one unknown in favor of the others; what is left can take any
/// whole values and the equations still hold.
struct QuadIntegers {
    private(set) var count: Int
    /// What each unknown is in terms of the free ones. Nil while it is free itself.
    private(set) var known: [QuadForm?]

    init(count: Int) {
        self.count = count
        known = [QuadForm?](repeating: nil, count: count)
    }

    func substitute(_ form: QuadForm) -> QuadForm {
        var result = QuadForm(constant: form.constant)
        var plain = QuadForm()
        for term in form.terms {
            if let other = known[Int(term.unknown)] { result = result.adding(other, times: term.factor) }
            else { plain.terms.append(term) }
        }
        return result + plain
    }

    private mutating func eliminate(_ p: Int32, as form: QuadForm) {
        for i in 0..<count {
            guard let k = known[i]?.factor(of: p), k != 0 else { continue }
            var old = known[i]!
            old.terms.removeAll { $0.unknown == p }
            known[i] = old.adding(form, times: k)
        }
        known[Int(p)] = form
    }

    /// Require `form` to be zero. False, and no change, if no whole numbers do that.
    mutating func require(_ form: QuadForm) -> Bool {
        var row = substitute(form)
        guard !row.terms.isEmpty else { return row.constant == 0 }
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? abs(a) : gcd(b, a % b) }
        let common = row.terms.reduce(0) { gcd($0, $1.factor) }
        guard row.constant % common == 0 else { return false }
        for i in row.terms.indices { row.terms[i].factor /= common }
        row.constant /= common
        while !row.terms.contains(where: { abs($0.factor) == 1 }) {
            // Euclid's step: trade the unknown with the least factor for one that absorbs multiples of it.
            let least = row.terms.min { (abs($0.factor), $0.unknown) < (abs($1.factor), $1.unknown) }!
            let fresh = Int32(count)
            count += 1
            known.append(nil)
            var form = QuadForm(unknown: Int(fresh)), changed = QuadForm(constant: row.constant)
            for term in row.terms where term.unknown != least.unknown {
                let q = Int((Double(term.factor) / Double(least.factor)).rounded(.down))
                form = form.adding(QuadForm(unknown: Int(term.unknown)), times: -q)
                changed = changed.adding(QuadForm(unknown: Int(term.unknown)), times: term.factor - q * least.factor)
            }
            changed = changed.adding(QuadForm(unknown: Int(fresh)), times: least.factor)
            eliminate(least.unknown, as: form)
            row = changed
        }
        let pivot = row.terms.first { abs($0.factor) == 1 }!
        row.terms.removeAll { $0.unknown == pivot.unknown }
        eliminate(pivot.unknown, as: row.scaled(-pivot.factor))
        return true
    }
}
