#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// High-performance, pure-Swift `Codable` JSON decoder powered by a single-pass
/// flat UTF-8 tape, 16-bit per-object key bloom filters, sequential-hint inline
/// key matching, bulk `memchr`/`memcpy` escape decoding, and Eisel-Lemire exact
/// floating-point parsing.
public struct PopJSONDecoder: Sendable {
    public enum DateDecodingStrategy: Sendable {
        case deferredToDate
        case secondsSince1970
        case millisecondsSince1970
        case iso8601
    }

    public enum DataDecodingStrategy: Sendable {
        case base64
        case deferredToData
    }

    public var dateDecodingStrategy: DateDecodingStrategy = .deferredToDate
    public var dataDecodingStrategy: DataDecodingStrategy = .base64
    public var maxDepth: Int = DirectJSONParser.defaultMaxDepth

    public init() {}

    public func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        if type == JSONValue.self {
            return try DirectJSONParser.parse(JSONValue.self, from: data, maxDepth: maxDepth) as! T
        }
        if type == [JSONValue].self {
            return try DirectJSONParser.parseArray(JSONValue.self, from: data, maxDepth: maxDepth) as! T
        }
        if type == [String: JSONValue].self {
            return try DirectJSONParser.parseObject(JSONValue.self, from: data, maxDepth: maxDepth) as! T
        }
        guard data.count <= Int(Int32.max) else {
            throw DirectJSONError.invalidUTF8
        }
        return try data.withUnsafeBytes { raw in
            let tape = try JSONTape.build(from: raw, maxDepth: maxDepth)
            return try withExtendedLifetime(tape) {
                let decoder = PopTapeDecoder(
                    tape: tape,
                    index: 0,
                    depth: 0,
                    dateStrategy: dateDecodingStrategy,
                    dataStrategy: dataDecodingStrategy
                )
                return try decoder.unbox(type, at: 0)
            }
        }
    }
}

// MARK: - Compact 12-Byte Tape Entry

private enum TapeTag: UInt8 {
    case null = 0
    case boolFalse = 1
    case boolTrue = 2
    case number = 3
    case string = 4
    case array = 5
    case object = 6
}

/// Compact 12-byte tape token (4-byte aligned, zero padding).
/// - `.string`: `flags` bit 0 = hasEscapes, `aux` = firstByte | (lastByte << 8), `a` = start, `b` = length.
/// - `.number`: `flags` bit 0 = isFloat, `a` = start, `b` = length.
/// - `.object`: `aux` = 16-bit key bloom filter (`0xFFFF` if any escaped key), `a` = memberCount, `b` = endIndex.
/// - `.array`: `a` = elementCount, `b` = endIndex.
private struct TapeEntry {
    var tag: TapeTag
    var flags: UInt8
    var aux: UInt16
    var a: Int32
    var b: Int32
}

@inline(__always)
private func keyBloomBit(length: Int, first: UInt8, last: UInt8) -> UInt16 {
    let h = (length &* 7) ^ Int(first) ^ (Int(last) &<< 2)
    return UInt16(1) &<< (h & 15)
}

@inline(__always)
private func fastBytesEqual(_ lhs: UnsafePointer<UInt8>, _ rhs: UnsafePointer<UInt8>, count: Int) -> Bool {
    if count <= 2 {
        // First & last bytes already matched via `aux`.
        return true
    }
    if count == 3 {
        return lhs[1] == rhs[1]
    }
    if count <= 8 {
        let lp = UnsafeRawPointer(lhs)
        let rp = UnsafeRawPointer(rhs)
        let tail = count &- 4
        return lp.loadUnaligned(as: UInt32.self) == rp.loadUnaligned(as: UInt32.self)
            && lp.advanced(by: tail).loadUnaligned(as: UInt32.self) == rp.advanced(by: tail).loadUnaligned(as: UInt32.self)
    }
    if count <= 16 {
        let lp = UnsafeRawPointer(lhs)
        let rp = UnsafeRawPointer(rhs)
        let tail = count &- 8
        return lp.loadUnaligned(as: UInt64.self) == rp.loadUnaligned(as: UInt64.self)
            && lp.advanced(by: tail).loadUnaligned(as: UInt64.self) == rp.advanced(by: tail).loadUnaligned(as: UInt64.self)
    }
    return memcmp(lhs, rhs, count) == 0
}

// MARK: - Raw Backing Tape (Zero Exclusivity / Zero Bounds Checks in Hot Loops)

private final class JSONTape {
    let base: UnsafePointer<UInt8>
    let byteCount: Int
    let entries: UnsafeMutablePointer<TapeEntry>
    let entryCount: Int
    let hints: UnsafeMutablePointer<Int>
    let hintsCapacity: Int
    let scratchPtr: UnsafeMutablePointer<UInt8>
    let scratchCapacity: Int
    private var dynamicScratch: UnsafeMutablePointer<UInt8>?
    private var dynamicScratchCap: Int = 0

