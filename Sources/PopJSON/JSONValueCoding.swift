#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Encodes a value straight into a `JSONValue`, as encoding it with a
/// default `JSONEncoder` and decoding the result as `JSONValue` would, but
/// without the bytes in between: `Data` as Base64, `URL` as its absolute
/// string, `Date` as seconds since the reference date, nil optionals
/// omitted.
public struct JSONValueEncoder: Sendable {
    public init() {}

    public func encode<T: Encodable>(_ value: T) throws -> JSONValue {
        try JSONValueEncoding.box(value, codingPath: [], isRoot: true)
    }
}

/// Decodes a value straight from a `JSONValue`, as a default `JSONDecoder`
/// would from that value's encoding.
public struct JSONValueDecoder: Sendable {
    public init() {}

    public func decode<T: Decodable>(_ type: T.Type, from value: JSONValue) throws -> T {
        try JSONValueDecoding.unbox(value, as: type, codingPath: [])
    }
}

// MARK: - Encoding

/// Containers write plain values straight into their object or array; only
/// nested containers and super encoders become child encoders, folded into
/// the result once encoding ends.
private final class JSONValueEncoding: Encoder {
    let codingPath: [any CodingKey]
    var userInfo: [CodingUserInfoKey: Any] { [:] }
    fileprivate var storage: Storage = .none

    fileprivate enum Storage {
        case none
        case value(JSONValue)
        case object(EncodedObject)
        case array(EncodedArray)
    }

    init(codingPath: [any CodingKey]) {
        self.codingPath = codingPath
    }

    /// What was encoded; an encoder that encoded nothing yields an empty
    /// object, as `JSONEncoder` does.
    var value: JSONValue {
        switch storage {
        case .none: .object([:])
        case .value(let value): value
        case .object(let object): object.value
        case .array(let array): array.value
        }
    }

    static func box<T: Encodable>(_ value: T, codingPath: [any CodingKey], isRoot: Bool = false) throws -> JSONValue {
        if T.self == String.self {
            return .string(value as! String)
        }
        if T.self == Int.self {
            return .number(Double(value as! Int))
        }
        if T.self == Double.self {
            return try checkedNumber(value as! Double, codingPath: codingPath)
        }
        if T.self == Bool.self {
            return .bool(value as! Bool)
        }
        if T.self == Float.self {
            return try checkedFloat(value as! Float, codingPath: codingPath)
        }
        if T.self == Decimal.self {
            return try checkedDecimal(value as! Decimal, codingPath: codingPath)
        }
        if T.self == Int64.self {
            return .number(Double(value as! Int64))
        }
        if T.self == UInt64.self {
            return .number(Double(value as! UInt64))
        }
        if T.self == JSONValue.self {
            return try validateFiniteJSONValue(value as! JSONValue, basePath: codingPath)
        }
        if T.self == [String: JSONValue].self {
            let dict = value as! [String: JSONValue]
            return try validateFiniteJSONValue(.object(dict), basePath: codingPath)
        }
        if T.self == Data.self {
            return .string((value as! Data).base64EncodedString())
        }
        if T.self == URL.self {
            return .string((value as! URL).absoluteString)
        }
        if T.self == [Double].self {
            let arr = value as! [Double]
            var out: [JSONValue] = []
            out.reserveCapacity(arr.count)
            for i in 0..<arr.count {
                let v = arr[i]
                guard v.isFinite else {
                    throw nonFiniteError(v, codingPath: codingPath + [JSONValueIndexKey(i)])
                }
                out.append(.number(v))
            }
            return .array(out)
        }
        if T.self == [Float].self {
            let arr = value as! [Float]
            var out: [JSONValue] = []
            out.reserveCapacity(arr.count)
            for i in 0..<arr.count {
                let v = arr[i]
                guard v.isFinite else {
                    throw nonFiniteError(v, codingPath: codingPath + [JSONValueIndexKey(i)])
                }
                out.append(.number(floatToFiniteDouble(v)))
            }
            return .array(out)
        }
        if T.self == [Decimal].self {
            let arr = value as! [Decimal]
            var out: [JSONValue] = []
            out.reserveCapacity(arr.count)
            for i in 0..<arr.count {
                let dec = arr[i]
                guard let d = decimalToFiniteDouble(dec) else {
                    throw nonFiniteError(dec, codingPath: codingPath + [JSONValueIndexKey(i)])
                }
                out.append(.number(d))
            }
            return .array(out)
        }
        if T.self == [Int].self {
            let arr = value as! [Int]
            var out: [JSONValue] = []
            out.reserveCapacity(arr.count)
            for v in arr { out.append(.number(Double(v))) }
            return .array(out)
        }
        if T.self == [String].self {
            let arr = value as! [String]
            var out: [JSONValue] = []
            out.reserveCapacity(arr.count)
            for s in arr { out.append(.string(s)) }
            return .array(out)
        }
        if T.self == [Bool].self {
            let arr = value as! [Bool]
            var out: [JSONValue] = []
            out.reserveCapacity(arr.count)
            for b in arr { out.append(.bool(b)) }
            return .array(out)
        }
        if T.self == [[Double]].self {
            let mat = value as! [[Double]]
            var out: [JSONValue] = []
            out.reserveCapacity(mat.count)
            for r in 0..<mat.count {
                let row = mat[r]
                var inner: [JSONValue] = []
                inner.reserveCapacity(row.count)
                for c in 0..<row.count {
                    let v = row[c]
                    guard v.isFinite else {
                        throw nonFiniteError(v, codingPath: codingPath + [JSONValueIndexKey(r), JSONValueIndexKey(c)])
                    }
                    inner.append(.number(v))
                }
                out.append(.array(inner))
            }
            return .array(out)
        }
        let encoder = JSONValueEncoding(codingPath: codingPath)
        try value.encode(to: encoder)
        if isRoot, case .none = encoder.storage {
            throw EncodingError.invalidValue(value, EncodingError.Context(
                codingPath: codingPath,
                debugDescription: "Top-level \(T.self) did not encode any values."
            ))
        }
        return encoder.value
    }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        let object: EncodedObject
        if case .object(let existing) = storage {
            object = existing
        } else {
            object = EncodedObject()
            storage = .object(object)
        }
        return KeyedEncodingContainer(JSONValueKeyedEncoding<Key>(object: object, codingPath: codingPath))
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        let array: EncodedArray
        if case .array(let existing) = storage {
            array = existing
        } else {
            array = EncodedArray()
            storage = .array(array)
        }
        return JSONValueUnkeyedEncoding(array: array, codingPath: codingPath)
    }

    func singleValueContainer() -> any SingleValueEncodingContainer {
        JSONValueSingleEncoding(encoder: self)
    }
}

