#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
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
        try withUnsafeTemporaryAllocation(of: PopJSONEncodingState.ScopeMeta.self, capacity: 64) { metaBuf in
            var state = PopJSONEncodingState(
                escapeSlashes: outputFormatting.contains(.escapeSlashes),
                dateStrategy: dateEncodingStrategy,
                dataStrategy: dataEncodingStrategy,
                scopeMeta: metaBuf.baseAddress!
            )
            defer { state.deallocate() }
            return try withUnsafeMutablePointer(to: &state) { statePtr in
                try PopJSONEncodingState.encodeRoot(value, state: statePtr)
                return statePtr.pointee.raw.finishData()
            }
        }
    }
}

// MARK: - Stack-Hosted Single-Pass Encoding State (Zero Class Alloc / Zero ARC / Zero Exclusivity)

private struct PopJSONEncodingState {
    static let flagAwaitingValue: UInt8 = 1 << 0
    static let flagStructuralError: UInt8 = 1 << 1
    static let flagHasReopened: UInt8 = 1 << 2
    static let flagSlowScopeMask: UInt8 = flagAwaitingValue | flagStructuralError

    struct ScopeMeta {
        var generation: UInt32
        var startOffset: Int
        var elementCount: Int
    }

    struct OverflowScope {
        var isObject: Bool
        var hasElements: Bool
        var isReopened: Bool
        var generation: UInt32
        var startOffset: Int
        var elementCount: Int
    }

    struct Checkpoint {
        let rawCount: Int
        let scopeDepth: Int
        let scopeIsObject: UInt64
        let scopeHasElements: UInt64
        let scopeReopened: UInt64
        let overflowCount: Int
        let overflowReopenedCount: Int
        let activeOverflowHadElements: Bool
        let activeElementCount: Int
        let flags: UInt8
    }

    var raw: RawJSONBuffer
    let dateStrategy: PopJSONEncoder.DateEncodingStrategy
    let dataStrategy: PopJSONEncoder.DataEncodingStrategy

    // Zero-allocation LIFO scope stack for nesting depth <= 64 (100% trivial, zero ARC).
    var scopeDepth: Int = 0
    var scopeIsObject: UInt64 = 0
    var scopeHasElements: UInt64 = 0
    var scopeReopened: UInt64 = 0
    let scopeMeta: UnsafeMutablePointer<ScopeMeta>
    var overflowScopes: UnsafeMutablePointer<OverflowScope>? = nil
    var overflowCount: Int = 0
    var overflowCap: Int = 0
    var overflowReopenedCount: Int = 0
    var nextGeneration: UInt32 = 1
    var flags: UInt8 = 0
    var structuralErrorMessage: StaticString? = nil

    init(
        escapeSlashes: Bool,
        dateStrategy: PopJSONEncoder.DateEncodingStrategy,
        dataStrategy: PopJSONEncoder.DataEncodingStrategy,
        scopeMeta: UnsafeMutablePointer<ScopeMeta>
    ) {
        self.raw = RawJSONBuffer(initialCapacity: 512, escapeSlashes: escapeSlashes)
        self.dateStrategy = dateStrategy
        self.dataStrategy = dataStrategy
        self.scopeMeta = scopeMeta
    }

    mutating func deallocate() {
        raw.deallocate()
        if let ov = overflowScopes {
            free(ov)
            overflowScopes = nil
            overflowCount = 0
            overflowCap = 0
            overflowReopenedCount = 0
        }
    }

    @inline(__always)
    var hasStructuralError: Bool { (flags & Self.flagStructuralError) != 0 }

    @inline(__always)
    var awaitingValue: Bool {
        get { (flags & Self.flagAwaitingValue) != 0 }
        set {
            if newValue { flags |= Self.flagAwaitingValue }
            else { flags &= ~Self.flagAwaitingValue }
        }
    }

    @inline(never)
    private mutating func appendOverflowScope(_ scope: OverflowScope) {
        if overflowCount == overflowCap {
            let newCap = max(16, overflowCap &* 2)
            let bytes = newCap &* MemoryLayout<OverflowScope>.stride
            let ptr: UnsafeMutableRawPointer?
            if let existing = overflowScopes {
                ptr = realloc(existing, bytes)
            } else {
                ptr = malloc(bytes)
            }
            guard let ptr else { fatalError("PopJSONEncodingState overflow allocation failed") }
            overflowScopes = ptr.assumingMemoryBound(to: OverflowScope.self)
            overflowCap = newCap
        }
        overflowScopes![overflowCount] = scope
        overflowCount &+= 1
    }

    // MARK: - Scope Management & Transactional Rollback