    init(
        base: UnsafePointer<UInt8>,
        byteCount: Int,
        entries: UnsafeMutablePointer<TapeEntry>,
        entryCount: Int,
        maxDepth: Int
    ) {
        self.base = base
        self.byteCount = byteCount
        self.entries = entries
        self.entryCount = entryCount
        let hCap = max(64, maxDepth &+ 4)
        self.hintsCapacity = hCap
        self.hints = UnsafeMutablePointer<Int>.allocate(capacity: hCap)
        self.hints.initialize(repeating: 0, count: hCap)
        let sCap = 4096
        self.scratchCapacity = sCap
        self.scratchPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: sCap)
    }

    deinit {
        free(entries)
        hints.deallocate()
        scratchPtr.deallocate()
        if let dyn = dynamicScratch {
            free(dyn)
        }
    }

    @inline(__always)
    func nextIndex(after index: Int) -> Int {
        let entry = entries[index]
        if entry.tag == .array || entry.tag == .object {
            return Int(entry.b)
        }
        return index &+ 1
    }

    // MARK: - Scalar Decoders from Tape

    @inline(__always)
    func decodeString(at index: Int) throws -> String {
        let entry = entries[index]
        guard entry.tag == .string else {
            throw DirectJSONError.typeMismatch(expected: "String")
        }
        let start = Int(entry.a)
        let len = Int(entry.b)
        if entry.flags == 0 {
            if len == 0 { return "" }
            return String(
                decoding: UnsafeBufferPointer(start: base.advanced(by: start), count: len),
                as: UTF8.self
            )
        }
        return try decodeEscapedString(start: start, length: len)
    }

    private func scratchBuffer(minCapacity: Int) -> UnsafeMutablePointer<UInt8> {
        if minCapacity <= scratchCapacity {
            return scratchPtr
        }
        if minCapacity > dynamicScratchCap {
            let newCap = max(minCapacity, dynamicScratchCap &* 2)
            let raw = dynamicScratch == nil ? malloc(newCap) : realloc(dynamicScratch, newCap)
            guard let raw else { fatalError("JSONTape scratch allocation failed") }
            dynamicScratch = raw.assumingMemoryBound(to: UInt8.self)
            dynamicScratchCap = newCap
        }
        return dynamicScratch!
    }

    func decodeEscapedString(start: Int, length: Int) throws -> String {
        let dst = scratchBuffer(minCapacity: length)
        var outLen = 0
        var i = start
        let end = start &+ length
        let rawBase = UnsafeRawPointer(base)

        while i < end {
            if let slashPtr = memchr(rawBase.advanced(by: i), 0x5C, end &- i) {
                let slashOffset = rawBase.distance(to: slashPtr)
                let plainLen = slashOffset &- i
                if plainLen > 0 {
                    memcpy(dst.advanced(by: outLen), base.advanced(by: i), plainLen)
                    outLen &+= plainLen
                }
                i = slashOffset &+ 1
                let esc = base[i]
                i &+= 1
                switch esc {
                case 0x22: dst[outLen] = 0x22; outLen &+= 1
                case 0x5C: dst[outLen] = 0x5C; outLen &+= 1
                case 0x2F: dst[outLen] = 0x2F; outLen &+= 1
                case 0x62: dst[outLen] = 0x08; outLen &+= 1
                case 0x66: dst[outLen] = 0x0C; outLen &+= 1
                case 0x6E: dst[outLen] = 0x0A; outLen &+= 1
                case 0x72: dst[outLen] = 0x0D; outLen &+= 1
                case 0x74: dst[outLen] = 0x09; outLen &+= 1
                case 0x75:
                    let unit = parseHex4(at: i)
                    i &+= 4
                    if unit >= 0xD800 && unit <= 0xDBFF {
                        i &+= 2 // skip \u
                        let low = parseHex4(at: i)
                        i &+= 4
                        let scalarValue = 0x10000 &+ ((UInt32(unit &- 0xD800) &<< 10) | UInt32(low &- 0xDC00))
                        outLen = writeUTF8Scalar(scalarValue, to: dst, at: outLen)
                    } else {
                        outLen = writeUTF8Scalar(UInt32(unit), to: dst, at: outLen)
                    }
                default:
                    throw DirectJSONError.invalidEscape(offset: i)
                }
            } else {
                let rem = end &- i
                memcpy(dst.advanced(by: outLen), base.advanced(by: i), rem)
                outLen &+= rem
                break
            }
        }
        return String(decoding: UnsafeBufferPointer(start: dst, count: outLen), as: UTF8.self)
    }

    @inline(__always)
    private func parseHex4(at offset: Int) -> UInt16 {
        func hex(_ b: UInt8) -> UInt16 {
            if b <= 0x39 { return UInt16(b &- 0x30) }
            if b <= 0x46 { return UInt16(b &- 0x41 &+ 10) }
            return UInt16(b &- 0x61 &+ 10)
        }
        return (hex(base[offset]) &<< 12)
            | (hex(base[offset &+ 1]) &<< 8)
            | (hex(base[offset &+ 2]) &<< 4)
            | hex(base[offset &+ 3])
    }

    @inline(__always)
    private func writeUTF8Scalar(_ v: UInt32, to dst: UnsafeMutablePointer<UInt8>, at pos: Int) -> Int {
        if v < 0x80 {
            dst[pos] = UInt8(truncatingIfNeeded: v)
            return pos &+ 1
        } else if v < 0x800 {
            dst[pos] = UInt8(0xC0 | (v >> 6))
            dst[pos &+ 1] = UInt8(0x80 | (v & 0x3F))
            return pos &+ 2
        } else if v < 0x10000 {
            dst[pos] = UInt8(0xE0 | (v >> 12))
            dst[pos &+ 1] = UInt8(0x80 | ((v >> 6) & 0x3F))
            dst[pos &+ 2] = UInt8(0x80 | (v & 0x3F))
            return pos &+ 3
        } else {
            dst[pos] = UInt8(0xF0 | (v >> 18))
            dst[pos &+ 1] = UInt8(0x80 | ((v >> 12) & 0x3F))
            dst[pos &+ 2] = UInt8(0x80 | ((v >> 6) & 0x3F))
            dst[pos &+ 3] = UInt8(0x80 | (v & 0x3F))
            return pos &+ 4
        }
    }

    @inline(__always)
    func keyEquals(
        at keyIndex: Int,
        utf8Base: UnsafePointer<UInt8>?,
        length: Int,
        length32: Int32,
        aux: UInt16
    ) -> Bool {
        let entry = entries[keyIndex]
        if entry.flags == 0 {
            guard entry.b == length32 && entry.aux == aux else { return false }
            if length <= 2 { return true }
            return fastBytesEqual(base.advanced(by: Int(entry.a)), utf8Base!, count: length)
        }
        guard let decoded = try? decodeEscapedString(start: Int(entry.a), length: Int(entry.b)) else {
            return false
        }
        var copy = decoded
        return copy.withUTF8 { dUTF8 in
            dUTF8.count == length
                && (length == 0 || memcmp(dUTF8.baseAddress!, utf8Base!, length) == 0)
        }
    }

    @inline(__always)
    func decodeInt64(at index: Int) throws -> Int64 {
        let entry = entries[index]
        guard entry.tag == .number else {
            throw DirectJSONError.typeMismatch(expected: "Int64")
        }
        if entry.flags != 0 {
            let d = try decodeDouble(at: index)
            guard let exact = Int64(exactly: d) else {
                throw DirectJSONError.typeMismatch(expected: "Int64")
            }
            return exact
        }
        var p = Int(entry.a)
        let end = p &+ Int(entry.b)
        let isNeg: Bool
        if base[p] == 0x2D {
            isNeg = true
            p &+= 1
        } else {
            isNeg = false
        }
        var mag: UInt64 = 0
        var digits = 0
        while p < end {
            let d = base[p] &- 0x30
            guard digits < 19 else {
                throw DirectJSONError.typeMismatch(expected: "Int64")
            }
            mag = mag &* 10 &+ UInt64(d)
            digits &+= 1
            p &+= 1
        }
        if isNeg {
            if mag == 0 { return 0 }
            if mag <= UInt64(Int64.max) { return -Int64(mag) }
            if mag == UInt64(Int64.max) &+ 1 { return Int64.min }
            throw DirectJSONError.typeMismatch(expected: "Int64")
        }
        guard mag <= UInt64(Int64.max) else {
            throw DirectJSONError.typeMismatch(expected: "Int64")
        }
        return Int64(mag)
    }

    @inline(__always)
    func decodeUInt64(at index: Int) throws -> UInt64 {
        let entry = entries[index]
        guard entry.tag == .number else {
            throw DirectJSONError.typeMismatch(expected: "UInt64")
        }
        if entry.flags != 0 {
            let d = try decodeDouble(at: index)
            guard let exact = UInt64(exactly: d) else {
                throw DirectJSONError.typeMismatch(expected: "UInt64")
            }
            return exact
        }
        var p = Int(entry.a)
        let end = p &+ Int(entry.b)
        guard base[p] != 0x2D else {
            throw DirectJSONError.typeMismatch(expected: "UInt64")
        }
        var mag: UInt64 = 0
        while p < end {
            let d = UInt64(base[p] &- 0x30)
            let (m1, o1) = mag.multipliedReportingOverflow(by: 10)
            let (m2, o2) = m1.addingReportingOverflow(d)
            if o1 || o2 {
                throw DirectJSONError.typeMismatch(expected: "UInt64")
            }
            mag = m2
            p &+= 1
        }
        return mag
    }

    @inline(__always)
    func decodeDouble(at index: Int) throws -> Double {
        let entry = entries[index]
        guard entry.tag == .number else {
            throw DirectJSONError.typeMismatch(expected: "Double")
        }
        let start = Int(entry.a)
        let end = start &+ Int(entry.b)
        var p = start
        let isNegative: Bool
        if base[p] == 0x2D {
            isNegative = true
            p &+= 1
        } else {
            isNegative = false
        }

        var mantissa: UInt64 = 0
        var sigDigits = 0
        var exp10 = 0
        var truncated = false

        while p < end {
            let d = base[p] &- 0x30
            if d > 9 { break }
            if mantissa == 0 && d == 0 {
                // leading zero
            } else if sigDigits < 19 {
                mantissa = mantissa &* 10 &+ UInt64(d)
                sigDigits &+= 1
            } else {
                if d != 0 { truncated = true }
                exp10 &+= 1
            }
            p &+= 1
        }

        if p < end, base[p] == 0x2E {
            p &+= 1
            while p < end {
                let d = base[p] &- 0x30
                if d > 9 { break }
                if mantissa == 0 && d == 0 {
                    exp10 &-= 1
                } else if sigDigits < 19 {
                    mantissa = mantissa &* 10 &+ UInt64(d)
                    sigDigits &+= 1
                    exp10 &-= 1
                } else if d != 0 {
                    truncated = true
                }
                p &+= 1
            }
        }

        if p < end, base[p] == 0x65 || base[p] == 0x45 {
            p &+= 1
            var expNeg = false
            if p < end {
                if base[p] == 0x2D { expNeg = true; p &+= 1 }
                else if base[p] == 0x2B { p &+= 1 }
            }
            var parsedExp = 0
            while p < end {
                let d = base[p] &- 0x30
                if parsedExp < 10_000 {
                    parsedExp = parsedExp &* 10 &+ Int(d)
                }
                p &+= 1
            }
            exp10 += expNeg ? -parsedExp : parsedExp
        }

        if !truncated && sigDigits <= 15 && exp10 >= -22 && exp10 <= 22 {
            let v = exp10 >= 0
                ? Double(mantissa) * DirectJSONParser.powerOf10(exp10)
                : Double(mantissa) / DirectJSONParser.powerOf10(-exp10)
            return isNegative ? -v : v
        }

        if let fast = EiselLemire.parse(mantissa: mantissa, exp10: exp10, isNegative: isNegative, truncated: truncated) {
            return fast
        }

        let text = String(
            decoding: UnsafeBufferPointer(start: base.advanced(by: start), count: end &- start),
            as: UTF8.self
        )
        guard let value = Double(text), value.isFinite else {
            throw DirectJSONError.invalidNumber(offset: start)
        }
        return value
    }

    func decodeJSONValue(at index: Int) throws -> JSONValue {
        let entry = entries[index]
        switch entry.tag {
        case .null:
            return .null
        case .boolFalse:
            return .bool(false)
        case .boolTrue:
            return .bool(true)
        case .number:
            return .number(try decodeDouble(at: index))
        case .string:
            return .string(try decodeString(at: index))
        case .array:
            let count = Int(entry.a)
            let endIndex = Int(entry.b)
            var result: [JSONValue] = []
            result.reserveCapacity(count)
            var cur = index &+ 1
            while cur < endIndex {
                result.append(try decodeJSONValue(at: cur))
                cur = nextIndex(after: cur)
            }
            return .array(result)
        case .object:
            let count = Int(entry.a)
            let endIndex = Int(entry.b)
            var dict: [String: JSONValue] = Dictionary(minimumCapacity: count)
            var cur = index &+ 1
            while cur < endIndex {
                let key = try decodeString(at: cur)
                let valIdx = cur &+ 1
                dict[key] = try decodeJSONValue(at: valIdx)
                cur = nextIndex(after: valIdx)
            }
            return .object(dict)
        }
    }

    // MARK: - Single-Pass Raw-Buffer Tape Builder

    static func build(from buffer: UnsafeRawBufferPointer, maxDepth: Int) throws -> JSONTape {
        guard !buffer.isEmpty, let rawBase = buffer.baseAddress else {
            throw DirectJSONError.emptyInput
        }
        let bytes = rawBase.assumingMemoryBound(to: UInt8.self)
        var builder = TapeBuilder(bytes: bytes, count: buffer.count, maxDepth: maxDepth)
        do {
            builder.skipWhitespace()
            guard builder.cursor < builder.count else {
                throw DirectJSONError.emptyInput
            }
            try builder.scanValue(depth: 0)
            builder.skipWhitespace()
            guard builder.cursor == builder.count else {
                throw DirectJSONError.trailingGarbage(offset: builder.cursor)
            }
        } catch {
            free(builder.entries)
            throw error
        }
        return JSONTape(
            base: bytes,
            byteCount: buffer.count,
            entries: builder.entries,
            entryCount: builder.entryCount,
            maxDepth: maxDepth
        )
    }
}