private final class EncodedObject {
    var values: [String: JSONValue] = [:]
    var children: [String: JSONValueEncoding] = [:]

    func set(_ value: JSONValue, for key: String) {
        values[key] = value
        children[key] = nil
    }

    func child(for key: String, codingPath: [any CodingKey]) -> JSONValueEncoding {
        let child = JSONValueEncoding(codingPath: codingPath)
        values[key] = nil
        children[key] = child
        return child
    }

    func nestedObject(for key: String, codingPath: [any CodingKey]) -> EncodedObject {
        if let existingChild = children[key], case .object(let existing) = existingChild.storage {
            return existing
        }
        let obj = EncodedObject()
        if children[key] == nil, case .object(let dict) = values[key] {
            obj.values = dict
        }
        let child = JSONValueEncoding(codingPath: codingPath)
        child.storage = .object(obj)
        values[key] = nil
        children[key] = child
        return obj
    }

    func nestedArray(for key: String, codingPath: [any CodingKey]) -> EncodedArray {
        if let existingChild = children[key], case .array(let existing) = existingChild.storage {
            return existing
        }
        let arr = EncodedArray()
        if children[key] == nil, case .array(let elements) = values[key] {
            arr.values = elements
        }
        let child = JSONValueEncoding(codingPath: codingPath)
        child.storage = .array(arr)
        values[key] = nil
        children[key] = child
        return arr
    }

    var value: JSONValue {
        guard !children.isEmpty else { return .object(values) }
        var merged = values
        for (key, child) in children {
            merged[key] = child.value
        }
        return .object(merged)
    }
}

private final class EncodedArray {
    var values: [JSONValue] = []
    var children: [Int: JSONValueEncoding] = [:]

    func child(codingPath: [any CodingKey]) -> JSONValueEncoding {
        let child = JSONValueEncoding(codingPath: codingPath)
        children[values.count] = child
        values.append(.null)
        return child
    }

    var value: JSONValue {
        guard !children.isEmpty else { return .array(values) }
        var merged = values
        for (index, child) in children {
            merged[index] = child.value
        }
        return .array(merged)
    }
}

private func number<T: BinaryInteger>(_ value: T) -> JSONValue { .number(Double(value)) }

@inline(never)
private func nonFiniteError(_ value: Any, codingPath: [any CodingKey]) -> EncodingError {
    EncodingError.invalidValue(value, EncodingError.Context(
        codingPath: codingPath,
        debugDescription: "Unable to encode \(value) directly in JSON."
    ))
}

private struct NonFiniteJSONValueFailure {
    let number: Double
    var reversedSuffix: [any CodingKey]
}

