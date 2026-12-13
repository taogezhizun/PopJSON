#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// High-performance, pure-Swift UTF-8 JSON byte writer.
///
/// Writes directly into a single contiguous raw byte buffer using SWAR 8-byte
/// string escape scanning, two-digit table integer formatting, and zero-copy
/// `Data` handoff on completion.
public final class DirectJSONWriter {
    @usableFromInline var buffer: UnsafeMutablePointer<UInt8>
    @usableFromInline var capacity: Int
    @usableFromInline var count: Int = 0
    @usableFromInline var ownsBuffer: Bool = true
    public let escapeSlashes: Bool

    @usableFromInline
    static let twoDigitTable: StaticString =
        "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899"

    @usableFromInline
    static let hexTable: StaticString = "0123456789abcdef"

    public init(initialCapacity: Int = 4096, escapeSlashes: Bool = false) {
        let cap = max(64, initialCapacity)
        guard let raw = malloc(cap) else {
            fatalError("DirectJSONWriter failed to allocate \(cap) bytes")
        }
        self.buffer = raw.assumingMemoryBound(to: UInt8.self)
        self.capacity = cap
        self.escapeSlashes = escapeSlashes
    }

    deinit {
        if ownsBuffer {
            free(buffer)
        }
    }

    /// Ensures space for at least `additional` more bytes.
    @inlinable @inline(__always)
    public func ensureCapacity(_ additional: Int) {
        let needed = count &+ additional
        if needed > capacity {
            grow(minCapacity: needed)
        }
    }

    @usableFromInline
    func grow(minCapacity: Int) {
        var newCap = capacity &* 2
        while newCap < minCapacity {
            newCap &*= 2
        }
        guard let raw = realloc(buffer, newCap) else {
            fatalError("DirectJSONWriter failed to reallocate \(newCap) bytes")
        }
        buffer = raw.assumingMemoryBound(to: UInt8.self)
        capacity = newCap
    }

    /// Consumes the internal buffer and returns a `Data` without copying.
    /// After calling this method, the writer is reset to a fresh empty buffer
    /// if used again (prefer creating a new writer per encode).
    public func finishData() -> Data {
        guard ownsBuffer else { return Data() }
        ownsBuffer = false
        let ptr = buffer
        let len = count
        count = 0
        capacity = 0
        return Data(bytesNoCopy: ptr, count: len, deallocator: .free)
    }

    /// Copies the currently written bytes into a `Data` without consuming the buffer.
    public func copyData() -> Data {
        Data(bytes: buffer, count: count)
    }

    /// Resets the write cursor to zero while retaining the allocated buffer.
    public func reset() {
        count = 0
    }

    // MARK: - Primitive Byte Writes

    @inlinable @inline(__always)
    public func writeByte(_ byte: UInt8) {
        ensureCapacity(1)
        buffer[count] = byte
        count &+= 1
    }

    @inlinable @inline(__always)
    public func writeRawASCII(_ literal: StaticString) {
        let len = literal.utf8CodeUnitCount
        ensureCapacity(len)
        literal.withUTF8Buffer { src in
            if let base = src.baseAddress {
                memcpy(buffer.advanced(by: count), base, len)
            }
        }
        count &+= len
    }

    @inlinable @inline(__always)
    public func writeNull() {
        ensureCapacity(4)
        let p = buffer.advanced(by: count)
        p[0] = 0x6E // n
        p[1] = 0x75 // u
        p[2] = 0x6C // l
        p[3] = 0x6C // l
        count &+= 4
    }

    @inlinable @inline(__always)
    public func writeBool(_ value: Bool) {
        if value {
            ensureCapacity(4)
            let p = buffer.advanced(by: count)
            p[0] = 0x74 // t
            p[1] = 0x72 // r
            p[2] = 0x75 // u
            p[3] = 0x65 // e
            count &+= 4
        } else {
            ensureCapacity(5)
            let p = buffer.advanced(by: count)
            p[0] = 0x66 // f
            p[1] = 0x61 // a
            p[2] = 0x6C // l
            p[3] = 0x73 // s
            p[4] = 0x65 // e
            count &+= 5
        }
    }

    // MARK: - Fast Integer Formatting

    @inlinable
    public func writeInt64(_ value: Int64) {
        if value >= 0 {
            writeUInt64(UInt64(bitPattern: value))
        } else {
            ensureCapacity(21)
            buffer[count] = 0x2D // '-'
            count &+= 1
            writeUInt64(UInt64(bitPattern: 0 &- value))
        }
    }

