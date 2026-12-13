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
            return try DirectJSONParser.parseFirstKeyWins(JSONValue.self, from: data, maxDepth: maxDepth) as! T
        }
        if type == [JSONValue].self {
            return try DirectJSONParser.parseArrayFirstKeyWins(JSONValue.self, from: data, maxDepth: maxDepth) as! T
        }
        if type == [String: JSONValue].self {
            return try DirectJSONParser.parseObjectFirstKeyWins(JSONValue.self, from: data, maxDepth: maxDepth) as! T
        }
        guard data.count < Int(Int32.max) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: [], debugDescription: "JSON payload exceeds maximum supported size (2 GiB)")
            )
        }
        return try data.withUnsafeBytes { raw in
            guard !raw.isEmpty, let rawBase = raw.baseAddress else {
                throw DirectJSONError.emptyInput
            }
            let bytes = rawBase.assumingMemoryBound(to: UInt8.self)
            return try withUnsafeTemporaryAllocation(of: KeyedLookupSlot.self, capacity: JSONTape.inlineSlotCount) { slotsBuf in
                let slotsPtr = slotsBuf.baseAddress!
                return try withUnsafeTemporaryAllocation(of: PathNode.self, capacity: JSONTape.inlinePathNodeCount) { pathBuf in
                    let pathPtr = pathBuf.baseAddress!
                    if raw.count <= 256 {
                        let cap = max(16, raw.count)
                        return try withUnsafeTemporaryAllocation(of: TapeEntry.self, capacity: cap) { stackEntries in
                            try decodeWithBuffer(
                                bytes: bytes,
                                byteCount: raw.count,
                                initialEntries: stackEntries.baseAddress!,
                                initialCapacity: cap,
                                ownsInitialEntries: false,
                                inlineSlots: slotsPtr,
                                inlinePathNodes: pathPtr,
                                type: type
                            )
                        }
                    } else {
                        let cap = max(32, raw.count / 6)
                        guard let heapRaw = malloc(cap &* MemoryLayout<TapeEntry>.stride) else {
                            fatalError("TapeBuilder allocation failed")
                        }
                        let heapEntries = heapRaw.assumingMemoryBound(to: TapeEntry.self)
                        return try decodeWithBuffer(
                            bytes: bytes,
                            byteCount: raw.count,
                            initialEntries: heapEntries,
                            initialCapacity: cap,
                            ownsInitialEntries: true,
                            inlineSlots: slotsPtr,
                            inlinePathNodes: pathPtr,
                            type: type
                        )
                    }
                }
            }
        }
    }

    @inline(__always)
    private func decodeWithBuffer<T: Decodable>(
        bytes: UnsafePointer<UInt8>,
        byteCount: Int,
        initialEntries: UnsafeMutablePointer<TapeEntry>,
        initialCapacity: Int,
        ownsInitialEntries: Bool,
        inlineSlots: UnsafeMutablePointer<KeyedLookupSlot>,
        inlinePathNodes: UnsafeMutablePointer<PathNode>,
        type: T.Type
    ) throws -> T {
        var tape = try JSONTape.build(
            bytes: bytes,
            byteCount: byteCount,
            initialEntries: initialEntries,
            initialCapacity: initialCapacity,
            ownsInitialEntries: ownsInitialEntries,
            inlineSlots: inlineSlots,
            inlinePathNodes: inlinePathNodes,
            maxDepth: maxDepth
        )
        defer { tape.deallocate() }
        return try withUnsafeMutablePointer(to: &tape) { tapePtr in
            let decoder = PopTapeDecoder(
                tape: tapePtr,
                index: 0,
                depth: 0,
                pathNode: -1,
                dateStrategy: dateDecodingStrategy,
                dataStrategy: dataDecodingStrategy
            )
            return try decoder.unbox(type, at: 0)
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

@inline(__always)
private func hashUTF8Bytes(_ ptr: UnsafePointer<UInt8>?, count: Int) -> UInt64 {
    var h: UInt64 = 0xCBF2_9CE4_8422_2325
    guard let ptr, count > 0 else { return h }
    var i = 0
    while i < count {
        h ^= UInt64(ptr[i])
        h &*= 0x0000_0100_0000_01B3
        i &+= 1
    }
    return h ^ (h &>> 33)
}

// MARK: - Stack-Hosted Raw Backing Tape (Zero ARC / Zero Exclusivity / Zero Bounds Checks)

internal struct PopCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init(stringValue: String, intValue: Int?) {
        self.stringValue = stringValue
        self.intValue = intValue
    }

    init(intValue: Int) {
        self.stringValue = "Index \(intValue)"
        self.intValue = intValue
    }

    static let `super` = PopCodingKey(stringValue: "super")
}

/// Zero-ARC stack-hosted coding-path step recorded lazily on `JSONTape`.
/// - `keyTapeIndex >= 0`: tape entry index of the JSON string key.
/// - `keyTapeIndex == -1`: array index stored in `intValue`.
/// - `keyTapeIndex == -2`: literal `"super"` key.
/// - `keyTapeIndex == -3`: sentinel meaning no additional leaf step.
private struct RawPathStep {
    var keyTapeIndex: Int32
    var hasIntValue: UInt8
    var intValue: Int

    static let none = RawPathStep(keyTapeIndex: -3, hasIntValue: 0, intValue: 0)
    static let superKey = RawPathStep(keyTapeIndex: -2, hasIntValue: 0, intValue: 0)

    @inline(__always)
    static func keyIndex(_ idx: Int32, intValue: Int? = nil) -> RawPathStep {
        if let iv = intValue {
            return RawPathStep(keyTapeIndex: idx, hasIntValue: 1, intValue: iv)
        }
        return RawPathStep(keyTapeIndex: idx, hasIntValue: 0, intValue: 0)
    }

    @inline(__always)
    static func arrayIndex(_ idx: Int) -> RawPathStep {
        RawPathStep(keyTapeIndex: -1, hasIntValue: 1, intValue: idx)
    }
}

/// Immutable parent-linked path node stored in a zero-ARC arena on `JSONTape`.
/// Sibling containers each keep their own node index, preventing path cross-talk.
private struct PathNode {
    var parent: Int32 // -1 for root
    var depth: Int32  // 1-based depth (fills alignment padding; zero extra struct size)
    var step: RawPathStep
}

private struct KeyedLookupSlot {
    var objectIndex: Int = -1
    var hint: Int = 0
    var linearSteps: Int = 0
    var keyTable: UnsafeMutablePointer<Int32>? = nil
    var keyTableCap: Int = 0
    var keyTableMask: Int = 0
    var tableBuilt: Bool = false
    var hasDuplicates: Bool = false
}

private struct JSONTape {
    static let inlineSlotCount = 32
    static let inlinePathNodeCount = 64
    static let smallObjectKeyThreshold = 16
    static let lazyHashStepBudget = 20

    let base: UnsafePointer<UInt8>
    let byteCount: Int
    let entries: UnsafeMutablePointer<TapeEntry>
    let entryCount: Int
    let ownsEntries: Bool
    let inlineSlots: UnsafeMutablePointer<KeyedLookupSlot>
    let inlinePathNodes: UnsafeMutablePointer<PathNode>
    let maxDepth: Int
    var inlineSlotsInitialized: UInt32 = 0
    var nextInlineSlot: Int = 0
    var overflowSlots: UnsafeMutablePointer<KeyedLookupSlot>? = nil
    var overflowSlotsCapacity: Int = 0
    var overflowSlotsCount: Int = 0
    var pathNodeCount: Int = 0
    var overflowPathNodes: UnsafeMutablePointer<PathNode>? = nil
    var overflowPathCapacity: Int = 0
    private var dynamicScratch: UnsafeMutablePointer<UInt8>? = nil
    private var dynamicScratchCap: Int = 0

    init(
        base: UnsafePointer<UInt8>,
        byteCount: Int,
        entries: UnsafeMutablePointer<TapeEntry>,
        entryCount: Int,
        ownsEntries: Bool,
        inlineSlots: UnsafeMutablePointer<KeyedLookupSlot>,
        inlinePathNodes: UnsafeMutablePointer<PathNode>,
        maxDepth: Int
    ) {
        self.base = base
        self.byteCount = byteCount
        self.entries = entries
        self.entryCount = entryCount
        self.ownsEntries = ownsEntries
        self.inlineSlots = inlineSlots
        self.inlinePathNodes = inlinePathNodes
        self.maxDepth = maxDepth
    }

    mutating func deallocate() {
        if ownsEntries {
            free(entries)
        }
        var mask = inlineSlotsInitialized
        while mask != 0 {
            let bit = mask.trailingZeroBitCount
            mask &= mask &- 1
            if let t = inlineSlots[bit].keyTable {
                free(t)
                inlineSlots[bit].keyTable = nil
            }
        }
        inlineSlotsInitialized = 0
        if let ov = overflowSlots {
            for i in 0..<overflowSlotsCapacity {
                if let t = ov[i].keyTable {
                    free(t)
                }
            }
            ov.deallocate()
            overflowSlots = nil
            overflowSlotsCapacity = 0
            overflowSlotsCount = 0
        }
        if let ovp = overflowPathNodes {
            free(ovp)
            overflowPathNodes = nil
            overflowPathCapacity = 0
        }
        if let dyn = dynamicScratch {
            free(dyn)
            dynamicScratch = nil
        }
    }

    @inline(__always)
    mutating func pushPathNode(parent: Int32, step: RawPathStep) -> Int32 {
        let depth: Int32 = parent >= 0 ? (pathNode(at: parent).depth &+ 1) : 1
        let id = pathNodeCount
        if id < Self.inlinePathNodeCount {
            inlinePathNodes[id] = PathNode(parent: parent, depth: depth, step: step)
            pathNodeCount = id &+ 1
            return Int32(id)
        }
        return pushOverflowPathNode(parent: parent, depth: depth, step: step)
    }

    @inline(never)
    private mutating func pushOverflowPathNode(parent: Int32, depth: Int32, step: RawPathStep) -> Int32 {
        let id = pathNodeCount
        let ovIdx = id &- Self.inlinePathNodeCount
        if ovIdx >= overflowPathCapacity {
            let newCap = max(64, max(overflowPathCapacity &* 2, ovIdx &+ 1))
            let byteSize = newCap &* MemoryLayout<PathNode>.stride
            let raw = overflowPathNodes == nil ? malloc(byteSize) : realloc(overflowPathNodes, byteSize)
            guard let raw else { fatalError("JSONTape path node allocation failed") }
            overflowPathNodes = raw.assumingMemoryBound(to: PathNode.self)
            overflowPathCapacity = newCap
        }
        overflowPathNodes![ovIdx] = PathNode(parent: parent, depth: depth, step: step)
        pathNodeCount = id &+ 1
        return Int32(id)
    }

    @inline(__always)
    private func pathNode(at id: Int32) -> PathNode {
        let i = Int(id)
        if i < Self.inlinePathNodeCount {
            return inlinePathNodes[i]
        }
        return overflowPathNodes![i &- Self.inlinePathNodeCount]
    }

    @inline(never)
    private func decodeStringNonMutating(at index: Int) -> String {
        let entry = entries[index]
        guard entry.tag == .string else { return "" }
        let start = Int(entry.a)
        let len = Int(entry.b)
        if len == 0 { return "" }
        if entry.flags == 0 {
            return String(
                decoding: UnsafeBufferPointer(start: base.advanced(by: start), count: len),
                as: UTF8.self
            )
        }
        return (try? withUnsafeTemporaryAllocation(of: UInt8.self, capacity: len) { buf in
            try decodeEscapedStringInto(dst: buf.baseAddress!, start: start, length: len)
        }) ?? ""
    }

    @inline(__always)
    private func codingKey(for step: RawPathStep) -> any CodingKey {
        if step.keyTapeIndex >= 0 {
            let name = decodeStringNonMutating(at: Int(step.keyTapeIndex))
            return PopCodingKey(stringValue: name, intValue: step.hasIntValue != 0 ? step.intValue : nil)
        }
        if step.keyTapeIndex == -1 {
            return PopCodingKey(intValue: step.intValue)
        }
        return PopCodingKey.super
    }

    @inline(never)
    func materializeCodingPath(
        pathNode nodeId: Int32,
        leafStep: RawPathStep = .none,
        appending extraKey: (any CodingKey)? = nil
    ) -> [any CodingKey] {
        let hasLeaf = leafStep.keyTapeIndex != -3
        if nodeId < 0 && !hasLeaf && extraKey == nil { return [] }
        let chainDepth = nodeId >= 0 ? Int(pathNode(at: nodeId).depth) : 0
        let total = chainDepth &+ (hasLeaf ? 1 : 0) &+ (extraKey != nil ? 1 : 0)
        var path: [any CodingKey] = []
        path.reserveCapacity(total)
        if chainDepth > 0 {
            withUnsafeTemporaryAllocation(of: Int32.self, capacity: chainDepth) { ids in
                var cur = nodeId
                var idx = chainDepth &- 1
                while idx >= 0 {
                    ids[idx] = cur
                    cur = pathNode(at: cur).parent
                    idx &-= 1
                }
                var i = 0
                while i < chainDepth {
                    path.append(codingKey(for: pathNode(at: ids[i]).step))
                    i &+= 1
                }
            }
        }
        if hasLeaf {
            path.append(codingKey(for: leafStep))
        }
        if let extraKey {
            path.append(extraKey)
        }
        return path
    }

    @inline(never)
    func scalarError(
        _ expectedType: Any.Type,
        at index: Int,
        pathNode: Int32,
        leafStep: RawPathStep
    ) -> DecodingError {
        let tag = entries[index].tag
        let path = materializeCodingPath(pathNode: pathNode, leafStep: leafStep)
        if tag == .null {
            return DecodingError.valueNotFound(
                expectedType,
                .init(codingPath: path, debugDescription: "Expected non-null value but found null instead.")
            )
        }
        return DecodingError.typeMismatch(
            expectedType,
            .init(codingPath: path, debugDescription: "Type mismatch while decoding JSON value.")
        )
    }

    @inline(never)
    func numberDataCorrupted(
        _ expectedType: Any.Type,
        at index: Int,
        pathNode: Int32,
        leafStep: RawPathStep
    ) -> DecodingError {
        let path = materializeCodingPath(pathNode: pathNode, leafStep: leafStep)
        return DecodingError.dataCorrupted(
            .init(codingPath: path, debugDescription: "Parsed JSON number does not fit in requested numeric type.")
        )
    }

    /// Allocates or reuses a stack-hosted lookup slot for a wide object (`> 16` keys).
    /// Uses a 32-slot ring rather than depth indexing so simultaneously live sibling
    /// wide containers never evict each other's hash tables.
    @inline(never)
    mutating func acquireWideLookupSlot(forObject objectIndex: Int) -> UnsafeMutablePointer<KeyedLookupSlot> {
        // Fast reuse when reopening the exact same wide object container.
        let prevIdx = (nextInlineSlot &- 1) & (Self.inlineSlotCount &- 1)
        if (inlineSlotsInitialized & (UInt32(1) &<< prevIdx)) != 0
            && inlineSlots[prevIdx].objectIndex == objectIndex {
            return inlineSlots.advanced(by: prevIdx)
        }
        let idx = nextInlineSlot
        nextInlineSlot = (idx &+ 1) & (Self.inlineSlotCount &- 1)
        let bit = UInt32(1) &<< idx
        let ptr = inlineSlots.advanced(by: idx)
        if (inlineSlotsInitialized & bit) == 0 {
            ptr.initialize(to: KeyedLookupSlot())
            inlineSlotsInitialized |= bit
        }
        ptr.pointee.objectIndex = objectIndex
        ptr.pointee.hint = objectIndex &+ 1
        ptr.pointee.linearSteps = 0
        ptr.pointee.tableBuilt = false
        ptr.pointee.hasDuplicates = false
        return ptr
    }

    /// Cold-path persistent slot lookup for a wide object evicted from the 32-slot
    /// inline ring (when > 32 wide containers are held open simultaneously).
    /// Keyed by `objectIndex` in an open-addressed table so interleaved reads stay O(1).
    @inline(never)
    mutating func acquireEvictedSlot(forObject objectIndex: Int) -> UnsafeMutablePointer<KeyedLookupSlot> {
        if overflowSlots == nil {
            let cap = 64
            let ptr = UnsafeMutablePointer<KeyedLookupSlot>.allocate(capacity: cap)
            ptr.initialize(repeating: KeyedLookupSlot(), count: cap)
            overflowSlots = ptr
            overflowSlotsCapacity = cap
            overflowSlotsCount = 0
        } else if (overflowSlotsCount &+ 1) &* 2 > overflowSlotsCapacity {
            rehashOverflowSlots()
        }
        let slots = overflowSlots!
        let mask = overflowSlotsCapacity &- 1
        var b = Int(truncatingIfNeeded: UInt64(bitPattern: Int64(objectIndex)) &* 0x9E37_79B9_7F4A_7C15) & mask
        while true {
            let existing = slots[b].objectIndex
            if existing == objectIndex {
                return slots.advanced(by: b)
            }
            if existing < 0 {
                slots[b].objectIndex = objectIndex
                slots[b].hint = objectIndex &+ 1
                slots[b].linearSteps = 0
                slots[b].tableBuilt = false
                slots[b].hasDuplicates = false
                overflowSlotsCount &+= 1
                return slots.advanced(by: b)
            }
            b = (b &+ 1) & mask
        }
    }

    @inline(never)
    private mutating func rehashOverflowSlots() {
        let oldCap = overflowSlotsCapacity
        let newCap = oldCap &* 2
        let newSlots = UnsafeMutablePointer<KeyedLookupSlot>.allocate(capacity: newCap)
        newSlots.initialize(repeating: KeyedLookupSlot(), count: newCap)
        let oldSlots = overflowSlots!
        let newMask = newCap &- 1
        var i = 0
        while i < oldCap {
            let entry = oldSlots[i]
            if entry.objectIndex >= 0 {
                var b = Int(truncatingIfNeeded: UInt64(bitPattern: Int64(entry.objectIndex)) &* 0x9E37_79B9_7F4A_7C15) & newMask
                while newSlots[b].objectIndex >= 0 {
                    b = (b &+ 1) & newMask
                }
                newSlots[b] = entry
            }
            i &+= 1
        }
        oldSlots.deallocate()
        overflowSlots = newSlots
        overflowSlotsCapacity = newCap
    }

    @inline(never)
    mutating func buildKeyTable(
        into slotPtr: UnsafeMutablePointer<KeyedLookupSlot>,
        objectIndex: Int,
        endIndex: Int,
        memberCount: Int
    ) {
        var tableSize = 32
        let minSlots = max(32, memberCount &* 2)
        while tableSize < minSlots {
            let (doubled, ov) = tableSize.multipliedReportingOverflow(by: 2)
            if ov { fatalError("JSONTape key table size overflow") }
            tableSize = doubled
        }
        let (byteSize, ov) = tableSize.multipliedReportingOverflow(by: MemoryLayout<Int32>.stride)
        guard !ov else { fatalError("JSONTape key table size overflow") }

        let table: UnsafeMutablePointer<Int32>
        if let existing = slotPtr.pointee.keyTable, slotPtr.pointee.keyTableCap >= tableSize {
            table = existing
        } else {
            let raw: UnsafeMutableRawPointer?
            if let existing = slotPtr.pointee.keyTable {
                raw = realloc(existing, byteSize)
            } else {
                raw = malloc(byteSize)
            }
            guard let raw else { fatalError("JSONTape key table allocation failed") }
            table = raw.assumingMemoryBound(to: Int32.self)
            slotPtr.pointee.keyTable = table
            slotPtr.pointee.keyTableCap = tableSize
        }
        memset(table, 0xFF, byteSize)
        let mask = tableSize &- 1
        var hadDuplicates = false

        var cur = objectIndex &+ 1
        while cur < endIndex {
            let entry = entries[cur]
            if entry.flags == 0 {
                let len = Int(entry.b)
                let ptr = len > 0 ? base.advanced(by: Int(entry.a)) : nil
                let hash = hashUTF8Bytes(ptr, count: len)
                var bucket = Int(truncatingIfNeeded: hash) & mask
                while true {
                    let existing = Int(table[bucket])
                    if existing < 0 {
                        table[bucket] = Int32(cur)
                        break
                    }
                    if keyEquals(at: existing, utf8Base: ptr, length: len, length32: entry.b, aux: entry.aux) {
                        hadDuplicates = true
                        break
                    }
                    bucket = (bucket &+ 1) & mask
                }
            } else if var decoded = try? decodeEscapedString(start: Int(entry.a), length: Int(entry.b)) {
                decoded.withUTF8 { utf8 in
                    let len = utf8.count
                    let first: UInt8 = len > 0 ? utf8[0] : 0
                    let last: UInt8 = len > 0 ? utf8[len &- 1] : 0
                    let aux = len > 0 ? (UInt16(first) | (UInt16(last) &<< 8)) : 0
                    let len32 = Int32(len)
                    let utf8Base = utf8.baseAddress
                    var bucket = Int(truncatingIfNeeded: hashUTF8Bytes(utf8Base, count: len)) & mask
                    while true {
                        let existing = Int(table[bucket])
                        if existing < 0 {
                            table[bucket] = Int32(cur)
                            break
                        }
                        if keyEquals(at: existing, utf8Base: utf8Base, length: len, length32: len32, aux: aux) {
                            hadDuplicates = true
                            break
                        }
                        bucket = (bucket &+ 1) & mask
                    }
                }
            }
            cur = nextIndex(after: cur &+ 1)
        }
        slotPtr.pointee.keyTableMask = mask
        slotPtr.pointee.hasDuplicates = hadDuplicates
        slotPtr.pointee.tableBuilt = true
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
    func decodeBool(
        at index: Int,
        pathNode: Int32 = -1,
        leafStep: RawPathStep = .none
    ) throws -> Bool {
        let tag = entries[index].tag
        if tag == .boolTrue { return true }
        if tag == .boolFalse { return false }
        throw scalarError(Bool.self, at: index, pathNode: pathNode, leafStep: leafStep)
    }

    @inline(__always)
    mutating func decodeString(
        at index: Int,
        pathNode: Int32 = -1,
        leafStep: RawPathStep = .none
    ) throws -> String {
        let entry = entries[index]
        guard entry.tag == .string else {
            throw scalarError(String.self, at: index, pathNode: pathNode, leafStep: leafStep)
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

    private mutating func scratchBuffer(minCapacity: Int) -> UnsafeMutablePointer<UInt8> {
        if minCapacity > dynamicScratchCap {
            let newCap = JSONByteScanner.grownCapacity(current: dynamicScratchCap, minCapacity: minCapacity, floor: 4096)
            let raw = dynamicScratch == nil ? malloc(newCap) : realloc(dynamicScratch, newCap)
            guard let raw else { fatalError("JSONTape scratch allocation failed") }
            dynamicScratch = raw.assumingMemoryBound(to: UInt8.self)
            dynamicScratchCap = newCap
        }
        return dynamicScratch!
    }

    mutating func decodeEscapedString(start: Int, length: Int) throws -> String {
        if length <= 256 {
            return try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: max(1, length)) { buf in
                try decodeEscapedStringInto(dst: buf.baseAddress!, start: start, length: length)
            }
        }
        let dst = scratchBuffer(minCapacity: length)
        return try decodeEscapedStringInto(dst: dst, start: start, length: length)
    }

    private func decodeEscapedStringInto(
        dst: UnsafeMutablePointer<UInt8>,
        start: Int,
        length: Int
    ) throws -> String {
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
                    let unit = JSONByteScanner.parseHex4Unchecked(bytes: base, at: i)
                    i &+= 4
                    if unit >= 0xD800 && unit <= 0xDBFF {
                        i &+= 2 // skip \u
                        let low = JSONByteScanner.parseHex4Unchecked(bytes: base, at: i)
                        i &+= 4
                        let scalarValue = 0x10000 &+ ((UInt32(unit &- 0xD800) &<< 10) | UInt32(low &- 0xDC00))
                        outLen = JSONByteScanner.writeUTF8Scalar(scalarValue, to: dst, at: outLen)
                    } else {
                        outLen = JSONByteScanner.writeUTF8Scalar(UInt32(unit), to: dst, at: outLen)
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
    mutating func keyEquals(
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
    private func finishInt64(
        isNeg: Bool,
        mag: UInt64,
        expectedType: Any.Type,
        index: Int,
        pathNode: Int32,
        leafStep: RawPathStep
    ) throws -> Int64 {
        if isNeg {
            if mag == 0 { return 0 }
            if mag <= UInt64(Int64.max) { return -Int64(mag) }
            if mag == UInt64(Int64.max) &+ 1 { return Int64.min }
            throw numberDataCorrupted(expectedType, at: index, pathNode: pathNode, leafStep: leafStep)
        }
        guard mag <= UInt64(Int64.max) else {
            throw numberDataCorrupted(expectedType, at: index, pathNode: pathNode, leafStep: leafStep)
        }
        return Int64(mag)
    }

    @inline(__always)
    func decodeInt64(
        at index: Int,
        expectedType: Any.Type = Int64.self,
        pathNode: Int32 = -1,
        leafStep: RawPathStep = .none
    ) throws -> Int64 {
        let entry = entries[index]
        guard entry.tag == .number else {
            throw scalarError(expectedType, at: index, pathNode: pathNode, leafStep: leafStep)
        }
        if entry.flags != 0 {
            let start = Int(entry.a)
            let end = start &+ Int(entry.b)
            guard let (isNeg, mag) = JSONByteScanner.parseExactDecimalMagnitude(bytes: base, start: start, end: end) else {
                throw numberDataCorrupted(expectedType, at: index, pathNode: pathNode, leafStep: leafStep)
            }
            return try finishInt64(isNeg: isNeg, mag: mag, expectedType: expectedType, index: index, pathNode: pathNode, leafStep: leafStep)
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
                throw numberDataCorrupted(expectedType, at: index, pathNode: pathNode, leafStep: leafStep)
            }
            mag = mag &* 10 &+ UInt64(d)
            digits &+= 1
            p &+= 1
        }
        return try finishInt64(isNeg: isNeg, mag: mag, expectedType: expectedType, index: index, pathNode: pathNode, leafStep: leafStep)
    }

    @inline(__always)
    func decodeSigned<T: FixedWidthInteger & SignedInteger>(
        _ type: T.Type,
        at index: Int,
        pathNode: Int32 = -1,
        leafStep: RawPathStep = .none
    ) throws -> T {
        let v = try decodeInt64(at: index, expectedType: type, pathNode: pathNode, leafStep: leafStep)
        guard let exact = T(exactly: v) else {
            throw numberDataCorrupted(type, at: index, pathNode: pathNode, leafStep: leafStep)
        }
        return exact
    }

    @inline(__always)
    func decodeUnsigned<T: FixedWidthInteger & UnsignedInteger>(
        _ type: T.Type,
        at index: Int,
        pathNode: Int32 = -1,
        leafStep: RawPathStep = .none
    ) throws -> T {
        let v = try decodeUInt64(at: index, expectedType: type, pathNode: pathNode, leafStep: leafStep)
        guard let exact = T(exactly: v) else {
            throw numberDataCorrupted(type, at: index, pathNode: pathNode, leafStep: leafStep)
        }
        return exact
    }

    @inline(__always)
    func decodeUInt64(
        at index: Int,
        expectedType: Any.Type = UInt64.self,
        pathNode: Int32 = -1,
        leafStep: RawPathStep = .none
    ) throws -> UInt64 {
        let entry = entries[index]
        guard entry.tag == .number else {
            throw scalarError(expectedType, at: index, pathNode: pathNode, leafStep: leafStep)
        }
        if entry.flags != 0 {
            let start = Int(entry.a)
            let end = start &+ Int(entry.b)
            guard let (isNeg, mag) = JSONByteScanner.parseExactDecimalMagnitude(bytes: base, start: start, end: end) else {
                throw numberDataCorrupted(expectedType, at: index, pathNode: pathNode, leafStep: leafStep)
            }
            if isNeg && mag != 0 {
                throw numberDataCorrupted(expectedType, at: index, pathNode: pathNode, leafStep: leafStep)
            }
            return mag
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
        while p < end {
            let d = UInt64(base[p] &- 0x30)
            let (m1, o1) = mag.multipliedReportingOverflow(by: 10)
            let (m2, o2) = m1.addingReportingOverflow(d)
            if o1 || o2 {
                throw numberDataCorrupted(expectedType, at: index, pathNode: pathNode, leafStep: leafStep)
            }
            mag = m2
            p &+= 1
        }
        if isNeg && mag != 0 {
            throw numberDataCorrupted(expectedType, at: index, pathNode: pathNode, leafStep: leafStep)
        }
        return mag
    }

    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    @inline(never)
    func decodeInt128(
        at index: Int,
        pathNode: Int32 = -1,
        leafStep: RawPathStep = .none
    ) throws -> Int128 {
        let entry = entries[index]
        guard entry.tag == .number else {
            throw scalarError(Int128.self, at: index, pathNode: pathNode, leafStep: leafStep)
        }
        let isNeg: Bool
        var mag: UInt128 = 0
        if entry.flags != 0 {
            let start = Int(entry.a)
            let end = start &+ Int(entry.b)
            guard let parsed = JSONByteScanner.parseExactDecimalMagnitude128(bytes: base, start: start, end: end) else {
                throw numberDataCorrupted(Int128.self, at: index, pathNode: pathNode, leafStep: leafStep)
            }
            isNeg = parsed.isNegative
            mag = parsed.magnitude
        } else {
            var p = Int(entry.a)
            let end = p &+ Int(entry.b)
            if base[p] == 0x2D {
                isNeg = true
                p &+= 1
            } else {
                isNeg = false
            }
            while p < end {
                let d = UInt128(base[p] &- 0x30)
                let (m1, o1) = mag.multipliedReportingOverflow(by: 10)
                let (m2, o2) = m1.addingReportingOverflow(d)
                if o1 || o2 {
                    throw numberDataCorrupted(Int128.self, at: index, pathNode: pathNode, leafStep: leafStep)
                }
                mag = m2
                p &+= 1
            }
        }
        if isNeg {
            if mag == 0 { return 0 }
            if mag <= UInt128(Int128.max) { return -Int128(mag) }
            if mag == UInt128(Int128.max) &+ 1 { return Int128.min }
            throw numberDataCorrupted(Int128.self, at: index, pathNode: pathNode, leafStep: leafStep)
        }
        guard mag <= UInt128(Int128.max) else {
            throw numberDataCorrupted(Int128.self, at: index, pathNode: pathNode, leafStep: leafStep)
        }
        return Int128(mag)
    }

    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    @inline(never)
    func decodeUInt128(
        at index: Int,
        pathNode: Int32 = -1,
        leafStep: RawPathStep = .none
    ) throws -> UInt128 {
        let entry = entries[index]
        guard entry.tag == .number else {
            throw scalarError(UInt128.self, at: index, pathNode: pathNode, leafStep: leafStep)
        }
        let isNeg: Bool
        var mag: UInt128 = 0
        if entry.flags != 0 {
            let start = Int(entry.a)
            let end = start &+ Int(entry.b)
            guard let parsed = JSONByteScanner.parseExactDecimalMagnitude128(bytes: base, start: start, end: end) else {
                throw numberDataCorrupted(UInt128.self, at: index, pathNode: pathNode, leafStep: leafStep)
            }
            isNeg = parsed.isNegative
            mag = parsed.magnitude
        } else {
            var p = Int(entry.a)
            let end = p &+ Int(entry.b)
            if base[p] == 0x2D {
                isNeg = true
                p &+= 1
            } else {
                isNeg = false
            }
            while p < end {
                let d = UInt128(base[p] &- 0x30)
                let (m1, o1) = mag.multipliedReportingOverflow(by: 10)
                let (m2, o2) = m1.addingReportingOverflow(d)
                if o1 || o2 {
                    throw numberDataCorrupted(UInt128.self, at: index, pathNode: pathNode, leafStep: leafStep)
                }
                mag = m2
                p &+= 1
            }
        }
        if isNeg && mag != 0 {
            throw numberDataCorrupted(UInt128.self, at: index, pathNode: pathNode, leafStep: leafStep)
        }
        return mag
    }

    private struct ScannedDecimal {
        let start: Int
        let end: Int
        let mantissa: UInt64
        let sigDigits: Int
        let exp10: Int
        let isNegative: Bool
        let truncated: Bool
        let expOverflowed: Bool
    }

    @inline(__always)
    private func scanDecimalComponents(
        at index: Int,
        expectedType: Any.Type,
        pathNode: Int32,
        leafStep: RawPathStep
    ) throws -> ScannedDecimal {
        let entry = entries[index]
        guard entry.tag == .number else {
            throw scalarError(expectedType, at: index, pathNode: pathNode, leafStep: leafStep)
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

        var expOverflowed = false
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
                if parsedExp < 100_000_000 {
                    parsedExp = parsedExp &* 10 &+ Int(d)
                } else {
                    expOverflowed = true
                }
                p &+= 1
            }
            let (combined, ov) = exp10.addingReportingOverflow(expNeg ? -parsedExp : parsedExp)
            if ov { expOverflowed = true } else { exp10 = combined }
        }

        return ScannedDecimal(
            start: start,
            end: end,
            mantissa: mantissa,
            sigDigits: sigDigits,
            exp10: exp10,
            isNegative: isNegative,
            truncated: truncated,
            expOverflowed: expOverflowed
        )
    }

    @inline(__always)
    func decodeFloat(
        at index: Int,
        pathNode: Int32 = -1,
        leafStep: RawPathStep = .none
    ) throws -> Float {
        let dec = try scanDecimalComponents(at: index, expectedType: Float.self, pathNode: pathNode, leafStep: leafStep)
        do {
            return try JSONByteScanner.finalizeFloat(
                bytes: base,
                start: dec.start,
                end: dec.end,
                mantissa: dec.mantissa,
                sigDigits: dec.sigDigits,
                exp10: dec.exp10,
                isNegative: dec.isNegative,
                truncated: dec.truncated,
                expOverflowed: dec.expOverflowed
            )
        } catch {
            throw numberDataCorrupted(Float.self, at: index, pathNode: pathNode, leafStep: leafStep)
        }
    }

    @inline(__always)
    func decodeDouble(
        at index: Int,
        pathNode: Int32 = -1,
        leafStep: RawPathStep = .none
    ) throws -> Double {
        let dec = try scanDecimalComponents(at: index, expectedType: Double.self, pathNode: pathNode, leafStep: leafStep)
        do {
            return try JSONByteScanner.finalizeDouble(
                bytes: base,
                start: dec.start,
                end: dec.end,
                mantissa: dec.mantissa,
                sigDigits: dec.sigDigits,
                exp10: dec.exp10,
                isNegative: dec.isNegative,
                truncated: dec.truncated,
                expOverflowed: dec.expOverflowed
            )
        } catch {
            throw numberDataCorrupted(Double.self, at: index, pathNode: pathNode, leafStep: leafStep)
        }
    }

    mutating func decodeJSONValue(at index: Int) throws -> JSONValue {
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
                let val = try decodeJSONValue(at: valIdx)
                if let existing = dict.updateValue(val, forKey: key) {
                    dict[key] = existing
                }
                cur = nextIndex(after: valIdx)
            }
            return .object(dict)
        }
    }

    // MARK: - Single-Pass Raw-Buffer Tape Builder

    @inline(__always)
    static func build(
        bytes: UnsafePointer<UInt8>,
        byteCount: Int,
        initialEntries: UnsafeMutablePointer<TapeEntry>,
        initialCapacity: Int,
        ownsInitialEntries: Bool,
        inlineSlots: UnsafeMutablePointer<KeyedLookupSlot>,
        inlinePathNodes: UnsafeMutablePointer<PathNode>,
        maxDepth: Int
    ) throws -> JSONTape {
        var builder = TapeBuilder(
            bytes: bytes,
            count: byteCount,
            maxDepth: maxDepth,
            entries: initialEntries,
            entryCapacity: initialCapacity,
            ownsEntries: ownsInitialEntries
        )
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
            if builder.ownsEntries {
                free(builder.entries)
            }
            throw error
        }
        return JSONTape(
            base: bytes,
            byteCount: byteCount,
            entries: builder.entries,
            entryCount: builder.entryCount,
            ownsEntries: builder.ownsEntries,
            inlineSlots: inlineSlots,
            inlinePathNodes: inlinePathNodes,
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
    var ownsEntries: Bool

    init(
        bytes: UnsafePointer<UInt8>,
        count: Int,
        maxDepth: Int,
        entries: UnsafeMutablePointer<TapeEntry>,
        entryCapacity: Int,
        ownsEntries: Bool
    ) {
        self.bytes = bytes
        self.count = count
        self.maxDepth = maxDepth
        self.entries = entries
        self.entryCapacity = entryCapacity
        self.ownsEntries = ownsEntries
    }

    @inline(__always)
    mutating func append(_ entry: TapeEntry) {
        if entryCount == entryCapacity {
            grow()
        }
        entries[entryCount] = entry
        entryCount &+= 1
    }

    @inline(never)
    mutating func grow() {
        let newCap = JSONByteScanner.grownCapacity(current: entryCapacity, minCapacity: entryCapacity &+ 1, floor: 32)
        let (byteSize, overflow) = newCap.multipliedReportingOverflow(by: MemoryLayout<TapeEntry>.stride)
        guard !overflow else {
            fatalError("TapeBuilder capacity overflow")
        }
        if ownsEntries {
            guard let raw = realloc(entries, byteSize) else {
                fatalError("TapeBuilder reallocation failed")
            }
            entries = raw.assumingMemoryBound(to: TapeEntry.self)
        } else {
            guard let raw = malloc(byteSize) else {
                fatalError("TapeBuilder allocation failed")
            }
            memcpy(raw, entries, entryCount &* MemoryLayout<TapeEntry>.stride)
            entries = raw.assumingMemoryBound(to: TapeEntry.self)
            ownsEntries = true
        }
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
        JSONByteScanner.skipPlainASCII8(bytes: bytes, count: count, cursor: &cursor)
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
                    try validateUTF8Run()
                    if cursor < count && bytes[cursor] == 0x22 {
                        continue
                    }
                    break
                }
                cursor &+= 1
            }
        }
        throw DirectJSONError.unexpectedEndOfInput
    }

    mutating func validateEscape() throws {
        try JSONByteScanner.validateEscape(bytes: bytes, count: count, cursor: &cursor)
    }

    mutating func validateUTF8Run() throws {
        try JSONByteScanner.validateUTF8Run(bytes: bytes, count: count, cursor: &cursor)
    }

    mutating func scanNumber() throws {
        let start = cursor
        let isFloat = try JSONByteScanner.scanNumber(bytes: bytes, count: count, cursor: &cursor)
        append(TapeEntry(tag: .number, flags: isFloat ? 1 : 0, aux: 0, a: Int32(start), b: Int32(cursor &- start)))
    }
}

// MARK: - Decoder & Containers

private struct PopTapeDecoder: Decoder {
    let tape: UnsafeMutablePointer<JSONTape>
    let index: Int
    let depth: Int
    let pathNode: Int32
    let dateStrategy: PopJSONDecoder.DateDecodingStrategy
    let dataStrategy: PopJSONDecoder.DataDecodingStrategy
    var codingPath: [any CodingKey] { tape.pointee.materializeCodingPath(pathNode: pathNode) }
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        let entry = tape.pointee.entries[index]
        guard entry.tag == .object else {
            throw tape.pointee.scalarError([String: Any].self, at: index, pathNode: pathNode, leafStep: .none)
        }
        let memberCount = Int(entry.a)
        let lookupSlot: UnsafeMutablePointer<KeyedLookupSlot>?
        if memberCount > JSONTape.smallObjectKeyThreshold {
            lookupSlot = tape.pointee.acquireWideLookupSlot(forObject: index)
        } else {
            lookupSlot = nil
        }
        return KeyedDecodingContainer(PopTapeKeyedDecodingContainer<Key>(
            tape: tape,
            objectIndex: index,
            endIndex: Int(entry.b),
            memberCount: memberCount,
            bloom: entry.aux,
            depth: depth,
            pathNode: pathNode,
            lookupSlot: lookupSlot,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        ))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        let entry = tape.pointee.entries[index]
        guard entry.tag == .array else {
            throw tape.pointee.scalarError([Any].self, at: index, pathNode: pathNode, leafStep: .none)
        }
        return PopTapeUnkeyedDecodingContainer(
            tape: tape,
            arrayIndex: index,
            count: Int(entry.a),
            endIndex: Int(entry.b),
            depth: depth,
            pathNode: pathNode,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        PopTapeSingleValueDecodingContainer(
            tape: tape,
            index: index,
            depth: depth,
            pathNode: pathNode,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
    }

    @inline(__always)
    func unbox<T: Decodable>(_ type: T.Type, at idx: Int) throws -> T {
        let tag = tape.pointee.entries[idx].tag
        switch tag {
        case .object:
            if type == JSONValue.self {
                return try tape.pointee.decodeJSONValue(at: idx) as! T
            }
            if type == [String: JSONValue].self {
                return try decodeJSONValueDictionary(at: idx) as! T
            }
            if type == URL.self || type == Decimal.self {
                try throwSpecialTypeMismatch(type, found: "object")
            }
        case .array:
            if type == JSONValue.self {
                return try tape.pointee.decodeJSONValue(at: idx) as! T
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
            if type == Data.self, case .base64 = dataStrategy {
                try throwSpecialTypeMismatch(Data.self, found: "array")
            }
        case .string:
            if type == String.self {
                return try tape.pointee.decodeString(at: idx, pathNode: pathNode) as! T
            }
            if type == JSONValue.self {
                return JSONValue.string(try tape.pointee.decodeString(at: idx, pathNode: pathNode)) as! T
            }
            if type == URL.self {
                return try decodeURL(at: idx) as! T
            }
            if type == Data.self, case .base64 = dataStrategy {
                return try decodeBase64Data(at: idx) as! T
            }
            if type == Date.self, case .iso8601 = dateStrategy {
                return try decodeISO8601Date(at: idx) as! T
            }
        case .number:
            if type == Double.self {
                return try tape.pointee.decodeDouble(at: idx, pathNode: pathNode) as! T
            }
            if type == Int.self {
                return try tape.pointee.decodeSigned(Int.self, at: idx, pathNode: pathNode) as! T
            }
            if type == Int64.self {
                return try tape.pointee.decodeInt64(at: idx, pathNode: pathNode) as! T
            }
            if type == Float.self {
                return try tape.pointee.decodeFloat(at: idx, pathNode: pathNode) as! T
            }
            if #available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *) {
                if type == Int128.self {
                    return try tape.pointee.decodeInt128(at: idx, pathNode: pathNode) as! T
                }
                if type == UInt128.self {
                    return try tape.pointee.decodeUInt128(at: idx, pathNode: pathNode) as! T
                }
            }
            if type == JSONValue.self {
                return JSONValue.number(try tape.pointee.decodeDouble(at: idx, pathNode: pathNode)) as! T
            }
            if type == Date.self {
                return try decodeNumericDate(at: idx) as! T
            }
            if type == Decimal.self {
                return try decodeDecimal(at: idx) as! T
            }
        case .boolTrue:
            if type == Bool.self { return true as! T }
            if type == JSONValue.self { return JSONValue.bool(true) as! T }
        case .boolFalse:
            if type == Bool.self { return false as! T }
            if type == JSONValue.self { return JSONValue.bool(false) as! T }
        case .null:
            if type == JSONValue.self { return JSONValue.null as! T }
            if type == URL.self || type == Data.self || type == Date.self || type == Decimal.self {
                throw tape.pointee.scalarError(type, at: idx, pathNode: pathNode, leafStep: .none)
            }
        }

        if idx == index {
            return try T(from: self)
        }
        let child = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth,
            pathNode: pathNode,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        return try T(from: child)
    }

    @inline(never)
    private func throwSpecialTypeMismatch(_ type: Any.Type, found: StaticString) throws -> Never {
        throw DecodingError.typeMismatch(
            type,
            .init(codingPath: codingPath, debugDescription: "Expected scalar value for \(type), found \(found)")
        )
    }

    @inline(never)
    private func decodeURL(at idx: Int) throws -> URL {
        let str = try tape.pointee.decodeString(at: idx, pathNode: pathNode)
        guard let url = URL(string: str) else {
            throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "Invalid URL"))
        }
        return url
    }

    @inline(never)
    private func decodeBase64Data(at idx: Int) throws -> Data {
        let str = try tape.pointee.decodeString(at: idx, pathNode: pathNode)
        guard let data = Data(base64Encoded: str) else {
            throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "Invalid base64"))
        }
        return data
    }

    @inline(never)
    private func decodeISO8601Date(at idx: Int) throws -> Date {
        let str = try tape.pointee.decodeString(at: idx, pathNode: pathNode)
        if let date = try? Date.ISO8601FormatStyle().parse(str) {
            return date
        }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(str) {
            return date
        }
        throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "Invalid ISO8601 date"))
    }

    @inline(never)
    private func decodeNumericDate(at idx: Int) throws -> Date {
        switch dateStrategy {
        case .deferredToDate:
            return Date(timeIntervalSinceReferenceDate: try tape.pointee.decodeDouble(at: idx, pathNode: pathNode))
        case .secondsSince1970:
            return Date(timeIntervalSince1970: try tape.pointee.decodeDouble(at: idx, pathNode: pathNode))
        case .millisecondsSince1970:
            return Date(timeIntervalSince1970: try tape.pointee.decodeDouble(at: idx, pathNode: pathNode) / 1000.0)
        case .iso8601:
            throw DecodingError.typeMismatch(
                Date.self,
                .init(codingPath: codingPath, debugDescription: "Expected ISO8601 Date string")
            )
        }
    }

    @inline(never)
    private func decodeDecimal(at idx: Int) throws -> Decimal {
        let entry = tape.pointee.entries[idx]
        let str = String(
            decoding: UnsafeBufferPointer(start: tape.pointee.base.advanced(by: Int(entry.a)), count: Int(entry.b)),
            as: UTF8.self
        )
        guard let dec = Decimal(string: str, locale: Locale(identifier: "en_US_POSIX")), !dec.isNaN else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: codingPath, debugDescription: "Invalid Decimal number <\(str)>")
            )
        }
        return dec
    }

    private func decodeDoubleArray(at idx: Int) throws -> [Double] {
        let entry = tape.pointee.entries[idx]
        var out: [Double] = []
        out.reserveCapacity(Int(entry.a))
        var cur = idx &+ 1
        let end = Int(entry.b)
        var elemIdx = 0
        while cur < end {
            out.append(try tape.pointee.decodeDouble(at: cur, pathNode: pathNode, leafStep: .arrayIndex(elemIdx)))
            cur = tape.pointee.nextIndex(after: cur)
            elemIdx &+= 1
        }
        return out
    }

    private func decodeDoubleMatrix(at idx: Int) throws -> [[Double]] {
        let entry = tape.pointee.entries[idx]
        var out: [[Double]] = []
        out.reserveCapacity(Int(entry.a))
        var cur = idx &+ 1
        let end = Int(entry.b)
        var elemIdx = 0
        while cur < end {
            guard tape.pointee.entries[cur].tag == .array else {
                throw tape.pointee.scalarError([Double].self, at: cur, pathNode: pathNode, leafStep: .arrayIndex(elemIdx))
            }
            let savedNodes = tape.pointee.pathNodeCount
            let rowNode = tape.pointee.pushPathNode(parent: pathNode, step: .arrayIndex(elemIdx))
            defer { tape.pointee.pathNodeCount = savedNodes }
            let rowDecoder = PopTapeDecoder(
                tape: tape,
                index: cur,
                depth: depth &+ 1,
                pathNode: rowNode,
                dateStrategy: dateStrategy,
                dataStrategy: dataStrategy
            )
            out.append(try rowDecoder.decodeDoubleArray(at: cur))
            cur = tape.pointee.nextIndex(after: cur)
            elemIdx &+= 1
        }
        return out
    }

    private func decodeStringArray(at idx: Int) throws -> [String] {
        let entry = tape.pointee.entries[idx]
        var out: [String] = []
        out.reserveCapacity(Int(entry.a))
        var cur = idx &+ 1
        let end = Int(entry.b)
        var elemIdx = 0
        while cur < end {
            out.append(try tape.pointee.decodeString(at: cur, pathNode: pathNode, leafStep: .arrayIndex(elemIdx)))
            cur = tape.pointee.nextIndex(after: cur)
            elemIdx &+= 1
        }
        return out
    }

    private func decodeIntArray(at idx: Int) throws -> [Int] {
        let entry = tape.pointee.entries[idx]
        var out: [Int] = []
        out.reserveCapacity(Int(entry.a))
        var cur = idx &+ 1
        let end = Int(entry.b)
        var elemIdx = 0
        while cur < end {
            out.append(try tape.pointee.decodeSigned(Int.self, at: cur, pathNode: pathNode, leafStep: .arrayIndex(elemIdx)))
            cur = tape.pointee.nextIndex(after: cur)
            elemIdx &+= 1
        }
        return out
    }

    private func decodeJSONValueArray(at idx: Int) throws -> [JSONValue] {
        let entry = tape.pointee.entries[idx]
        var out: [JSONValue] = []
        out.reserveCapacity(Int(entry.a))
        var cur = idx &+ 1
        let end = Int(entry.b)
        while cur < end {
            out.append(try tape.pointee.decodeJSONValue(at: cur))
            cur = tape.pointee.nextIndex(after: cur)
        }
        return out
    }

    private func decodeJSONValueDictionary(at idx: Int) throws -> [String: JSONValue] {
        let entry = tape.pointee.entries[idx]
        var out: [String: JSONValue] = Dictionary(minimumCapacity: Int(entry.a))
        var cur = idx &+ 1
        let end = Int(entry.b)
        while cur < end {
            let k = try tape.pointee.decodeString(at: cur)
            let vIdx = cur &+ 1
            let val = try tape.pointee.decodeJSONValue(at: vIdx)
            if let existing = out.updateValue(val, forKey: k) {
                out[k] = existing
            }
            cur = tape.pointee.nextIndex(after: vIdx)
        }
        return out
    }
}