private func findNonFinite(in value: JSONValue) -> NonFiniteJSONValueFailure? {
    switch value {
    case .null, .bool, .string:
        return nil
    case .number(let n):
        return n.isFinite ? nil : NonFiniteJSONValueFailure(number: n, reversedSuffix: [])
    case .array(let arr):
        var i = 0
        while i < arr.count {
            if var failure = findNonFinite(in: arr[i]) {
                failure.reversedSuffix.append(JSONValueIndexKey(i))
                return failure
            }
            i &+= 1
        }
        return nil
    case .object(let dict):
        for (k, v) in dict {
            if var failure = findNonFinite(in: v) {
                failure.reversedSuffix.append(PopCodingKey(stringValue: k))
                return failure
            }
        }
        return nil
    }
}

private func validateFiniteJSONValue(_ value: JSONValue, basePath: [any CodingKey]) throws -> JSONValue {
    if let failure = findNonFinite(in: value) {
        var fullPath = basePath
        fullPath.append(contentsOf: failure.reversedSuffix.reversed())
        throw nonFiniteError(failure.number, codingPath: fullPath)
    }
    return value
}

@inline(__always)
private func parseShortDecimalASCII(bytes: UnsafePointer<UInt8>, count: Int) -> Double? {
    var i = 0
    var isNeg = false
    if bytes[0] == 0x2D {
        isNeg = true
        i = 1
    }
    var mantissa: UInt64 = 0
    var sigDigits = 0
    var fracDigits = 0
    var seenDot = false
    var truncated = false
    while i < count {
        let b = bytes[i]
        let d = b &- 0x30
        if d <= 9 {
            if sigDigits < 19 {
                if d != 0 || sigDigits > 0 {
                    mantissa = mantissa &* 10 &+ UInt64(d)
                    sigDigits &+= 1
                }
            } else {
                truncated = true
                if !seenDot {
                    fracDigits &-= 1
                }
            }
            if seenDot && !truncated {
                fracDigits &+= 1
            }
            i &+= 1
        } else if b == 0x2E {
            seenDot = true
            i &+= 1
        } else {
            break
        }
    }
    var exp = 0
    if i < count && (bytes[i] == 0x65 || bytes[i] == 0x45) {
        i &+= 1
        var expNeg = false
        if i < count {
            if bytes[i] == 0x2D {
                expNeg = true
                i &+= 1
            } else if bytes[i] == 0x2B {
                i &+= 1
            }
        }
        while i < count {
            let d = bytes[i] &- 0x30
            guard d <= 9 else { break }
            if exp < 10_000 {
                exp = exp &* 10 &+ Int(d)
            }
            i &+= 1
        }
        if expNeg { exp = -exp }
    }
    let exp10 = exp &- fracDigits
    if !truncated && sigDigits <= 15 && exp10 >= -22 && exp10 <= 22 {
        let val = exp10 >= 0
            ? Double(mantissa) * DirectJSONParser.powerOf10(exp10)
            : Double(mantissa) / DirectJSONParser.powerOf10(-exp10)
        return isNeg ? -val : val
    }
    return EiselLemire.parse(mantissa: mantissa, exp10: exp10, isNegative: isNeg, truncated: truncated)
}

@inline(__always)
private func floatToFiniteDouble(_ value: Float) -> Double {
    if value == 0 {
        return Double(value)
    }
    let absVal = value.magnitude
    if absVal < 16_777_216.0 && value.rounded(.towardZero) == value {
        return Double(value)
    }
    var str = String(value)
    return str.withUTF8 { utf8 in
        guard let base = utf8.baseAddress, utf8.count > 0 else { return Double(value) }
        return parseShortDecimalASCII(bytes: base, count: utf8.count)
    } ?? Double(str) ?? Double(value)
}

@inline(__always)
private func decimalToFiniteDouble(_ decimal: Decimal) -> Double? {
    guard !decimal.isNaN else { return nil }
    if decimal.isZero {
        return decimal.sign == .minus ? -0.0 : 0.0
    }
    var desc = decimal.description
    if let fast = desc.withUTF8({ utf8 -> Double? in
        guard let base = utf8.baseAddress, utf8.count > 0 else { return nil }
        return parseShortDecimalASCII(bytes: base, count: utf8.count)
    }), fast.isFinite {
        return fast
    }
    guard let d = Double(desc), d.isFinite else { return nil }
    return d
}

@inline(__always)
private func checkedNumber(_ value: Double, codingPath: [any CodingKey]) throws -> JSONValue {
    guard value.isFinite else {
        throw nonFiniteError(value, codingPath: codingPath)
    }
    return .number(value)
}

