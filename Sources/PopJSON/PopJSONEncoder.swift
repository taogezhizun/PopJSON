import Foundation

/// High-performance, pure-Swift `Codable` JSON encoder that streams UTF-8 bytes
/// directly into a single contiguous raw buffer with zero intermediate DOM.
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
        var state = PopJSONEncodingState(
            escapeSlashes: outputFormatting.contains(.escapeSlashes),
            dateStrategy: dateEncodingStrategy,
            dataStrategy: dataEncodingStrategy
        )
        defer { state.raw.deallocate() }
        return try withUnsafeMutablePointer(to: &state) { statePtr in
            try PopJSONEncodingState.encodeRoot(value, state: statePtr)
            return statePtr.pointee.raw.finishData()
        }
    }
}

// MARK: - Stack-Hosted Single-Pass Encoding State (Zero Class Alloc / Zero Exclusivity)

private struct PopJSONEncodingState {
    var raw: RawJSONBuffer
    let dateStrategy: PopJSONEncoder.DateEncodingStrategy
    let dataStrategy: PopJSONEncoder.DataEncodingStrategy

    // Zero-allocation LIFO scope stack for nesting depth <= 64.
    var scopeDepth: Int = 0
    var scopeIsObject: UInt64 = 0
    var scopeHasElements: UInt64 = 0
    var overflowScopes: [(isObject: Bool, hasElements: Bool)] = []

    init(
        escapeSlashes: Bool,
        dateStrategy: PopJSONEncoder.DateEncodingStrategy,
        dataStrategy: PopJSONEncoder.DataEncodingStrategy
    ) {
        self.raw = RawJSONBuffer(initialCapacity: 512, escapeSlashes: escapeSlashes)
        self.dateStrategy = dateStrategy
        self.dataStrategy = dataStrategy
    }

    // MARK: - Scope Management

    @inline(__always)
    mutating func openObject() -> Int {
        raw.writeByte(0x7B) // '{'
        let d = scopeDepth
        if d < 64 {
            let bit = UInt64(1) &<< d
            scopeIsObject |= bit
            scopeHasElements &= ~bit
        } else {
            overflowScopes.append((true, false))
        }
        scopeDepth = d &+ 1
        return d
    }

    @inline(__always)
    mutating func openArray() -> Int {
        raw.writeByte(0x5B) // '['
        let d = scopeDepth
        if d < 64 {
            let bit = UInt64(1) &<< d
            scopeIsObject &= ~bit
            scopeHasElements &= ~bit
        } else {
            overflowScopes.append((false, false))
        }
        scopeDepth = d &+ 1
        return d
    }

    @inline(__always)
    mutating func closeToCount(_ targetCount: Int) {
        while scopeDepth > targetCount {
            scopeDepth &-= 1
            let isObj: Bool
            if scopeDepth < 64 {
                isObj = (scopeIsObject & (UInt64(1) &<< scopeDepth)) != 0
            } else {
                isObj = overflowScopes.removeLast().isObject
            }
            raw.writeByte(isObj ? 0x7D : 0x5D)
        }
    }

    @inline(__always)
    private mutating func markElementWritten(at depth: Int) -> Bool {
        let targetCount = depth &+ 1
        if scopeDepth > targetCount {
            closeToCount(targetCount)
        }
        if depth < 64 {
            let bit = UInt64(1) &<< depth
            let hadElement = (scopeHasElements & bit) != 0
            scopeHasElements |= bit
            return hadElement
        }
        let idx = depth &- 64
        let hadElement = overflowScopes[idx].hasElements
        overflowScopes[idx].hasElements = true
        return hadElement
    }

    @inline(__always)
    mutating func prepareKeyedElement(depth: Int, key: String) {
        let needComma = markElementWritten(at: depth)
        raw.writeKeyElement(key, leadingComma: needComma)
    }

    @inline(__always)
    mutating func prepareUnkeyedElement(depth: Int) {
        if markElementWritten(at: depth) {
            raw.writeByte(0x2C) // ','
        }
    }

    // MARK: - Checked Float / Decimal / JSONValue Writes

    @inline(__always)
    mutating func writeDoubleChecked(_ value: Double) throws {
        guard value.isFinite else {
            throw EncodingError.invalidValue(
                value,
                .init(codingPath: [], debugDescription: "Unable to encode non-finite Double \(value)")
            )
        }
        raw.writeFiniteDouble(value)
    }