    @inline(__always)
    private func isObject(at depth: Int) -> Bool {
        if depth < 64 {
            return (scopeIsObject & (UInt64(1) &<< depth)) != 0
        }
        return overflowScopes![depth &- 64].isObject
    }

    @inline(__always)
    private func generation(at depth: Int) -> UInt32 {
        if depth < 64 {
            return scopeMeta[depth].generation
        }
        return overflowScopes![depth &- 64].generation
    }

    @inline(__always)
    private func startOffset(at depth: Int) -> Int {
        if depth < 64 {
            return scopeMeta[depth].startOffset
        }
        return overflowScopes![depth &- 64].startOffset
    }

    @inline(__always)
    private func isReopened(at depth: Int) -> Bool {
        if depth < 64 {
            return (scopeReopened & (UInt64(1) &<< depth)) != 0
        }
        return overflowScopes![depth &- 64].isReopened
    }

    @inline(__always)
    func elementCount(at depth: Int, generation: UInt32) -> Int {
        guard isActiveScope(depth: depth, generation: generation) else {
            return 0
        }
        if depth < 64 {
            return scopeMeta[depth].elementCount
        }
        return overflowScopes![depth &- 64].elementCount
    }

    @inline(__always)
    mutating func incrementElementCount(at depth: Int) {
        if depth < 64 {
            scopeMeta[depth].elementCount &+= 1
        } else {
            overflowScopes![depth &- 64].elementCount &+= 1
        }
    }

    @inline(__always)
    func isActiveScope(depth: Int, generation: UInt32) -> Bool {
        guard depth >= 0 && depth < scopeDepth && !hasStructuralError else {
            return false
        }
        if depth < 64 {
            return scopeMeta[depth].generation == generation
        }
        return overflowScopes![depth &- 64].generation == generation
    }

    @inline(never)
    func buildStructuralError() -> EncodingError {
        let msg = structuralErrorMessage ?? "Invalid JSON container structure"
        return EncodingError.invalidValue("", .init(codingPath: [], debugDescription: "\(msg)"))
    }

    @inline(never)
    @discardableResult
    mutating func recordStructuralError(_ message: StaticString) -> EncodingError {
        if !hasStructuralError {
            flags |= Self.flagStructuralError
            structuralErrorMessage = message
        }
        return buildStructuralError()
    }

    @inline(never)
    private mutating func failInactiveScope() -> EncodingError {
        recordStructuralError("Cannot encode into a closed, superseded, or conflicting container")
    }

    @inline(__always)
    mutating func openObject() -> (depth: Int, generation: UInt32) {
        let start = raw.count
        raw.writeByte(0x7B) // '{'
        let d = scopeDepth
        let gen = nextGeneration
        nextGeneration = gen == UInt32.max ? 1 : (gen &+ 1)
        if d < 64 {
            let bit = UInt64(1) &<< d
            scopeIsObject |= bit
            scopeHasElements &= ~bit
            scopeReopened &= ~bit
            scopeMeta[d] = ScopeMeta(generation: gen, startOffset: start, elementCount: 0)
        } else {
            appendOverflowScope(OverflowScope(isObject: true, hasElements: false, isReopened: false, generation: gen, startOffset: start, elementCount: 0))
        }
        scopeDepth = d &+ 1
        return (d, gen)
    }

    @inline(__always)
    mutating func openArray() -> (depth: Int, generation: UInt32) {
        let start = raw.count
        raw.writeByte(0x5B) // '['
        let d = scopeDepth
        let gen = nextGeneration
        nextGeneration = gen == UInt32.max ? 1 : (gen &+ 1)
        if d < 64 {
            let bit = UInt64(1) &<< d
            scopeIsObject &= ~bit
            scopeHasElements &= ~bit
            scopeReopened &= ~bit
            scopeMeta[d] = ScopeMeta(generation: gen, startOffset: start, elementCount: 0)
        } else {
            appendOverflowScope(OverflowScope(isObject: false, hasElements: false, isReopened: false, generation: gen, startOffset: start, elementCount: 0))
        }
        scopeDepth = d &+ 1
        return (d, gen)
    }

    @inline(__always)
    mutating func acquireObject(slotDepth: Int, slotByteOffset: Int) -> (depth: Int, generation: UInt32) {
        if (flags & Self.flagSlowScopeMask) == 0 && scopeDepth == slotDepth && raw.count == slotByteOffset {
            return openObject()
        }
        return acquireObjectSlow(slotDepth: slotDepth, slotByteOffset: slotByteOffset)
    }