@inline(__always)
private func checkedFloat(_ value: Float, codingPath: [any CodingKey]) throws -> JSONValue {
    guard value.isFinite else {
        throw nonFiniteError(value, codingPath: codingPath)
    }
    return .number(floatToFiniteDouble(value))
}

@inline(__always)
private func checkedDecimal(_ value: Decimal, codingPath: [any CodingKey]) throws -> JSONValue {
    guard let double = decimalToFiniteDouble(value) else {
        throw nonFiniteError(value, codingPath: codingPath)
    }
    return .number(double)
}

private struct JSONValueKeyedEncoding<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let object: EncodedObject
    let codingPath: [any CodingKey]

    private func set(_ value: JSONValue, _ key: Key) { object.set(value, for: key.stringValue) }

    mutating func encodeNil(forKey key: Key) { set(.null, key) }
    mutating func encode(_ value: Bool, forKey key: Key) { set(.bool(value), key) }
    mutating func encode(_ value: String, forKey key: Key) { set(.string(value), key) }
    mutating func encode(_ value: Double, forKey key: Key) throws {
        set(try checkedNumber(value, codingPath: codingPath + [key]), key)
    }
    mutating func encode(_ value: Float, forKey key: Key) throws {
        set(try checkedFloat(value, codingPath: codingPath + [key]), key)
    }
    mutating func encode(_ value: Int, forKey key: Key) { set(number(value), key) }
    mutating func encode(_ value: Int8, forKey key: Key) { set(number(value), key) }
    mutating func encode(_ value: Int16, forKey key: Key) { set(number(value), key) }
    mutating func encode(_ value: Int32, forKey key: Key) { set(number(value), key) }
    mutating func encode(_ value: Int64, forKey key: Key) { set(number(value), key) }
    mutating func encode(_ value: UInt, forKey key: Key) { set(number(value), key) }
    mutating func encode(_ value: UInt8, forKey key: Key) { set(number(value), key) }
    mutating func encode(_ value: UInt16, forKey key: Key) { set(number(value), key) }
    mutating func encode(_ value: UInt32, forKey key: Key) { set(number(value), key) }
    mutating func encode(_ value: UInt64, forKey key: Key) { set(number(value), key) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    mutating func encode(_ value: Int128, forKey key: Key) { set(number(value), key) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    mutating func encode(_ value: UInt128, forKey key: Key) { set(number(value), key) }
    mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
        set(try JSONValueEncoding.box(value, codingPath: codingPath + [key]), key)
    }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy keyType: NestedKey.Type,
        forKey key: Key
    ) -> KeyedEncodingContainer<NestedKey> {
        let path = codingPath + [key]
        let nested = object.nestedObject(for: key.stringValue, codingPath: path)
        return KeyedEncodingContainer(JSONValueKeyedEncoding<NestedKey>(object: nested, codingPath: path))
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
        let path = codingPath + [key]
        let nested = object.nestedArray(for: key.stringValue, codingPath: path)
        return JSONValueUnkeyedEncoding(array: nested, codingPath: path)
    }

    mutating func superEncoder() -> any Encoder {
        object.child(for: "super", codingPath: codingPath + [JSONValueSuperKey()])
    }

    mutating func superEncoder(forKey key: Key) -> any Encoder {
        object.child(for: key.stringValue, codingPath: codingPath + [key])
    }
}

private struct JSONValueUnkeyedEncoding: UnkeyedEncodingContainer {
    let array: EncodedArray
    let codingPath: [any CodingKey]
    var count: Int { array.values.count }

    private var nextPath: [any CodingKey] { codingPath + [JSONValueIndexKey(count)] }

    private func append(_ value: JSONValue) { array.values.append(value) }