    @inline(__always)
    mutating func writeFloatChecked(_ value: Float) throws {
        guard value.isFinite else {
            throw EncodingError.invalidValue(
                value,
                .init(codingPath: [], debugDescription: "Unable to encode non-finite Float \(value)")
            )
        }
        raw.writeFiniteFloat(value)
    }

    @inline(__always)
    mutating func writeDecimalChecked(_ value: Decimal) throws {
        guard !value.isNaN else {
            throw EncodingError.invalidValue(
                value,
                .init(codingPath: [], debugDescription: "Unable to encode NaN Decimal")
            )
        }
        var text = value.description
        text.withUTF8 { utf8 in
            if let base = utf8.baseAddress {
                raw.writeRawBytes(base, count: utf8.count)
            }
        }
    }

    mutating func writeJSONValue(_ value: JSONValue) throws {
        switch value {
        case .null:
            raw.writeNull()
        case .bool(let b):
            raw.writeBool(b)
        case .number(let n):
            try writeDoubleChecked(n)
        case .string(let s):
            raw.writeString(s)
        case .array(let arr):
            raw.writeByte(0x5B)
            var first = true
            for elem in arr {
                if !first { raw.writeByte(0x2C) }
                first = false
                try writeJSONValue(elem)
            }
            raw.writeByte(0x5D)
        case .object(let dict):
            raw.writeByte(0x7B)
            var first = true
            for (k, v) in dict {
                raw.writeKeyElement(k, leadingComma: !first)
                first = false
                try writeJSONValue(v)
            }
            raw.writeByte(0x7D)
        }
    }

    // MARK: - Value Dispatch

    static func encodeRoot<T: Encodable>(
        _ value: T,
        state: UnsafeMutablePointer<PopJSONEncodingState>
    ) throws {
        try encodeValue(value, state: state)
        state.pointee.closeToCount(0)
    }

    @inline(__always)
    static func encodeValue<T: Encodable>(
        _ value: T,
        state: UnsafeMutablePointer<PopJSONEncodingState>
    ) throws {
        if T.self == String.self {
            state.pointee.raw.writeString(value as! String)
            return
        }
        if T.self == Int.self {
            state.pointee.raw.writeInt(value as! Int)
            return
        }
        if T.self == Double.self {
            try state.pointee.writeDoubleChecked(value as! Double)
            return
        }
        if T.self == Bool.self {
            state.pointee.raw.writeBool(value as! Bool)
            return
        }
        if T.self == Int64.self {
            state.pointee.raw.writeInt64(value as! Int64)
            return
        }
        if T.self == UInt64.self {
            state.pointee.raw.writeUInt64(value as! UInt64)
            return
        }
        if T.self == Float.self {
            try state.pointee.writeFloatChecked(value as! Float)
            return
        }
        if T.self == JSONValue.self {
            try state.pointee.writeJSONValue(value as! JSONValue)
            return
        }
        if T.self == [String: JSONValue].self {
            let dict = value as! [String: JSONValue]
            state.pointee.raw.writeByte(0x7B)
            var first = true
            for (k, v) in dict {
                state.pointee.raw.writeKeyElement(k, leadingComma: !first)
                first = false
                try state.pointee.writeJSONValue(v)
            }
            state.pointee.raw.writeByte(0x7D)
            return
        }
        if T.self == Data.self {
            let data = value as! Data
            switch state.pointee.dataStrategy {
            case .base64:
                state.pointee.raw.writeString(data.base64EncodedString())
                return
            case .deferredToData:
                break
            }
        }
        if T.self == URL.self {
            state.pointee.raw.writeString((value as! URL).absoluteString)
            return
        }
        if T.self == Date.self {
            let date = value as! Date
            switch state.pointee.dateStrategy {
            case .deferredToDate:
                try state.pointee.writeDoubleChecked(date.timeIntervalSinceReferenceDate)
            case .secondsSince1970:
                try state.pointee.writeDoubleChecked(date.timeIntervalSince1970)
            case .millisecondsSince1970:
                try state.pointee.writeDoubleChecked(date.timeIntervalSince1970 * 1000.0)
            case .iso8601:
                state.pointee.raw.writeString(date.ISO8601Format())
            }
            return
        }
        if T.self == Decimal.self {
            try state.pointee.writeDecimalChecked(value as! Decimal)
            return
        }
        if T.self == [Double].self {
            let arr = value as! [Double]
            state.pointee.raw.writeByte(0x5B)
            var first = true
            for v in arr {
                if !first { state.pointee.raw.writeByte(0x2C) }
                first = false
                try state.pointee.writeDoubleChecked(v)
            }
            state.pointee.raw.writeByte(0x5D)
            return
        }
        if T.self == [[Double]].self {
            let mat = value as! [[Double]]
            state.pointee.raw.writeByte(0x5B)
            var firstOuter = true
            for inner in mat {
                if !firstOuter { state.pointee.raw.writeByte(0x2C) }
                firstOuter = false
                state.pointee.raw.writeByte(0x5B)
                var firstInner = true
                for v in inner {
                    if !firstInner { state.pointee.raw.writeByte(0x2C) }
                    firstInner = false
                    try state.pointee.writeDoubleChecked(v)
                }
                state.pointee.raw.writeByte(0x5D)
            }
            state.pointee.raw.writeByte(0x5D)
            return
        }
        if T.self == [Int].self {
            let arr = value as! [Int]
            state.pointee.raw.writeByte(0x5B)
            var first = true
            for v in arr {
                if !first { state.pointee.raw.writeByte(0x2C) }
                first = false
                state.pointee.raw.writeInt(v)
            }
            state.pointee.raw.writeByte(0x5D)
            return
        }
        if T.self == [String].self {
            let arr = value as! [String]
            state.pointee.raw.writeByte(0x5B)
            var first = true
            for s in arr {
                if !first { state.pointee.raw.writeByte(0x2C) }
                first = false
                state.pointee.raw.writeString(s)
            }
            state.pointee.raw.writeByte(0x5D)
            return
        }
        try encodeGeneric(value, state: state)
    }