    @inline(never)
    private mutating func acquireObjectSlow(slotDepth: Int, slotByteOffset: Int) -> (depth: Int, generation: UInt32) {
        if hasStructuralError {
            return (-1, 0)
        }
        if scopeDepth == slotDepth {
            if raw.count == slotByteOffset {
                awaitingValue = false
                return openObject()
            }
            recordStructuralError("Cannot open a keyed container after encoding a value to the same encoder")
            return (-1, 0)
        }
        if scopeDepth > slotDepth && slotDepth >= 0 && isObject(at: slotDepth) && startOffset(at: slotDepth) == slotByteOffset {
            if scopeDepth > slotDepth &+ 1 {
                closeToCount(slotDepth &+ 1)
            } else if awaitingValue {
                raw.writeRawASCII("{}")
                awaitingValue = false
            }
            if slotDepth < 64 {
                scopeReopened |= (UInt64(1) &<< slotDepth)
            } else {
                let idx = slotDepth &- 64
                if !overflowScopes![idx].isReopened {
                    overflowScopes![idx].isReopened = true
                    overflowReopenedCount &+= 1
                }
            }
            flags |= Self.flagHasReopened
            return (slotDepth, generation(at: slotDepth))
        }
        recordStructuralError("Cannot open a keyed container on a closed or conflicting encoder")
        return (-1, 0)
    }

    @inline(__always)
    mutating func acquireArray(slotDepth: Int, slotByteOffset: Int) -> (depth: Int, generation: UInt32) {
        if (flags & Self.flagSlowScopeMask) == 0 && scopeDepth == slotDepth && raw.count == slotByteOffset {
            return openArray()
        }
        return acquireArraySlow(slotDepth: slotDepth, slotByteOffset: slotByteOffset)
    }

    @inline(never)
    private mutating func acquireArraySlow(slotDepth: Int, slotByteOffset: Int) -> (depth: Int, generation: UInt32) {
        if hasStructuralError {
            return (-1, 0)
        }
        if scopeDepth == slotDepth {
            if raw.count == slotByteOffset {
                awaitingValue = false
                return openArray()
            }
            recordStructuralError("Cannot open an unkeyed container after encoding a value to the same encoder")
            return (-1, 0)
        }
        if scopeDepth > slotDepth && slotDepth >= 0 && !isObject(at: slotDepth) && startOffset(at: slotDepth) == slotByteOffset {
            if scopeDepth > slotDepth &+ 1 {
                closeToCount(slotDepth &+ 1)
            } else if awaitingValue {
                raw.writeRawASCII("{}")
                awaitingValue = false
            }
            return (slotDepth, generation(at: slotDepth))
        }
        recordStructuralError("Cannot open an unkeyed container on a closed or conflicting encoder")
        return (-1, 0)
    }

    @inline(__always)
    mutating func checkSingleValueSlot(slotDepth: Int, slotByteOffset: Int) throws {
        if !hasStructuralError && scopeDepth == slotDepth && raw.count == slotByteOffset {
            return
        }
        throw failSingleValueSlot()
    }

    @inline(never)
    private mutating func failSingleValueSlot() -> EncodingError {
        if hasStructuralError {
            return buildStructuralError()
        }
        return recordStructuralError("Cannot encode multiple or conflicting values to the same single-value container")
    }

    @inline(__always)
    mutating func closeToCount(_ targetCount: Int) {
        if awaitingValue {
            raw.writeRawASCII("{}")
            awaitingValue = false
        }
        while scopeDepth > targetCount {
            scopeDepth &-= 1
            let isObj: Bool
            if scopeDepth < 64 {
                let bit = UInt64(1) &<< scopeDepth
                isObj = (scopeIsObject & bit) != 0
                scopeReopened &= ~bit
            } else {
                overflowCount &-= 1
                let popped = overflowScopes![overflowCount]
                isObj = popped.isObject
                if popped.isReopened {
                    overflowReopenedCount &-= 1
                }
            }
            raw.writeByte(isObj ? 0x7D : 0x5D)
        }
        if (flags & Self.flagHasReopened) != 0 && scopeReopened == 0 && overflowReopenedCount == 0 {
            flags &= ~Self.flagHasReopened
        }
    }

    @inline(__always)
    mutating func prepareActiveScope(depth: Int, generation: UInt32) throws {
        if (flags & Self.flagSlowScopeMask) == 0 && scopeDepth == depth &+ 1 && depth >= 0 && depth < 64 && scopeMeta[depth].generation == generation {
            return
        }
        try prepareActiveScopeSlow(depth: depth, generation: generation)
    }

    @inline(never)
    private mutating func prepareActiveScopeSlow(depth: Int, generation: UInt32) throws {
        guard isActiveScope(depth: depth, generation: generation) else {
            throw failInactiveScope()
        }
        let targetCount = depth &+ 1
        if scopeDepth > targetCount {
            closeToCount(targetCount)
        } else if awaitingValue {
            raw.writeRawASCII("{}")
            awaitingValue = false
        }
    }