    mutating func encodeNil() { append(.null) }
    mutating func encode(_ value: Bool) { append(.bool(value)) }
    mutating func encode(_ value: String) { append(.string(value)) }
    mutating func encode(_ value: Double) throws { append(try checkedNumber(value, codingPath: nextPath)) }
    mutating func encode(_ value: Float) throws { append(try checkedFloat(value, codingPath: nextPath)) }
    mutating func encode(_ value: Int) { append(number(value)) }
    mutating func encode(_ value: Int8) { append(number(value)) }
    mutating func encode(_ value: Int16) { append(number(value)) }
    mutating func encode(_ value: Int32) { append(number(value)) }
    mutating func encode(_ value: Int64) { append(number(value)) }
    mutating func encode(_ value: UInt) { append(number(value)) }
    mutating func encode(_ value: UInt8) { append(number(value)) }
    mutating func encode(_ value: UInt16) { append(number(value)) }
    mutating func encode(_ value: UInt32) { append(number(value)) }
    mutating func encode(_ value: UInt64) { append(number(value)) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    mutating func encode(_ value: Int128) { append(number(value)) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    mutating func encode(_ value: UInt128) { append(number(value)) }
    mutating func encode<T: Encodable>(_ value: T) throws {
        if T.self == Double.self {
            let v = value as! Double
            guard v.isFinite else { throw nonFiniteError(v, codingPath: nextPath) }
            append(.number(v))
            return
        }
        if T.self == Float.self {
            let v = value as! Float
            guard v.isFinite else { throw nonFiniteError(v, codingPath: nextPath) }
            append(.number(floatToFiniteDouble(v)))
            return
        }
        if T.self == Decimal.self {
            let dec = value as! Decimal
            guard let d = decimalToFiniteDouble(dec) else { throw nonFiniteError(dec, codingPath: nextPath) }
            append(.number(d))
            return
        }
        if T.self == Int.self { append(.number(Double(value as! Int))); return }
        if T.self == String.self { append(.string(value as! String)); return }
        if T.self == Bool.self { append(.bool(value as! Bool)); return }
        append(try JSONValueEncoding.box(value, codingPath: nextPath))
    }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy keyType: NestedKey.Type
    ) -> KeyedEncodingContainer<NestedKey> {
        array.child(codingPath: nextPath).container(keyedBy: keyType)
    }

    mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer {
        array.child(codingPath: nextPath).unkeyedContainer()
    }

    mutating func superEncoder() -> any Encoder {
        array.child(codingPath: nextPath)
    }
}

private struct JSONValueSingleEncoding: SingleValueEncodingContainer {
    let encoder: JSONValueEncoding
    var codingPath: [any CodingKey] { encoder.codingPath }

    private func set(_ value: JSONValue) { encoder.storage = .value(value) }

    mutating func encodeNil() { set(.null) }
    mutating func encode(_ value: Bool) { set(.bool(value)) }
    mutating func encode(_ value: String) { set(.string(value)) }
    mutating func encode(_ value: Double) throws { set(try checkedNumber(value, codingPath: codingPath)) }
    mutating func encode(_ value: Float) throws { set(try checkedFloat(value, codingPath: codingPath)) }
    mutating func encode(_ value: Int) { set(number(value)) }
    mutating func encode(_ value: Int8) { set(number(value)) }
    mutating func encode(_ value: Int16) { set(number(value)) }
    mutating func encode(_ value: Int32) { set(number(value)) }
    mutating func encode(_ value: Int64) { set(number(value)) }
    mutating func encode(_ value: UInt) { set(number(value)) }
    mutating func encode(_ value: UInt8) { set(number(value)) }
    mutating func encode(_ value: UInt16) { set(number(value)) }
    mutating func encode(_ value: UInt32) { set(number(value)) }
    mutating func encode(_ value: UInt64) { set(number(value)) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    mutating func encode(_ value: Int128) { set(number(value)) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    mutating func encode(_ value: UInt128) { set(number(value)) }
    mutating func encode<T: Encodable>(_ value: T) throws {
        set(try JSONValueEncoding.box(value, codingPath: codingPath))
    }
}

private struct JSONValueSuperKey: CodingKey {
    var stringValue: String { "super" }
    var intValue: Int? { nil }
    init() {}
    init?(stringValue: String) { nil }
    init?(intValue: Int) { nil }
}

private struct JSONValueIndexKey: CodingKey {
    let intValue: Int?
    var stringValue: String { "Index \(intValue ?? 0)" }
    init(_ index: Int) { intValue = index }
    init?(stringValue: String) { nil }
    init?(intValue: Int) { self.intValue = intValue }
}

// MARK: - Decoding

private struct JSONValueDecoding: Decoder {
    let value: JSONValue
    let codingPath: [any CodingKey]
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    static func unbox<T: Decodable>(_ value: JSONValue, as type: T.Type, codingPath: [any CodingKey]) throws -> T {
        if type == Data.self {
            guard case .string(let string) = value else { throw mismatch(type, value, codingPath) }
            guard let data = Data(base64Encoded: string) else {
                throw DecodingError.dataCorrupted(DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "Encountered Data is not valid Base64."
                ))
            }
            return data as! T
        }
        if type == URL.self {
            guard case .string(let string) = value else { throw mismatch(type, value, codingPath) }
            guard let url = URL(string: string) else {
                throw DecodingError.dataCorrupted(DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "Invalid URL string."
                ))
            }
            return url as! T
        }
        if type == Decimal.self {
            guard case .number(let number) = value else { throw mismatch(type, value, codingPath) }
            guard let dec = decimalFromFiniteDouble(number) else {
                throw DecodingError.dataCorrupted(DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "Parsed JSON number <\(number)> does not fit in Decimal."
                ))
            }
            return dec as! T
        }
        if type == JSONValue.self {
            return value as! T
        }
        return try T(from: JSONValueDecoding(value: value, codingPath: codingPath))
    }

