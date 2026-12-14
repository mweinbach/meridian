import Foundation

/// OpenEXR's Huffman coder for 16-bit words, as PIZ uses it: a canonical code
/// of at most 58 bits per symbol, the code lengths packed six bits each with
/// runs of unused symbols, and one extra symbol that repeats the last word.
enum EXRHuffman {
    private static let symbols = 65537, longest = 58
    private static let shortZeroRun = 59, longZeroRun = 63, shortestLongRun = 6, longestLongRun = 261

    private struct BitWriter {
        var bytes = [UInt8]()
        private var buffer: UInt64 = 0
        private(set) var count = 0

        mutating func put(_ value: UInt64, bits: Int) {
            if bits > 32 {
                put(value >> 32, bits: bits - 32)
                put(value & 0xffff_ffff, bits: 32)
                return
            }
            buffer = buffer << UInt64(bits) | value
            count += bits
            while count >= 8 {
                count -= 8
                bytes.append(UInt8(truncatingIfNeeded: buffer >> UInt64(count)))
            }
        }

        /// Pad the last byte with zeros. Returns the bits written.
        mutating func finish() -> Int {
            let bits = bytes.count * 8 + count
            if count > 0 { bytes.append(UInt8(truncatingIfNeeded: buffer << UInt64(8 - count))) }
            count = 0
            return bits
        }
    }

    private struct BitReader {
        let bytes: ArraySlice<UInt8>
        var at: Int
        private var buffer: UInt64 = 0
        private var count = 0
        private(set) var used = 0

        init(_ bytes: ArraySlice<UInt8>) {
            self.bytes = bytes
            at = bytes.startIndex
        }

        /// The next `n` bits without consuming them; zeros past the end.
        mutating func peek(_ n: Int) -> Int {
            while count <= 56, at < bytes.endIndex {
                buffer = buffer << 8 | UInt64(bytes[at])
                at += 1
                count += 8
            }
            let mask = (1 << n) - 1
            return count >= n ? Int(truncatingIfNeeded: buffer >> UInt64(count - n)) & mask
                : Int(truncatingIfNeeded: buffer << UInt64(n - count)) & mask
        }

        mutating func skip(_ n: Int) {
            count = max(0, count - n)
            used += n
        }

        mutating func take(_ n: Int) -> Int {
            let value = peek(n)
            skip(n)
            return value
        }
    }

    /// Code lengths from frequencies: the depth of each used symbol in its Huffman tree.
    private static func lengths(_ frequency: [UInt64]) -> [UInt8]? {
        var weight = [UInt64](), parent = [Int](), leaf = [Int]()
        for (symbol, n) in frequency.enumerated() where n > 0 {
            weight.append(n)
            leaf.append(symbol)
        }
        parent = [Int](repeating: -1, count: weight.count)
        // A binary min-heap of node indices, ordered by weight and then index so the tree is the same on every run.
        var heap = Array(weight.indices)
        func before(_ a: Int, _ b: Int) -> Bool { weight[a] != weight[b] ? weight[a] < weight[b] : a < b }
        func sink(_ start: Int) {
            var i = start
            while true {
                var least = i
                for child in [2 * i + 1, 2 * i + 2] where child < heap.count && before(heap[child], heap[least]) { least = child }
                if least == i { return }
                heap.swapAt(i, least)
                i = least
            }
        }
        func pop() -> Int {
            let top = heap[0]
            heap[0] = heap[heap.count - 1]
            heap.removeLast()
            if !heap.isEmpty { sink(0) }
            return top
        }
        for i in stride(from: heap.count / 2 - 1, through: 0, by: -1) { sink(i) }
        while heap.count > 1 {
            let a = pop(), b = pop()
            weight.append(weight[a] + weight[b])
            parent.append(-1)
            parent[a] = weight.count - 1
            parent[b] = weight.count - 1
            heap.append(weight.count - 1)
            var i = heap.count - 1
            while i > 0, before(heap[i], heap[(i - 1) / 2]) {
                heap.swapAt(i, (i - 1) / 2)
                i = (i - 1) / 2
            }
        }
        var result = [UInt8](repeating: 0, count: symbols)
        for (i, symbol) in leaf.enumerated() {
            var depth = 0, node = i
            while parent[node] >= 0 {
                node = parent[node]
                depth += 1
            }
            guard depth <= longest else { return nil }
            result[symbol] = UInt8(depth)
        }
        return result
    }

    /// OpenEXR's canonical codes: within a length, ascending symbols take
    /// ascending codes; longer codes are numerically lower.
    private static func codes(_ lengths: [UInt8]) -> [UInt64] {
        var next = [UInt64](repeating: 0, count: longest + 1)
        for length in lengths { next[Int(length)] += 1 }
        var code: UInt64 = 0
        for length in stride(from: longest, to: 0, by: -1) {
            let following = (code + next[length]) >> 1
            next[length] = code
            code = following
        }
        return lengths.map { length in
            guard length > 0 else { return 0 }
            defer { next[Int(length)] += 1 }
            return next[Int(length)]
        }
    }