    @inline(__always)
    private mutating func markElementWrittenUnchecked(at depth: Int) -> Bool {
        if depth < 64 {
            let bit = UInt64(1) &<< depth
            let hadElement = (scopeHasElements & bit) != 0
            scopeHasElements |= bit
            return hadElement
        }
        let idx = depth &- 64
        let hadElement = overflowScopes![idx].hasElements
        overflowScopes![idx].hasElements = true
        return hadElement
    }

    @inline(__always)
    @discardableResult
    mutating func writeKeyedPrefixUnchecked(depth: Int, key: String) -> Int {
        let memberStart = raw.count
        let needComma = markElementWrittenUnchecked(at: depth)
        raw.writeKeyElement(key, leadingComma: needComma)
        return memberStart
    }

    @inline(__always)
    mutating func writeUnkeyedPrefixUnchecked(depth: Int) {
        if markElementWrittenUnchecked(at: depth) {
            raw.writeByte(0x2C) // ','
        }
    }

    @inline(__always)
    @discardableResult
    mutating func prepareKeyedElement(depth: Int, generation: UInt32, key: String) throws -> Int {
        try prepareActiveScope(depth: depth, generation: generation)
        return writeKeyedPrefixUnchecked(depth: depth, key: key)
    }

    @inline(__always)
    mutating func prepareUnkeyedElement(depth: Int, generation: UInt32) throws {
        try prepareActiveScope(depth: depth, generation: generation)
        writeUnkeyedPrefixUnchecked(depth: depth)
    }

    @inline(__always)
    mutating func finishKeyedElementIfReopened(depth: Int, newMemberStart: Int) {
        if (flags & Self.flagHasReopened) != 0 {
            deduplicateReopenedKeyIfNeeded(depth: depth, newMemberStart: newMemberStart)
        }
    }

    private static func skipEncodedJSONString(in buf: UnsafePointer<UInt8>, from start: Int, limit: Int) -> Int {
        var i = start &+ 1
        while i < limit {
            let b = buf[i]
            if b == 0x22 { return i &+ 1 }
            if b == 0x5C { i &+= 2; continue }
            i &+= 1
        }
        return i
    }

    private static func skipEncodedJSONValue(in buf: UnsafePointer<UInt8>, from start: Int, limit: Int) -> Int {
        guard start < limit else { return start }
        let first = buf[start]
        if first == 0x22 {
            return skipEncodedJSONString(in: buf, from: start, limit: limit)
        }
        if first == 0x7B || first == 0x5B {
            var depth = 1
            var i = start &+ 1
            while i < limit && depth > 0 {
                let b = buf[i]
                if b == 0x22 {
                    i = skipEncodedJSONString(in: buf, from: i, limit: limit)
                    continue
                }
                if b == 0x7B || b == 0x5B {
                    depth &+= 1
                } else if b == 0x7D || b == 0x5D {
                    depth &-= 1
                }
                i &+= 1
            }
            return i
        }
        var i = start
        while i < limit && buf[i] != 0x2C {
            i &+= 1
        }
        return i
    }

    /// On reopened keyed objects, overwrites any earlier member with the same key
    /// (matching Foundation's last-write-wins dictionary semantics) by excising the
    /// prior member bytes in-place after the new member succeeds.
    @inline(never)
    private mutating func deduplicateReopenedKeyIfNeeded(depth: Int, newMemberStart: Int) {
        guard depth >= 0 && depth < scopeDepth && isReopened(at: depth) else {
            return
        }
        let scanStart = startOffset(at: depth) &+ 1
        guard newMemberStart > scanStart else {
            return
        }
        var curNewMemberStart = newMemberStart
        var newKeyStart = curNewMemberStart &+ 1 // byte after ','
        let newKeyEnd = Self.skipEncodedJSONString(in: raw.buffer, from: newKeyStart, limit: raw.count)
        let newKeyLen = newKeyEnd &- newKeyStart

        var pos = scanStart
        while pos < curNewMemberStart {
            let memberStart = pos
            let keyEnd = Self.skipEncodedJSONString(in: raw.buffer, from: pos, limit: curNewMemberStart)
            let kLen = keyEnd &- memberStart
            let matches = (kLen == newKeyLen)
                && memcmp(raw.buffer.advanced(by: memberStart), raw.buffer.advanced(by: newKeyStart), kLen) == 0
            pos = keyEnd &+ 1 // skip ':'
            pos = Self.skipEncodedJSONValue(in: raw.buffer, from: pos, limit: curNewMemberStart)
            let removeEnd = pos &+ 1 // include trailing ',' (which is curNewMemberStart for the last prior member)
            if matches {
                let removed = removeEnd &- memberStart
                let tailLen = raw.count &- removeEnd
                if tailLen > 0 {
                    memmove(raw.buffer.advanced(by: memberStart), raw.buffer.advanced(by: removeEnd), tailLen)
                }
                raw.count &-= removed
                curNewMemberStart &-= removed
                newKeyStart &-= removed
                pos = memberStart
            } else {
                pos = removeEnd
            }
        }
    }