    private static func decimalFromFiniteDouble(_ number: Double) -> Decimal? {
        guard number.isFinite else { return nil }
        let posix = TapeReader.posixLocale
        let text = String(number)
        if let dec = Decimal(string: text, locale: posix), !dec.isNaN {
            return dec
        }
        // Decimal's Int8 exponent caps at 127 while its 128-bit significand holds
        // values up to ~3.4028e+165. Re-express scientific strings with exponent
        // 128...165 as ...e+127 so valid Decimal values round-trip through JSONValue.
        guard let eIdx = text.firstIndex(where: { $0 == "e" || $0 == "E" }),
              let exp = Int(text[text.index(after: eIdx)...]),
              exp > 127 && exp <= 165 else {
            return nil
        }
        let isNegative = text.hasPrefix("-")
        let mantissa = isNegative ? text[text.index(after: text.startIndex)..<eIdx] : text[..<eIdx]
        let digits: String
        let fracCount: Int
        if let dot = mantissa.firstIndex(of: ".") {
            digits = String(mantissa[..<dot]) + String(mantissa[mantissa.index(after: dot)...])
            fracCount = mantissa.distance(from: mantissa.index(after: dot), to: mantissa.endIndex)
        } else {
            digits = String(mantissa)
            fracCount = 0
        }
        let shift = exp - 127
        let normalized: String
        if shift >= fracCount {
            normalized = (isNegative ? "-" : "") + digits + String(repeating: "0", count: shift - fracCount) + "e+127"
        } else {
            let split = digits.index(digits.endIndex, offsetBy: -(fracCount - shift))
            normalized = (isNegative ? "-" : "") + digits[..<split] + "." + digits[split...] + "e+127"
        }
        guard let dec = Decimal(string: normalized, locale: posix), !dec.isNaN else {
            return nil
        }
        return dec
    }

    static func mismatch(_ type: Any.Type, _ value: JSONValue, _ codingPath: [any CodingKey]) -> DecodingError {
        if case .null = value {
            return DecodingError.valueNotFound(type, DecodingError.Context(
                codingPath: codingPath,
                debugDescription: "Expected \(type) value but found null instead."
            ))
        }
        return DecodingError.typeMismatch(type, DecodingError.Context(
            codingPath: codingPath,
            debugDescription: "Expected to decode \(type) but found \(value) instead."
        ))
    }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        guard case .object(let object) = value else {
            throw Self.mismatch([String: JSONValue].self, value, codingPath)
        }
        return KeyedDecodingContainer(JSONValueKeyedDecoding<Key>(object: object, codingPath: codingPath))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        guard case .array(let array) = value else {
            throw Self.mismatch([JSONValue].self, value, codingPath)
        }
        return JSONValueUnkeyedDecoding(array: array, codingPath: codingPath)
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        JSONValueSingleDecoding(value: value, codingPath: codingPath)
    }
}

private func decodeBool(_ value: JSONValue, _ codingPath: [any CodingKey]) throws -> Bool {
    guard case .bool(let bool) = value else { throw JSONValueDecoding.mismatch(Bool.self, value, codingPath) }
    return bool
}

private func decodeString(_ value: JSONValue, _ codingPath: [any CodingKey]) throws -> String {
    guard case .string(let string) = value else { throw JSONValueDecoding.mismatch(String.self, value, codingPath) }
    return string
}

private func decodeFloating<T: BinaryFloatingPoint>(_ value: JSONValue, as type: T.Type, _ codingPath: [any CodingKey]) throws -> T {
    guard case .number(let number) = value else { throw JSONValueDecoding.mismatch(type, value, codingPath) }
    let converted = T(number)
    guard converted.isFinite else {
        throw DecodingError.dataCorrupted(DecodingError.Context(
            codingPath: codingPath,
            debugDescription: "Parsed JSON number <\(number)> does not fit in \(type)."
        ))
    }
    return converted
}

private func decodeInteger<T: FixedWidthInteger>(_ value: JSONValue, as type: T.Type, _ codingPath: [any CodingKey]) throws -> T {
    guard case .number(let number) = value else { throw JSONValueDecoding.mismatch(type, value, codingPath) }
    guard let integer = T(exactly: number) else {
        throw DecodingError.dataCorrupted(DecodingError.Context(
            codingPath: codingPath,
            debugDescription: "Parsed JSON number <\(number)> does not fit in \(type)."
        ))
    }
    return integer
}