private struct TapeBuilder {
    let bytes: UnsafePointer<UInt8>
    let count: Int
    let maxDepth: Int
    var cursor: Int = 0
    var entries: UnsafeMutablePointer<TapeEntry>
    var entryCount: Int = 0
    var entryCapacity: Int

    init(bytes: UnsafePointer<UInt8>, count: Int, maxDepth: Int) {
        self.bytes = bytes
        self.count = count
        self.maxDepth = maxDepth
        let initialCap = max(32, count / 6)
        guard let raw = malloc(initialCap &* MemoryLayout<TapeEntry>.stride) else {
            fatalError("TapeBuilder allocation failed")
        }
        self.entries = raw.assumingMemoryBound(to: TapeEntry.self)
        self.entryCapacity = initialCap
    }

    @inline(__always)
    mutating func append(_ entry: TapeEntry) {
        if entryCount == entryCapacity {
            grow()
        }
        entries[entryCount] = entry
        entryCount &+= 1
    }

    mutating func grow() {
        let newCap = entryCapacity &* 2
        guard let raw = realloc(entries, newCap &* MemoryLayout<TapeEntry>.stride) else {
            fatalError("TapeBuilder reallocation failed")
        }
        entries = raw.assumingMemoryBound(to: TapeEntry.self)
        entryCapacity = newCap
    }

    @inline(__always)
    mutating func skipWhitespace() {
        while cursor < count {
            let b = bytes[cursor]
            if b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 {
                cursor &+= 1
            } else {
                return
            }
        }
    }

    mutating func scanValue(depth: Int) throws {
        guard depth <= maxDepth else {
            throw DirectJSONError.depthLimitExceeded
        }
        guard cursor < count else {
            throw DirectJSONError.unexpectedEndOfInput
        }
        switch bytes[cursor] {
        case 0x22: // '"'
            try scanString()
        case 0x7B: // '{'
            try scanObject(depth: depth)
        case 0x5B: // '['
            try scanArray(depth: depth)
        case 0x74: // 't'
            guard cursor &+ 3 < count,
                  bytes[cursor &+ 1] == 0x72,
                  bytes[cursor &+ 2] == 0x75,
                  bytes[cursor &+ 3] == 0x65 else {
                throw DirectJSONError.invalidLiteral(offset: cursor)
            }
            cursor &+= 4
            append(TapeEntry(tag: .boolTrue, flags: 0, aux: 0, a: 0, b: 0))
        case 0x66: // 'f'
            guard cursor &+ 4 < count,
                  bytes[cursor &+ 1] == 0x61,
                  bytes[cursor &+ 2] == 0x6C,
                  bytes[cursor &+ 3] == 0x73,
                  bytes[cursor &+ 4] == 0x65 else {
                throw DirectJSONError.invalidLiteral(offset: cursor)
            }
            cursor &+= 5
            append(TapeEntry(tag: .boolFalse, flags: 0, aux: 0, a: 0, b: 0))
        case 0x6E: // 'n'
            guard cursor &+ 3 < count,
                  bytes[cursor &+ 1] == 0x75,
                  bytes[cursor &+ 2] == 0x6C,
                  bytes[cursor &+ 3] == 0x6C else {
                throw DirectJSONError.invalidLiteral(offset: cursor)
            }
            cursor &+= 4
            append(TapeEntry(tag: .null, flags: 0, aux: 0, a: 0, b: 0))
        case 0x2D, 0x30...0x39:
            try scanNumber()
        default:
            throw DirectJSONError.unexpectedByte(offset: cursor)
        }
    }