    @inline(__always)
    func checkpoint(depth: Int) -> Checkpoint {
        let activeOvHadElem: Bool
        let activeElemCount: Int
        if depth >= 0 && depth < scopeDepth {
            if depth < 64 {
                activeOvHadElem = false
                activeElemCount = scopeMeta[depth].elementCount
            } else {
                let ov = overflowScopes![depth &- 64]
                activeOvHadElem = ov.hasElements
                activeElemCount = ov.elementCount
            }
        } else {
            activeOvHadElem = false
            activeElemCount = 0
        }
        return Checkpoint(
            rawCount: raw.count,
            scopeDepth: scopeDepth,
            scopeIsObject: scopeIsObject,
            scopeHasElements: scopeHasElements,
            scopeReopened: scopeReopened,
            overflowCount: overflowCount,
            overflowReopenedCount: overflowReopenedCount,
            activeOverflowHadElements: activeOvHadElem,
            activeElementCount: activeElemCount,
            flags: flags
        )
    }

    @inline(never)
    mutating func rollback(to cp: Checkpoint, depth: Int) {
        raw.count = cp.rawCount
        scopeDepth = cp.scopeDepth
        scopeIsObject = cp.scopeIsObject
        scopeHasElements = cp.scopeHasElements
        scopeReopened = cp.scopeReopened
        overflowCount = cp.overflowCount
        overflowReopenedCount = cp.overflowReopenedCount
        flags = cp.flags
        if !hasStructuralError {
            structuralErrorMessage = nil
        }
        if depth >= 0 && depth < cp.scopeDepth {
            if depth < 64 {
                scopeMeta[depth].elementCount = cp.activeElementCount
            } else {
                let idx = depth &- 64
                overflowScopes![idx].hasElements = cp.activeOverflowHadElements
                overflowScopes![idx].elementCount = cp.activeElementCount
            }
        }
    }

    // MARK: - Checked Float / Decimal / JSONValue Writes

    @inline(never)
    private static func throwNonFiniteDouble(_ value: Double) throws -> Never {
        throw EncodingError.invalidValue(
            value,
            .init(codingPath: [], debugDescription: "Unable to encode non-finite Double \(value)")
        )
    }

    @inline(never)
    private static func throwNonFiniteFloat(_ value: Float) throws -> Never {
        throw EncodingError.invalidValue(
            value,
            .init(codingPath: [], debugDescription: "Unable to encode non-finite Float \(value)")
        )
    }

    @inline(__always)
    func checkFiniteDouble(_ value: Double) throws {
        guard value.isFinite else {
            try Self.throwNonFiniteDouble(value)
        }
    }

    @inline(__always)
    func checkFiniteFloat(_ value: Float) throws {
        guard value.isFinite else {
            try Self.throwNonFiniteFloat(value)
        }
    }

    @inline(__always)
    mutating func writeDoubleChecked(_ value: Double) throws {
        try checkFiniteDouble(value)
        raw.writeFiniteDouble(value)
    }

    @inline(__always)
    mutating func writeFloatChecked(_ value: Float) throws {
        try checkFiniteFloat(value)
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
        if state.pointee.hasStructuralError {
            throw state.pointee.buildStructuralError()
        }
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
        let encoder = PopSinglePassEncoder(
            state: state,
            slotDepth: startScopeDepth,
            slotByteOffset: startByteCount
        )
        try value.encode(to: encoder)
        if state.pointee.hasStructuralError {
            throw state.pointee.buildStructuralError()
        }
        state.pointee.closeToCount(startScopeDepth)
        if state.pointee.raw.count == startByteCount {
            state.pointee.raw.writeRawASCII("{}")
        }
    }
}

// MARK: - Encoder & Pointer-Backed Containers

private struct PopSinglePassEncoder: Encoder {
    let state: UnsafeMutablePointer<PopJSONEncodingState>
    let slotDepth: Int
    let slotByteOffset: Int
    var codingPath: [any CodingKey] { [] }
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        let (depth, gen) = state.pointee.acquireObject(slotDepth: slotDepth, slotByteOffset: slotByteOffset)
        return KeyedEncodingContainer(PopKeyedEncodingContainer<Key>(state: state, depth: depth, generation: gen))
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        let (depth, gen) = state.pointee.acquireArray(slotDepth: slotDepth, slotByteOffset: slotByteOffset)
        return PopUnkeyedEncodingContainer(state: state, depth: depth, generation: gen)
    }

    func singleValueContainer() -> any SingleValueEncodingContainer {
        PopSingleValueEncodingContainer(state: state, slotDepth: slotDepth, slotByteOffset: slotByteOffset)
    }
}

