import Foundation

/// High-performance, pure-Swift `Codable` JSON encoder that streams UTF-8 bytes
/// directly into a `DirectJSONWriter` in a single pass with zero intermediate DOM.
public struct PopJSONEncoder: Sendable {
    public enum DateEncodingStrategy: Sendable {
        case deferredToDate
        case secondsSince1970
        case millisecondsSince1970
        case iso8601
    }

    public enum DataEncodingStrategy: Sendable {
        case base64
        case deferredToData
    }

    public struct OutputFormatting: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let escapeSlashes = OutputFormatting(rawValue: 1 << 0)
    }

    public var dateEncodingStrategy: DateEncodingStrategy = .deferredToDate
    public var dataEncodingStrategy: DataEncodingStrategy = .base64
    public var outputFormatting: OutputFormatting = []

    public init() {}

    public func encode<T: Encodable>(_ value: T) throws -> Data {
        let state = PopJSONEncodingState(
            escapeSlashes: outputFormatting.contains(.escapeSlashes),
            dateStrategy: dateEncodingStrategy,
            dataStrategy: dataEncodingStrategy
        )
        try state.encodeRoot(value)
        return state.writer.finishData()
    }
}

// MARK: - Single-Pass Encoding State

private final class PopJSONEncodingState {
    struct Scope {
        let isObject: Bool
        var hasElements: Bool
    }

    let writer: DirectJSONWriter
    let dateStrategy: PopJSONEncoder.DateEncodingStrategy
    let dataStrategy: PopJSONEncoder.DataEncodingStrategy
    var scopes: [Scope] = []
    var codingPath: [any CodingKey] = []

    init(
        escapeSlashes: Bool,
        dateStrategy: PopJSONEncoder.DateEncodingStrategy,
        dataStrategy: PopJSONEncoder.DataEncodingStrategy
    ) {
        self.writer = DirectJSONWriter(initialCapacity: 4096, escapeSlashes: escapeSlashes)
        self.dateStrategy = dateStrategy
        self.dataStrategy = dataStrategy
        self.scopes.reserveCapacity(16)
    }

    @inline(__always)
    func openObject() -> Int {
        writer.writeByte(0x7B) // '{'
        let depth = scopes.count
        scopes.append(Scope(isObject: true, hasElements: false))
        return depth
    }

    @inline(__always)
    func openArray() -> Int {
        writer.writeByte(0x5B) // '['
        let depth = scopes.count
        scopes.append(Scope(isObject: false, hasElements: false))
        return depth
    }

    @inline(__always)
    func closeToCount(_ targetCount: Int) {
        while scopes.count > targetCount {
            let scope = scopes.removeLast()
            writer.writeByte(scope.isObject ? 0x7D : 0x5D)
        }
    }

    @inline(__always)
    func closeToDepth(_ depth: Int) {
        closeToCount(depth &+ 1)
    }

    @inline(__always)
    func prepareKeyedElement(depth: Int, key: String) {
        closeToDepth(depth)
        if scopes[depth].hasElements {
            writer.writeByte(0x2C) // ','
        } else {
            scopes[depth].hasElements = true
        }
        writer.writeString(key)
        writer.writeByte(0x3A) // ':'
    }

    @inline(__always)
    func prepareUnkeyedElement(depth: Int) {
        closeToDepth(depth)
        if scopes[depth].hasElements {
            writer.writeByte(0x2C) // ','
        } else {
            scopes[depth].hasElements = true
        }
    }

    func encodeRoot<T: Encodable>(_ value: T) throws {
        try encodeValue(value)
        closeToCount(0)
    }