private struct JSONValueKeyedDecoding<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let object: [String: JSONValue]
    let codingPath: [any CodingKey]

    var allKeys: [Key] { object.keys.compactMap(Key.init(stringValue:)) }

    func contains(_ key: Key) -> Bool { object[key.stringValue] != nil }

    private func value(for key: Key) throws -> JSONValue {
        guard let value = object[key.stringValue] else {
            throw DecodingError.keyNotFound(key, DecodingError.Context(
                codingPath: codingPath,
                debugDescription: "No value associated with key \(key.stringValue)."
            ))
        }
        return value
    }

    private func path(_ key: Key) -> [any CodingKey] { codingPath + [key] }

    func decodeNil(forKey key: Key) throws -> Bool {
        try value(for: key) == .null
    }

    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool { try decodeBool(value(for: key), path(key)) }
    func decode(_ type: String.Type, forKey key: Key) throws -> String { try decodeString(value(for: key), path(key)) }
    func decode(_ type: Double.Type, forKey key: Key) throws -> Double { try decodeFloating(value(for: key), as: type, path(key)) }
    func decode(_ type: Float.Type, forKey key: Key) throws -> Float { try decodeFloating(value(for: key), as: type, path(key)) }
    func decode(_ type: Int.Type, forKey key: Key) throws -> Int { try decodeInteger(value(for: key), as: type, path(key)) }
    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { try decodeInteger(value(for: key), as: type, path(key)) }
    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { try decodeInteger(value(for: key), as: type, path(key)) }
    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { try decodeInteger(value(for: key), as: type, path(key)) }
    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { try decodeInteger(value(for: key), as: type, path(key)) }
    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { try decodeInteger(value(for: key), as: type, path(key)) }
    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { try decodeInteger(value(for: key), as: type, path(key)) }
    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { try decodeInteger(value(for: key), as: type, path(key)) }
    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { try decodeInteger(value(for: key), as: type, path(key)) }
    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { try decodeInteger(value(for: key), as: type, path(key)) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    func decode(_ type: Int128.Type, forKey key: Key) throws -> Int128 { try decodeInteger(value(for: key), as: type, path(key)) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    func decode(_ type: UInt128.Type, forKey key: Key) throws -> UInt128 { try decodeInteger(value(for: key), as: type, path(key)) }
    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
        try JSONValueDecoding.unbox(value(for: key), as: type, codingPath: path(key))
    }

    func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type,
        forKey key: Key
    ) throws -> KeyedDecodingContainer<NestedKey> {
        try JSONValueDecoding(value: value(for: key), codingPath: path(key)).container(keyedBy: type)
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
        try JSONValueDecoding(value: value(for: key), codingPath: path(key)).unkeyedContainer()
    }

    func superDecoder() throws -> any Decoder {
        JSONValueDecoding(value: object["super"] ?? .null, codingPath: codingPath + [JSONValueSuperKey()])
    }

    func superDecoder(forKey key: Key) throws -> any Decoder {
        JSONValueDecoding(value: object[key.stringValue] ?? .null, codingPath: path(key))
    }
}

private struct JSONValueUnkeyedDecoding: UnkeyedDecodingContainer {
    let array: [JSONValue]
    let codingPath: [any CodingKey]
    var currentIndex = 0
    var count: Int? { array.count }
    var isAtEnd: Bool { currentIndex >= array.count }

    init(array: [JSONValue], codingPath: [any CodingKey]) {
        self.array = array
        self.codingPath = codingPath
    }

    private var path: [any CodingKey] { codingPath + [JSONValueIndexKey(currentIndex)] }

    private func peek(_ type: Any.Type) throws -> JSONValue {
        guard !isAtEnd else {
            throw DecodingError.valueNotFound(type, DecodingError.Context(
                codingPath: path,
                debugDescription: "Unkeyed container is at end."
            ))
        }
        return array[currentIndex]
    }

    private mutating func decodeCurrent<R>(_ type: Any.Type, _ body: (JSONValue, [any CodingKey]) throws -> R) throws -> R {
        let value = try peek(type)
        let result = try body(value, path)
        currentIndex += 1
        return result
    }

    mutating func decodeNil() throws -> Bool {
        guard !isAtEnd else {
            throw DecodingError.valueNotFound(JSONValue.self, DecodingError.Context(
                codingPath: path,
                debugDescription: "Unkeyed container is at end."
            ))
        }
        guard array[currentIndex] == .null else { return false }
        currentIndex += 1
        return true
    }