    mutating func scanObject(depth: Int) throws {
        let nextDepth = depth &+ 1
        guard nextDepth <= maxDepth else {
            throw DirectJSONError.depthLimitExceeded
        }
        let headerIdx = entryCount
        append(TapeEntry(tag: .object, flags: 0, aux: 0, a: 0, b: 0))
        cursor &+= 1 // '{'
        skipWhitespace()
        guard cursor < count else { throw DirectJSONError.unexpectedEndOfInput }
        if bytes[cursor] == 0x7D {
            cursor &+= 1
            entries[headerIdx].b = Int32(entryCount)
            return
        }
        var members: Int32 = 0
        var bloom: UInt16 = 0
        while true {
            guard cursor < count, bytes[cursor] == 0x22 else {
                throw DirectJSONError.unexpectedByte(offset: cursor)
            }
            let keyIdx = entryCount
            try scanString()
            let keyEntry = entries[keyIdx]
            if keyEntry.flags == 0 {
                let first = UInt8(truncatingIfNeeded: keyEntry.aux)
                let last = UInt8(truncatingIfNeeded: keyEntry.aux >> 8)
                bloom |= keyBloomBit(length: Int(keyEntry.b), first: first, last: last)
            } else {
                bloom = 0xFFFF
            }
            skipWhitespace()
            guard cursor < count else { throw DirectJSONError.unexpectedEndOfInput }
            guard bytes[cursor] == 0x3A else { throw DirectJSONError.unexpectedByte(offset: cursor) }
            cursor &+= 1
            skipWhitespace()
            try scanValue(depth: nextDepth)
            members &+= 1
            skipWhitespace()
            guard cursor < count else { throw DirectJSONError.unexpectedEndOfInput }
            let delim = bytes[cursor]
            if delim == 0x2C {
                cursor &+= 1
                skipWhitespace()
                continue
            }
            if delim == 0x7D {
                cursor &+= 1
                entries[headerIdx].aux = bloom
                entries[headerIdx].a = members
                entries[headerIdx].b = Int32(entryCount)
                return
            }
            throw DirectJSONError.unexpectedByte(offset: cursor)
        }
    }

    mutating func scanArray(depth: Int) throws {
        let nextDepth = depth &+ 1
        guard nextDepth <= maxDepth else {
            throw DirectJSONError.depthLimitExceeded
        }
        let headerIdx = entryCount
        append(TapeEntry(tag: .array, flags: 0, aux: 0, a: 0, b: 0))
        cursor &+= 1 // '['
        skipWhitespace()
        guard cursor < count else { throw DirectJSONError.unexpectedEndOfInput }
        if bytes[cursor] == 0x5D {
            cursor &+= 1
            entries[headerIdx].b = Int32(entryCount)
            return
        }
        var elems: Int32 = 0
        while true {
            try scanValue(depth: nextDepth)
            elems &+= 1
            skipWhitespace()
            guard cursor < count else { throw DirectJSONError.unexpectedEndOfInput }
            let delim = bytes[cursor]
            if delim == 0x2C {
                cursor &+= 1
                skipWhitespace()
                continue
            }
            if delim == 0x5D {
                cursor &+= 1
                entries[headerIdx].a = elems
                entries[headerIdx].b = Int32(entryCount)
                return
            }
            throw DirectJSONError.unexpectedByte(offset: cursor)
        }
    }

    @inline(__always)
    mutating func skipPlainASCII8() {
        while cursor &+ 8 <= count {
            let word = UnsafeRawPointer(bytes.advanced(by: cursor)).loadUnaligned(as: UInt64.self)
            let hasHigh = word & 0x8080_8080_8080_8080
            let lowCtrl = (word &- 0x2020_2020_2020_2020) & ~word & 0x8080_8080_8080_8080
            let xQuote = word ^ 0x2222_2222_2222_2222
            let hasQuote = (xQuote &- 0x0101_0101_0101_0101) & ~xQuote & 0x8080_8080_8080_8080
            let xSlash = word ^ 0x5C5C_5C5C_5C5C_5C5C
            let hasSlash = (xSlash &- 0x0101_0101_0101_0101) & ~xSlash & 0x8080_8080_8080_8080
            if (hasHigh | lowCtrl | hasQuote | hasSlash) != 0 {
                return
            }
            cursor &+= 8
        }
    }

    mutating func scanString() throws {
        cursor &+= 1 // '"'
        let contentStart = cursor
        var hasEscapes: UInt8 = 0
        while cursor < count {
            skipPlainASCII8()
            while cursor < count {
                let b = bytes[cursor]
                if b == 0x22 {
                    let len = cursor &- contentStart
                    let aux: UInt16 = len > 0
                        ? (UInt16(bytes[contentStart]) | (UInt16(bytes[cursor &- 1]) &<< 8))
                        : 0
                    cursor &+= 1
                    append(TapeEntry(tag: .string, flags: hasEscapes, aux: aux, a: Int32(contentStart), b: Int32(len)))
                    return
                }
                if b == 0x5C {
                    hasEscapes = 1
                    try validateEscape()
                    break
                }
                if b < 0x20 {
                    throw DirectJSONError.unescapedControlCharacter(offset: cursor)
                }
                if b >= 0x80 {
                    try validateUTF8Sequence()
                    break
                }
                cursor &+= 1
            }
        }
        throw DirectJSONError.unexpectedEndOfInput
    }

    mutating func validateEscape() throws {
        let escStart = cursor
        cursor &+= 1
        guard cursor < count else { throw DirectJSONError.unexpectedEndOfInput }
        let esc = bytes[cursor]
        cursor &+= 1
        switch esc {
        case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74:
            return
        case 0x75:
            let unit = try parseValidatedHex4()
            if unit >= 0xD800 && unit <= 0xDBFF {
                guard cursor &+ 6 <= count, bytes[cursor] == 0x5C, bytes[cursor &+ 1] == 0x75 else {
                    throw DirectJSONError.invalidEscape(offset: escStart)
                }
                cursor &+= 2
                let low = try parseValidatedHex4()
                guard low >= 0xDC00 && low <= 0xDFFF else {
                    throw DirectJSONError.invalidEscape(offset: escStart)
                }
            } else if unit >= 0xDC00 && unit <= 0xDFFF {
                throw DirectJSONError.invalidEscape(offset: escStart)
            }
        default:
            throw DirectJSONError.invalidEscape(offset: escStart)
        }
    }

    mutating func parseValidatedHex4() throws -> UInt16 {
        guard cursor &+ 4 <= count else { throw DirectJSONError.invalidEscape(offset: cursor) }
        var result: UInt16 = 0
        for _ in 0..<4 {
            let b = bytes[cursor]
            let digit: UInt16
            if b >= 0x30 && b <= 0x39 { digit = UInt16(b &- 0x30) }
            else if b >= 0x41 && b <= 0x46 { digit = UInt16(b &- 0x41 &+ 10) }
            else if b >= 0x61 && b <= 0x66 { digit = UInt16(b &- 0x61 &+ 10) }
            else { throw DirectJSONError.invalidEscape(offset: cursor) }
            result = (result &<< 4) | digit
            cursor &+= 1
        }
        return result
    }

