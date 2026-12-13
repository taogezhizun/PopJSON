import Foundation

/// Encodes a value straight into a `JSONValue`, as encoding it with a
/// default `JSONEncoder` and decoding the result as `JSONValue` would, but
/// without the bytes in between: `Data` as Base64, `URL` as its absolute
/// string, `Date` as seconds since the reference date, nil optionals
/// omitted.
public struct JSONValueEncoder: Sendable {
    public init() {}

    public func encode<T: Encodable>(_ value: T) throws -> JSONValue {
        try JSONValueEncoding.box(value, codingPath: [])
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

    static func box<T: Encodable>(_ value: T, codingPath: [any CodingKey]) throws -> JSONValue {
        switch value {
        case let json as JSONValue:
            return json
        case let data as Data:
            return .string(data.base64EncodedString())
        case let url as URL:
            return .string(url.absoluteString)
        case let float as Float:
            return try checkedFloat(float, codingPath: codingPath)
        case let decimal as Decimal:
            guard !decimal.isNaN,
                  let double = Double(decimal.description),
                  double.isFinite else {
                throw EncodingError.invalidValue(decimal, EncodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "Unable to encode non-finite Decimal directly in JSON."
                ))
            }
            return .number(double)
        default:
            let encoder = JSONValueEncoding(codingPath: codingPath)
            try value.encode(to: encoder)
            return encoder.value
        }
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

private func checkedNumber(_ value: Double, codingPath: [any CodingKey]) throws -> JSONValue {
    guard value.isFinite else {
        throw EncodingError.invalidValue(value, EncodingError.Context(
            codingPath: codingPath,
            debugDescription: "Unable to encode \(value) directly in JSON."
        ))
    }
    return .number(value)
}

private func checkedFloat(_ value: Float, codingPath: [any CodingKey]) throws -> JSONValue {
    guard value.isFinite else {
        throw EncodingError.invalidValue(value, EncodingError.Context(
            codingPath: codingPath,
            debugDescription: "Unable to encode \(value) directly in JSON."
        ))
    }
    return .number(Double(String(value)) ?? Double(value))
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
            guard number.isFinite,
                  let dec = Decimal(string: String(number), locale: Locale(identifier: "en_US_POSIX")),
                  !dec.isNaN else {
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