    @inline(__always)
    private static func encodeGeneric<T: Encodable>(
        _ value: T,
        state: UnsafeMutablePointer<PopJSONEncodingState>
    ) throws {
        let startScopeDepth = state.pointee.scopeDepth
        let startByteCount = state.pointee.raw.count
        let encoder = PopSinglePassEncoder(state: state)
        try value.encode(to: encoder)
        state.pointee.closeToCount(startScopeDepth)
        if state.pointee.raw.count == startByteCount {
            state.pointee.raw.writeRawASCII("{}")
        }
    }
}

// MARK: - Encoder & Pointer-Backed Containers

private struct PopSinglePassEncoder: Encoder {
    let state: UnsafeMutablePointer<PopJSONEncodingState>
    var codingPath: [any CodingKey] { [] }
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        let depth = state.pointee.openObject()
        return KeyedEncodingContainer(PopKeyedEncodingContainer<Key>(state: state, depth: depth))
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        let depth = state.pointee.openArray()
        return PopUnkeyedEncodingContainer(state: state, depth: depth)
    }

    func singleValueContainer() -> any SingleValueEncodingContainer {
        PopSingleValueEncodingContainer(state: state)
    }
}

private struct PopKeyedEncodingContainer<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let state: UnsafeMutablePointer<PopJSONEncodingState>
    let depth: Int
    var codingPath: [any CodingKey] { [] }

    mutating func encodeNil(forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.pointee.raw.writeNull()
    }

    mutating func encode(_ value: Bool, forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.pointee.raw.writeBool(value)
    }

    mutating func encode(_ value: String, forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.pointee.raw.writeString(value)
    }

    mutating func encode(_ value: Double, forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        try state.pointee.writeDoubleChecked(value)
    }

    mutating func encode(_ value: Float, forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        try state.pointee.writeFloatChecked(value)
    }

    mutating func encode(_ value: Int, forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.pointee.raw.writeInt(value)
    }

    mutating func encode(_ value: Int8, forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.pointee.raw.writeInt64(Int64(value))
    }

    mutating func encode(_ value: Int16, forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.pointee.raw.writeInt64(Int64(value))
    }

    mutating func encode(_ value: Int32, forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.pointee.raw.writeInt64(Int64(value))
    }

    mutating func encode(_ value: Int64, forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.pointee.raw.writeInt64(value)
    }

    mutating func encode(_ value: UInt, forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.pointee.raw.writeUInt64(UInt64(value))
    }

    mutating func encode(_ value: UInt8, forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.pointee.raw.writeUInt64(UInt64(value))
    }

    mutating func encode(_ value: UInt16, forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.pointee.raw.writeUInt64(UInt64(value))
    }

    mutating func encode(_ value: UInt32, forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.pointee.raw.writeUInt64(UInt64(value))
    }

    mutating func encode(_ value: UInt64, forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        state.pointee.raw.writeUInt64(value)
    }

    mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        try PopJSONEncodingState.encodeValue(value, state: state)
    }

    mutating func encodeIfPresent(_ value: Bool?, forKey key: Key) throws { if let value { try encode(value, forKey: key) } }
    mutating func encodeIfPresent(_ value: String?, forKey key: Key) throws { if let value { try encode(value, forKey: key) } }
    mutating func encodeIfPresent(_ value: Double?, forKey key: Key) throws { if let value { try encode(value, forKey: key) } }
    mutating func encodeIfPresent(_ value: Float?, forKey key: Key) throws { if let value { try encode(value, forKey: key) } }
    mutating func encodeIfPresent(_ value: Int?, forKey key: Key) throws { if let value { try encode(value, forKey: key) } }
    mutating func encodeIfPresent(_ value: Int8?, forKey key: Key) throws { if let value { try encode(value, forKey: key) } }
    mutating func encodeIfPresent(_ value: Int16?, forKey key: Key) throws { if let value { try encode(value, forKey: key) } }
    mutating func encodeIfPresent(_ value: Int32?, forKey key: Key) throws { if let value { try encode(value, forKey: key) } }
    mutating func encodeIfPresent(_ value: Int64?, forKey key: Key) throws { if let value { try encode(value, forKey: key) } }
    mutating func encodeIfPresent(_ value: UInt?, forKey key: Key) throws { if let value { try encode(value, forKey: key) } }
    mutating func encodeIfPresent(_ value: UInt8?, forKey key: Key) throws { if let value { try encode(value, forKey: key) } }
    mutating func encodeIfPresent(_ value: UInt16?, forKey key: Key) throws { if let value { try encode(value, forKey: key) } }
    mutating func encodeIfPresent(_ value: UInt32?, forKey key: Key) throws { if let value { try encode(value, forKey: key) } }
    mutating func encodeIfPresent(_ value: UInt64?, forKey key: Key) throws { if let value { try encode(value, forKey: key) } }
    mutating func encodeIfPresent<T: Encodable>(_ value: T?, forKey key: Key) throws { if let value { try encode(value, forKey: key) } }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy keyType: NestedKey.Type,
        forKey key: Key
    ) -> KeyedEncodingContainer<NestedKey> {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        let nestedDepth = state.pointee.openObject()
        return KeyedEncodingContainer(PopKeyedEncodingContainer<NestedKey>(state: state, depth: nestedDepth))
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        let nestedDepth = state.pointee.openArray()
        return PopUnkeyedEncodingContainer(state: state, depth: nestedDepth)
    }

    mutating func superEncoder() -> any Encoder {
        state.pointee.prepareKeyedElement(depth: depth, key: "super")
        return PopSinglePassEncoder(state: state)
    }

    mutating func superEncoder(forKey key: Key) -> any Encoder {
        state.pointee.prepareKeyedElement(depth: depth, key: key.stringValue)
        return PopSinglePassEncoder(state: state)
    }
}