    static func compress(_ words: [UInt16]) -> [UInt8]? {
        guard !words.isEmpty else { return [] }
        var frequency = [UInt64](repeating: 0, count: symbols)
        for word in words { frequency[Int(word)] += 1 }
        let first = frequency.firstIndex { $0 > 0 }!, run = frequency.lastIndex { $0 > 0 }! + 1
        frequency[run] = 1
        guard let lengths = lengths(frequency) else { return nil }
        let codes = codes(lengths)

        var table = BitWriter()
        var symbol = first
        while symbol <= run {
            let length = Int(lengths[symbol])
            if length == 0 {
                var zeros = 1
                while symbol < run, zeros < longestLongRun, lengths[symbol + 1] == 0 {
                    symbol += 1
                    zeros += 1
                }
                if zeros >= shortestLongRun {
                    table.put(UInt64(longZeroRun), bits: 6)
                    table.put(UInt64(zeros - shortestLongRun), bits: 8)
                } else if zeros >= 2 {
                    table.put(UInt64(shortZeroRun + zeros - 2), bits: 6)
                } else {
                    table.put(0, bits: 6)
                }
            } else {
                table.put(UInt64(length), bits: 6)
            }
            symbol += 1
        }
        _ = table.finish()

        var data = BitWriter()
        func send(_ word: UInt16, repeats: Int) {
            let length = Int(lengths[Int(word)]), code = codes[Int(word)]
            // The word, then either the run symbol and a count, or the word again each time.
            if length + Int(lengths[run]) + 8 < length * repeats {
                data.put(code, bits: length)
                data.put(codes[run], bits: Int(lengths[run]))
                data.put(UInt64(repeats), bits: 8)
            } else {
                for _ in 0...repeats { data.put(code, bits: length) }
            }
        }
        var last = words[0], repeats = 0
        for word in words.dropFirst() {
            if word == last && repeats < 255 {
                repeats += 1
            } else {
                send(last, repeats: repeats)
                repeats = 0
            }
            last = word
        }
        send(last, repeats: repeats)
        let bits = data.finish()

        var out = [UInt8]()
        out.reserveCapacity(20 + table.bytes.count + data.bytes.count)
        for value in [first, run, table.bytes.count, bits, 0] {
            withUnsafeBytes(of: UInt32(value).littleEndian) { out.append(contentsOf: $0) }
        }
        return out + table.bytes + data.bytes
    }

    /// Decode exactly `count` words, or nil when the stream is not a valid code for them.
    static func decompress(_ input: ArraySlice<UInt8>, count: Int) -> [UInt16]? {
        guard count > 0 else { return input.isEmpty ? [] : nil }
        guard input.count >= 20 else { return nil }
        func u32(_ at: Int) -> Int {
            let i = input.startIndex + at
            return Int(input[i]) | Int(input[i + 1]) << 8 | Int(input[i + 2]) << 16 | Int(input[i + 3]) << 24
        }
        let first = u32(0), run = u32(4), bits = u32(12)
        guard first <= run, run < symbols, bits >= 0, (bits + 7) / 8 <= input.count - 20 else { return nil }
        var lengths = [UInt8](repeating: 0, count: symbols)
        var table = BitReader(input.dropFirst(20))
        var symbol = first
        while symbol <= run {
            let length = table.take(6)
            var zeros = 0
            if length == longZeroRun { zeros = table.take(8) + shortestLongRun }
            else if length >= shortZeroRun { zeros = length - shortZeroRun + 2 }
            else {
                lengths[symbol] = UInt8(length)
                symbol += 1
                continue
            }
            guard symbol + zeros <= run + 1 else { return nil }
            symbol += zeros
        }
        let start = input.startIndex + 20 + (table.used + 7) / 8
        guard start + (bits + 7) / 8 <= input.endIndex else { return nil }
        let codes = codes(lengths)

        // Codes of up to `quick` bits resolve in one lookup; longer ones by length.
        let quick = 12
        var fast = [UInt32](repeating: 0, count: 1 << quick)
        var slow = [[(code: UInt64, symbol: Int)]](repeating: [], count: longest + 1)
        for s in first...run where lengths[s] > 0 {
            let length = Int(lengths[s])
            if length <= quick {
                let low = Int(codes[s]) << (quick - length)
                for entry in low..<(low + 1 << (quick - length)) { fast[entry] = UInt32(s) << 8 | UInt32(length) }
            } else {
                slow[length].append((codes[s], s))
            }
        }
        var out = [UInt16]()
        out.reserveCapacity(count)
        var reader = BitReader(input[start...])
        while reader.used < bits {
            var decoded = -1
            let entry = fast[reader.peek(quick)]
            if entry != 0 {
                decoded = Int(entry >> 8)
                reader.skip(Int(entry & 0xff))
            } else {
                var code = UInt64(reader.take(quick)), length = quick
                while decoded < 0 {
                    length += 1
                    guard length <= longest else { return nil }
                    code = code << 1 | UInt64(reader.take(1))
                    // Symbols of one length hold consecutive codes in order.
                    if let base = slow[length].first?.code, code >= base, Int(code - base) < slow[length].count {
                        decoded = slow[length][Int(code - base)].symbol
                    }
                }
            }
            guard reader.used <= bits else { return nil }
            if decoded == run {
                let repeats = reader.take(8)
                guard let last = out.last, out.count + repeats <= count, reader.used <= bits else { return nil }
                out.append(contentsOf: repeatElement(last, count: repeats))
            } else {
                guard out.count < count else { return nil }
                out.append(UInt16(decoded))
            }
        }
        return out.count == count ? out : nil
    }
}