    func encodeValue<T: Encodable>(_ value: T) throws {
        if T.self == String.self {
            writer.writeString(value as! String)
            return
        }
        if T.self == Int.self {
            writer.writeInt(value as! Int)
            return
        }
        if T.self == Double.self {
            try writeDoubleChecked(value as! Double)
            return
        }
        if T.self == Bool.self {
            writer.writeBool(value as! Bool)
            return
        }
        if T.self == Int64.self {
            writer.writeInt64(value as! Int64)
            return
        }
        if T.self == UInt64.self {
            writer.writeUInt64(value as! UInt64)
            return
        }
        if T.self == Float.self {
            try writeFloatChecked(value as! Float)
            return
        }
        if T.self == JSONValue.self {
            try writer.writeJSONValue(value as! JSONValue)
            return
        }
        if T.self == [String: JSONValue].self {
            let dict = value as! [String: JSONValue]
            writer.writeByte(0x7B)
            var first = true
            for (k, v) in dict {
                if !first { writer.writeByte(0x2C) }
                first = false
                writer.writeString(k)
                writer.writeByte(0x3A)
                try writer.writeJSONValue(v)
            }
            writer.writeByte(0x7D)
            return
        }
        if T.self == Data.self {
            let data = value as! Data
            switch dataStrategy {
            case .base64:
                writer.writeString(data.base64EncodedString())
                return
            case .deferredToData:
                break
            }
        }
        if T.self == URL.self {
            writer.writeString((value as! URL).absoluteString)
            return
        }
        if T.self == Date.self {
            let date = value as! Date
            switch dateStrategy {
            case .deferredToDate:
                try writeDoubleChecked(date.timeIntervalSinceReferenceDate)
            case .secondsSince1970:
                try writeDoubleChecked(date.timeIntervalSince1970)
            case .millisecondsSince1970:
                try writeDoubleChecked(date.timeIntervalSince1970 * 1000.0)
            case .iso8601:
                writer.writeString(date.ISO8601Format())
            }
            return
        }
        if T.self == Decimal.self {
            try writeDoubleChecked(NSDecimalNumber(decimal: value as! Decimal).doubleValue)
            return
        }
        if T.self == [Double].self {
            let arr = value as! [Double]
            writer.writeByte(0x5B)
            var first = true
            for v in arr {
                if !first { writer.writeByte(0x2C) }
                first = false
                try writeDoubleChecked(v)
            }
            writer.writeByte(0x5D)
            return
        }
        if T.self == [[Double]].self {
            let mat = value as! [[Double]]
            writer.writeByte(0x5B)
            var firstOuter = true
            for inner in mat {
                if !firstOuter { writer.writeByte(0x2C) }
                firstOuter = false
                writer.writeByte(0x5B)
                var firstInner = true
                for v in inner {
                    if !firstInner { writer.writeByte(0x2C) }
                    firstInner = false
                    try writeDoubleChecked(v)
                }
                writer.writeByte(0x5D)
            }
            writer.writeByte(0x5D)
            return
        }
        if T.self == [Int].self {
            let arr = value as! [Int]
            writer.writeByte(0x5B)
            var first = true
            for v in arr {
                if !first { writer.writeByte(0x2C) }
                first = false
                writer.writeInt(v)
            }
            writer.writeByte(0x5D)
            return
        }
        if T.self == [String].self {
            let arr = value as! [String]
            writer.writeByte(0x5B)
            var first = true
            for s in arr {
                if !first { writer.writeByte(0x2C) }
                first = false
                writer.writeString(s)
            }
            writer.writeByte(0x5D)
            return
        }
        try encodeGeneric(value)
    }

    @inline(__always)
    private func encodeGeneric<T: Encodable>(_ value: T) throws {
        let startScopeCount = scopes.count
        let startByteCount = writer.count
        let encoder = PopSinglePassEncoder(state: self)
        try value.encode(to: encoder)
        closeToCount(startScopeCount)
        if writer.count == startByteCount {
            // An encoder that wrote nothing yields an empty object (matches JSONEncoder).
            writer.writeByte(0x7B)
            writer.writeByte(0x7D)
        }
    }

    @inline(__always)
    func writeDoubleChecked(_ value: Double) throws {
        guard value.isFinite else {
            throw EncodingError.invalidValue(
                value,
                .init(codingPath: codingPath, debugDescription: "Unable to encode non-finite Double \(value)")
            )
        }
        try writer.writeDouble(value)
    }

    @inline(__always)
    func writeFloatChecked(_ value: Float) throws {
        guard value.isFinite else {
            throw EncodingError.invalidValue(
                value,
                .init(codingPath: codingPath, debugDescription: "Unable to encode non-finite Float \(value)")
            )
        }
        try writer.writeFloat(value)
    }
}

// MARK: - Encoder & Containers

private struct PopSinglePassEncoder: Encoder {
    let state: PopJSONEncodingState
    var codingPath: [any CodingKey] { state.codingPath }
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        let depth = state.openObject()
        return KeyedEncodingContainer(PopKeyedEncodingContainer<Key>(state: state, depth: depth))
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        let depth = state.openArray()
        return PopUnkeyedEncodingContainer(state: state, depth: depth)
    }

    func singleValueContainer() -> any SingleValueEncodingContainer {
        PopSingleValueEncodingContainer(state: state)
    }
}