    mutating func validateUTF8Sequence() throws {
        let first = bytes[cursor]
        let length: Int
        if first >= 0xC2 && first <= 0xDF { length = 2 }
        else if first >= 0xE0 && first <= 0xEF { length = 3 }
        else if first >= 0xF0 && first <= 0xF4 { length = 4 }
        else { throw DirectJSONError.invalidUTF8 }
        guard cursor &+ length <= count else { throw DirectJSONError.invalidUTF8 }
        let second = bytes[cursor &+ 1]
        if length == 2 {
            guard second >= 0x80 && second <= 0xBF else { throw DirectJSONError.invalidUTF8 }
        } else if length == 3 {
            if first == 0xE0 { guard second >= 0xA0 && second <= 0xBF else { throw DirectJSONError.invalidUTF8 } }
            else if first == 0xED { guard second >= 0x80 && second <= 0x9F else { throw DirectJSONError.invalidUTF8 } }
            else { guard second >= 0x80 && second <= 0xBF else { throw DirectJSONError.invalidUTF8 } }
            let third = bytes[cursor &+ 2]
            guard third >= 0x80 && third <= 0xBF else { throw DirectJSONError.invalidUTF8 }
        } else {
            if first == 0xF0 { guard second >= 0x90 && second <= 0xBF else { throw DirectJSONError.invalidUTF8 } }
            else if first == 0xF4 { guard second >= 0x80 && second <= 0x8F else { throw DirectJSONError.invalidUTF8 } }
            else { guard second >= 0x80 && second <= 0xBF else { throw DirectJSONError.invalidUTF8 } }
            let third = bytes[cursor &+ 2]
            let fourth = bytes[cursor &+ 3]
            guard third >= 0x80 && third <= 0xBF && fourth >= 0x80 && fourth <= 0xBF else {
                throw DirectJSONError.invalidUTF8
            }
        }
        cursor &+= length
    }

    mutating func scanNumber() throws {
        let start = cursor
        var isFloat: UInt8 = 0
        if bytes[cursor] == 0x2D {
            cursor &+= 1
            guard cursor < count else { throw DirectJSONError.invalidNumber(offset: start) }
        }
        let first = bytes[cursor]
        if first == 0x30 {
            cursor &+= 1
            if cursor < count, bytes[cursor] >= 0x30, bytes[cursor] <= 0x39 {
                throw DirectJSONError.invalidNumber(offset: start)
            }
        } else if first >= 0x31 && first <= 0x39 {
            cursor &+= 1
            while cursor < count, (bytes[cursor] &- 0x30) <= 9 {
                cursor &+= 1
            }
        } else {
            throw DirectJSONError.invalidNumber(offset: start)
        }
        if cursor < count, bytes[cursor] == 0x2E {
            isFloat = 1
            cursor &+= 1
            guard cursor < count, (bytes[cursor] &- 0x30) <= 9 else {
                throw DirectJSONError.invalidNumber(offset: start)
            }
            while cursor < count, (bytes[cursor] &- 0x30) <= 9 {
                cursor &+= 1
            }
        }
        if cursor < count, bytes[cursor] == 0x65 || bytes[cursor] == 0x45 {
            isFloat = 1
            cursor &+= 1
            if cursor < count, bytes[cursor] == 0x2D || bytes[cursor] == 0x2B {
                cursor &+= 1
            }
            guard cursor < count, (bytes[cursor] &- 0x30) <= 9 else {
                throw DirectJSONError.invalidNumber(offset: start)
            }
            while cursor < count, (bytes[cursor] &- 0x30) <= 9 {
                cursor &+= 1
            }
        }
        append(TapeEntry(tag: .number, flags: isFloat, aux: 0, a: Int32(start), b: Int32(cursor &- start)))
    }
}

// MARK: - Decoder & Containers

private struct PopTapeDecoder: Decoder {
    unowned(unsafe) let tape: JSONTape
    let index: Int
    let depth: Int
    let dateStrategy: PopJSONDecoder.DateDecodingStrategy
    let dataStrategy: PopJSONDecoder.DataDecodingStrategy
    var codingPath: [any CodingKey] { [] }
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        let entry = tape.entries[index]
        guard entry.tag == .object else {
            throw DecodingError.typeMismatch(
                [String: Any].self,
                .init(codingPath: codingPath, debugDescription: "Expected JSON object")
            )
        }
        let hintDepth = depth < tape.hintsCapacity ? depth : (tape.hintsCapacity &- 1)
        tape.hints[hintDepth] = index &+ 1
        return KeyedDecodingContainer(PopTapeKeyedDecodingContainer<Key>(
            tape: tape,
            objectIndex: index,
            endIndex: Int(entry.b),
            bloom: entry.aux,
            depth: hintDepth,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        ))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        let entry = tape.entries[index]
        guard entry.tag == .array else {
            throw DecodingError.typeMismatch(
                [Any].self,
                .init(codingPath: codingPath, debugDescription: "Expected JSON array")
            )
        }
        return PopTapeUnkeyedDecodingContainer(
            tape: tape,
            arrayIndex: index,
            count: Int(entry.a),
            endIndex: Int(entry.b),
            depth: depth,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        PopTapeSingleValueDecodingContainer(
            tape: tape,
            index: index,
            depth: depth,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
    }

    @inline(__always)
    func unbox<T: Decodable>(_ type: T.Type, at idx: Int) throws -> T {
        let tag = tape.entries[idx].tag
        switch tag {
        case .object:
            if type == JSONValue.self {
                return try tape.decodeJSONValue(at: idx) as! T
            }
            if type == [String: JSONValue].self {
                return try decodeJSONValueDictionary(at: idx) as! T
            }
        case .array:
            if type == JSONValue.self {
                return try tape.decodeJSONValue(at: idx) as! T
            }
            if type == [JSONValue].self {
                return try decodeJSONValueArray(at: idx) as! T
            }
            if type == [Double].self {
                return try decodeDoubleArray(at: idx) as! T
            }
            if type == [[Double]].self {
                return try decodeDoubleMatrix(at: idx) as! T
            }
            if type == [String].self {
                return try decodeStringArray(at: idx) as! T
            }
            if type == [Int].self {
                return try decodeIntArray(at: idx) as! T
            }
        case .string:
            if type == String.self {
                return try tape.decodeString(at: idx) as! T
            }
            if type == JSONValue.self {
                return JSONValue.string(try tape.decodeString(at: idx)) as! T
            }
            if type == URL.self {
                let str = try tape.decodeString(at: idx)
                guard let url = URL(string: str) else {
                    throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "Invalid URL"))
                }
                return url as! T
            }
            if type == Data.self, case .base64 = dataStrategy {
                let str = try tape.decodeString(at: idx)
                guard let data = Data(base64Encoded: str) else {
                    throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "Invalid base64"))
                }
                return data as! T
            }
            if type == Date.self, case .iso8601 = dateStrategy {
                let str = try tape.decodeString(at: idx)
                guard let date = try? Date.ISO8601FormatStyle().parse(str) else {
                    throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "Invalid ISO8601 date"))
                }
                return date as! T
            }
        case .number:
            if type == Double.self {
                return try tape.decodeDouble(at: idx) as! T
            }
            if type == Int.self {
                let v = try tape.decodeInt64(at: idx)
                guard let exact = Int(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int") }
                return exact as! T
            }
            if type == Int64.self {
                return try tape.decodeInt64(at: idx) as! T
            }
            if type == Float.self {
                return Float(try tape.decodeDouble(at: idx)) as! T
            }
            if type == JSONValue.self {
                return JSONValue.number(try tape.decodeDouble(at: idx)) as! T
            }
            if type == Date.self {
                switch dateStrategy {
                case .deferredToDate:
                    return Date(timeIntervalSinceReferenceDate: try tape.decodeDouble(at: idx)) as! T
                case .secondsSince1970:
                    return Date(timeIntervalSince1970: try tape.decodeDouble(at: idx)) as! T
                case .millisecondsSince1970:
                    return Date(timeIntervalSince1970: try tape.decodeDouble(at: idx) / 1000.0) as! T
                case .iso8601:
                    throw DirectJSONError.typeMismatch(expected: "ISO8601 Date string")
                }
            }
            if type == Decimal.self {
                let entry = tape.entries[idx]
                let str = String(
                    decoding: UnsafeBufferPointer(start: tape.base.advanced(by: Int(entry.a)), count: Int(entry.b)),
                    as: UTF8.self
                )
                guard let dec = Decimal(string: str, locale: Locale(identifier: "en_US_POSIX")) else {
                    throw DirectJSONError.typeMismatch(expected: "Decimal")
                }
                return dec as! T
            }
        case .boolTrue:
            if type == Bool.self { return true as! T }
            if type == JSONValue.self { return JSONValue.bool(true) as! T }
        case .boolFalse:
            if type == Bool.self { return false as! T }
            if type == JSONValue.self { return JSONValue.bool(false) as! T }
        case .null:
            if type == JSONValue.self { return JSONValue.null as! T }
        }

        let child = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        return try T(from: child)
    }

    private func decodeDoubleArray(at idx: Int) throws -> [Double] {
        let entry = tape.entries[idx]
        var out: [Double] = []
        out.reserveCapacity(Int(entry.a))
        var cur = idx &+ 1
        let end = Int(entry.b)
        while cur < end {
            out.append(try tape.decodeDouble(at: cur))
            cur = tape.nextIndex(after: cur)
        }
        return out
    }

    private func decodeDoubleMatrix(at idx: Int) throws -> [[Double]] {
        let entry = tape.entries[idx]
        var out: [[Double]] = []
        out.reserveCapacity(Int(entry.a))
        var cur = idx &+ 1
        let end = Int(entry.b)
        while cur < end {
            guard tape.entries[cur].tag == .array else {
                throw DirectJSONError.typeMismatch(expected: "[Double]")
            }
            out.append(try decodeDoubleArray(at: cur))
            cur = tape.nextIndex(after: cur)
        }
        return out
    }

    private func decodeStringArray(at idx: Int) throws -> [String] {
        let entry = tape.entries[idx]
        var out: [String] = []
        out.reserveCapacity(Int(entry.a))
        var cur = idx &+ 1
        let end = Int(entry.b)
        while cur < end {
            out.append(try tape.decodeString(at: cur))
            cur = tape.nextIndex(after: cur)
        }
        return out
    }

    private func decodeIntArray(at idx: Int) throws -> [Int] {
        let entry = tape.entries[idx]
        var out: [Int] = []
        out.reserveCapacity(Int(entry.a))
        var cur = idx &+ 1
        let end = Int(entry.b)
        while cur < end {
            let v = try tape.decodeInt64(at: cur)
            guard let exact = Int(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int") }
            out.append(exact)
            cur = tape.nextIndex(after: cur)
        }
        return out
    }

    private func decodeJSONValueArray(at idx: Int) throws -> [JSONValue] {
        let entry = tape.entries[idx]
        var out: [JSONValue] = []
        out.reserveCapacity(Int(entry.a))
        var cur = idx &+ 1
        let end = Int(entry.b)
        while cur < end {
            out.append(try tape.decodeJSONValue(at: cur))
            cur = tape.nextIndex(after: cur)
        }
        return out
    }

    private func decodeJSONValueDictionary(at idx: Int) throws -> [String: JSONValue] {
        let entry = tape.entries[idx]
        var out: [String: JSONValue] = Dictionary(minimumCapacity: Int(entry.a))
        var cur = idx &+ 1
        let end = Int(entry.b)
        while cur < end {
            let k = try tape.decodeString(at: cur)
            let vIdx = cur &+ 1
            out[k] = try tape.decodeJSONValue(at: vIdx)
            cur = tape.nextIndex(after: vIdx)
        }
        return out
    }
}