private struct PopUnkeyedEncodingContainer: UnkeyedEncodingContainer {
    let state: UnsafeMutablePointer<PopJSONEncodingState>
    let depth: Int
    var count: Int = 0
    var codingPath: [any CodingKey] { [] }

    mutating func encodeNil() throws { state.pointee.prepareUnkeyedElement(depth: depth); state.pointee.raw.writeNull(); count &+= 1 }
    mutating func encode(_ value: Bool) throws { state.pointee.prepareUnkeyedElement(depth: depth); state.pointee.raw.writeBool(value); count &+= 1 }
    mutating func encode(_ value: String) throws { state.pointee.prepareUnkeyedElement(depth: depth); state.pointee.raw.writeString(value); count &+= 1 }
    mutating func encode(_ value: Double) throws { state.pointee.prepareUnkeyedElement(depth: depth); try state.pointee.writeDoubleChecked(value); count &+= 1 }
    mutating func encode(_ value: Float) throws { state.pointee.prepareUnkeyedElement(depth: depth); try state.pointee.writeFloatChecked(value); count &+= 1 }
    mutating func encode(_ value: Int) throws { state.pointee.prepareUnkeyedElement(depth: depth); state.pointee.raw.writeInt(value); count &+= 1 }
    mutating func encode(_ value: Int8) throws { state.pointee.prepareUnkeyedElement(depth: depth); state.pointee.raw.writeInt64(Int64(value)); count &+= 1 }
    mutating func encode(_ value: Int16) throws { state.pointee.prepareUnkeyedElement(depth: depth); state.pointee.raw.writeInt64(Int64(value)); count &+= 1 }
    mutating func encode(_ value: Int32) throws { state.pointee.prepareUnkeyedElement(depth: depth); state.pointee.raw.writeInt64(Int64(value)); count &+= 1 }
    mutating func encode(_ value: Int64) throws { state.pointee.prepareUnkeyedElement(depth: depth); state.pointee.raw.writeInt64(value); count &+= 1 }
    mutating func encode(_ value: UInt) throws { state.pointee.prepareUnkeyedElement(depth: depth); state.pointee.raw.writeUInt64(UInt64(value)); count &+= 1 }
    mutating func encode(_ value: UInt8) throws { state.pointee.prepareUnkeyedElement(depth: depth); state.pointee.raw.writeUInt64(UInt64(value)); count &+= 1 }
    mutating func encode(_ value: UInt16) throws { state.pointee.prepareUnkeyedElement(depth: depth); state.pointee.raw.writeUInt64(UInt64(value)); count &+= 1 }
    mutating func encode(_ value: UInt32) throws { state.pointee.prepareUnkeyedElement(depth: depth); state.pointee.raw.writeUInt64(UInt64(value)); count &+= 1 }
    mutating func encode(_ value: UInt64) throws { state.pointee.prepareUnkeyedElement(depth: depth); state.pointee.raw.writeUInt64(value); count &+= 1 }
    mutating func encode<T: Encodable>(_ value: T) throws { state.pointee.prepareUnkeyedElement(depth: depth); try PopJSONEncodingState.encodeValue(value, state: state); count &+= 1 }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy keyType: NestedKey.Type
    ) -> KeyedEncodingContainer<NestedKey> {
        state.pointee.prepareUnkeyedElement(depth: depth)
        count &+= 1
        let nestedDepth = state.pointee.openObject()
        return KeyedEncodingContainer(PopKeyedEncodingContainer<NestedKey>(state: state, depth: nestedDepth))
    }

    mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer {
        state.pointee.prepareUnkeyedElement(depth: depth)
        count &+= 1
        let nestedDepth = state.pointee.openArray()
        return PopUnkeyedEncodingContainer(state: state, depth: nestedDepth)
    }

    mutating func superEncoder() -> any Encoder {
        state.pointee.prepareUnkeyedElement(depth: depth)
        count &+= 1
        return PopSinglePassEncoder(state: state)
    }
}