private struct PopKeyedEncodingContainer<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let state: UnsafeMutablePointer<PopJSONEncodingState>
    let depth: Int
    let generation: UInt32
    var codingPath: [any CodingKey] { [] }

    mutating func encodeNil(forKey key: Key) throws {
        let start = try state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue)
        state.pointee.raw.writeNull()
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
    }

    mutating func encode(_ value: Bool, forKey key: Key) throws {
        let start = try state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue)
        state.pointee.raw.writeBool(value)
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
    }

    mutating func encode(_ value: String, forKey key: Key) throws {
        let start = try state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue)
        state.pointee.raw.writeString(value)
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
    }

    mutating func encode(_ value: Double, forKey key: Key) throws {
        try state.pointee.checkFiniteDouble(value)
        let start = try state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue)
        state.pointee.raw.writeFiniteDouble(value)
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
    }

    mutating func encode(_ value: Float, forKey key: Key) throws {
        try state.pointee.checkFiniteFloat(value)
        let start = try state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue)
        state.pointee.raw.writeFiniteFloat(value)
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
    }

    mutating func encode(_ value: Int, forKey key: Key) throws {
        let start = try state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue)
        state.pointee.raw.writeInt(value)
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
    }

    mutating func encode(_ value: Int8, forKey key: Key) throws {
        let start = try state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue)
        state.pointee.raw.writeInt64(Int64(value))
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
    }

    mutating func encode(_ value: Int16, forKey key: Key) throws {
        let start = try state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue)
        state.pointee.raw.writeInt64(Int64(value))
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
    }

    mutating func encode(_ value: Int32, forKey key: Key) throws {
        let start = try state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue)
        state.pointee.raw.writeInt64(Int64(value))
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
    }

    mutating func encode(_ value: Int64, forKey key: Key) throws {
        let start = try state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue)
        state.pointee.raw.writeInt64(value)
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
    }

    mutating func encode(_ value: UInt, forKey key: Key) throws {
        let start = try state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue)
        state.pointee.raw.writeUInt64(UInt64(value))
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
    }

    mutating func encode(_ value: UInt8, forKey key: Key) throws {
        let start = try state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue)
        state.pointee.raw.writeUInt64(UInt64(value))
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
    }

    mutating func encode(_ value: UInt16, forKey key: Key) throws {
        let start = try state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue)
        state.pointee.raw.writeUInt64(UInt64(value))
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
    }

    mutating func encode(_ value: UInt32, forKey key: Key) throws {
        let start = try state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue)
        state.pointee.raw.writeUInt64(UInt64(value))
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
    }

    mutating func encode(_ value: UInt64, forKey key: Key) throws {
        let start = try state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue)
        state.pointee.raw.writeUInt64(value)
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
    }

    mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
        try state.pointee.prepareActiveScope(depth: depth, generation: generation)
        let cp = state.pointee.checkpoint(depth: depth)
        let start = state.pointee.writeKeyedPrefixUnchecked(depth: depth, key: key.stringValue)
        do {
            try PopJSONEncodingState.encodeValue(value, state: state)
        } catch {
            state.pointee.rollback(to: cp, depth: depth)
            throw error
        }
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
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
        guard let start = try? state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue) else {
            return KeyedEncodingContainer(PopKeyedEncodingContainer<NestedKey>(state: state, depth: -1, generation: 0))
        }
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
        let (nestedDepth, nestedGen) = state.pointee.openObject()
        return KeyedEncodingContainer(PopKeyedEncodingContainer<NestedKey>(state: state, depth: nestedDepth, generation: nestedGen))
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
        guard let start = try? state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue) else {
            return PopUnkeyedEncodingContainer(state: state, depth: -1, generation: 0)
        }
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
        let (nestedDepth, nestedGen) = state.pointee.openArray()
        return PopUnkeyedEncodingContainer(state: state, depth: nestedDepth, generation: nestedGen)
    }

    mutating func superEncoder() -> any Encoder {
        guard let start = try? state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: "super") else {
            return PopSinglePassEncoder(state: state, slotDepth: -1, slotByteOffset: -1)
        }
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
        state.pointee.awaitingValue = true
        return PopSinglePassEncoder(state: state, slotDepth: state.pointee.scopeDepth, slotByteOffset: state.pointee.raw.count)
    }

    mutating func superEncoder(forKey key: Key) -> any Encoder {
        guard let start = try? state.pointee.prepareKeyedElement(depth: depth, generation: generation, key: key.stringValue) else {
            return PopSinglePassEncoder(state: state, slotDepth: -1, slotByteOffset: -1)
        }
        state.pointee.finishKeyedElementIfReopened(depth: depth, newMemberStart: start)
        state.pointee.awaitingValue = true
        return PopSinglePassEncoder(state: state, slotDepth: state.pointee.scopeDepth, slotByteOffset: state.pointee.raw.count)
    }
}