private struct PopTapeKeyedDecodingContainer<Key: CodingKey>: KeyedDecodingContainerProtocol {
    unowned(unsafe) let tape: JSONTape
    let objectIndex: Int
    let endIndex: Int
    let bloom: UInt16
    let depth: Int
    let dateStrategy: PopJSONDecoder.DateDecodingStrategy
    let dataStrategy: PopJSONDecoder.DataDecodingStrategy
    var codingPath: [any CodingKey] { [] }

    var allKeys: [Key] {
        var keys: [Key] = []
        var cur = objectIndex &+ 1
        while cur < endIndex {
            if let name = try? tape.decodeString(at: cur), let k = Key(stringValue: name) {
                keys.append(k)
            }
            cur = tape.nextIndex(after: cur &+ 1)
        }
        return keys
    }

    @inline(__always)
    private func findValueIndex(forKey key: String) -> Int? {
        let firstKeyIdx = objectIndex &+ 1
        guard firstKeyIdx < endIndex else { return nil }
        var keyCopy = key
        return keyCopy.withUTF8 { utf8 in
            let len = utf8.count
            let first: UInt8 = len > 0 ? utf8[0] : 0
            let last: UInt8 = len > 0 ? utf8[len &- 1] : 0
            // 16-bit per-object bloom filter rejects missing optional keys in O(1).
            if (bloom & keyBloomBit(length: len, first: first, last: last)) == 0 {
                return nil
            }
            let len32 = Int32(len)
            let aux = len > 0 ? (UInt16(first) | (UInt16(last) &<< 8)) : 0
            let utf8Base = utf8.baseAddress

            let saved = tape.hints[depth]
            let start = (saved >= firstKeyIdx && saved < endIndex) ? saved : firstKeyIdx
            var cur = start
            while cur < endIndex {
                let valIdx = cur &+ 1
                if tape.keyEquals(at: cur, utf8Base: utf8Base, length: len, length32: len32, aux: aux) {
                    let next = tape.nextIndex(after: valIdx)
                    tape.hints[depth] = next < endIndex ? next : firstKeyIdx
                    return valIdx
                }
                cur = tape.nextIndex(after: valIdx)
            }
            cur = firstKeyIdx
            while cur < start {
                let valIdx = cur &+ 1
                if tape.keyEquals(at: cur, utf8Base: utf8Base, length: len, length32: len32, aux: aux) {
                    let next = tape.nextIndex(after: valIdx)
                    tape.hints[depth] = next < endIndex ? next : firstKeyIdx
                    return valIdx
                }
                cur = tape.nextIndex(after: valIdx)
            }
            return nil
        }
    }

    @inline(__always)
    private func requireValueIndex(forKey key: Key) throws -> Int {
        guard let valIdx = findValueIndex(forKey: key.stringValue) else {
            throw DecodingError.keyNotFound(
                key,
                .init(codingPath: codingPath, debugDescription: "No value associated with key \(key.stringValue)")
            )
        }
        return valIdx
    }

    func contains(_ key: Key) -> Bool {
        findValueIndex(forKey: key.stringValue) != nil
    }

    func decodeNil(forKey key: Key) throws -> Bool {
        guard let idx = findValueIndex(forKey: key.stringValue) else { return true }
        return tape.entries[idx].tag == .null
    }

    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool {
        let idx = try requireValueIndex(forKey: key)
        let tag = tape.entries[idx].tag
        if tag == .boolTrue { return true }
        if tag == .boolFalse { return false }
        throw DecodingError.typeMismatch(Bool.self, .init(codingPath: [key], debugDescription: "Expected Bool"))
    }

    func decode(_ type: String.Type, forKey key: Key) throws -> String {
        try tape.decodeString(at: try requireValueIndex(forKey: key))
    }