private struct PopKeyedEncodingContainer<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let state: PopJSONEncodingState
    let depth: Int
    var codingPath: [any CodingKey] { state.codingPath }

    mutating func encodeNil(forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.writer.writeNull()
    }

    mutating func encode(_ value: Bool, forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.writer.writeBool(value)
    }

    mutating func encode(_ value: String, forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.writer.writeString(value)
    }

    mutating func encode(_ value: Double, forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        try state.writeDoubleChecked(value)
    }

    mutating func encode(_ value: Float, forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        try state.writeFloatChecked(value)
    }

    mutating func encode(_ value: Int, forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.writer.writeInt(value)
    }

    mutating func encode(_ value: Int8, forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.writer.writeInt64(Int64(value))
    }

    mutating func encode(_ value: Int16, forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.writer.writeInt64(Int64(value))
    }

    mutating func encode(_ value: Int32, forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.writer.writeInt64(Int64(value))
    }

    mutating func encode(_ value: Int64, forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.writer.writeInt64(value)
    }

    mutating func encode(_ value: UInt, forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.writer.writeUInt64(UInt64(value))
    }

    mutating func encode(_ value: UInt8, forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.writer.writeUInt64(UInt64(value))
    }

    mutating func encode(_ value: UInt16, forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.writer.writeUInt64(UInt64(value))
    }

    mutating func encode(_ value: UInt32, forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.writer.writeUInt64(UInt64(value))
    }

    mutating func encode(_ value: UInt64, forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.writer.writeUInt64(value)
    }

    mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        try state.encodeValue(value)
    }

    mutating func encodeIfPresent(_ value: Bool?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func encodeIfPresent(_ value: String?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func encodeIfPresent(_ value: Double?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func encodeIfPresent(_ value: Float?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func encodeIfPresent(_ value: Int?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func encodeIfPresent(_ value: Int8?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func encodeIfPresent(_ value: Int16?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func encodeIfPresent(_ value: Int32?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func encodeIfPresent(_ value: Int64?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func encodeIfPresent(_ value: UInt?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func encodeIfPresent(_ value: UInt8?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func encodeIfPresent(_ value: UInt16?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func encodeIfPresent(_ value: UInt32?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func encodeIfPresent(_ value: UInt64?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func encodeIfPresent<T: Encodable>(_ value: T?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy keyType: NestedKey.Type,
        forKey key: Key
    ) -> KeyedEncodingContainer<NestedKey> {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        let nestedDepth = state.openObject()
        return KeyedEncodingContainer(PopKeyedEncodingContainer<NestedKey>(state: state, depth: nestedDepth))
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        let nestedDepth = state.openArray()
        return PopUnkeyedEncodingContainer(state: state, depth: nestedDepth)
    }

    mutating func superEncoder() -> any Encoder {
        state.prepareKeyedElement(depth: depth, key: "super")
        return PopSinglePassEncoder(state: state)
    }

    mutating func superEncoder(forKey key: Key) -> any Encoder {
        state.prepareKeyedElement(depth: depth, key: key.stringValue)
        return PopSinglePassEncoder(state: state)
    }
}

private struct PopUnkeyedEncodingContainer: UnkeyedEncodingContainer {
    let state: PopJSONEncodingState
    let depth: Int
    var count: Int = 0
    var codingPath: [any CodingKey] { state.codingPath }

    mutating func encodeNil() throws {
        state.prepareUnkeyedElement(depth: depth)
        state.writer.writeNull()
        count &+= 1
    }

    mutating func encode(_ value: Bool) throws {
        state.prepareUnkeyedElement(depth: depth)
        state.writer.writeBool(value)
        count &+= 1
    }

    mutating func encode(_ value: String) throws {
        state.prepareUnkeyedElement(depth: depth)
        state.writer.writeString(value)
        count &+= 1
    }

    mutating func encode(_ value: Double) throws {
        state.prepareUnkeyedElement(depth: depth)
        try state.writeDoubleChecked(value)
        count &+= 1
    }

    mutating func encode(_ value: Float) throws {
        state.prepareUnkeyedElement(depth: depth)
        try state.writeFloatChecked(value)
        count &+= 1
    }

    mutating func encode(_ value: Int) throws {
        state.prepareUnkeyedElement(depth: depth)
        state.writer.writeInt(value)
        count &+= 1
    }

    mutating func encode(_ value: Int8) throws {
        state.prepareUnkeyedElement(depth: depth)
        state.writer.writeInt64(Int64(value))
        count &+= 1
    }

    mutating func encode(_ value: Int16) throws {
        state.prepareUnkeyedElement(depth: depth)
        state.writer.writeInt64(Int64(value))
        count &+= 1
    }

    mutating func encode(_ value: Int32) throws {
        state.prepareUnkeyedElement(depth: depth)
        state.writer.writeInt64(Int64(value))
        count &+= 1
    }

    mutating func encode(_ value: Int64) throws {
        state.prepareUnkeyedElement(depth: depth)
        state.writer.writeInt64(value)
        count &+= 1
    }

    mutating func encode(_ value: UInt) throws {
        state.prepareUnkeyedElement(depth: depth)
        state.writer.writeUInt64(UInt64(value))
        count &+= 1
    }

    mutating func encode(_ value: UInt8) throws {
        state.prepareUnkeyedElement(depth: depth)
        state.writer.writeUInt64(UInt64(value))
        count &+= 1
    }

    mutating func encode(_ value: UInt16) throws {
        state.prepareUnkeyedElement(depth: depth)
        state.writer.writeUInt64(UInt64(value))
        count &+= 1
    }

    mutating func encode(_ value: UInt32) throws {
        state.prepareUnkeyedElement(depth: depth)
        state.writer.writeUInt64(UInt64(value))
        count &+= 1
    }

    mutating func encode(_ value: UInt64) throws {
        state.prepareUnkeyedElement(depth: depth)
        state.writer.writeUInt64(value)
        count &+= 1
    }

    mutating func encode<T: Encodable>(_ value: T) throws {
        state.prepareUnkeyedElement(depth: depth)
        try state.encodeValue(value)
        count &+= 1
    }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy keyType: NestedKey.Type
    ) -> KeyedEncodingContainer<NestedKey> {
        state.prepareUnkeyedElement(depth: depth)
        count &+= 1
        let nestedDepth = state.openObject()
        return KeyedEncodingContainer(PopKeyedEncodingContainer<NestedKey>(state: state, depth: nestedDepth))
    }

    mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer {
        state.prepareUnkeyedElement(depth: depth)
        count &+= 1
        let nestedDepth = state.openArray()
        return PopUnkeyedEncodingContainer(state: state, depth: nestedDepth)
    }

    mutating func superEncoder() -> any Encoder {
        state.prepareUnkeyedElement(depth: depth)
        count &+= 1
        return PopSinglePassEncoder(state: state)
    }
}

private struct PopSingleValueEncodingContainer: SingleValueEncodingContainer {
    let state: PopJSONEncodingState
    var codingPath: [any CodingKey] { state.codingPath }

    mutating func encodeNil() throws { state.writer.writeNull() }
    mutating func encode(_ value: Bool) throws { state.writer.writeBool(value) }
    mutating func encode(_ value: String) throws { state.writer.writeString(value) }
    mutating func encode(_ value: Double) throws { try state.writeDoubleChecked(value) }
    mutating func encode(_ value: Float) throws { try state.writeFloatChecked(value) }
    mutating func encode(_ value: Int) throws { state.writer.writeInt(value) }
    mutating func encode(_ value: Int8) throws { state.writer.writeInt64(Int64(value)) }
    mutating func encode(_ value: Int16) throws { state.writer.writeInt64(Int64(value)) }
    mutating func encode(_ value: Int32) throws { state.writer.writeInt64(Int64(value)) }
    mutating func encode(_ value: Int64) throws { state.writer.writeInt64(value) }
    mutating func encode(_ value: UInt) throws { state.writer.writeUInt64(UInt64(value)) }
    mutating func encode(_ value: UInt8) throws { state.writer.writeUInt64(UInt64(value)) }
    mutating func encode(_ value: UInt16) throws { state.writer.writeUInt64(UInt64(value)) }
    mutating func encode(_ value: UInt32) throws { state.writer.writeUInt64(UInt64(value)) }
    mutating func encode(_ value: UInt64) throws { state.writer.writeUInt64(value) }
    mutating func encode<T: Encodable>(_ value: T) throws { try state.encodeValue(value) }
}