private struct PopUnkeyedEncodingContainer: UnkeyedEncodingContainer {
    let state: UnsafeMutablePointer<PopJSONEncodingState>
    let depth: Int
    let generation: UInt32
    var count: Int { state.pointee.elementCount(at: depth, generation: generation) }
    var codingPath: [any CodingKey] { [] }

    mutating func encodeNil() throws { try state.pointee.prepareUnkeyedElement(depth: depth, generation: generation); state.pointee.raw.writeNull(); state.pointee.incrementElementCount(at: depth) }
    mutating func encode(_ value: Bool) throws { try state.pointee.prepareUnkeyedElement(depth: depth, generation: generation); state.pointee.raw.writeBool(value); state.pointee.incrementElementCount(at: depth) }
    mutating func encode(_ value: String) throws { try state.pointee.prepareUnkeyedElement(depth: depth, generation: generation); state.pointee.raw.writeString(value); state.pointee.incrementElementCount(at: depth) }
    mutating func encode(_ value: Double) throws {
        try state.pointee.checkFiniteDouble(value)
        try state.pointee.prepareUnkeyedElement(depth: depth, generation: generation)
        state.pointee.raw.writeFiniteDouble(value)
        state.pointee.incrementElementCount(at: depth)
    }
    mutating func encode(_ value: Float) throws {
        try state.pointee.checkFiniteFloat(value)
        try state.pointee.prepareUnkeyedElement(depth: depth, generation: generation)
        state.pointee.raw.writeFiniteFloat(value)
        state.pointee.incrementElementCount(at: depth)
    }
    mutating func encode(_ value: Int) throws { try state.pointee.prepareUnkeyedElement(depth: depth, generation: generation); state.pointee.raw.writeInt(value); state.pointee.incrementElementCount(at: depth) }
    mutating func encode(_ value: Int8) throws { try state.pointee.prepareUnkeyedElement(depth: depth, generation: generation); state.pointee.raw.writeInt64(Int64(value)); state.pointee.incrementElementCount(at: depth) }
    mutating func encode(_ value: Int16) throws { try state.pointee.prepareUnkeyedElement(depth: depth, generation: generation); state.pointee.raw.writeInt64(Int64(value)); state.pointee.incrementElementCount(at: depth) }
    mutating func encode(_ value: Int32) throws { try state.pointee.prepareUnkeyedElement(depth: depth, generation: generation); state.pointee.raw.writeInt64(Int64(value)); state.pointee.incrementElementCount(at: depth) }
    mutating func encode(_ value: Int64) throws { try state.pointee.prepareUnkeyedElement(depth: depth, generation: generation); state.pointee.raw.writeInt64(value); state.pointee.incrementElementCount(at: depth) }
    mutating func encode(_ value: UInt) throws { try state.pointee.prepareUnkeyedElement(depth: depth, generation: generation); state.pointee.raw.writeUInt64(UInt64(value)); state.pointee.incrementElementCount(at: depth) }
    mutating func encode(_ value: UInt8) throws { try state.pointee.prepareUnkeyedElement(depth: depth, generation: generation); state.pointee.raw.writeUInt64(UInt64(value)); state.pointee.incrementElementCount(at: depth) }
    mutating func encode(_ value: UInt16) throws { try state.pointee.prepareUnkeyedElement(depth: depth, generation: generation); state.pointee.raw.writeUInt64(UInt64(value)); state.pointee.incrementElementCount(at: depth) }
    mutating func encode(_ value: UInt32) throws { try state.pointee.prepareUnkeyedElement(depth: depth, generation: generation); state.pointee.raw.writeUInt64(UInt64(value)); state.pointee.incrementElementCount(at: depth) }
    mutating func encode(_ value: UInt64) throws { try state.pointee.prepareUnkeyedElement(depth: depth, generation: generation); state.pointee.raw.writeUInt64(value); state.pointee.incrementElementCount(at: depth) }
    mutating func encode<T: Encodable>(_ value: T) throws {
        try state.pointee.prepareActiveScope(depth: depth, generation: generation)
        let cp = state.pointee.checkpoint(depth: depth)
        state.pointee.writeUnkeyedPrefixUnchecked(depth: depth)
        do {
            try PopJSONEncodingState.encodeValue(value, state: state)
        } catch {
            state.pointee.rollback(to: cp, depth: depth)
            throw error
        }
        state.pointee.incrementElementCount(at: depth)
    }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy keyType: NestedKey.Type
    ) -> KeyedEncodingContainer<NestedKey> {
        guard (try? state.pointee.prepareUnkeyedElement(depth: depth, generation: generation)) != nil else {
            return KeyedEncodingContainer(PopKeyedEncodingContainer<NestedKey>(state: state, depth: -1, generation: 0))
        }
        state.pointee.incrementElementCount(at: depth)
        let (nestedDepth, nestedGen) = state.pointee.openObject()
        return KeyedEncodingContainer(PopKeyedEncodingContainer<NestedKey>(state: state, depth: nestedDepth, generation: nestedGen))
    }

    mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer {
        guard (try? state.pointee.prepareUnkeyedElement(depth: depth, generation: generation)) != nil else {
            return PopUnkeyedEncodingContainer(state: state, depth: -1, generation: 0)
        }
        state.pointee.incrementElementCount(at: depth)
        let (nestedDepth, nestedGen) = state.pointee.openArray()
        return PopUnkeyedEncodingContainer(state: state, depth: nestedDepth, generation: nestedGen)
    }

    mutating func superEncoder() -> any Encoder {
        guard (try? state.pointee.prepareUnkeyedElement(depth: depth, generation: generation)) != nil else {
            return PopSinglePassEncoder(state: state, slotDepth: -1, slotByteOffset: -1)
        }
        state.pointee.incrementElementCount(at: depth)
        state.pointee.awaitingValue = true
        return PopSinglePassEncoder(state: state, slotDepth: state.pointee.scopeDepth, slotByteOffset: state.pointee.raw.count)
    }
}