    func decode(_ type: Double.Type, forKey key: Key) throws -> Double {
        try tape.decodeDouble(at: try requireValueIndex(forKey: key))
    }

    func decode(_ type: Float.Type, forKey key: Key) throws -> Float {
        Float(try tape.decodeDouble(at: try requireValueIndex(forKey: key)))
    }

    func decode(_ type: Int.Type, forKey key: Key) throws -> Int {
        let v = try tape.decodeInt64(at: try requireValueIndex(forKey: key))
        guard let exact = Int(exactly: v) else {
            throw DecodingError.typeMismatch(Int.self, .init(codingPath: [key], debugDescription: "Int overflow"))
        }
        return exact
    }

    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 {
        let v = try tape.decodeInt64(at: try requireValueIndex(forKey: key))
        guard let exact = Int8(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int8") }
        return exact
    }

    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 {
        let v = try tape.decodeInt64(at: try requireValueIndex(forKey: key))
        guard let exact = Int16(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int16") }
        return exact
    }

    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 {
        let v = try tape.decodeInt64(at: try requireValueIndex(forKey: key))
        guard let exact = Int32(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int32") }
        return exact
    }

    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 {
        try tape.decodeInt64(at: try requireValueIndex(forKey: key))
    }

    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt {
        let v = try tape.decodeUInt64(at: try requireValueIndex(forKey: key))
        guard let exact = UInt(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt") }
        return exact
    }

    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 {
        let v = try tape.decodeUInt64(at: try requireValueIndex(forKey: key))
        guard let exact = UInt8(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt8") }
        return exact
    }

    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 {
        let v = try tape.decodeUInt64(at: try requireValueIndex(forKey: key))
        guard let exact = UInt16(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt16") }
        return exact
    }

    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 {
        let v = try tape.decodeUInt64(at: try requireValueIndex(forKey: key))
        guard let exact = UInt32(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt32") }
        return exact
    }

    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 {
        try tape.decodeUInt64(at: try requireValueIndex(forKey: key))
    }

    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
        let idx = try requireValueIndex(forKey: key)
        let decoder = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        return try decoder.unbox(type, at: idx)
    }

    // Complete set of single-lookup decodeIfPresent overloads.
    func decodeIfPresent(_ type: String.Type, forKey key: Key) throws -> String? {
        guard let idx = findValueIndex(forKey: key.stringValue), tape.entries[idx].tag != .null else { return nil }
        return try tape.decodeString(at: idx)
    }

    func decodeIfPresent(_ type: Bool.Type, forKey key: Key) throws -> Bool? {
        guard let idx = findValueIndex(forKey: key.stringValue) else { return nil }
        let tag = tape.entries[idx].tag
        if tag == .null { return nil }
        if tag == .boolTrue { return true }
        if tag == .boolFalse { return false }
        throw DirectJSONError.typeMismatch(expected: "Bool")
    }

    func decodeIfPresent(_ type: Double.Type, forKey key: Key) throws -> Double? {
        guard let idx = findValueIndex(forKey: key.stringValue), tape.entries[idx].tag != .null else { return nil }
        return try tape.decodeDouble(at: idx)
    }

    func decodeIfPresent(_ type: Float.Type, forKey key: Key) throws -> Float? {
        guard let idx = findValueIndex(forKey: key.stringValue), tape.entries[idx].tag != .null else { return nil }
        return Float(try tape.decodeDouble(at: idx))
    }

    func decodeIfPresent(_ type: Int.Type, forKey key: Key) throws -> Int? {
        guard let idx = findValueIndex(forKey: key.stringValue), tape.entries[idx].tag != .null else { return nil }
        let v = try tape.decodeInt64(at: idx)
        guard let exact = Int(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int") }
        return exact
    }

    func decodeIfPresent(_ type: Int8.Type, forKey key: Key) throws -> Int8? {
        guard let idx = findValueIndex(forKey: key.stringValue), tape.entries[idx].tag != .null else { return nil }
        let v = try tape.decodeInt64(at: idx)
        guard let exact = Int8(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int8") }
        return exact
    }

    func decodeIfPresent(_ type: Int16.Type, forKey key: Key) throws -> Int16? {
        guard let idx = findValueIndex(forKey: key.stringValue), tape.entries[idx].tag != .null else { return nil }
        let v = try tape.decodeInt64(at: idx)
        guard let exact = Int16(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int16") }
        return exact
    }

    func decodeIfPresent(_ type: Int32.Type, forKey key: Key) throws -> Int32? {
        guard let idx = findValueIndex(forKey: key.stringValue), tape.entries[idx].tag != .null else { return nil }
        let v = try tape.decodeInt64(at: idx)
        guard let exact = Int32(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int32") }
        return exact
    }

    func decodeIfPresent(_ type: Int64.Type, forKey key: Key) throws -> Int64? {
        guard let idx = findValueIndex(forKey: key.stringValue), tape.entries[idx].tag != .null else { return nil }
        return try tape.decodeInt64(at: idx)
    }

    func decodeIfPresent(_ type: UInt.Type, forKey key: Key) throws -> UInt? {
        guard let idx = findValueIndex(forKey: key.stringValue), tape.entries[idx].tag != .null else { return nil }
        let v = try tape.decodeUInt64(at: idx)
        guard let exact = UInt(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt") }
        return exact
    }

    func decodeIfPresent(_ type: UInt8.Type, forKey key: Key) throws -> UInt8? {
        guard let idx = findValueIndex(forKey: key.stringValue), tape.entries[idx].tag != .null else { return nil }
        let v = try tape.decodeUInt64(at: idx)
        guard let exact = UInt8(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt8") }
        return exact
    }

    func decodeIfPresent(_ type: UInt16.Type, forKey key: Key) throws -> UInt16? {
        guard let idx = findValueIndex(forKey: key.stringValue), tape.entries[idx].tag != .null else { return nil }
        let v = try tape.decodeUInt64(at: idx)
        guard let exact = UInt16(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt16") }
        return exact
    }

    func decodeIfPresent(_ type: UInt32.Type, forKey key: Key) throws -> UInt32? {
        guard let idx = findValueIndex(forKey: key.stringValue), tape.entries[idx].tag != .null else { return nil }
        let v = try tape.decodeUInt64(at: idx)
        guard let exact = UInt32(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt32") }
        return exact
    }

    func decodeIfPresent(_ type: UInt64.Type, forKey key: Key) throws -> UInt64? {
        guard let idx = findValueIndex(forKey: key.stringValue), tape.entries[idx].tag != .null else { return nil }
        return try tape.decodeUInt64(at: idx)
    }

    func decodeIfPresent<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T? {
        guard let idx = findValueIndex(forKey: key.stringValue), tape.entries[idx].tag != .null else { return nil }
        let decoder = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        return try decoder.unbox(type, at: idx)
    }

    func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type,
        forKey key: Key
    ) throws -> KeyedDecodingContainer<NestedKey> {
        let idx = try requireValueIndex(forKey: key)
        let decoder = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        return try decoder.container(keyedBy: type)
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
        let idx = try requireValueIndex(forKey: key)
        let decoder = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        return try decoder.unkeyedContainer()
    }

    func superDecoder() throws -> any Decoder {
        let idx = findValueIndex(forKey: "super") ?? objectIndex
        return PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
    }

    func superDecoder(forKey key: Key) throws -> any Decoder {
        let idx = try requireValueIndex(forKey: key)
        return PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
    }
}

private struct PopTapeUnkeyedDecodingContainer: UnkeyedDecodingContainer {
    unowned(unsafe) let tape: JSONTape
    let arrayIndex: Int
    let count: Int?
    let endIndex: Int
    let depth: Int
    let dateStrategy: PopJSONDecoder.DateDecodingStrategy
    let dataStrategy: PopJSONDecoder.DataDecodingStrategy
    var codingPath: [any CodingKey] { [] }
    var currentIndex: Int = 0
    var tapeCursor: Int

    init(
        tape: JSONTape,
        arrayIndex: Int,
        count: Int,
        endIndex: Int,
        depth: Int,
        dateStrategy: PopJSONDecoder.DateDecodingStrategy,
        dataStrategy: PopJSONDecoder.DataDecodingStrategy
    ) {
        self.tape = tape
        self.arrayIndex = arrayIndex
        self.count = count
        self.endIndex = endIndex
        self.depth = depth
        self.dateStrategy = dateStrategy
        self.dataStrategy = dataStrategy
        self.tapeCursor = arrayIndex &+ 1
    }

    var isAtEnd: Bool { tapeCursor >= endIndex }

    @inline(__always)
    private mutating func nextValueIndex() throws -> Int {
        guard tapeCursor < endIndex else {
            throw DecodingError.valueNotFound(
                Any.self,
                .init(codingPath: codingPath, debugDescription: "Unkeyed container is at end")
            )
        }
        let idx = tapeCursor
        tapeCursor = tape.nextIndex(after: idx)
        currentIndex &+= 1
        return idx
    }

    mutating func decodeNil() throws -> Bool {
        guard tapeCursor < endIndex else { return false }
        if tape.entries[tapeCursor].tag == .null {
            tapeCursor &+= 1
            currentIndex &+= 1
            return true
        }
        return false
    }

    mutating func decode(_ type: Bool.Type) throws -> Bool {
        let idx = try nextValueIndex()
        let tag = tape.entries[idx].tag
        if tag == .boolTrue { return true }
        if tag == .boolFalse { return false }
        throw DirectJSONError.typeMismatch(expected: "Bool")
    }

    mutating func decode(_ type: String.Type) throws -> String {
        try tape.decodeString(at: try nextValueIndex())
    }

    mutating func decode(_ type: Double.Type) throws -> Double {
        try tape.decodeDouble(at: try nextValueIndex())
    }

    mutating func decode(_ type: Float.Type) throws -> Float {
        Float(try tape.decodeDouble(at: try nextValueIndex()))
    }

    mutating func decode(_ type: Int.Type) throws -> Int {
        let v = try tape.decodeInt64(at: try nextValueIndex())
        guard let exact = Int(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int") }
        return exact
    }

    mutating func decode(_ type: Int8.Type) throws -> Int8 {
        let v = try tape.decodeInt64(at: try nextValueIndex())
        guard let exact = Int8(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int8") }
        return exact
    }

    mutating func decode(_ type: Int16.Type) throws -> Int16 {
        let v = try tape.decodeInt64(at: try nextValueIndex())
        guard let exact = Int16(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int16") }
        return exact
    }

    mutating func decode(_ type: Int32.Type) throws -> Int32 {
        let v = try tape.decodeInt64(at: try nextValueIndex())
        guard let exact = Int32(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int32") }
        return exact
    }

    mutating func decode(_ type: Int64.Type) throws -> Int64 {
        try tape.decodeInt64(at: try nextValueIndex())
    }

    mutating func decode(_ type: UInt.Type) throws -> UInt {
        let v = try tape.decodeUInt64(at: try nextValueIndex())
        guard let exact = UInt(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt") }
        return exact
    }

    mutating func decode(_ type: UInt8.Type) throws -> UInt8 {
        let v = try tape.decodeUInt64(at: try nextValueIndex())
        guard let exact = UInt8(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt8") }
        return exact
    }

    mutating func decode(_ type: UInt16.Type) throws -> UInt16 {
        let v = try tape.decodeUInt64(at: try nextValueIndex())
        guard let exact = UInt16(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt16") }
        return exact
    }

    mutating func decode(_ type: UInt32.Type) throws -> UInt32 {
        let v = try tape.decodeUInt64(at: try nextValueIndex())
        guard let exact = UInt32(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt32") }
        return exact
    }

    mutating func decode(_ type: UInt64.Type) throws -> UInt64 {
        try tape.decodeUInt64(at: try nextValueIndex())
    }

    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let idx = try nextValueIndex()
        let decoder = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        return try decoder.unbox(type, at: idx)
    }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type
    ) throws -> KeyedDecodingContainer<NestedKey> {
        let idx = try nextValueIndex()
        let decoder = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        return try decoder.container(keyedBy: type)
    }

    mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
        let idx = try nextValueIndex()
        let decoder = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        return try decoder.unkeyedContainer()
    }

    mutating func superDecoder() throws -> any Decoder {
        let idx = try nextValueIndex()
        return PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
    }
}

private struct PopTapeSingleValueDecodingContainer: SingleValueDecodingContainer {
    unowned(unsafe) let tape: JSONTape
    let index: Int
    let depth: Int
    let dateStrategy: PopJSONDecoder.DateDecodingStrategy
    let dataStrategy: PopJSONDecoder.DataDecodingStrategy
    var codingPath: [any CodingKey] { [] }

    func decodeNil() -> Bool { tape.entries[index].tag == .null }

    func decode(_ type: Bool.Type) throws -> Bool {
        let tag = tape.entries[index].tag
        if tag == .boolTrue { return true }
        if tag == .boolFalse { return false }
        throw DirectJSONError.typeMismatch(expected: "Bool")
    }

    func decode(_ type: String.Type) throws -> String { try tape.decodeString(at: index) }
    func decode(_ type: Double.Type) throws -> Double { try tape.decodeDouble(at: index) }
    func decode(_ type: Float.Type) throws -> Float { Float(try tape.decodeDouble(at: index)) }

    func decode(_ type: Int.Type) throws -> Int {
        let v = try tape.decodeInt64(at: index)
        guard let exact = Int(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int") }
        return exact
    }

    func decode(_ type: Int8.Type) throws -> Int8 {
        let v = try tape.decodeInt64(at: index)
        guard let exact = Int8(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int8") }
        return exact
    }

    func decode(_ type: Int16.Type) throws -> Int16 {
        let v = try tape.decodeInt64(at: index)
        guard let exact = Int16(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int16") }
        return exact
    }

    func decode(_ type: Int32.Type) throws -> Int32 {
        let v = try tape.decodeInt64(at: index)
        guard let exact = Int32(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "Int32") }
        return exact
    }

    func decode(_ type: Int64.Type) throws -> Int64 { try tape.decodeInt64(at: index) }

    func decode(_ type: UInt.Type) throws -> UInt {
        let v = try tape.decodeUInt64(at: index)
        guard let exact = UInt(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt") }
        return exact
    }

    func decode(_ type: UInt8.Type) throws -> UInt8 {
        let v = try tape.decodeUInt64(at: index)
        guard let exact = UInt8(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt8") }
        return exact
    }

    func decode(_ type: UInt16.Type) throws -> UInt16 {
        let v = try tape.decodeUInt64(at: index)
        guard let exact = UInt16(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt16") }
        return exact
    }

    func decode(_ type: UInt32.Type) throws -> UInt32 {
        let v = try tape.decodeUInt64(at: index)
        guard let exact = UInt32(exactly: v) else { throw DirectJSONError.typeMismatch(expected: "UInt32") }
        return exact
    }

    func decode(_ type: UInt64.Type) throws -> UInt64 { try tape.decodeUInt64(at: index) }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let decoder = PopTapeDecoder(
            tape: tape,
            index: index,
            depth: depth,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        return try decoder.unbox(type, at: index)
    }
}