private struct PopSingleValueEncodingContainer: SingleValueEncodingContainer {
    let state: UnsafeMutablePointer<PopJSONEncodingState>
    var codingPath: [any CodingKey] { [] }

    mutating func encodeNil() throws { state.pointee.raw.writeNull() }
    mutating func encode(_ value: Bool) throws { state.pointee.raw.writeBool(value) }
    mutating func encode(_ value: String) throws { state.pointee.raw.writeString(value) }
    mutating func encode(_ value: Double) throws { try state.pointee.writeDoubleChecked(value) }
    mutating func encode(_ value: Float) throws { try state.pointee.writeFloatChecked(value) }
    mutating func encode(_ value: Int) throws { state.pointee.raw.writeInt(value) }
    mutating func encode(_ value: Int8) throws { state.pointee.raw.writeInt64(Int64(value)) }
    mutating func encode(_ value: Int16) throws { state.pointee.raw.writeInt64(Int64(value)) }
    mutating func encode(_ value: Int32) throws { state.pointee.raw.writeInt64(Int64(value)) }
    mutating func encode(_ value: Int64) throws { state.pointee.raw.writeInt64(value) }
    mutating func encode(_ value: UInt) throws { state.pointee.raw.writeUInt64(UInt64(value)) }
    mutating func encode(_ value: UInt8) throws { state.pointee.raw.writeUInt64(UInt64(value)) }
    mutating func encode(_ value: UInt16) throws { state.pointee.raw.writeUInt64(UInt64(value)) }
    mutating func encode(_ value: UInt32) throws { state.pointee.raw.writeUInt64(UInt64(value)) }
    mutating func encode(_ value: UInt64) throws { state.pointee.raw.writeUInt64(value) }
    mutating func encode<T: Encodable>(_ value: T) throws { try PopJSONEncodingState.encodeValue(value, state: state) }
}