private struct PopTapeKeyedDecodingContainer<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let tape: UnsafeMutablePointer<JSONTape>
    let objectIndex: Int
    let endIndex: Int
    let memberCount: Int
    let bloom: UInt16
    let depth: Int
    let pathNode: Int32
    let lookupSlot: UnsafeMutablePointer<KeyedLookupSlot>?
    let dateStrategy: PopJSONDecoder.DateDecodingStrategy
    let dataStrategy: PopJSONDecoder.DataDecodingStrategy
    var codingPath: [any CodingKey] { tape.pointee.materializeCodingPath(pathNode: pathNode) }

    var allKeys: [Key] {
        var keys: [Key] = []
        keys.reserveCapacity(memberCount)
        let needDedup: Bool
        if let rawSlot = lookupSlot {
            let slot = rawSlot.pointee.objectIndex == objectIndex
                ? rawSlot
                : tape.pointee.acquireEvictedSlot(forObject: objectIndex)
            if !slot.pointee.tableBuilt {
                tape.pointee.buildKeyTable(
                    into: slot,
                    objectIndex: objectIndex,
                    endIndex: endIndex,
                    memberCount: memberCount
                )
            }
            needDedup = slot.pointee.hasDuplicates
        } else {
            needDedup = true
        }
        var cur = objectIndex &+ 1
        while cur < endIndex {
            if let name = try? tape.pointee.decodeString(at: cur), let k = Key(stringValue: name) {
                if !needDedup || findValueIndex(forKey: name) == (cur &+ 1) {
                    keys.append(k)
                }
            }
            cur = tape.pointee.nextIndex(after: cur &+ 1)
        }
        return keys
    }

    @inline(never)
    private func findValueIndexWide(
        slot rawSlot: UnsafeMutablePointer<KeyedLookupSlot>,
        utf8Base: UnsafePointer<UInt8>?,
        length len: Int,
        length32 len32: Int32,
        aux: UInt16
    ) -> Int? {
        let firstKeyIdx = objectIndex &+ 1
        let slot = rawSlot.pointee.objectIndex == objectIndex
            ? rawSlot
            : tape.pointee.acquireEvictedSlot(forObject: objectIndex)

        if !slot.pointee.tableBuilt {
            var steps = slot.pointee.linearSteps
            var cur = firstKeyIdx
            while cur < endIndex && steps < JSONTape.lazyHashStepBudget {
                let valIdx = cur &+ 1
                steps &+= 1
                if tape.pointee.keyEquals(at: cur, utf8Base: utf8Base, length: len, length32: len32, aux: aux) {
                    slot.pointee.linearSteps = steps
                    return valIdx
                }
                cur = tape.pointee.nextIndex(after: valIdx)
            }
            if cur >= endIndex {
                slot.pointee.linearSteps = steps
                return nil
            }
            tape.pointee.buildKeyTable(
                into: slot,
                objectIndex: objectIndex,
                endIndex: endIndex,
                memberCount: memberCount
            )
        }

        if !slot.pointee.hasDuplicates {
            let saved = slot.pointee.hint
            if saved >= firstKeyIdx && saved < endIndex
                && tape.pointee.keyEquals(at: saved, utf8Base: utf8Base, length: len, length32: len32, aux: aux) {
                let valIdx = saved &+ 1
                let next = tape.pointee.nextIndex(after: valIdx)
                slot.pointee.hint = next < endIndex ? next : firstKeyIdx
                return valIdx
            }
        }

        let table = slot.pointee.keyTable!
        let mask = slot.pointee.keyTableMask
        var bucket = Int(truncatingIfNeeded: hashUTF8Bytes(utf8Base, count: len)) & mask
        while true {
            let keyIdx = Int(table[bucket])
            if keyIdx < 0 {
                return nil
            }
            if tape.pointee.keyEquals(at: keyIdx, utf8Base: utf8Base, length: len, length32: len32, aux: aux) {
                let valIdx = keyIdx &+ 1
                if !slot.pointee.hasDuplicates {
                    let next = tape.pointee.nextIndex(after: valIdx)
                    slot.pointee.hint = next < endIndex ? next : firstKeyIdx
                }
                return valIdx
            }
            bucket = (bucket &+ 1) & mask
        }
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

            if let slot = lookupSlot {
                return findValueIndexWide(slot: slot, utf8Base: utf8Base, length: len, length32: len32, aux: aux)
            }

            // Small objects (<= 16 keys): tight linear scan from firstKeyIdx guarantees
            // deterministic first-occurrence matching with zero hint/hash overhead.
            var cur = firstKeyIdx
            while cur < endIndex {
                let valIdx = cur &+ 1
                if tape.pointee.keyEquals(at: cur, utf8Base: utf8Base, length: len, length32: len32, aux: aux) {
                    return valIdx
                }
                cur = tape.pointee.nextIndex(after: valIdx)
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
        let idx = try requireValueIndex(forKey: key)
        return tape.pointee.entries[idx].tag == .null
    }

    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool {
        let idx = try requireValueIndex(forKey: key)
        return try tape.pointee.decodeBool(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue))
    }

    func decode(_ type: String.Type, forKey key: Key) throws -> String {
        let idx = try requireValueIndex(forKey: key)
        return try tape.pointee.decodeString(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue))
    }

    func decode(_ type: Double.Type, forKey key: Key) throws -> Double {
        let idx = try requireValueIndex(forKey: key)
        return try tape.pointee.decodeDouble(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue))
    }

    func decode(_ type: Float.Type, forKey key: Key) throws -> Float {
        let idx = try requireValueIndex(forKey: key)
        return try tape.pointee.decodeFloat(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue))
    }

    func decode(_ type: Int.Type, forKey key: Key) throws -> Int { let idx = try requireValueIndex(forKey: key); return try tape.pointee.decodeSigned(Int.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { let idx = try requireValueIndex(forKey: key); return try tape.pointee.decodeSigned(Int8.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { let idx = try requireValueIndex(forKey: key); return try tape.pointee.decodeSigned(Int16.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { let idx = try requireValueIndex(forKey: key); return try tape.pointee.decodeSigned(Int32.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { let idx = try requireValueIndex(forKey: key); return try tape.pointee.decodeInt64(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { let idx = try requireValueIndex(forKey: key); return try tape.pointee.decodeUnsigned(UInt.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { let idx = try requireValueIndex(forKey: key); return try tape.pointee.decodeUnsigned(UInt8.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { let idx = try requireValueIndex(forKey: key); return try tape.pointee.decodeUnsigned(UInt16.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { let idx = try requireValueIndex(forKey: key); return try tape.pointee.decodeUnsigned(UInt32.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { let idx = try requireValueIndex(forKey: key); return try tape.pointee.decodeUInt64(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    func decode(_ type: Int128.Type, forKey key: Key) throws -> Int128 { let idx = try requireValueIndex(forKey: key); return try tape.pointee.decodeInt128(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    func decode(_ type: UInt128.Type, forKey key: Key) throws -> UInt128 { let idx = try requireValueIndex(forKey: key); return try tape.pointee.decodeUInt128(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }

    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
        let idx = try requireValueIndex(forKey: key)
        let savedNodes = tape.pointee.pathNodeCount
        let childNode = tape.pointee.pushPathNode(parent: pathNode, step: .keyIndex(Int32(idx &- 1), intValue: key.intValue))
        defer { tape.pointee.pathNodeCount = savedNodes }
        let decoder = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            pathNode: childNode,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        return try decoder.unbox(type, at: idx)
    }

    @inline(__always)
    private func presentValueIndex(forKey key: Key) -> Int? {
        guard let idx = findValueIndex(forKey: key.stringValue), tape.pointee.entries[idx].tag != .null else { return nil }
        return idx
    }

    // Complete set of single-lookup decodeIfPresent overloads.
    func decodeIfPresent(_ type: String.Type, forKey key: Key) throws -> String? {
        guard let idx = presentValueIndex(forKey: key) else { return nil }
        return try tape.pointee.decodeString(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue))
    }

    func decodeIfPresent(_ type: Bool.Type, forKey key: Key) throws -> Bool? {
        guard let idx = presentValueIndex(forKey: key) else { return nil }
        return try tape.pointee.decodeBool(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue))
    }

    func decodeIfPresent(_ type: Double.Type, forKey key: Key) throws -> Double? {
        guard let idx = presentValueIndex(forKey: key) else { return nil }
        return try tape.pointee.decodeDouble(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue))
    }

    func decodeIfPresent(_ type: Float.Type, forKey key: Key) throws -> Float? {
        guard let idx = presentValueIndex(forKey: key) else { return nil }
        return try tape.pointee.decodeFloat(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue))
    }

    func decodeIfPresent(_ type: Int.Type, forKey key: Key) throws -> Int? { guard let idx = presentValueIndex(forKey: key) else { return nil }; return try tape.pointee.decodeSigned(Int.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decodeIfPresent(_ type: Int8.Type, forKey key: Key) throws -> Int8? { guard let idx = presentValueIndex(forKey: key) else { return nil }; return try tape.pointee.decodeSigned(Int8.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decodeIfPresent(_ type: Int16.Type, forKey key: Key) throws -> Int16? { guard let idx = presentValueIndex(forKey: key) else { return nil }; return try tape.pointee.decodeSigned(Int16.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decodeIfPresent(_ type: Int32.Type, forKey key: Key) throws -> Int32? { guard let idx = presentValueIndex(forKey: key) else { return nil }; return try tape.pointee.decodeSigned(Int32.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decodeIfPresent(_ type: Int64.Type, forKey key: Key) throws -> Int64? { guard let idx = presentValueIndex(forKey: key) else { return nil }; return try tape.pointee.decodeInt64(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decodeIfPresent(_ type: UInt.Type, forKey key: Key) throws -> UInt? { guard let idx = presentValueIndex(forKey: key) else { return nil }; return try tape.pointee.decodeUnsigned(UInt.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decodeIfPresent(_ type: UInt8.Type, forKey key: Key) throws -> UInt8? { guard let idx = presentValueIndex(forKey: key) else { return nil }; return try tape.pointee.decodeUnsigned(UInt8.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decodeIfPresent(_ type: UInt16.Type, forKey key: Key) throws -> UInt16? { guard let idx = presentValueIndex(forKey: key) else { return nil }; return try tape.pointee.decodeUnsigned(UInt16.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decodeIfPresent(_ type: UInt32.Type, forKey key: Key) throws -> UInt32? { guard let idx = presentValueIndex(forKey: key) else { return nil }; return try tape.pointee.decodeUnsigned(UInt32.self, at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    func decodeIfPresent(_ type: UInt64.Type, forKey key: Key) throws -> UInt64? { guard let idx = presentValueIndex(forKey: key) else { return nil }; return try tape.pointee.decodeUInt64(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    func decodeIfPresent(_ type: Int128.Type, forKey key: Key) throws -> Int128? { guard let idx = presentValueIndex(forKey: key) else { return nil }; return try tape.pointee.decodeInt128(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    func decodeIfPresent(_ type: UInt128.Type, forKey key: Key) throws -> UInt128? { guard let idx = presentValueIndex(forKey: key) else { return nil }; return try tape.pointee.decodeUInt128(at: idx, pathNode: pathNode, leafStep: .keyIndex(Int32(idx &- 1), intValue: key.intValue)) }

    func decodeIfPresent<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T? {
        guard let idx = presentValueIndex(forKey: key) else { return nil }
        let savedNodes = tape.pointee.pathNodeCount
        let childNode = tape.pointee.pushPathNode(parent: pathNode, step: .keyIndex(Int32(idx &- 1), intValue: key.intValue))
        defer { tape.pointee.pathNodeCount = savedNodes }
        let decoder = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            pathNode: childNode,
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
        let childNode = tape.pointee.pushPathNode(parent: pathNode, step: .keyIndex(Int32(idx &- 1), intValue: key.intValue))
        let decoder = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            pathNode: childNode,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        return try decoder.container(keyedBy: type)
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
        let idx = try requireValueIndex(forKey: key)
        let childNode = tape.pointee.pushPathNode(parent: pathNode, step: .keyIndex(Int32(idx &- 1), intValue: key.intValue))
        let decoder = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            pathNode: childNode,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        return try decoder.unkeyedContainer()
    }

    func superDecoder() throws -> any Decoder {
        guard let idx = findValueIndex(forKey: "super") else {
            return PopNullDecoder(codingPath: tape.pointee.materializeCodingPath(pathNode: pathNode, appending: PopCodingKey.super))
        }
        let childNode = tape.pointee.pushPathNode(parent: pathNode, step: .keyIndex(Int32(idx &- 1)))
        return PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            pathNode: childNode,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
    }

    func superDecoder(forKey key: Key) throws -> any Decoder {
        guard let idx = findValueIndex(forKey: key.stringValue) else {
            return PopNullDecoder(codingPath: tape.pointee.materializeCodingPath(pathNode: pathNode, appending: key))
        }
        let childNode = tape.pointee.pushPathNode(parent: pathNode, step: .keyIndex(Int32(idx &- 1), intValue: key.intValue))
        return PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            pathNode: childNode,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
    }
}

/// Decoder representing a missing `super` / `superDecoder(forKey:)` key as JSON `null`
/// (matching `Foundation.JSONDecoder` and `JSONValueDecoder`), never falling back to the
/// enclosing subclass object.
private struct PopNullDecoder: Decoder {
    let codingPath: [any CodingKey]
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        throw DecodingError.valueNotFound(
            [String: Any].self,
            .init(codingPath: codingPath, debugDescription: "Cannot get keyed container -- found null value instead")
        )
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        throw DecodingError.valueNotFound(
            [Any].self,
            .init(codingPath: codingPath, debugDescription: "Cannot get unkeyed container -- found null value instead")
        )
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        PopNullSingleValueDecodingContainer(codingPath: codingPath)
    }
}

private struct PopNullSingleValueDecodingContainer: SingleValueDecodingContainer {
    let codingPath: [any CodingKey]

    func decodeNil() -> Bool { true }

    private func valueNotFound<T>(_ type: T.Type) -> DecodingError {
        DecodingError.valueNotFound(
            type,
            .init(codingPath: codingPath, debugDescription: "Expected \(type) value but found null instead")
        )
    }

    func decode(_ type: Bool.Type) throws -> Bool { throw valueNotFound(type) }
    func decode(_ type: String.Type) throws -> String { throw valueNotFound(type) }
    func decode(_ type: Double.Type) throws -> Double { throw valueNotFound(type) }
    func decode(_ type: Float.Type) throws -> Float { throw valueNotFound(type) }
    func decode(_ type: Int.Type) throws -> Int { throw valueNotFound(type) }
    func decode(_ type: Int8.Type) throws -> Int8 { throw valueNotFound(type) }
    func decode(_ type: Int16.Type) throws -> Int16 { throw valueNotFound(type) }
    func decode(_ type: Int32.Type) throws -> Int32 { throw valueNotFound(type) }
    func decode(_ type: Int64.Type) throws -> Int64 { throw valueNotFound(type) }
    func decode(_ type: UInt.Type) throws -> UInt { throw valueNotFound(type) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { throw valueNotFound(type) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { throw valueNotFound(type) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { throw valueNotFound(type) }
    func decode(_ type: UInt64.Type) throws -> UInt64 { throw valueNotFound(type) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    func decode(_ type: Int128.Type) throws -> Int128 { throw valueNotFound(type) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    func decode(_ type: UInt128.Type) throws -> UInt128 { throw valueNotFound(type) }
    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        if type == JSONValue.self {
            return JSONValue.null as! T
        }
        return try T(from: PopNullDecoder(codingPath: codingPath))
    }
}

private struct PopTapeUnkeyedDecodingContainer: UnkeyedDecodingContainer {
    let tape: UnsafeMutablePointer<JSONTape>
    let arrayIndex: Int
    let count: Int?
    let endIndex: Int
    let depth: Int
    let pathNode: Int32
    let dateStrategy: PopJSONDecoder.DateDecodingStrategy
    let dataStrategy: PopJSONDecoder.DataDecodingStrategy
    var codingPath: [any CodingKey] { tape.pointee.materializeCodingPath(pathNode: pathNode) }
    var currentIndex: Int = 0
    var tapeCursor: Int

    init(
        tape: UnsafeMutablePointer<JSONTape>,
        arrayIndex: Int,
        count: Int,
        endIndex: Int,
        depth: Int,
        pathNode: Int32,
        dateStrategy: PopJSONDecoder.DateDecodingStrategy,
        dataStrategy: PopJSONDecoder.DataDecodingStrategy
    ) {
        self.tape = tape
        self.arrayIndex = arrayIndex
        self.count = count
        self.endIndex = endIndex
        self.depth = depth
        self.pathNode = pathNode
        self.dateStrategy = dateStrategy
        self.dataStrategy = dataStrategy
        self.tapeCursor = arrayIndex &+ 1
    }

    var isAtEnd: Bool { tapeCursor >= endIndex }

    @inline(never)
    private func throwEndOfArray(_ type: Any.Type) throws -> Never {
        throw DecodingError.valueNotFound(
            type,
            .init(
                codingPath: tape.pointee.materializeCodingPath(pathNode: pathNode, leafStep: .arrayIndex(currentIndex)),
                debugDescription: "Unkeyed container is at end"
            )
        )
    }

    @inline(__always)
    private func peekValueIndex(for type: Any.Type) throws -> Int {
        guard tapeCursor < endIndex else {
            try throwEndOfArray(type)
        }
        return tapeCursor
    }

    @inline(__always)
    private mutating func advanceCursor(past idx: Int) {
        tapeCursor = tape.pointee.nextIndex(after: idx)
        currentIndex &+= 1
    }

    @inline(__always)
    private mutating func decodeCurrent<R>(_ body: (UnsafeMutablePointer<JSONTape>, Int, Int32, Int) throws -> R) throws -> R {
        let idx = try peekValueIndex(for: R.self)
        let result = try body(tape, idx, pathNode, currentIndex)
        advanceCursor(past: idx)
        return result
    }

    mutating func decodeNil() throws -> Bool {
        let idx = try peekValueIndex(for: Any?.self)
        if tape.pointee.entries[idx].tag == .null {
            tapeCursor &+= 1
            currentIndex &+= 1
            return true
        }
        return false
    }

    mutating func decode(_ type: Bool.Type) throws -> Bool {
        try decodeCurrent { try $0.pointee.decodeBool(at: $1, pathNode: $2, leafStep: .arrayIndex($3)) }
    }

    mutating func decode(_ type: String.Type) throws -> String {
        try decodeCurrent { try $0.pointee.decodeString(at: $1, pathNode: $2, leafStep: .arrayIndex($3)) }
    }

    mutating func decode(_ type: Double.Type) throws -> Double {
        try decodeCurrent { try $0.pointee.decodeDouble(at: $1, pathNode: $2, leafStep: .arrayIndex($3)) }
    }

    mutating func decode(_ type: Float.Type) throws -> Float {
        try decodeCurrent { try $0.pointee.decodeFloat(at: $1, pathNode: $2, leafStep: .arrayIndex($3)) }
    }

    mutating func decode(_ type: Int.Type) throws -> Int { try decodeCurrent { try $0.pointee.decodeSigned(Int.self, at: $1, pathNode: $2, leafStep: .arrayIndex($3)) } }
    mutating func decode(_ type: Int8.Type) throws -> Int8 { try decodeCurrent { try $0.pointee.decodeSigned(Int8.self, at: $1, pathNode: $2, leafStep: .arrayIndex($3)) } }
    mutating func decode(_ type: Int16.Type) throws -> Int16 { try decodeCurrent { try $0.pointee.decodeSigned(Int16.self, at: $1, pathNode: $2, leafStep: .arrayIndex($3)) } }
    mutating func decode(_ type: Int32.Type) throws -> Int32 { try decodeCurrent { try $0.pointee.decodeSigned(Int32.self, at: $1, pathNode: $2, leafStep: .arrayIndex($3)) } }
    mutating func decode(_ type: Int64.Type) throws -> Int64 { try decodeCurrent { try $0.pointee.decodeInt64(at: $1, pathNode: $2, leafStep: .arrayIndex($3)) } }
    mutating func decode(_ type: UInt.Type) throws -> UInt { try decodeCurrent { try $0.pointee.decodeUnsigned(UInt.self, at: $1, pathNode: $2, leafStep: .arrayIndex($3)) } }
    mutating func decode(_ type: UInt8.Type) throws -> UInt8 { try decodeCurrent { try $0.pointee.decodeUnsigned(UInt8.self, at: $1, pathNode: $2, leafStep: .arrayIndex($3)) } }
    mutating func decode(_ type: UInt16.Type) throws -> UInt16 { try decodeCurrent { try $0.pointee.decodeUnsigned(UInt16.self, at: $1, pathNode: $2, leafStep: .arrayIndex($3)) } }
    mutating func decode(_ type: UInt32.Type) throws -> UInt32 { try decodeCurrent { try $0.pointee.decodeUnsigned(UInt32.self, at: $1, pathNode: $2, leafStep: .arrayIndex($3)) } }
    mutating func decode(_ type: UInt64.Type) throws -> UInt64 { try decodeCurrent { try $0.pointee.decodeUInt64(at: $1, pathNode: $2, leafStep: .arrayIndex($3)) } }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    mutating func decode(_ type: Int128.Type) throws -> Int128 { try decodeCurrent { try $0.pointee.decodeInt128(at: $1, pathNode: $2, leafStep: .arrayIndex($3)) } }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    mutating func decode(_ type: UInt128.Type) throws -> UInt128 { try decodeCurrent { try $0.pointee.decodeUInt128(at: $1, pathNode: $2, leafStep: .arrayIndex($3)) } }

    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let idx = try peekValueIndex(for: type)
        let savedNodes = tape.pointee.pathNodeCount
        let childNode = tape.pointee.pushPathNode(parent: pathNode, step: .arrayIndex(currentIndex))
        defer { tape.pointee.pathNodeCount = savedNodes }
        let decoder = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            pathNode: childNode,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        let result = try decoder.unbox(type, at: idx)
        advanceCursor(past: idx)
        return result
    }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type
    ) throws -> KeyedDecodingContainer<NestedKey> {
        let idx = try peekValueIndex(for: KeyedDecodingContainer<NestedKey>.self)
        let childNode = tape.pointee.pushPathNode(parent: pathNode, step: .arrayIndex(currentIndex))
        let decoder = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            pathNode: childNode,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        let result = try decoder.container(keyedBy: type)
        advanceCursor(past: idx)
        return result
    }

    mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
        let idx = try peekValueIndex(for: (any UnkeyedDecodingContainer).self)
        let childNode = tape.pointee.pushPathNode(parent: pathNode, step: .arrayIndex(currentIndex))
        let decoder = PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            pathNode: childNode,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        let result = try decoder.unkeyedContainer()
        advanceCursor(past: idx)
        return result
    }

    mutating func superDecoder() throws -> any Decoder {
        let idx = try peekValueIndex(for: (any Decoder).self)
        let childNode = tape.pointee.pushPathNode(parent: pathNode, step: .arrayIndex(currentIndex))
        advanceCursor(past: idx)
        return PopTapeDecoder(
            tape: tape,
            index: idx,
            depth: depth &+ 1,
            pathNode: childNode,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
    }
}

private struct PopTapeSingleValueDecodingContainer: SingleValueDecodingContainer {
    let tape: UnsafeMutablePointer<JSONTape>
    let index: Int
    let depth: Int
    let pathNode: Int32
    let dateStrategy: PopJSONDecoder.DateDecodingStrategy
    let dataStrategy: PopJSONDecoder.DataDecodingStrategy
    var codingPath: [any CodingKey] { tape.pointee.materializeCodingPath(pathNode: pathNode) }

    func decodeNil() -> Bool { tape.pointee.entries[index].tag == .null }

    func decode(_ type: Bool.Type) throws -> Bool { try tape.pointee.decodeBool(at: index, pathNode: pathNode) }
    func decode(_ type: String.Type) throws -> String { try tape.pointee.decodeString(at: index, pathNode: pathNode) }
    func decode(_ type: Double.Type) throws -> Double { try tape.pointee.decodeDouble(at: index, pathNode: pathNode) }
    func decode(_ type: Float.Type) throws -> Float { try tape.pointee.decodeFloat(at: index, pathNode: pathNode) }

    func decode(_ type: Int.Type) throws -> Int { try tape.pointee.decodeSigned(Int.self, at: index, pathNode: pathNode) }
    func decode(_ type: Int8.Type) throws -> Int8 { try tape.pointee.decodeSigned(Int8.self, at: index, pathNode: pathNode) }
    func decode(_ type: Int16.Type) throws -> Int16 { try tape.pointee.decodeSigned(Int16.self, at: index, pathNode: pathNode) }
    func decode(_ type: Int32.Type) throws -> Int32 { try tape.pointee.decodeSigned(Int32.self, at: index, pathNode: pathNode) }
    func decode(_ type: Int64.Type) throws -> Int64 { try tape.pointee.decodeInt64(at: index, pathNode: pathNode) }
    func decode(_ type: UInt.Type) throws -> UInt { try tape.pointee.decodeUnsigned(UInt.self, at: index, pathNode: pathNode) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try tape.pointee.decodeUnsigned(UInt8.self, at: index, pathNode: pathNode) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try tape.pointee.decodeUnsigned(UInt16.self, at: index, pathNode: pathNode) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try tape.pointee.decodeUnsigned(UInt32.self, at: index, pathNode: pathNode) }
    func decode(_ type: UInt64.Type) throws -> UInt64 { try tape.pointee.decodeUInt64(at: index, pathNode: pathNode) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    func decode(_ type: Int128.Type) throws -> Int128 { try tape.pointee.decodeInt128(at: index, pathNode: pathNode) }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
    func decode(_ type: UInt128.Type) throws -> UInt128 { try tape.pointee.decodeUInt128(at: index, pathNode: pathNode) }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let decoder = PopTapeDecoder(
            tape: tape,
            index: index,
            depth: depth,
            pathNode: pathNode,
            dateStrategy: dateStrategy,
            dataStrategy: dataStrategy
        )
        return try decoder.unbox(type, at: index)
    }
}