    mutating func decode(_ type: Bool.Type) throws -> Bool { try decodeCurrent(type) { try decodeBool($0, $1) } }
    mutating func decode(_ type: String.Type) throws -> String { try decodeCurrent(type) { try decodeString($0, $1) } }
    mutating func decode(_ type: Double.Type) throws -> Double { try decodeCurrent(type) { try decodeFloating($0, as: type, $1) } }
    mutating func decode(_ type: Float.Type) throws -> Float { try decodeCurrent(type) { try decodeFloating($0, as: type, $1) } }
    mutating func decode(_ type: Int.Type) throws -> Int { try decodeCurrent(type) { try decodeInteger($0, as: type, $1) } }
    mutating func decode(_ type: Int8.Type) throws -> Int8 { try decodeCurrent(type) { try decodeInteger($0, as: type, $1) } }
    mutating func decode(_ type: Int16.Type) throws -> Int16 { try decodeCurrent(type) { try decodeInteger($0, as: type, $1) } }
    mutating func decode(_ type: Int32.Type) throws -> Int32 { try decodeCurrent(type) { try decodeInteger($0, as: type, $1) } }
    mutating func decode(_ type: Int64.Type) throws -> Int64 { try decodeCurrent(type) { try decodeInteger($0, as: type, $1) } }
    mutating func decode(_ type: UInt.Type) throws -> UInt { try decodeCurrent(type) { try decodeInteger($0, as: type, $1) } }
    mutating func decode(_ type: UInt8.Type) throws -> UInt8 { try decodeCurrent(type) { try decodeInteger($0, as: type, $1) } }
    mutating func decode(_ type: UInt16.Type) throws -> UInt16 { try decodeCurrent(type) { try decodeInteger($0, as: type, $1) } }
    mutating func decode(_ type: UInt32.Type) throws -> UInt32 { try decodeCurrent(type) { try decodeInteger($0, as: type, $1) } }
    mutating func decode(_ type: UInt64.Type) throws -> UInt64 { try decodeCurrent(type) { try decodeInteger($0, as: type, $1) } }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    mutating func decode(_ type: Int128.Type) throws -> Int128 { try decodeCurrent(type) { try decodeInteger($0, as: type, $1) } }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    mutating func decode(_ type: UInt128.Type) throws -> UInt128 { try decodeCurrent(type) { try decodeInteger($0, as: type, $1) } }
    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try decodeCurrent(type) { try JSONValueDecoding.unbox($0, as: type, codingPath: $1) }
    }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type
    ) throws -> KeyedDecodingContainer<NestedKey> {
        try decodeCurrent(type) { try JSONValueDecoding(value: $0, codingPath: $1).container(keyedBy: type) }
    }

    mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
        try decodeCurrent([JSONValue].self) { try JSONValueDecoding(value: $0, codingPath: $1).unkeyedContainer() }
    }

    mutating func superDecoder() throws -> any Decoder {
        let value = try peek(JSONValue.self)
        let p = path
        currentIndex += 1
        return JSONValueDecoding(value: value, codingPath: p)
    }
}

private struct JSONValueSingleDecoding: SingleValueDecodingContainer {
    let value: JSONValue
    let codingPath: [any CodingKey]

    func decodeNil() -> Bool { value == .null }
    func decode(_ type: Bool.Type) throws -> Bool { try decodeBool(value, codingPath) }
    func decode(_ type: String.Type) throws -> String { try decodeString(value, codingPath) }
    func decode(_ type: Double.Type) throws -> Double { try decodeFloating(value, as: type, codingPath) }
    func decode(_ type: Float.Type) throws -> Float { try decodeFloating(value, as: type, codingPath) }
    func decode(_ type: Int.Type) throws -> Int { try decodeInteger(value, as: type, codingPath) }
    func decode(_ type: Int8.Type) throws -> Int8 { try decodeInteger(value, as: type, codingPath) }
    func decode(_ type: Int16.Type) throws -> Int16 { try decodeInteger(value, as: type, codingPath) }
    func decode(_ type: Int32.Type) throws -> Int32 { try decodeInteger(value, as: type, codingPath) }
    func decode(_ type: Int64.Type) throws -> Int64 { try decodeInteger(value, as: type, codingPath) }
    func decode(_ type: UInt.Type) throws -> UInt { try decodeInteger(value, as: type, codingPath) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try decodeInteger(value, as: type, codingPath) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try decodeInteger(value, as: type, codingPath) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try decodeInteger(value, as: type, codingPath) }
    func decode(_ type: UInt64.Type) throws -> UInt64 { try decodeInteger(value, as: type, codingPath) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    func decode(_ type: Int128.Type) throws -> Int128 { try decodeInteger(value, as: type, codingPath) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    func decode(_ type: UInt128.Type) throws -> UInt128 { try decodeInteger(value, as: type, codingPath) }
    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONValueDecoding.unbox(value, as: type, codingPath: codingPath)
    }
}