    @inlinable
    public func writeInt(_ value: Int) {
        writeInt64(Int64(value))
    }

    @inlinable
    public func writeUInt64(_ value: UInt64) {
        ensureCapacity(20)
        if value < 10 {
            buffer[count] = UInt8(value) &+ 0x30
            count &+= 1
            return
        }
        if value < 100 {
            let idx = Int(value) &* 2
            Self.twoDigitTable.withUTF8Buffer { digits in
                buffer[count] = digits[idx]
                buffer[count &+ 1] = digits[idx &+ 1]
            }
            count &+= 2
            return
        }

        var tmp: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

        withUnsafeMutableBytes(of: &tmp) { raw in
            let dst = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
            var pos = 20
            var v = value
            Self.twoDigitTable.withUTF8Buffer { digits in
                while v >= 100 {
                    let rem = Int(v % 100) &* 2
                    v /= 100
                    pos &-= 2
                    dst[pos] = digits[rem]
                    dst[pos &+ 1] = digits[rem &+ 1]
                }
                if v >= 10 {
                    let rem = Int(v) &* 2
                    pos &-= 2
                    dst[pos] = digits[rem]
                    dst[pos &+ 1] = digits[rem &+ 1]
                } else {
                    pos &-= 1
                    dst[pos] = UInt8(v) &+ 0x30
                }
            }
            let len = 20 &- pos
            memcpy(buffer.advanced(by: count), dst.advanced(by: pos), len)
            count &+= len
        }
    }

    // MARK: - Floating Point Formatting

    @inlinable
    public func writeDouble(_ value: Double) throws {
        guard value.isFinite else {
            throw DirectJSONError.invalidNumber(offset: count)
        }
        if value == 0 {
            if value.sign == .minus {
                ensureCapacity(2)
                buffer[count] = 0x2D
                buffer[count &+ 1] = 0x30
                count &+= 2
            } else {
                writeByte(0x30)
            }
            return
        }
        // Fast path for exact integer-valued doubles within 2^53.
        let absVal = value.magnitude
        if absVal < 9_007_199_254_740_992.0 {
            let truncated = value.rounded(.towardZero)
            if truncated == value {
                writeInt64(Int64(truncated))
                return
            }
        }
        ensureCapacity(32)
        let written = RyuDouble.write(value, to: buffer.advanced(by: count))
        count &+= written
    }

    @inlinable
    public func writeFloat(_ value: Float) throws {
        guard value.isFinite else {
            throw DirectJSONError.invalidNumber(offset: count)
        }
        if value == 0 {
            if value.sign == .minus {
                ensureCapacity(2)
                buffer[count] = 0x2D
                buffer[count &+ 1] = 0x30
                count &+= 2
            } else {
                writeByte(0x30)
            }
            return
        }
        let absVal = value.magnitude
        if absVal < 16_777_216.0 {
            let truncated = value.rounded(.towardZero)
            if truncated == value {
                writeInt64(Int64(truncated))
                return
            }
        }
        var str = String(value)
        str.withUTF8 { utf8 in
            let len = utf8.count
            ensureCapacity(len)
            if let base = utf8.baseAddress {
                memcpy(buffer.advanced(by: count), base, len)
            }
            count &+= len
        }
    }

    // MARK: - SWAR String Escaping

    @inlinable
    public func writeString(_ string: String) {
        var copy = string
        copy.withUTF8 { utf8 in
            writeStringUTF8(utf8)
        }
    }