private struct PopSingleValueEncodingContainer: SingleValueEncodingContainer {
    let state: UnsafeMutablePointer<PopJSONEncodingState>
    let slotDepth: Int
    let slotByteOffset: Int
    var codingPath: [any CodingKey] { [] }

    mutating func encodeNil() throws { try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset); state.pointee.awaitingValue = false; state.pointee.raw.writeNull() }
    mutating func encode(_ value: Bool) throws { try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset); state.pointee.awaitingValue = false; state.pointee.raw.writeBool(value) }
    mutating func encode(_ value: String) throws { try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset); state.pointee.awaitingValue = false; state.pointee.raw.writeString(value) }
    mutating func encode(_ value: Double) throws {
        try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset)
        try state.pointee.checkFiniteDouble(value)
        state.pointee.awaitingValue = false
        state.pointee.raw.writeFiniteDouble(value)
    }
    mutating func encode(_ value: Float) throws {
        try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset)
        try state.pointee.checkFiniteFloat(value)
        state.pointee.awaitingValue = false
        state.pointee.raw.writeFiniteFloat(value)
    }
    mutating func encode(_ value: Int) throws { try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset); state.pointee.awaitingValue = false; state.pointee.raw.writeInt(value) }
    mutating func encode(_ value: Int8) throws { try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset); state.pointee.awaitingValue = false; state.pointee.raw.writeInt64(Int64(value)) }
    mutating func encode(_ value: Int16) throws { try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset); state.pointee.awaitingValue = false; state.pointee.raw.writeInt64(Int64(value)) }
    mutating func encode(_ value: Int32) throws { try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset); state.pointee.awaitingValue = false; state.pointee.raw.writeInt64(Int64(value)) }
    mutating func encode(_ value: Int64) throws { try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset); state.pointee.awaitingValue = false; state.pointee.raw.writeInt64(value) }
    mutating func encode(_ value: UInt) throws { try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset); state.pointee.awaitingValue = false; state.pointee.raw.writeUInt64(UInt64(value)) }
    mutating func encode(_ value: UInt8) throws { try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset); state.pointee.awaitingValue = false; state.pointee.raw.writeUInt64(UInt64(value)) }
    mutating func encode(_ value: UInt16) throws { try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset); state.pointee.awaitingValue = false; state.pointee.raw.writeUInt64(UInt64(value)) }
    mutating func encode(_ value: UInt32) throws { try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset); state.pointee.awaitingValue = false; state.pointee.raw.writeUInt64(UInt64(value)) }
    mutating func encode(_ value: UInt64) throws { try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset); state.pointee.awaitingValue = false; state.pointee.raw.writeUInt64(value) }
    mutating func encode<T: Encodable>(_ value: T) throws {
        try state.pointee.checkSingleValueSlot(slotDepth: slotDepth, slotByteOffset: slotByteOffset)
        let cp = state.pointee.checkpoint(depth: -1)
        state.pointee.awaitingValue = false
        do {
            try PopJSONEncodingState.encodeValue(value, state: state)
        } catch {
            state.pointee.rollback(to: cp, depth: -1)
            throw error
        }
    }
}