    @inlinable
    public func writeStringUTF8(_ utf8: UnsafeBufferPointer<UInt8>) {
        let len = utf8.count
        // Reserve enough for unescaped string + quotes upfront.
        ensureCapacity(len &+ 2)
        buffer[count] = 0x22 // '"'
        count &+= 1

        guard len > 0, let src = utf8.baseAddress else {
            buffer[count] = 0x22
            count &+= 1
            return
        }

        let escapeSlash = escapeSlashes
        var chunkStart = 0
        var i = 0

        while i < len {
            // SWAR 8-byte fast scan when not escaping slashes.
            if !escapeSlash {
                while i &+ 8 <= len {
                    let word = UnsafeRawPointer(src.advanced(by: i)).loadUnaligned(as: UInt64.self)
                    let lowCtrl = (word &- 0x2020_2020_2020_2020) & ~word & 0x8080_8080_8080_8080
                    let xQuote = word ^ 0x2222_2222_2222_2222
                    let hasQuote = (xQuote &- 0x0101_0101_0101_0101) & ~xQuote & 0x8080_8080_8080_8080
                    let xSlash = word ^ 0x5C5C_5C5C_5C5C_5C5C
                    let hasSlash = (xSlash &- 0x0101_0101_0101_0101) & ~xSlash & 0x8080_8080_8080_8080
                    if (lowCtrl | hasQuote | hasSlash) != 0 {
                        break
                    }
                    i &+= 8
                }
            }

            while i < len {
                let b = src[i]
                if b >= 0x20 && b != 0x22 && b != 0x5C && (!escapeSlash || b != 0x2F) {
                    i &+= 1
                    continue
                }
                // Flush preceding plain span in one memcpy.
                let plainLen = i &- chunkStart
                if plainLen > 0 {
                    ensureCapacity(plainLen &+ 6)
                    memcpy(buffer.advanced(by: count), src.advanced(by: chunkStart), plainLen)
                    count &+= plainLen
                } else {
                    ensureCapacity(6)
                }

                switch b {
                case 0x22: // "
                    buffer[count] = 0x5C; buffer[count &+ 1] = 0x22; count &+= 2
                case 0x5C: // \
                    buffer[count] = 0x5C; buffer[count &+ 1] = 0x5C; count &+= 2
                case 0x2F: // /
                    buffer[count] = 0x5C; buffer[count &+ 1] = 0x2F; count &+= 2
                case 0x08: // \b
                    buffer[count] = 0x5C; buffer[count &+ 1] = 0x62; count &+= 2
                case 0x0C: // \f
                    buffer[count] = 0x5C; buffer[count &+ 1] = 0x66; count &+= 2
                case 0x0A: // \n
                    buffer[count] = 0x5C; buffer[count &+ 1] = 0x6E; count &+= 2
                case 0x0D: // \r
                    buffer[count] = 0x5C; buffer[count &+ 1] = 0x72; count &+= 2
                case 0x09: // \t
                    buffer[count] = 0x5C; buffer[count &+ 1] = 0x74; count &+= 2
                default:
                    // Control character 0x00...0x1F -> \u00XX
                    Self.hexTable.withUTF8Buffer { hex in
                        buffer[count] = 0x5C
                        buffer[count &+ 1] = 0x75
                        buffer[count &+ 2] = 0x30
                        buffer[count &+ 3] = 0x30
                        buffer[count &+ 4] = hex[Int(b >> 4)]
                        buffer[count &+ 5] = hex[Int(b & 0x0F)]
                    }
                    count &+= 6
                }
                i &+= 1
                chunkStart = i
                break
            }
        }

        let remLen = len &- chunkStart
        if remLen > 0 {
            ensureCapacity(remLen &+ 1)
            memcpy(buffer.advanced(by: count), src.advanced(by: chunkStart), remLen)
            count &+= remLen
        } else {
            ensureCapacity(1)
        }
        buffer[count] = 0x22 // '"'
        count &+= 1
    }

    // MARK: - Direct JSONValue Serialization

    public func writeJSONValue(_ value: JSONValue, sortedKeys: Bool = false) throws {
        switch value {
        case .null:
            writeNull()
        case .bool(let b):
            writeBool(b)
        case .number(let n):
            try writeDouble(n)
        case .string(let s):
            writeString(s)
        case .array(let arr):
            writeByte(0x5B) // '['
            var first = true
            for elem in arr {
                if !first { writeByte(0x2C) }
                first = false
                try writeJSONValue(elem, sortedKeys: sortedKeys)
            }
            writeByte(0x5D) // ']'
        case .object(let dict):
            writeByte(0x7B) // '{'
            var first = true
            if sortedKeys {
                for key in dict.keys.sorted() {
                    if !first { writeByte(0x2C) }
                    first = false
                    writeString(key)
                    writeByte(0x3A) // ':'
                    try writeJSONValue(dict[key]!, sortedKeys: true)
                }
            } else {
                for (key, val) in dict {
                    if !first { writeByte(0x2C) }
                    first = false
                    writeString(key)
                    writeByte(0x3A) // ':'
                    try writeJSONValue(val, sortedKeys: false)
                }
            }
            writeByte(0x7D) // '}'
        }
    }
}

extension JSONValue {
    /// Serializes this `JSONValue` directly to UTF-8 JSON bytes without `JSONEncoder`.
    public func encodeDirect(sortedKeys: Bool = false, escapeSlashes: Bool = false) throws -> Data {
        let writer = DirectJSONWriter(escapeSlashes: escapeSlashes)
        try writer.writeJSONValue(self, sortedKeys: sortedKeys)
        return writer.finishData()
    }
}
