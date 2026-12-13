import Foundation
import PopJSON
import Testing

@Suite struct PopJSONCodecAndFloatTests {
    // MARK: - Eisel-Lemire Bit-Exact Float Parsing

    @Test func eiselLemireMatchesStdlibAcrossHardAndRandomFloats() throws {
        let hardLiterals = [
            "0.0", "-0.0", "1.0", "-1.0",
            "0.1", "0.2", "0.3", "0.12345678901234567",
            "18014398509481984.0", "9007199254740993.0", "9007199254740992.0",
            "18014398509481985.0", "4503599627370497e-1", "36028797018963968e-1",
            "72057594037927936e-2", "2.2250738585072014e-308", "2.225073858507201e-308",
            "1.7976931348623157e308", "5e-324", "2.5e-324", "1e-325", "1e-400",
            "3.1415926535897932384626433832795",
            "-141.00123456789012", "41.676555999912345",
            "99999999999999999999", "99999999999999999999.9999999",
            "1.0000000000000000000000000001",
            "0.0000000000000000000000001e30",
            "0.0e99999",
            "-0.0e-99999",
        ]

        for lit in hardLiterals {
            let expected = try #require(Double(lit))
            let parsed = try JSONValue.decode(fromUTF8: lit)
            guard case .number(let got) = parsed else {
                Issue.record("Expected number for \(lit)")
                continue
            }
            #expect(got.bitPattern == expected.bitPattern, "JSONValue mismatch for \(lit): \(got) vs \(expected)")

            let viaPopDecoder = try PopJSONDecoder().decode(Double.self, from: Data(lit.utf8))
            #expect(viaPopDecoder.bitPattern == expected.bitPattern, "PopJSONDecoder mismatch for \(lit)")
        }

        // 10,000 deterministic pseudo-random doubles across full exponent range
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func nextRand() -> UInt64 {
            state ^= state >> 12
            state ^= state << 25
            state ^= state >> 27
            return state &* 0x2545_F491_4F6C_DD1D
        }

        var jsonArray = "["
        var expectedValues: [Double] = []
        expectedValues.reserveCapacity(10_000)
        for i in 0..<10_000 {
            let r = nextRand()
            let neg = (r & 1) == 1
            let mant = (nextRand() % 9_999_999_999_999_999_999) + 1
            let exp = Int(nextRand() % 580) - 290
            let s = "\(neg ? "-" : "")\(mant)e\(exp)"
            if let d = Double(s), d.isFinite {
                if !expectedValues.isEmpty { jsonArray.append(",") }
                jsonArray.append(s)
                expectedValues.append(d)
            }
            _ = i
        }
        jsonArray.append("]")

        let data = Data(jsonArray.utf8)
        let decodedDirect = try data.withUnsafeBytes { raw -> [Double] in
            var scratch = DirectJSONScratch()
            return try DirectJSONParser.withRootParser(from: raw, scratch: &scratch) { parser in
                var out: [Double] = []
                out.reserveCapacity(expectedValues.count)
                try parser.forEachArrayElement(depth: 0) { p in
                    out.append(try p.readDouble())
                }
                return out
            }
        }
        let decodedPop = try PopJSONDecoder().decode([Double].self, from: data)
        #expect(decodedDirect.count == expectedValues.count)
        #expect(decodedPop.count == expectedValues.count)
        for i in 0..<expectedValues.count {
            #expect(decodedDirect[i].bitPattern == expectedValues[i].bitPattern, "Direct mismatch at \(i)")
            #expect(decodedPop[i].bitPattern == expectedValues[i].bitPattern, "PopJSONDecoder mismatch at \(i)")
        }
    }

    // MARK: - DirectJSONWriter & SWAR Escaping

    @Test func writerHandlesControlCharsUTF8AndBoundaryLengths() throws {
        var controlChars = ""
        for code in 0..<0x20 {
            controlChars.append(Character(UnicodeScalar(code)!))
        }
        let cases: [String] = [
            "",
            "a",
            "1234567",
            "12345678",
            "123456789",
            "1234567890123456",
            "12345678901234567",
            "plain_ascii_longer_than_32_bytes_for_swar_loop_coverage_0123456789",
            "quote\"and\\slash/and\nnewline\ttab\rCR",
            controlChars,
            "中文测试 🚀🎉 with \"quotes\" and \\backslashes\\ after long ascii prefix 0123456789abcdef",
        ]

        let value: JSONValue = .object([
            "strings": .array(cases.map { .string($0) }),
            "ints": .array([.number(0), .number(-1), .number(42), .number(9007199254740991)]),
            "floats": .array([.number(0.125), .number(-141.0012345678), .number(1.25e-18)]),
            "bools": .array([.bool(true), .bool(false), .null]),
        ])

        let encoded = try value.encodeDirect(sortedKeys: true)
        let roundTripFoundation = try JSONDecoder().decode(JSONValue.self, from: encoded)
        let roundTripDirect = try JSONValue.decode(from: encoded)
        #expect(roundTripFoundation == value)
        #expect(roundTripDirect == value)
    }

    // MARK: - PopJSONEncoder / PopJSONDecoder Codable Compatibility

    private enum Kind: String, Codable, Equatable { case alpha, beta }

    private enum Shape: Codable, Equatable {
        case circle(radius: Double)
        case labelled(String, Int)
        case empty
    }

    private struct Leaf: Codable, Equatable {
        var name: String
        var count: Int
        var ratio: Double
        var flag: Bool
        var optional: String?
        var explicitNil: Int?
    }

    private struct Sample: Codable, Equatable {
        var leaf: Leaf
        var leaves: [Leaf]
        var kind: Kind
        var shapes: [Shape]
        var map: [String: [Int]]
        var intKeyed: [Int: String]
        var nested: [[String?]]
        var date: Date
        var data: Data
        var url: URL
        var unsigned: UInt64
        var minInt64: Int64
        var maxInt64: Int64
        var negative: Int8
        var float: Float
        var json: JSONValue
        var set: Set<String>
    }

    private final class Manual: Codable, Equatable {
        let id: Int
        let tags: [String]
        let base: String
        let point: (x: Int, y: Int)

        init(id: Int, tags: [String], base: String, point: (x: Int, y: Int)) {
            self.id = id
            self.tags = tags
            self.base = base
            self.point = point
        }

        enum CodingKeys: String, CodingKey { case id, inner, base }
        enum InnerKeys: String, CodingKey { case tags, point }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            var inner = container.nestedContainer(keyedBy: InnerKeys.self, forKey: .inner)
            var tagsContainer = inner.nestedUnkeyedContainer(forKey: .tags)
            for tag in tags { try tagsContainer.encode(tag) }
            var pointContainer = inner.nestedUnkeyedContainer(forKey: .point)
            var pair = pointContainer.nestedUnkeyedContainer()
            try pair.encode(point.x)
            try pair.encode(point.y)
            try base.encode(to: container.superEncoder(forKey: .base))
            try base.encode(to: container.superEncoder())
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(Int.self, forKey: .id)
            let inner = try container.nestedContainer(keyedBy: InnerKeys.self, forKey: .inner)
            var tagsContainer = try inner.nestedUnkeyedContainer(forKey: .tags)
            var tags: [String] = []
            while !tagsContainer.isAtEnd { tags.append(try tagsContainer.decode(String.self)) }
            self.tags = tags
            var pointContainer = try inner.nestedUnkeyedContainer(forKey: .point)
            var pair = try pointContainer.nestedUnkeyedContainer()
            point = (try pair.decode(Int.self), try pair.decode(Int.self))
            base = try String(from: container.superDecoder(forKey: .base))
            #expect(try String(from: container.superDecoder()) == base)
        }

        static func == (lhs: Manual, rhs: Manual) -> Bool {
            lhs.id == rhs.id && lhs.tags == rhs.tags && lhs.base == rhs.base && lhs.point == rhs.point
        }
    }

    @Test func popJSONEncoderAndDecoderMatchFoundation() throws {
        let sample = Sample(
            leaf: Leaf(name: "a", count: 3, ratio: 0.25, flag: true, optional: nil, explicitNil: nil),
            leaves: [
                Leaf(name: "b\"c\\d\ne", count: -7, ratio: 1e300, flag: false, optional: "x", explicitNil: 4),
                Leaf(name: "", count: 0, ratio: -0.5, flag: true, optional: "", explicitNil: nil),
            ],
            kind: .beta,
            shapes: [.circle(radius: 2.5), .labelled("l", 9), .empty],
            map: ["one": [1], "none": []],
            intKeyed: [1: "one", -2: "minus two"],
            nested: [["a", nil], [], [nil]],
            date: Date(timeIntervalSinceReferenceDate: 812_345_678.125),
            data: Data([0, 1, 2, 250, 255]),
            url: URL(string: "https://example.com/a%20b?c=d#e")!,
            unsigned: UInt64.max,
            minInt64: Int64.min,
            maxInt64: Int64.max,
            negative: -128,
            float: 1.5,
            json: .object(["k": .array([.null, .bool(true), .number(2.5), .string("s")])]),
            set: ["x", "y"]
        )

        let popEncoded = try PopJSONEncoder().encode(sample)
        let foundationEncoded = try JSONEncoder().encode(sample)

        // PopJSONEncoder output decodes identically with Foundation.JSONDecoder & PopJSONDecoder
        #expect(try JSONDecoder().decode(Sample.self, from: popEncoded) == sample)
        #expect(try PopJSONDecoder().decode(Sample.self, from: popEncoded) == sample)

        // Foundation.JSONEncoder output decodes identically with PopJSONDecoder
        #expect(try PopJSONDecoder().decode(Sample.self, from: foundationEncoded) == sample)

        // Manual nested containers & superEncoder/superDecoder
        let manual = Manual(id: 7, tags: ["first", "second"], base: "root", point: (x: 3, y: 4))
        let manualPopData = try PopJSONEncoder().encode(manual)
        let manualFoundationData = try JSONEncoder().encode(manual)
        #expect(try JSONDecoder().decode(Manual.self, from: manualPopData) == manual)
        #expect(try PopJSONDecoder().decode(Manual.self, from: manualPopData) == manual)
        #expect(try PopJSONDecoder().decode(Manual.self, from: manualFoundationData) == manual)
    }

    @Test func popJSONEncoderRejectsNonFiniteFloats() {
        #expect(throws: EncodingError.self) {
            _ = try PopJSONEncoder().encode([Double.nan])
        }
        #expect(throws: EncodingError.self) {
            _ = try PopJSONEncoder().encode([Double.infinity])
        }
    }

    @Test func ryuDoubleRoundTripsTenThousandRandomAndEdgeFloats() throws {
        var values: [Double] = [
            0.0, -0.0, 1.0, -1.0, 0.1, 0.2, 0.3, 0.0001, 0.00001, 1e-4, 1e-5,
            1e15, 1e16, 1e20, 1e22, 1e23, 1e-308, 2.2250738585072014e-308,
            5e-324, 1.7976931348623157e308, -1.7976931348623157e308,
            -141.0012345678, 41.6765559999, 3.141592653589793,
            9007199254740992.0, 9007199254740993.0,
        ]
        var state: UInt64 = 0xD1B5_4A32_D192_ED03
        for _ in 0..<10_000 {
            state ^= state >> 12
            state ^= state << 25
            state ^= state >> 27
            let bits = state &* 0x2545_F491_4F6C_DD1D
            let d = Double(bitPattern: bits)
            if d.isFinite {
                values.append(d)
            }
        }
        let encoded = try PopJSONEncoder().encode(values)
        let decoded = try PopJSONDecoder().decode([Double].self, from: encoded)
        #expect(decoded.count == values.count)
        for i in 0..<values.count {
            #expect(decoded[i].bitPattern == values[i].bitPattern, "Ryu round-trip mismatch at \(i): \(values[i]) vs \(decoded[i])")
        }
    }

    private final class DeepNode: Codable, Equatable {
        let depth: Int
        let note: String
        let child: DeepNode?

        init(depth: Int, note: String, child: DeepNode?) {
            self.depth = depth
            self.note = note
            self.child = child
        }

        static func == (lhs: DeepNode, rhs: DeepNode) -> Bool {
            lhs.depth == rhs.depth && lhs.note == rhs.note && lhs.child == rhs.child
        }
    }

    @Test func deepNestingAndEscapedStringBoundaryPaths() throws {
        // Depth 80 exercises both PopJSONEncoder's >64 overflowScopes and PopJSONDecoder's >32 overflowHints.
        var node: DeepNode? = nil
        for d in stride(from: 80, through: 1, by: -1) {
            let note = d == 40
                ? String(repeating: "long_escaped_\\\"segment\\\"\\n", count: 32) // > 256 bytes (heap scratch)
                : "日本語テキスト🔥\"q\"\\\(d)" // <= 256 bytes (stack scratch) + multibyte UTF-8 run
            node = DeepNode(depth: d, note: note, child: node)
        }
        let root = try #require(node)
        let encoded = try PopJSONEncoder().encode(root)
        #expect(try JSONDecoder().decode(DeepNode.self, from: encoded) == root)
        #expect(try PopJSONDecoder().decode(DeepNode.self, from: encoded) == root)

        // Small JSON (<= 256 bytes) exercises stack-allocated TapeEntry + stack escaped-string scratch.
        let small = DeepNode(depth: 1, note: "東京タワー🗼 \"quote\"\nline2", child: nil)
        let smallData = try PopJSONEncoder().encode(small)
        #expect(smallData.count <= 256)
        #expect(try PopJSONDecoder().decode(DeepNode.self, from: smallData) == small)
        #expect(try JSONDecoder().decode(DeepNode.self, from: smallData) == small)

        // Reject invalid UTF-8 bytes embedded inside a valid CJK run.
        var badUTF8 = Data(#"{"depth":1,"note":"日本語"#.utf8)
        badUTF8.append(contentsOf: [0xE3, 0x81, 0x20]) // truncated 3-byte sequence
        badUTF8.append(contentsOf: #"テスト"}"#.utf8)
        #expect(throws: DirectJSONError.invalidUTF8) {
            _ = try PopJSONDecoder().decode(DeepNode.self, from: badUTF8)
        }
        #expect(throws: DirectJSONError.invalidUTF8) {
            _ = try JSONValue.decode(from: badUTF8)
        }
    }

    @Test func writerSafeReuseDecimalPrecisionEscapeSlashesAndSendable() throws {
        // 1. DirectJSONWriter can be safely reused after finishData() without UAF.
        let writer = DirectJSONWriter(initialCapacity: 64)
        writer.writeString("first")
        let first = writer.finishData()
        #expect(String(decoding: first, as: UTF8.self) == #""first""#)

        writer.writeString("second/value")
        let second = writer.finishData()
        #expect(String(decoding: second, as: UTF8.self) == #""second/value""#)
        #expect(String(decoding: first, as: UTF8.self) == #""first""#)

        // 2. High-precision Decimal round-trip & NaN rejection.
        struct Amount: Codable, Equatable {
            let exact: Decimal
        }
        let precise = try #require(Decimal(string: "12345678901234567890.123456789", locale: Locale(identifier: "en_US_POSIX")))
        let amount = Amount(exact: precise)
        let encodedDecimal = try PopJSONEncoder().encode(amount)
        #expect(try PopJSONDecoder().decode(Amount.self, from: encodedDecimal) == amount)
        #expect(try JSONDecoder().decode(Amount.self, from: encodedDecimal) == amount)
        #expect(throws: EncodingError.self) {
            _ = try PopJSONEncoder().encode(Amount(exact: .nan))
        }

        // 3. escapeSlashes across both short (<= 24) and long (> 24) strings & keys.
        var slashEncoder = PopJSONEncoder()
        slashEncoder.outputFormatting = [.escapeSlashes]
        let slashPayload = [
            "a/b": "c/d",
            "long/key/exceeding/twenty/four/bytes": "long/value/with/multiple/slashes/0123456789/end",
        ]
        let slashData = try slashEncoder.encode(slashPayload)
        let slashText = String(decoding: slashData, as: UTF8.self)
        #expect(slashText.contains(#"a\/b"#))
        #expect(slashText.contains(#"c\/d"#))
        #expect(slashText.contains(#"long\/key\/exceeding\/twenty\/four\/bytes"#))
        #expect(slashText.contains(#"long\/value\/with\/multiple\/slashes\/0123456789\/end"#))
        #expect(try PopJSONDecoder().decode([String: String].self, from: slashData) == slashPayload)
        #expect(try JSONDecoder().decode([String: String].self, from: slashData) == slashPayload)

        // 4. Compile-time Sendable check for JSONValueEncoder / JSONValueDecoder.
        func requireSendable<T: Sendable>(_: T) {}
        requireSendable(JSONValueEncoder())
        requireSendable(JSONValueDecoder())
    }

    @Test func adversarialFloatExponentsSpecialTypesAndCodableEdgeCases() throws {
        // 1. Exponent truncation attack: 1e+10005 * 1e-100000 = 1e-89995 == 0.0 (not 1e-14!).
        let hugeUnderflow = "1" + String(repeating: "0", count: 10_005) + "e-100000"
        let hugeUnderflowData = Data(hugeUnderflow.utf8)
        #expect(try PopJSONDecoder().decode(Double.self, from: hugeUnderflowData) == 0.0)
        if case .number(let v) = try JSONValue.decode(from: hugeUnderflowData) {
            #expect(v == 0.0)
        } else {
            Issue.record("Expected number for hugeUnderflow")
        }
        let directUnderflow: Double = try hugeUnderflowData.withUnsafeBytes { raw in
            var scratch = DirectJSONScratch()
            return try DirectJSONParser.withRootParser(from: raw, scratch: &scratch) { try $0.readDouble() }
        }
        #expect(directUnderflow == 0.0)

        // Exact cancellation: 10^10005 * 10^-10005 == 1.0.
        let hugeCancel = "1" + String(repeating: "0", count: 10_005) + "e-10005"
        #expect(try PopJSONDecoder().decode(Double.self, from: Data(hugeCancel.utf8)) == 1.0)
        if case .number(let v) = try JSONValue.decode(fromUTF8: hugeCancel) {
            #expect(v == 1.0)
        } else {
            Issue.record("Expected number for hugeCancel")
        }

        // 2. Wrong-tag fail-closed for URL, Data(.base64), Decimal, Date(.iso8601).
        let popDec = PopJSONDecoder()
        #expect(throws: DecodingError.self) {
            _ = try popDec.decode(URL.self, from: Data(#"{"relative":"https://example.com"}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try popDec.decode(Data.self, from: Data("[1,2,3]".utf8))
        }
        var deferredDataDec = PopJSONDecoder()
        deferredDataDec.dataDecodingStrategy = .deferredToData
        #expect(try deferredDataDec.decode(Data.self, from: Data("[1,2,3]".utf8)) == Data([1, 2, 3]))

        #expect(throws: DecodingError.self) {
            _ = try popDec.decode(Decimal.self, from: Data(#"{"_exponent":0}"#.utf8))
        }

        var isoPopDec = PopJSONDecoder()
        isoPopDec.dateDecodingStrategy = .iso8601
        let isoFoundDec = JSONDecoder()
        isoFoundDec.dateDecodingStrategy = .iso8601
        for sample in [#""2026-01-01T00:00:00Z""#, #""2026-01-01T00:00:00.123Z""#] {
            let d = Data(sample.utf8)
            let popDate = try isoPopDec.decode(Date.self, from: d)
            let foundDate = try isoFoundDec.decode(Date.self, from: d)
            #expect(popDate == foundDate)
        }
        #expect(throws: Error.self) {
            _ = try isoPopDec.decode(Date.self, from: Data("123".utf8))
        }

        // 3. Negative zero for UInt64, Int64, and Double sign bit.
        #expect(try popDec.decode(UInt64.self, from: Data("-0".utf8)) == 0)
        #expect(try popDec.decode(Int64.self, from: Data("-0".utf8)) == 0)
        #expect(throws: Error.self) {
            _ = try popDec.decode(UInt64.self, from: Data("-1".utf8))
        }
        #expect(try popDec.decode(Double.self, from: Data("-0.0".utf8)).bitPattern == (-0.0).bitPattern)

        // 4. Unkeyed decodeNil() at end of array throws DecodingError.valueNotFound.
        struct UnkeyedEndProbe: Decodable {
            init(from decoder: Decoder) throws {
                var c = try decoder.unkeyedContainer()
                _ = try c.decodeNil()
            }
        }
        #expect(throws: DecodingError.self) {
            _ = try popDec.decode(UnkeyedEndProbe.self, from: Data("[]".utf8))
        }

        // 5. Extreme IEEE-754 boundary floats round-trip bit-exactly via Ryu + Eisel-Lemire.
        let extremeDoubles: [Double] = [
            0.0, -0.0,
            Double.leastNonzeroMagnitude, -Double.leastNonzeroMagnitude,
            Double.leastNormalMagnitude, -Double.leastNormalMagnitude,
            Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude,
            (1.0).nextDown, (1.0).nextUp,
            9.999999999999998e+307,
        ]
        let extremeData = try PopJSONEncoder().encode(extremeDoubles)
        let extremeDecoded = try popDec.decode([Double].self, from: extremeData)
        #expect(extremeDecoded.count == extremeDoubles.count)
        for i in 0..<extremeDoubles.count {
            #expect(extremeDecoded[i].bitPattern == extremeDoubles[i].bitPattern)
        }

        // 6. Empty key, escaped keys, empty structs, and duplicate key parity with Foundation.
        let trickyKeys = Data(#"{"":1,"a\u0062":2,"x\"y":3}"#.utf8)
        #expect(try popDec.decode([String: Int].self, from: trickyKeys) == ["": 1, "ab": 2, "x\"y": 3])

        struct Dup: Decodable, Equatable { let a: Int }
        let dupData = Data(#"{"a":1,"a":2}"#.utf8)
        let dupStructPop = try popDec.decode(Dup.self, from: dupData)
        let dupStructFound = try JSONDecoder().decode(Dup.self, from: dupData)
        #expect(dupStructPop == dupStructFound)
        // PopJSONDecoder resolves first occurrence consistently across structs and Dictionaries (matching Foundation.JSONDecoder),
        // while JSONValue.decode retains the last occurrence (matching Foundation.JSONSerialization).
        #expect(try popDec.decode([String: Int].self, from: dupData) == ["a": 1])
        #expect(try JSONValue.decodeObject(from: dupData) == ["a": .number(2)])

        struct EmptyStruct: Codable, Equatable {}
        let emptyData = try PopJSONEncoder().encode(EmptyStruct())
        #expect(String(decoding: emptyData, as: UTF8.self) == "{}")
        #expect(try popDec.decode(EmptyStruct.self, from: emptyData) == EmptyStruct())

        // 7. Float overflow rejection in PopJSONDecoder & JSONValueDecoder (never silent Float.infinity).
        struct FloatBox: Codable, Equatable { let f: Float; let opt: Float? }
        for badFloat in ["3.5e38", "1e100", "-1e100"] {
            #expect(throws: Error.self) { _ = try popDec.decode(Float.self, from: Data(badFloat.utf8)) }
            #expect(throws: Error.self) { _ = try popDec.decode([Float].self, from: Data("[\(badFloat)]".utf8)) }
            #expect(throws: Error.self) { _ = try popDec.decode(FloatBox.self, from: Data(#"{"f":\#(badFloat)}"#.utf8)) }
            #expect(throws: Error.self) { _ = try popDec.decode(FloatBox.self, from: Data(#"{"f":1.0,"opt":\#(badFloat)}"#.utf8)) }
        }
        #expect(throws: DecodingError.self) {
            _ = try JSONValueDecoder().decode(Float.self, from: .number(1e100))
        }

        // 8. Full strategy matrix: all 4 Date strategies + both Data strategies match Foundation.
        struct StrategyPayload: Codable, Equatable {
            let date: Date
            let payload: Data
        }
        let samplePayload = StrategyPayload(
            date: Date(timeIntervalSince1970: 1_760_000_000),
            payload: Data([0x00, 0x7F, 0x80, 0xFF])
        )
        let datePairs: [(PopJSONEncoder.DateEncodingStrategy, PopJSONDecoder.DateDecodingStrategy, JSONEncoder.DateEncodingStrategy, JSONDecoder.DateDecodingStrategy)] = [
            (.deferredToDate, .deferredToDate, .deferredToDate, .deferredToDate),
            (.secondsSince1970, .secondsSince1970, .secondsSince1970, .secondsSince1970),
            (.millisecondsSince1970, .millisecondsSince1970, .millisecondsSince1970, .millisecondsSince1970),
            (.iso8601, .iso8601, .iso8601, .iso8601),
        ]
        for (pe, pd, fe, fd) in datePairs {
            var popEnc = PopJSONEncoder(); popEnc.dateEncodingStrategy = pe
            var popDecS = PopJSONDecoder(); popDecS.dateDecodingStrategy = pd
            let foundEnc = JSONEncoder(); foundEnc.dateEncodingStrategy = fe
            let foundDec = JSONDecoder(); foundDec.dateDecodingStrategy = fd

            let pData = try popEnc.encode(samplePayload)
            let fData = try foundEnc.encode(samplePayload)
            #expect(try foundDec.decode(StrategyPayload.self, from: pData) == samplePayload)
            #expect(try popDecS.decode(StrategyPayload.self, from: fData) == samplePayload)
            #expect(try popDecS.decode(StrategyPayload.self, from: pData) == samplePayload)
        }

        var deferredPopEnc = PopJSONEncoder(); deferredPopEnc.dataEncodingStrategy = .deferredToData
        var deferredPopDec = PopJSONDecoder(); deferredPopDec.dataDecodingStrategy = .deferredToData
        let deferredFoundEnc = JSONEncoder(); deferredFoundEnc.dataEncodingStrategy = .deferredToData
        let deferredFoundDec = JSONDecoder(); deferredFoundDec.dataDecodingStrategy = .deferredToData
        let dpData = try deferredPopEnc.encode(samplePayload)
        let dfData = try deferredFoundEnc.encode(samplePayload)
        #expect(try deferredFoundDec.decode(StrategyPayload.self, from: dpData) == samplePayload)
        #expect(try deferredPopDec.decode(StrategyPayload.self, from: dfData) == samplePayload)
    }

    @Test func exactLargeIntegerDecimalsSingleRoundingFloatsAndNegativeZeroTree() throws {
        let dec = PopJSONDecoder()

        // 1. Exact large Int64 / UInt64 in fractional and scientific notation (no Double rounding).
        struct SignedRow: Decodable { let id: Int64 }
        struct UnsignedRow: Decodable { let id: UInt64 }

        let validInt64Cases: [(String, Int64)] = [
            ("9007199254740993", 9_007_199_254_740_993),
            ("9007199254740993.0", 9_007_199_254_740_993),
            ("9007199254740993.00000000000000000000000", 9_007_199_254_740_993),
            ("9007199254740993e0", 9_007_199_254_740_993),
            ("90071992547409930e-1", 9_007_199_254_740_993),
            ("90071992547409930000000000000000000000e-22", 9_007_199_254_740_993),
            ("9007199254740995.0", 9_007_199_254_740_995),
            ("-9223372036854775808.0", Int64.min),
            ("-9223372036854775808e0", Int64.min),
            ("9223372036854775807.0", Int64.max),
            ("92233720368547758070e-1", Int64.max),
            ("1.5e1", 15),
            ("100.0e-2", 1),
            ("100.01e2", 10_001),
            ("0.0000000000000000000000000001e28", 1),
            ("1" + String(repeating: "0", count: 30) + ".0e-30", 1),
            ("0.0", 0),
            ("-0.0", 0),
            ("-0.000e999999999999999999", 0),
            ("1e18", 1_000_000_000_000_000_000),
        ]
        for (literal, expected) in validInt64Cases {
            #expect(try dec.decode(Int64.self, from: Data(literal.utf8)) == expected)
            #expect(try dec.decode(SignedRow.self, from: Data(#"{"id":\#(literal)}"#.utf8)).id == expected)
        }

        let invalidInt64Cases = [
            "-9223372036854775809.0",
            "9223372036854775808.0",
            "9007199254740993.1",
            "9007199254740993.0000000000000000000001",
            "1.5",
            "1e-1",
            "1e19",
            "1e999999999999999999",
            "100.0000000000000000000000000001e28",
        ]
        for literal in invalidInt64Cases {
            #expect(throws: Error.self) { _ = try dec.decode(Int64.self, from: Data(literal.utf8)) }
            #expect(throws: Error.self) { _ = try dec.decode(SignedRow.self, from: Data(#"{"id":\#(literal)}"#.utf8)) }
        }

        let validUInt64Cases: [(String, UInt64)] = [
            ("9223372036854775807.0", 9_223_372_036_854_775_807),
            ("18446744073709551615.0", UInt64.max),
            ("184467440737095516150e-1", UInt64.max),
            ("100000000000000000000.0e-1", 10_000_000_000_000_000_000),
            ("1e19", 10_000_000_000_000_000_000),
            ("-0.0", 0),
            ("-0e0", 0),
        ]
        for (literal, expected) in validUInt64Cases {
            #expect(try dec.decode(UInt64.self, from: Data(literal.utf8)) == expected)
            #expect(try dec.decode(UnsignedRow.self, from: Data(#"{"id":\#(literal)}"#.utf8)).id == expected)
        }

        for literal in ["18446744073709551616.0", "-1.0", "1e20", "1.5"] {
            #expect(throws: Error.self) { _ = try dec.decode(UInt64.self, from: Data(literal.utf8)) }
        }

        // 2. Single-rounding Float decoding (zero double-rounding on hard binary32 boundaries).
        let hardFloatCases: [(String, UInt32)] = [
            ("1.0000000596046448", 0x3F80_0001),
            ("7.0064923216240854e-46", 0x0000_0001),
            ("-7.0064923216240854e-46", 0x8000_0001),
            ("2.1665680640000002384185791015625e9", 0x4F01_2335),
            ("8.589934335999999523162841796875e+09", 0x4FFF_FFFF),
            ("1.1754947011469036e-38", 0x0080_0003),
            ("0.00036393293703440577", 0x39BE_CE41),
            ("0.0015924838953651488", 0x3AD0_BAE5),
            ("0.004221370676532388", 0x3B8A_536D),
            ("0.012114629615098238", 0x3C46_7C71),
            ("0.09289376810193062", 0x3DBE_3F17),
            ("0.21791061013936996", 0x3E5F_23F5),
            ("0.30531780421733856", 0x3E9C_529D),
            ("1.1877630352973938", 0x3F98_089F),
            ("7.5464513301849365", 0x40F1_7C87),
            ("-0.0", Float(-0.0).bitPattern),
            ("-0", Float(-0.0).bitPattern),
            ("1e-999999999999", Float(0.0).bitPattern),
            ("-1e-999999999999", Float(-0.0).bitPattern),
        ]
        for (literal, expectedBits) in hardFloatCases {
            let decoded = try dec.decode(Float.self, from: Data(literal.utf8))
            let expected = Float(bitPattern: expectedBits)
            #expect(decoded.bitPattern == expectedBits, "Float \(literal): got \(decoded) (\(String(decoded.bitPattern, radix: 16))), expected \(expected) (\(String(expectedBits, radix: 16)))")
            let arrDecoded = try dec.decode([Float].self, from: Data("[\(literal)]".utf8))
            #expect(arrDecoded[0].bitPattern == expectedBits)
        }

        // 3. JSONValue dynamic tree preserves -0.0 sign bit through encode -> decode round-trip.
        let negZeroValue = JSONValue.number(-0.0)
        let encodedNegZero = try PopJSONEncoder().encode(negZeroValue)
        #expect(String(decoding: encodedNegZero, as: UTF8.self) == "-0")
        let decodedDirect = try JSONValue.decode(from: encodedNegZero)
        guard case .number(let n1) = decodedDirect else {
            Issue.record("Expected number for decoded -0")
            return
        }
        #expect(n1.bitPattern == (-0.0).bitPattern)

        let encodedViaWriter = try negZeroValue.encodeDirect()
        #expect(String(decoding: encodedViaWriter, as: UTF8.self) == "-0")
        let decodedViaPop = try dec.decode(JSONValue.self, from: encodedViaWriter)
        guard case .number(let n2) = decodedViaPop else {
            Issue.record("Expected number for PopJSONDecoder -0")
            return
        }
        #expect(n2.bitPattern == (-0.0).bitPattern)
    }

    @Test func codableContractRetryRecoverySequentialContainersAndDuplicateKeys() throws {
        // 1. UnkeyedDecodingContainer must NOT advance currentIndex on failed decode (both PopJSONDecoder & JSONValueDecoder).
        struct MixedArray: Decodable, Equatable {
            var values: [String] = []
            init(from decoder: Decoder) throws {
                var list = try decoder.unkeyedContainer()
                while !list.isAtEnd {
                    if let i = try? list.decode(Int.self) {
                        values.append(String(i))
                    } else if let obj = try? list.nestedContainer(keyedBy: DynamicCodingKey.self) {
                        values.append("obj:\(try obj.decode(String.self, forKey: DynamicCodingKey("k")))")
                    } else {
                        values.append(try list.decode(String.self))
                    }
                }
            }
        }
        struct DynamicCodingKey: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(_ s: String) { self.stringValue = s }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }
        let mixedBytes = Data(#"["first","second",3,{"k":"ok"},"tail"]"#.utf8)
        let mixedRef = try JSONDecoder().decode(MixedArray.self, from: mixedBytes)
        #expect(mixedRef.values == ["first", "second", "3", "obj:ok", "tail"])
        #expect(try PopJSONDecoder().decode(MixedArray.self, from: mixedBytes) == mixedRef)
        let mixedTree = try JSONValue.decode(from: mixedBytes)
        #expect(try JSONValueDecoder().decode(MixedArray.self, from: mixedTree) == mixedRef)

        // 2. Sequential keyed and unkeyed containers on the same Encoder merge cleanly like Foundation.
        struct FlatObject: Encodable {
            struct Identity: Encodable { let id: Int }
            struct Profile: Encodable { let name: String; let tags: [String] }
            func encode(to encoder: Encoder) throws {
                try Identity(id: 7).encode(to: encoder)
                try Profile(name: "Ada", tags: ["swift", "json"]).encode(to: encoder)
            }
        }
        let flatRef = try JSONValue.decode(from: JSONEncoder().encode(FlatObject()))
        let flatPopBytes = try PopJSONEncoder().encode(FlatObject())
        #expect(try JSONValue.decode(from: flatPopBytes) == flatRef)

        struct FlatArray: Encodable {
            func encode(to encoder: Encoder) throws {
                var a = encoder.unkeyedContainer()
                try a.encode(1)
                var b = encoder.unkeyedContainer()
                try b.encode(2)
            }
        }
        let flatArrBytes = try PopJSONEncoder().encode(FlatArray())
        #expect(try PopJSONDecoder().decode([Int].self, from: flatArrBytes) == [1, 2])

        // 3. Conflicting or non-LIFO interleaved encoder containers fail closed (never emit invalid JSON).
        struct KeyedThenUnkeyed: Encodable {
            enum K: String, CodingKey { case a }
            func encode(to encoder: Encoder) throws {
                var k = encoder.container(keyedBy: K.self)
                try k.encode(1, forKey: .a)
                var u = encoder.unkeyedContainer()
                try u.encode(2)
            }
        }
        #expect(throws: EncodingError.self) { _ = try PopJSONEncoder().encode(KeyedThenUnkeyed()) }

        struct DoubleSingleValue: Encodable {
            func encode(to encoder: Encoder) throws {
                var s = encoder.singleValueContainer()
                try s.encode(1)
                try s.encode(2)
            }
        }
        #expect(throws: EncodingError.self) { _ = try PopJSONEncoder().encode(DoubleSingleValue()) }

        struct InterleavedNonLIFO: Encodable {
            enum K: String, CodingKey { case a, b, x, y }
            func encode(to encoder: Encoder) throws {
                var root = encoder.container(keyedBy: K.self)
                var first = root.nestedContainer(keyedBy: K.self, forKey: .a)
                try first.encode(1, forKey: .x)
                var second = root.nestedContainer(keyedBy: K.self, forKey: .b)
                try second.encode(2, forKey: .y)
                try first.encode(3, forKey: .y) // stale closed container!
            }
        }
        #expect(throws: EncodingError.self) { _ = try PopJSONEncoder().encode(InterleavedNonLIFO()) }

        struct StaleSuperEncoder: Encodable {
            enum K: String, CodingKey { case a, b }
            func encode(to encoder: Encoder) throws {
                var root = encoder.container(keyedBy: K.self)
                let s1 = root.superEncoder(forKey: .a)
                let s2 = root.superEncoder(forKey: .b)
                var c2 = s2.container(keyedBy: K.self)
                try c2.encode(2, forKey: .b)
                var c1 = s1.container(keyedBy: K.self)
                try c1.encode(1, forKey: .a) // stale superEncoder!
            }
        }
        #expect(throws: EncodingError.self) { _ = try PopJSONEncoder().encode(StaleSuperEncoder()) }

        // Unused superEncoder emits empty object `{}` rather than corrupt `"super":}`.
        struct UnusedSuper: Encodable {
            enum K: String, CodingKey { case a, b }
            func encode(to encoder: Encoder) throws {
                var root = encoder.container(keyedBy: K.self)
                _ = root.superEncoder(forKey: .a)
                try root.encode(1, forKey: .b)
            }
        }
        let unusedSuperBytes = try PopJSONEncoder().encode(UnusedSuper())
        #expect(try JSONValue.decode(from: unusedSuperBytes) == .object(["a": .object([:]), "b": .number(1)]))

        // 4. Transactional error recovery: caught encoding errors leave zero dangling keys or corrupt JSON.
        struct PartialFailChild: Encodable {
            enum K: String, CodingKey { case ok, bad }
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: K.self)
                try c.encode("partial", forKey: .ok)
                try c.encode(Double.infinity, forKey: .bad)
            }
        }
        struct RecoverStruct: Encodable {
            enum K: String, CodingKey { case score, nested, title }
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: K.self)
                do { try c.encode(Double.nan, forKey: .score) }
                catch { try c.encodeNil(forKey: .score) }
                do { try c.encode(PartialFailChild(), forKey: .nested) }
                catch { try c.encodeNil(forKey: .nested) }
                try c.encode("test", forKey: .title)
            }
        }
        let recRef = try JSONValue.decode(from: JSONEncoder().encode(RecoverStruct()))
        let recPopBytes = try PopJSONEncoder().encode(RecoverStruct())
        #expect(try JSONValue.decode(from: recPopBytes) == recRef)

        struct RecoverArray: Encodable {
            func encode(to encoder: Encoder) throws {
                var c = encoder.unkeyedContainer()
                do { try c.encode(Double.nan) } catch { try c.encodeNil() }
                do { try c.encode(PartialFailChild()) } catch { try c.encode("fallback") }
                try c.encode(42)
            }
        }
        let recArrBytes = try PopJSONEncoder().encode(RecoverArray())
        #expect(try JSONValue.decode(from: recArrBytes) == .array([.null, .string("fallback"), .number(42)]))

        // 5. Deterministic first-occurrence duplicate key policy across field orders, repeated reads, escaped keys, and >32-key objects.
        struct OrderA: Decodable { let id: Int; let value: Int }
        struct OrderB: Decodable { let value: Int; let id: Int }
        struct FourReads: Decodable {
            enum K: String, CodingKey { case value }
            let reads: [Int]
            let allKeyCount: Int
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: K.self)
                allKeyCount = c.allKeys.count
                reads = try (0..<4).map { _ in try c.decode(Int.self, forKey: .value) }
            }
        }
        for rawDup in [#"{"value":1,"id":7,"value":2}"#, #"{"val\u0075e":1,"id":7,"value":2}"#, #"{"value":1,"id":7,"val\u0075e":2}"#] {
            let d = Data(rawDup.utf8)
            #expect(try PopJSONDecoder().decode(OrderA.self, from: d).value == 1)
            #expect(try PopJSONDecoder().decode(OrderB.self, from: d).value == 1)
            let four = try PopJSONDecoder().decode(FourReads.self, from: d)
            #expect(four.reads == [1, 1, 1, 1])
            #expect(four.allKeyCount == 1)
            #expect(try PopJSONDecoder().decode([String: Int].self, from: d) == ["value": 1, "id": 7])
        }

        // Large object (> 32 keys, exercises open-addressed hash table path & high-bit hashes) with duplicates and escaped duplicate.
        var bigPairs = (0..<512).map { "\"key_\($0)\":\($0)" }
        bigPairs.append("\"key_0\":999")
        bigPairs.append("\"key_\\u0031\":888")
        let bigDupData = Data(("{" + bigPairs.joined(separator: ",") + "}").utf8)
        struct BigProbe: Decodable { let key_511: Int; let key_0: Int; let key_1: Int }
        let bigStruct = try PopJSONDecoder().decode(BigProbe.self, from: bigDupData)
        #expect(bigStruct.key_0 == 0)
        #expect(bigStruct.key_1 == 1)
        #expect(bigStruct.key_511 == 511)
        let bigDict = try PopJSONDecoder().decode([String: Int].self, from: bigDupData)
        #expect(bigDict.count == 512)
        #expect(bigDict["key_0"] == 0)
        #expect(bigDict["key_1"] == 1)
        #expect(bigDict["key_511"] == 511)
    }

    @Test("v1.1.3 review regressions: deep rollback, reopened count/overlap, superDecoder, JSONValue dict duplicates, wide objects")
    func review113Regressions() throws {
        // 1. Deep nesting rollback (>= 65 levels) for both objects and arrays, with and without prefix elements.
        struct BadScore: Encodable { let score: Double }
        enum RecoveryKey: String, CodingKey { case name, record }
        struct DeepRecover: Encodable {
            let wrappers: Int
            let object: Bool
            let prefix: Bool
            func encode(to encoder: Encoder) throws {
                if wrappers > 0 {
                    var a = encoder.unkeyedContainer()
                    try a.encode(DeepRecover(wrappers: wrappers - 1, object: object, prefix: prefix))
                } else if object {
                    var c = encoder.container(keyedBy: RecoveryKey.self)
                    if prefix { try c.encode("ok", forKey: .name) }
                    do { try c.encode(BadScore(score: .nan), forKey: .record) }
                    catch { try c.encodeNil(forKey: .record) }
                } else {
                    var a = encoder.unkeyedContainer()
                    if prefix { try a.encode(17) }
                    let countBeforeFail = a.count
                    do { try a.encode(BadScore(score: .nan)) }
                    catch {
                        // Failed encode must not advance count even at overflow depths.
                        if a.count == countBeforeFail {
                            try a.encodeNil()
                        } else {
                            try a.encode(-1)
                        }
                    }
                }
            }
        }
        for depth in [1, 63, 64, 65, 66, 100] {
            for isObject in [false, true] {
                for hasPrefix in [false, true] {
                    let payload = DeepRecover(wrappers: depth - 1, object: isObject, prefix: hasPrefix)
                    let ref = try JSONEncoder().encode(payload)
                    let out = try PopJSONEncoder().encode(payload)
                    let appleParsed = try? JSONSerialization.jsonObject(with: out)
                    #expect(appleParsed != nil, "Invalid JSON at depth=\(depth) object=\(isObject) prefix=\(hasPrefix)")
                    #expect(try JSONValue.decode(from: out) == JSONValue.decode(from: ref))
                }
            }
        }

        // 2. Reopened UnkeyedEncodingContainer.count persists across reopens (both inline and overflow depths).
        struct ReopenedArrayCount: Encodable {
            let wrappers: Int
            func encode(to encoder: Encoder) throws {
                if wrappers > 0 {
                    var a = encoder.unkeyedContainer()
                    try a.encode(ReopenedArrayCount(wrappers: wrappers - 1))
                    return
                }
                do {
                    var a = encoder.unkeyedContainer()
                    try a.encode(100)
                    try a.encode(200)
                }
                var b = encoder.unkeyedContainer()
                let c0 = b.count
                try b.encode(c0)
                let c1 = b.count
                try b.encode(c1)
            }
        }
        for depth in [1, 65] {
            let ref = try JSONEncoder().encode(ReopenedArrayCount(wrappers: depth - 1))
            let out = try PopJSONEncoder().encode(ReopenedArrayCount(wrappers: depth - 1))
            #expect(out == ref)
        }

        // 3. Reopened keyed container overlapping keys: last write wins without duplicate keys, and throwing override keeps prior value.
        struct Named: Codable, Equatable { let name: String }
        struct ComposedOverlap: Encodable {
            func encode(to encoder: Encoder) throws {
                try Named(name: "default").encode(to: encoder)
                try Named(name: "final").encode(to: encoder)
            }
        }
        let overlapRef = try JSONEncoder().encode(ComposedOverlap())
        let overlapOut = try PopJSONEncoder().encode(ComposedOverlap())
        #expect(try PopJSONDecoder().decode(Named.self, from: overlapOut) == Named(name: "final"))
        #expect(try JSONDecoder().decode(Named.self, from: overlapOut) == Named(name: "final"))
        #expect(try JSONValue.decode(from: overlapOut) == JSONValue.decode(from: overlapRef))

        enum MultiKey: String, CodingKey { case first, middle, last, nested }
        struct ComplexOverlap: Encodable {
            func encode(to encoder: Encoder) throws {
                do {
                    var c = encoder.container(keyedBy: MultiKey.self)
                    try c.encode("a, \"quoted\" \\", forKey: .first)
                    try c.encode(1, forKey: .middle)
                    try c.encode(true, forKey: .last)
                    var n = c.nestedContainer(keyedBy: RecoveryKey.self, forKey: .nested)
                    try n.encode("old", forKey: .name)
                }
                var c2 = encoder.container(keyedBy: MultiKey.self)
                // Override middle key and nested container; throwing override on `first` must preserve old value.
                try c2.encode(2, forKey: .middle)
                var n2 = c2.nestedContainer(keyedBy: RecoveryKey.self, forKey: .nested)
                try n2.encode("new", forKey: .name)
                do { try c2.encode(BadScore(score: .nan), forKey: .first) } catch {}
            }
        }
        let complexOut = try PopJSONEncoder().encode(ComplexOverlap())
        let complexRef = try JSONEncoder().encode(ComplexOverlap())
        #expect(try JSONValue.decode(from: complexOut) == JSONValue.decode(from: complexRef))
        #expect(try PopJSONDecoder().decode([String: JSONValue].self, from: complexOut) == JSONDecoder().decode([String: JSONValue].self, from: complexRef))

        // 4. superDecoder() and superDecoder(forKey:) missing key must decode as null, never fall back to subclass object.
        struct InheritedModel: Decodable {
            struct Parent: Decodable { let id: Int }
            enum Key: String, CodingKey { case id, customParent }
            let defaultSuperID: Int?
            let keyedSuperID: Int?
            let missingSingleIsNil: Bool
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: Key.self)
                defaultSuperID = try? Parent(from: c.superDecoder()).id
                keyedSuperID = try? Parent(from: c.superDecoder(forKey: .customParent)).id
                missingSingleIsNil = try c.superDecoder(forKey: .customParent).singleValueContainer().decodeNil()
            }
        }
        for raw in [
            #"{"id":17}"#,
            #"{"id":17,"super":null}"#,
            #"{"id":17,"super":{"id":99}}"#,
            #"{"id":17,"customParent":{"id":42}}"#,
        ] {
            let d = Data(raw.utf8)
            let f = try JSONDecoder().decode(InheritedModel.self, from: d)
            let p = try PopJSONDecoder().decode(InheritedModel.self, from: d)
            let t = try JSONValueDecoder().decode(InheritedModel.self, from: JSONValue.decode(from: d))
            #expect(p.defaultSuperID == f.defaultSuperID && p.defaultSuperID == t.defaultSuperID)
            #expect(p.keyedSuperID == f.keyedSuperID && p.keyedSuperID == t.keyedSuperID)
            #expect(p.missingSingleIsNil == f.missingSingleIsNil && p.missingSingleIsNil == t.missingSingleIsNil)
        }

        // 5. PopJSONDecoder.decode([String: JSONValue].self / JSONValue.self / [JSONValue].self) preserves first-occurrence policy.
        let dupObj = Data(#"{"x":1,"nested":{"y":10,"y":20},"x":2}"#.utf8)
        let dupArr = Data(#"[{"x":1,"x":2}]"#.utf8)
        let popDec = PopJSONDecoder()
        let fndDec = JSONDecoder()
        #expect(try popDec.decode([String: JSONValue].self, from: dupObj) == fndDec.decode([String: JSONValue].self, from: dupObj))
        #expect(try popDec.decode(JSONValue.self, from: dupObj) == fndDec.decode(JSONValue.self, from: dupObj))
        #expect(try popDec.decode([JSONValue].self, from: dupArr) == fndDec.decode([JSONValue].self, from: dupArr))
        struct WrapDict: Decodable, Equatable { let box: [String: JSONValue] }
        let nestedDup = Data(#"{"box":{"x":1,"x":2}}"#.utf8)
        #expect(try popDec.decode(WrapDict.self, from: nestedDup) == fndDec.decode(WrapDict.self, from: nestedDup))
        // Direct JSONValue.decode retains last-write-wins (matching JSONSerialization).
        #expect(try JSONValue.decode(from: dupObj)["x"] == .number(2))

        // 6. Wide objects across threshold boundaries (16/17/32/64/65/96/512) with escaped duplicates and both ordered/reversed access.
        struct RowX: Decodable { let x: Int }
        for width in [2, 16, 17, 32, 63, 64, 65, 66, 96, 512] {
            let filler = (0..<(width - 2)).map { "\"a\($0)\":\($0)" }
            let raw = "{" + (["\"x\":1"] + filler + [#""\u0078":2"#]).joined(separator: ",") + "}"
            let d = Data(raw.utf8)
            #expect(try popDec.decode(RowX.self, from: d).x == 1)
            #expect(try popDec.decode([String: Int].self, from: d)["x"] == 1)
            #expect(try popDec.decode([String: JSONValue].self, from: d)["x"] == .number(1))
        }
    }

    @Test("v1.1.4 review parity: decodeNil keyNotFound, unified dedup, DecodingError taxonomy, live codingPath, Decimal.nan, Int128/UInt128")
    func review114ParityRegressions() throws {
        // 1. decodeNil(forKey:) throws DecodingError.keyNotFound when key is absent (distinguishing keep vs clear vs set).
        enum PatchKey: String, CodingKey { case title, id }
        struct Patch: Decodable {
            let action: String
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: PatchKey.self)
                do {
                    action = try c.decodeNil(forKey: .title) ? "clear" : "set"
                } catch DecodingError.keyNotFound {
                    action = "keep"
                }
            }
        }
        for raw in [#"{}"#, #"{"title":null}"#, #"{"title":"new"}"#] {
            let d = Data(raw.utf8)
            let expected = try JSONDecoder().decode(Patch.self, from: d).action
            #expect(try PopJSONDecoder().decode(Patch.self, from: d).action == expected)
            #expect(try JSONValueDecoder().decode(Patch.self, from: JSONValue.decode(from: d)).action == expected)
        }

        // 2. Standard DecodingError taxonomy (typeMismatch vs valueNotFound vs dataCorrupted) on both PopJSONDecoder and JSONValueDecoder.
        struct FlexEvent: Decodable {
            let value: String
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: PatchKey.self)
                do { value = try String(c.decode(Int.self, forKey: .id)) }
                catch DecodingError.typeMismatch { value = try c.decode(String.self, forKey: .id) }
                catch DecodingError.valueNotFound { value = "none" }
                catch DecodingError.dataCorrupted { value = "corrupted" }
            }
        }
        for raw in [#"{"id":42}"#, #"{"id":"A27"}"#, #"{"id":null}"#] {
            let d = Data(raw.utf8)
            let expected = try JSONDecoder().decode(FlexEvent.self, from: d).value
            #expect(try PopJSONDecoder().decode(FlexEvent.self, from: d).value == expected)
            #expect(try JSONValueDecoder().decode(FlexEvent.self, from: JSONValue.decode(from: d)).value == expected)
        }
        struct IntBox: Decodable { let id: Int }
        for badNum in [#"{"id":1.5}"#, #"{"id":999999999999999999999999}"#] {
            let d = Data(badNum.utf8)
            for decodeFn in [{ try PopJSONDecoder().decode(IntBox.self, from: d) }, { try JSONDecoder().decode(IntBox.self, from: d) }] {
                var gotDataCorrupted = false
                do { _ = try decodeFn() }
                catch DecodingError.dataCorrupted { gotDataCorrupted = true }
                catch {}
                #expect(gotDataCorrupted)
            }
        }

        // 3. Unified duplicate key overwrite in both single-container and reopened-container encodes (including wide objects > 16 keys).
        struct DynamicKey: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }
        struct WriteTwice: Encodable {
            let reopen: Bool
            let wide: Bool
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: DynamicKey.self)
                if wide {
                    for i in 0..<40 {
                        try c.encode(i, forKey: DynamicKey(stringValue: "k_\(i)"))
                    }
                }
                try c.encode("old", forKey: DynamicKey(stringValue: "title"))
                if reopen {
                    c = encoder.container(keyedBy: DynamicKey.self)
                }
                try c.encode("new", forKey: DynamicKey(stringValue: "title"))
                if wide {
                    // Also overwrite first key, middle key, and last key in hash-table mode.
                    try c.encode(1000, forKey: DynamicKey(stringValue: "k_0"))
                    try c.encode(1020, forKey: DynamicKey(stringValue: "k_20"))
                    try c.encode(1039, forKey: DynamicKey(stringValue: "k_39"))
                }
            }
        }
        for reopen in [false, true] {
            for wide in [false, true] {
                let model = WriteTwice(reopen: reopen, wide: wide)
                let ref = try JSONEncoder().encode(model)
                let out = try PopJSONEncoder().encode(model)
                #expect(try PopJSONDecoder().decode([String: JSONValue].self, from: out) == JSONDecoder().decode([String: JSONValue].self, from: ref))
            }
        }

        // 4. Live codingPath during normal decoding & encoding across nested dictionaries, arrays, and escaped keys.
        struct AttachedPath: Codable, Equatable {
            let joined: String
            init(joined: String) { self.joined = joined }
            init(from decoder: Decoder) throws {
                joined = decoder.codingPath.map(\.stringValue).joined(separator: "/")
            }
            func encode(to encoder: Encoder) throws {
                var c = encoder.singleValueContainer()
                try c.encode(encoder.codingPath.map(\.stringValue).joined(separator: "/"))
            }
        }
        let pathInput = Data(#"{"alice":[{},{"nested":"x"}],"b\"ob":[{}]}"#.utf8)
        struct NestedPathDoc: Codable, Equatable {
            let alice: [AttachedPath]
            let quoted: [AttachedPath]
            enum CodingKeys: String, CodingKey {
                case alice
                case quoted = "b\"ob"
            }
        }
        let fDoc = try JSONDecoder().decode(NestedPathDoc.self, from: pathInput)
        let pDoc = try PopJSONDecoder().decode(NestedPathDoc.self, from: pathInput)
        #expect(pDoc == fDoc)
        #expect(pDoc.alice == [AttachedPath(joined: "alice/Index 0"), AttachedPath(joined: "alice/Index 1")])
        #expect(pDoc.quoted == [AttachedPath(joined: "b\"ob/Index 0")])
        let fEnc = try JSONDecoder().decode([String: [String]].self, from: JSONEncoder().encode(fDoc))
        let pEnc = try JSONDecoder().decode([String: [String]].self, from: PopJSONEncoder().encode(pDoc))
        #expect(pEnc == fEnc)

        let dictInput = Data(#"{"alice":{},"bob":{}}"#.utf8)
        let fMap = try JSONDecoder().decode([String: AttachedPath].self, from: dictInput)
        let pMap = try PopJSONDecoder().decode([String: AttachedPath].self, from: dictInput)
        #expect(pMap == fMap)
        let fMapEnc = try JSONDecoder().decode([String: String].self, from: JSONEncoder().encode(fMap))
        let pMapEnc = try JSONDecoder().decode([String: String].self, from: PopJSONEncoder().encode(pMap))
        #expect(pMapEnc == fMapEnc)

        // 5. JSONValueEncoder rejects Decimal.nan just like PopJSONEncoder.
        struct Quote: Codable { let price: Decimal }
        #expect(throws: EncodingError.self) { _ = try PopJSONEncoder().encode(Quote(price: .nan)) }
        #expect(throws: EncodingError.self) { _ = try JSONValueEncoder().encode(Quote(price: .nan)) }

        // 6. Full Int128 / UInt128 round-trip parity (keyed, unkeyed, single-value, boundaries, scientific notation, overflow rejection).
        if #available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *) {
            struct WideInts: Codable, Equatable {
                let sMin: Int128
                let sMax: Int128
                let sSmall: Int128
                let uZero: UInt128
                let uSmall: UInt128
                let uMax: UInt128
                let arr: [Int128]
                let opt: UInt128?
            }
            let sample = WideInts(
                sMin: Int128.min,
                sMax: Int128.max,
                sSmall: -42,
                uZero: 0,
                uSmall: 42,
                uMax: UInt128.max,
                arr: [Int128.min, 0, 1, Int128.max],
                opt: UInt128.max
            )
            let popBytes = try PopJSONEncoder().encode(sample)
            let fndBytes = try JSONEncoder().encode(sample)
            #expect(try PopJSONDecoder().decode(WideInts.self, from: popBytes) == sample)
            #expect(try PopJSONDecoder().decode(WideInts.self, from: fndBytes) == sample)
            #expect(try JSONDecoder().decode(WideInts.self, from: popBytes) == sample)

            // Exact exponent form and overflow rejection for 128-bit integers.
            #expect(try PopJSONDecoder().decode(UInt128.self, from: Data("1e30".utf8)) == UInt128(1_000_000_000_000_000) * UInt128(1_000_000_000_000_000))
            #expect(try PopJSONDecoder().decode(Int128.self, from: Data("-0.0e5".utf8)) == 0)
            #expect(throws: DecodingError.self) {
                _ = try PopJSONDecoder().decode(UInt128.self, from: Data("340282366920938463463374607431768211456".utf8))
            }
            #expect(throws: DecodingError.self) {
                _ = try PopJSONDecoder().decode(Int128.self, from: Data("-170141183460469231731687303715884105729".utf8))
            }
            #expect(throws: DecodingError.self) {
                _ = try PopJSONDecoder().decode(UInt128.self, from: Data("-1".utf8))
            }
            #expect(throws: DecodingError.self) {
                _ = try PopJSONDecoder().decode(Int128.self, from: Data("1.5".utf8))
            }
        }
    }

    @Test("v1.1.5 review regressions: Decimal NaN range, sibling codingPath arena, numeric CodingKey.intValue, non-finite matrix/float paths, O(n) wide-object overwrite compaction")
    func review115Regressions() throws {
        // 1. JSONValueDecoder Decimal precision and out-of-range rejection (never silently NaN).
        struct Quote: Codable, Equatable { let price: Decimal }
        for raw in ["0.1", "19.99", "12.5", "1e-120", "1e-200", "1e200", "-1e200"] {
            let data = Data("{\"price\":\(raw)}".utf8)
            let val = try JSONValue.decode(from: data)
            let popRes = try? PopJSONDecoder().decode(Quote.self, from: data)
            let treeRes = try? JSONValueDecoder().decode(Quote.self, from: val)
            #expect(treeRes?.price.isNaN != true)
            #expect(popRes?.price.isNaN != true)
            #expect((treeRes != nil) == (popRes != nil))
            if let p = popRes, let t = treeRes {
                #expect(t == p)
            }
        }
        // Explicitly assert 19.99 stays exact (no BinaryFloatingPoint drift) and 1e200 throws dataCorrupted.
        let exact1999 = try JSONValueDecoder().decode(Quote.self, from: JSONValue.decode(from: Data(#"{"price":19.99}"#.utf8)))
        #expect(exact1999.price == Decimal(string: "19.99", locale: Locale(identifier: "en_US_POSIX")))
        for oob in ["1e-200", "1e200", "-1e200"] {
            let val = try JSONValue.decode(from: Data("{\"price\":\(oob)}".utf8))
            var gotCorrupted = false
            do { _ = try JSONValueDecoder().decode(Quote.self, from: val) }
            catch DecodingError.dataCorrupted(let ctx) {
                gotCorrupted = ctx.codingPath.map(\.stringValue) == ["price"]
            }
            #expect(gotCorrupted)
        }

        // 2. Sibling nested containers (object and array) keep independent codingPaths without cross-talk.
        enum SibKey: String, CodingKey { case left, right, name }
        struct PathLabel: Decodable {
            let trace: String
            init(from decoder: Decoder) throws {
                let p = decoder.codingPath.map(\.stringValue).joined(separator: "/")
                trace = try p + "=" + decoder.singleValueContainer().decode(String.self)
            }
        }
        struct ObjectSiblings: Decodable {
            let trace: [String]
            init(from decoder: Decoder) throws {
                let root = try decoder.container(keyedBy: SibKey.self)
                let a = try root.nestedContainer(keyedBy: SibKey.self, forKey: .left)
                let before = a.codingPath.map(\.stringValue).joined(separator: "/")
                let b = try root.nestedContainer(keyedBy: SibKey.self, forKey: .right)
                let after = a.codingPath.map(\.stringValue).joined(separator: "/")
                let x = try a.decode(PathLabel.self, forKey: .name).trace
                let y = try b.decode(PathLabel.self, forKey: .name).trace
                var err = "none"
                do { _ = try a.decode(Int.self, forKey: .name) }
                catch DecodingError.typeMismatch(_, let ctx) {
                    err = ctx.codingPath.map(\.stringValue).joined(separator: "/")
                }
                trace = [before, after, x, y, err]
            }
        }
        let sibObjData = Data(#"{"left":{"name":"A"},"right":{"name":"B"}}"#.utf8)
        let fSibObj = try JSONDecoder().decode(ObjectSiblings.self, from: sibObjData).trace
        let pSibObj = try PopJSONDecoder().decode(ObjectSiblings.self, from: sibObjData).trace
        #expect(pSibObj == fSibObj)
        #expect(pSibObj == ["left", "left", "left/name=A", "right/name=B", "left/name"])

        struct ArraySiblings: Decodable {
            let trace: [String]
            init(from decoder: Decoder) throws {
                var root = try decoder.unkeyedContainer()
                let a = try root.nestedContainer(keyedBy: SibKey.self)
                let b = try root.nestedContainer(keyedBy: SibKey.self)
                trace = [
                    try a.decode(PathLabel.self, forKey: .name).trace,
                    try b.decode(PathLabel.self, forKey: .name).trace,
                ]
            }
        }
        let sibArrData = Data(#"[{"name":"A"},{"name":"B"}]"#.utf8)
        let fSibArr = try JSONDecoder().decode(ArraySiblings.self, from: sibArrData).trace
        let pSibArr = try PopJSONDecoder().decode(ArraySiblings.self, from: sibArrData).trace
        #expect(pSibArr == fSibArr)
        #expect(pSibArr == ["Index 0/name=A", "Index 1/name=B"])

        // Overflow path-node arena (> 64 simultaneously live sibling nested containers).
        struct ManySiblings: Decodable {
            let paths: [String]
            init(from decoder: Decoder) throws {
                var arr = try decoder.unkeyedContainer()
                var containers: [KeyedDecodingContainer<SibKey>] = []
                while !arr.isAtEnd {
                    containers.append(try arr.nestedContainer(keyedBy: SibKey.self))
                }
                var out: [String] = []
                for c in containers {
                    out.append(try c.decode(PathLabel.self, forKey: .name).trace)
                }
                paths = out
            }
        }
        let manyJSON = "[" + (0..<80).map { "{\"name\":\"v\($0)\"}" }.joined(separator: ",") + "]"
        let manyDecoded = try PopJSONDecoder().decode(ManySiblings.self, from: Data(manyJSON.utf8))
        #expect(manyDecoded.paths.count == 80)
        #expect(manyDecoded.paths[0] == "Index 0/name=v0")
        #expect(manyDecoded.paths[79] == "Index 79/name=v79")

        // 3. Integer-backed CodingKey preserves intValue across decode and encode.
        enum IntField: Int, CodingKey { case name = 42 }
        struct KeyIDCapture: Codable, Equatable {
            let id: Int
            init(from decoder: Decoder) throws {
                id = decoder.codingPath.last?.intValue ?? -1
            }
            func encode(to encoder: Encoder) throws {
                var c = encoder.singleValueContainer()
                try c.encode(encoder.codingPath.last?.intValue ?? -1)
            }
        }
        struct IntKeyBox: Codable, Equatable {
            let value: KeyIDCapture
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: IntField.self)
                value = try c.decode(KeyIDCapture.self, forKey: .name)
            }
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: IntField.self)
                try c.encode(value, forKey: .name)
            }
        }
        let keyData = try JSONEncoder().encode([IntField.name.stringValue: 17])
        let fKeyBox = try JSONDecoder().decode(IntKeyBox.self, from: keyData)
        let pKeyBox = try PopJSONDecoder().decode(IntKeyBox.self, from: keyData)
        #expect(pKeyBox.value.id == 42)
        #expect(pKeyBox == fKeyBox)
        let fKeyOut = try JSONDecoder().decode([String: Int].self, from: JSONEncoder().encode(fKeyBox))
        let pKeyOut = try JSONDecoder().decode([String: Int].self, from: PopJSONEncoder().encode(pKeyBox))
        #expect(pKeyOut == fKeyOut)
        #expect(pKeyOut[IntField.name.stringValue] == 42)

        // 4. Non-finite float/double error codingPath parity (macOS 26 Foundation includes trailing Index 1; macOS 27 / Linux swift-foundation stops at container path).
        struct ScoreRow<T: Encodable>: Encodable { let scores: T }
        func checkNonFiniteParity<T: Encodable>(_ value: T, expected: String, allowFoundationTrailingIndex: Bool = true) {
            let row = ScoreRow(scores: value)
            let pop = Self.captureEncodeInvalidPath { try PopJSONEncoder().encode(row) }
            let fnd = Self.captureEncodeInvalidPath { try JSONEncoder().encode(row) }
            #expect(pop == expected)
            #expect(fnd == expected || (allowFoundationTrailingIndex && fnd == "\(expected)/Index 1"))
        }
        checkNonFiniteParity([1.0, Double.nan], expected: "invalid:scores")
        checkNonFiniteParity([[1.0], [2.0, Double.infinity]], expected: "invalid:scores/Index 1")
        checkNonFiniteParity([Float(1), Float.nan], expected: "invalid:scores")
        checkNonFiniteParity(Double.infinity, expected: "invalid:scores", allowFoundationTrailingIndex: false)

        // 5. Wide-object batch overwrite deferred compaction (in-order, reverse, repeated, nested, and post-overwrite rollback).
        struct DynKey: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(_ s: String) { self.stringValue = s }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }
        struct FailingChild: Encodable {
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: DynKey.self)
                for i in 0..<24 {
                    try c.encode(i, forKey: DynKey("child_\(i)"))
                }
                try c.encode(Double.nan, forKey: DynKey("boom"))
            }
        }
        struct WideOverwriteDoc: Encodable {
            let count: Int
            let reverse: Bool
            let reopen: Bool
            let overwriteWithNested: Bool
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: DynKey.self)
                for i in 0..<count {
                    try c.encode(i, forKey: DynKey("k\(i)"))
                }
                if reopen {
                    c = encoder.container(keyedBy: DynKey.self)
                }
                let indices: [Int] = reverse ? Array((0..<count).reversed()) : Array(0..<count)
                for i in indices {
                    try c.encode(i + 10_000, forKey: DynKey("k\(i)"))
                }
                // Triple-overwrite first, middle, and last keys plus optional nested overwrite & failing child rollback.
                try c.encode(999_001, forKey: DynKey("k0"))
                try c.encode(999_002, forKey: DynKey("k\(count / 2)"))
                if overwriteWithNested {
                    var nested = c.nestedContainer(keyedBy: DynKey.self, forKey: DynKey("k\(count - 1)"))
                    try nested.encode(77, forKey: DynKey("inner"))
                }
                try c.encode(999_003, forKey: DynKey("k\(count - 1)"))
                _ = try? c.encode(FailingChild(), forKey: DynKey("k1"))
            }
        }
        for reverse in [false, true] {
            for reopen in [false, true] {
                let doc = WideOverwriteDoc(count: 256, reverse: reverse, reopen: reopen, overwriteWithNested: false)
                let popData = try PopJSONEncoder().encode(doc)
                let fndData = try JSONEncoder().encode(doc)
                #expect(popData.filter { $0 == 0x3A }.count == 256)
                let popParsed = try JSONDecoder().decode([String: Int].self, from: popData)
                let fndParsed = try JSONDecoder().decode([String: Int].self, from: fndData)
                #expect(popParsed == fndParsed)
                #expect(popParsed["k0"] == 999_001)
                #expect(popParsed["k1"] == 10_001)
                #expect(popParsed["k128"] == 999_002)
                #expect(popParsed["k255"] == 999_003)

                // Also verify PopJSON handles overwriting a scalar with nestedContainer and back to scalar cleanly.
                let nestedDoc = WideOverwriteDoc(count: 256, reverse: reverse, reopen: reopen, overwriteWithNested: true)
                let popNestedData = try PopJSONEncoder().encode(nestedDoc)
                #expect(popNestedData.filter { $0 == 0x3A }.count == 256)
                #expect(try JSONDecoder().decode([String: Int].self, from: popNestedData) == fndParsed)
            }
        }
    }

    @Test("v1.1.6 review regressions: repeated nested containers, Decimal/Float tree parity, Data/URL dataCorrupted, wide sibling slots, mid-scope compaction watermark")
    func review116Regressions() throws {
        // 1. Repeated nestedContainer / nestedUnkeyedContainer merges instead of dropping prior fields/elements.
        enum Part: String, CodingKey { case profile, tags, other, a, b, c }
        struct DynKey: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(_ s: String) { self.stringValue = s }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }
        struct RepeatedNested: Encodable {
            let array: Bool
            let interleavedOther: Bool
            let wideParent: Bool
            let wideChild: Bool
            func encode(to encoder: Encoder) throws {
                var root = encoder.container(keyedBy: DynKey.self)
                if wideParent {
                    for i in 0..<24 {
                        try root.encode(i, forKey: DynKey("pad_\(i)"))
                    }
                }
                if array {
                    do {
                        var t = root.nestedUnkeyedContainer(forKey: DynKey("tags"))
                        try t.encode(1)
                    }
                    if interleavedOther {
                        try root.encode(99, forKey: DynKey("other"))
                    }
                    do {
                        var t = root.nestedUnkeyedContainer(forKey: DynKey("tags"))
                        #expect(t.count == 1)
                        try t.encode(2)
                    }
                } else {
                    do {
                        var p = root.nestedContainer(keyedBy: DynKey.self, forKey: DynKey("profile"))
                        if wideChild {
                            for i in 0..<24 { try p.encode(i, forKey: DynKey("f_\(i)")) }
                        }
                        try p.encode(1, forKey: DynKey("a"))
                    }
                    if interleavedOther {
                        try root.encode(99, forKey: DynKey("other"))
                    }
                    do {
                        var p = root.nestedContainer(keyedBy: DynKey.self, forKey: DynKey("profile"))
                        try p.encode(2, forKey: DynKey("b"))
                        if wideChild {
                            // Overwrite an existing key inside a reopened wide child.
                            try p.encode(100, forKey: DynKey("f_0"))
                            try p.encode(200, forKey: DynKey("f_23"))
                        }
                    }
                }
            }
        }
        for array in [false, true] {
            for interleaved in [false, true] {
                for wideParent in [false, true] {
                    let wideChildOptions = array ? [false] : [false, true]
                    for wideChild in wideChildOptions {
                        let model = RepeatedNested(
                            array: array,
                            interleavedOther: interleaved,
                            wideParent: wideParent,
                            wideChild: wideChild
                        )
                        let fndVal = try JSONValue.decode(from: JSONEncoder().encode(model))
                        let popBytes = try PopJSONEncoder().encode(model)
                        let popVal = try JSONValue.decode(from: popBytes)
                        let treeVal = try JSONValueEncoder().encode(model)
                        #expect(popVal == fndVal)
                        #expect(treeVal == fndVal)
                    }
                }
            }
        }

        // 2. JSONValueEncoder Decimal tree parity and exact round-trip across cent values.
        struct Price: Codable, Equatable { let amount: Decimal }
        for cents in [0, 1, 7, 11, 100, 1999, 12345, 99999] {
            let expected = Price(amount: Decimal(cents) / 100)
            let ref = try JSONValue.decode(from: JSONEncoder().encode(expected))
            let tree = try JSONValueEncoder().encode(expected)
            #expect(tree == ref)
            #expect(try JSONValueDecoder().decode(Price.self, from: tree) == expected)
        }

        // 3. JSONValueEncoder Float tree parity across keyed, unkeyed, and single-value containers.
        struct Sensor: Codable, Equatable { let value: Float; let list: [Float] }
        for i in [0, 1, 10, 33, 199, 9999] {
            let f = Float(i) / 100
            let expected = Sensor(value: f, list: [f, -f, Float(0.1)])
            let ref = try JSONValue.decode(from: JSONEncoder().encode(expected))
            let tree = try JSONValueEncoder().encode(expected)
            #expect(tree == ref)
            #expect(try JSONValueDecoder().decode(Sensor.self, from: tree) == expected)
        }
        let negZeroTree = try JSONValueEncoder().encode(Float(-0.0))
        if case .number(let n) = negZeroTree {
            #expect(n == 0.0 && n.sign == .minus)
        } else {
            Issue.record("Expected number for -0.0 Float")
        }

        // 4. JSONValueDecoder Data / URL error taxonomy parity (dataCorrupted vs typeMismatch vs valueNotFound).
        struct Blob<T: Decodable>: Decodable { let value: T }
        func classifyDecode(_ op: () throws -> Void) -> String {
            do { try op(); return "accepted" }
            catch DecodingError.dataCorrupted(let c) { return "corrupt:" + c.codingPath.map(\.stringValue).joined(separator: "/") }
            catch DecodingError.typeMismatch(_, let c) { return "mismatch:" + c.codingPath.map(\.stringValue).joined(separator: "/") }
            catch DecodingError.valueNotFound(_, let c) { return "null:" + c.codingPath.map(\.stringValue).joined(separator: "/") }
            catch { return "other:\(error)" }
        }
        for raw in [#""AQID""#, #""!bad!""#, "123", "null"] {
            let d = Data("{\"value\":\(raw)}".utf8)
            let v = try JSONValue.decode(from: d)
            let f = classifyDecode { _ = try JSONDecoder().decode(Blob<Data>.self, from: d) }
            let p = classifyDecode { _ = try PopJSONDecoder().decode(Blob<Data>.self, from: d) }
            let t = classifyDecode { _ = try JSONValueDecoder().decode(Blob<Data>.self, from: v) }
            #expect(p == f)
            #expect(t == f)
        }
        for raw in [#""https://example.com""#, #""http://[""#, "123", "null"] {
            let d = Data("{\"value\":\(raw)}".utf8)
            let v = try JSONValue.decode(from: d)
            let f = classifyDecode { _ = try JSONDecoder().decode(Blob<URL>.self, from: d) }
            let p = classifyDecode { _ = try PopJSONDecoder().decode(Blob<URL>.self, from: d) }
            let t = classifyDecode { _ = try JSONValueDecoder().decode(Blob<URL>.self, from: v) }
            #expect(p == f)
            #expect(t == f)
        }

        // 5. Simultaneously held wide sibling containers (both <= 32 inline ring and > 32 overflow table).
        struct InterleavedWideSiblings: Decodable {
            let results: [[String: Int]]
            init(from decoder: Decoder) throws {
                var arr = try decoder.unkeyedContainer()
                var containers: [KeyedDecodingContainer<DynKey>] = []
                while !arr.isAtEnd {
                    containers.append(try arr.nestedContainer(keyedBy: DynKey.self))
                }
                let allKeyLists = containers.map(\.allKeys)
                var dicts = Array(repeating: [String: Int](), count: containers.count)
                let maxKeys = allKeyLists.map(\.count).max() ?? 0
                for kIdx in 0..<maxKeys {
                    for cIdx in containers.indices where kIdx < allKeyLists[cIdx].count {
                        let key = allKeyLists[cIdx][kIdx]
                        dicts[cIdx][key.stringValue] = try containers[cIdx].decode(Int.self, forKey: key)
                    }
                }
                results = dicts
            }
        }
        let siblingCount = 48 // Exceeds 32-slot inline ring to exercise evicted overflow lookup table
        let keysPerSibling = 40
        let expectedSiblings: [[String: Int]] = (0..<siblingCount).map { s in
            Dictionary(uniqueKeysWithValues: (0..<keysPerSibling).map { k in ("k_\(k)", s * 1000 + k) })
        }
        let sibBytes = try JSONEncoder().encode(expectedSiblings)
        let decodedSiblings = try PopJSONDecoder().decode(InterleavedWideSiblings.self, from: sibBytes)
        #expect(decodedSiblings.results == expectedSiblings)

        // 6. Multi-round large-field overwrites trigger mid-scope compaction cleanly with exact output.
        struct LargeRounds: Encodable {
            let rounds: Int
            let keys: Int
            func encode(to encoder: Encoder) throws {
                for r in 0..<rounds {
                    var c = encoder.container(keyedBy: DynKey.self)
                    let payload = String(repeating: String(r), count: 8192)
                    for i in 0..<keys {
                        try c.encode(payload, forKey: DynKey("field_\(i)"))
                    }
                }
            }
        }
        let largeData = try PopJSONEncoder().encode(LargeRounds(rounds: 5, keys: 64))
        #expect(largeData.filter { $0 == 0x3A }.count == 64)
        let largeDecoded = try JSONDecoder().decode([String: String].self, from: largeData)
        #expect(largeDecoded.count == 64)
        let expectedVal = String(repeating: "4", count: 8192)
        for i in 0..<64 {
            #expect(largeDecoded["field_\(i)"] == expectedVal)
        }
    }

    @Test("v1.1.7 review regressions: repeated trailing reopen, nested watermark compaction, embedded JSONValue non-finite path, typed end-of-array valueNotFound, fast numeric array tree boxing")
    func review117Regressions() throws {
        struct DynKey: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(_ s: String) { self.stringValue = s }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        // 1. Repeated trailing nestedUnkeyedContainer reopen preserves exact count and order.
        enum ArrayKey: String, CodingKey { case values, extra }
        struct ReopenSeries: Encodable {
            let count: Int
            func encode(to encoder: Encoder) throws {
                var root = encoder.container(keyedBy: ArrayKey.self)
                try root.encode("hdr", forKey: .extra)
                for i in 0..<count {
                    var c = root.nestedUnkeyedContainer(forKey: .values)
                    #expect(c.count == i)
                    try c.encode(i)
                }
            }
        }
        let seriesModel = ReopenSeries(count: 512)
        let fSeries = try JSONValue.decode(from: JSONEncoder().encode(seriesModel))
        let pSeries = try JSONValue.decode(from: PopJSONEncoder().encode(seriesModel))
        #expect(pSeries == fSeries)

        // 2. Multi-round non-trailing nestedContainer updates trigger mid-scope compaction cleanly.
        enum InnerKey: String, CodingKey { case text }
        struct NestedLargeRounds: Encodable {
            let rounds: Int
            let keys: Int
            func encode(to encoder: Encoder) throws {
                var root = encoder.container(keyedBy: DynKey.self)
                for r in 0..<rounds {
                    let payload = String(repeating: String(r), count: 8192)
                    for i in 0..<keys {
                        var inner = root.nestedContainer(keyedBy: InnerKey.self, forKey: DynKey("field_\(i)"))
                        try inner.encode(payload, forKey: .text)
                    }
                }
            }
        }
        let nestedData = try PopJSONEncoder().encode(NestedLargeRounds(rounds: 4, keys: 64))
        #expect(nestedData.filter { $0 == 0x3A }.count == 128) // 64 outer + 64 inner "text"
        let nestedDecoded = try JSONDecoder().decode([String: [String: String]].self, from: nestedData)
        #expect(nestedDecoded.count == 64)
        let expectedText = String(repeating: "3", count: 8192)
        for i in 0..<64 {
            #expect(nestedDecoded["field_\(i)"] == ["text": expectedText])
        }

        // 3. Embedded non-finite JSONValue rejected with full nested codingPath across PopJSONEncoder & JSONValueEncoder.
        struct Envelope<T: Encodable>: Encodable { let body: T }
        for bad in [Double.nan, Double.infinity, -Double.infinity] {
            let embedded = Envelope(body: JSONValue.object(["samples": .array([.number(1), .number(bad)])]))
            let fErr = Self.captureEncodeInvalidPath { try JSONEncoder().encode(embedded) }
            let pErr = Self.captureEncodeInvalidPath { try PopJSONEncoder().encode(embedded) }
            let tErr = Self.captureEncodeInvalidPath { _ = try JSONValueEncoder().encode(embedded); return Data() }
            #expect(fErr == "invalid:body/samples/Index 1")
            #expect(pErr == fErr)
            #expect(tErr == fErr)

            let dictEmbedded = Envelope(body: ["samples": JSONValue.array([.number(1), .number(bad)])])
            let pDictErr = Self.captureEncodeInvalidPath { try PopJSONEncoder().encode(dictEmbedded) }
            let tDictErr = Self.captureEncodeInvalidPath { _ = try JSONValueEncoder().encode(dictEmbedded); return Data() }
            #expect(pDictErr == "invalid:body/samples/Index 1")
            #expect(tDictErr == "invalid:body/samples/Index 1")
        }

        // 4. End-of-array valueNotFound reports the exact requested type (not Any).
        struct EndReader<T: Decodable>: Decodable {
            let result: String
            init(from decoder: Decoder) throws {
                var c = try decoder.unkeyedContainer()
                _ = try c.decode(Int.self)
                do {
                    _ = try c.decode(T.self)
                    result = "accepted"
                } catch DecodingError.valueNotFound(let type, let ctx) {
                    result = String(describing: type) + ":" + ctx.codingPath.map(\.stringValue).joined(separator: "/")
                }
            }
        }
        let endInput = Data("[1]".utf8)
        let fEndInt = try JSONDecoder().decode(EndReader<Int>.self, from: endInput).result
        let pEndInt = try PopJSONDecoder().decode(EndReader<Int>.self, from: endInput).result
        let tEndInt = try JSONValueDecoder().decode(EndReader<Int>.self, from: JSONValue.decode(from: endInput)).result
        #expect(fEndInt == "Int:Index 1")
        #expect(pEndInt == fEndInt)
        #expect(tEndInt == fEndInt)

        let fEndStr = try JSONDecoder().decode(EndReader<String>.self, from: endInput).result
        let pEndStr = try PopJSONDecoder().decode(EndReader<String>.self, from: endInput).result
        #expect(pEndStr == fEndStr)

        // 5. Fast homogeneous numeric array boxing in JSONValueEncoder matches Foundation byte->tree bit-for-bit.
        let floats: [Float] = [Float(-0.0), 0, 0.1, 19.99, -123.45, Float.leastNonzeroMagnitude, Float.greatestFiniteMagnitude]
        let decimals: [Decimal] = [
            0, Decimal(7) / 100, Decimal(11) / 100, Decimal(1999) / 100,
            Decimal(string: "-12345678901234567890.12345", locale: Locale(identifier: "en_US_POSIX"))!,
            Decimal(string: "1e-120", locale: Locale(identifier: "en_US_POSIX"))!,
        ]
        let doubles: [Double] = [-0.0, 0.0, 0.1, 19.99, 1e-308, 1e308]
        #expect(try JSONValueEncoder().encode(floats) == JSONValue.decode(from: JSONEncoder().encode(floats)))
        #expect(try JSONValueEncoder().encode(decimals) == JSONValue.decode(from: JSONEncoder().encode(decimals)))
        #expect(try JSONValueEncoder().encode(doubles) == JSONValue.decode(from: JSONEncoder().encode(doubles)))
        #expect(try JSONValueEncoder().encode([[1.0, 2.5], [-3.25]]) == JSONValue.decode(from: JSONEncoder().encode([[1.0, 2.5], [-3.25]])))
        #expect(throws: EncodingError.self) { _ = try JSONValueEncoder().encode([1.0, Double.nan]) }
        #expect(throws: EncodingError.self) { _ = try JSONValueEncoder().encode([Float(1), Float.infinity]) }
        #expect(throws: EncodingError.self) { _ = try JSONValueEncoder().encode([Decimal(1), Decimal.nan]) }
    }

    @Test("v1.1.9 review regressions: escaped key isolation, overwrite-then-reopen consistency, repeated wide-child reopen, DirectJSONParser cursor rewind, JSONValue Decimal 1e128..1e165, empty top-level Encodable rejection")
    func review119Regressions() throws {
        struct DynKey: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(_ s: String) { self.stringValue = s }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        // 1. Escaped key vs literal backslash key must never collide in trailing reopen cache (all 34 escapable ASCII chars).
        struct EscapedPairProbe: Encodable {
            let first: String
            let second: String
            let isObject: Bool
            let pad: Int
            func encode(to encoder: Encoder) throws {
                var root = encoder.container(keyedBy: DynKey.self)
                for i in 0..<pad {
                    try root.encode(i, forKey: DynKey("p\(i)"))
                }
                if isObject {
                    var a = root.nestedContainer(keyedBy: DynKey.self, forKey: DynKey(first))
                    try a.encode(1, forKey: DynKey("x"))
                    var b = root.nestedContainer(keyedBy: DynKey.self, forKey: DynKey(second))
                    try b.encode(2, forKey: DynKey("y"))
                } else {
                    var a = root.nestedUnkeyedContainer(forKey: DynKey(first))
                    try a.encode(1)
                    var b = root.nestedUnkeyedContainer(forKey: DynKey(second))
                    try b.encode(2)
                }
            }
        }
        var escapablePairs: [(String, String)] = []
        for code: UInt8 in 0..<32 {
            let escapedChar = String(UnicodeScalar(code))
            let literal: String
            switch code {
            case 0x08: literal = "\\b"
            case 0x09: literal = "\\t"
            case 0x0A: literal = "\\n"
            case 0x0C: literal = "\\f"
            case 0x0D: literal = "\\r"
            default: literal = String(format: "\\u%04x", code)
            }
            escapablePairs.append((escapedChar, literal))
        }
        escapablePairs.append(("\"", "\\\""))
        escapablePairs.append(("\\", "\\\\"))

        let fEnc = JSONEncoder()
        let pEnc = PopJSONEncoder()
        for (a, b) in escapablePairs {
            for (first, second) in [(a, b), (b, a)] {
                for isObject in [false, true] {
                    for pad in [0, 20] {
                        let probe = EscapedPairProbe(first: first, second: second, isObject: isObject, pad: pad)
                        let fVal = try JSONValue.decode(from: fEnc.encode(probe))
                        let pVal = try JSONValue.decode(from: pEnc.encode(probe))
                        #expect(pVal == fVal)
                    }
                }
            }
        }

        // 2. Overwriting trailing container with same-length or different-length value must invalidate lastClosed* cache completely.
        enum RowKey: String, CodingKey { case row }
        struct ReplaceArrayThenReopen: Encodable {
            let pad: Int
            let useJSONValue: Bool
            let replacement: [Int]
            var observedCountBox: CountBox
            func encode(to encoder: Encoder) throws {
                var root = encoder.container(keyedBy: DynKey.self)
                for i in 0..<pad { try root.encode(i, forKey: DynKey("p\(i)")) }
                var a = root.nestedUnkeyedContainer(forKey: DynKey("row"))
                try a.encode(1)
                try a.encode(2)
                if useJSONValue {
                    try root.encode(JSONValue.array(replacement.map { .number(Double($0)) }), forKey: DynKey("row"))
                } else {
                    try root.encode(replacement, forKey: DynKey("row"))
                }
                var b = root.nestedUnkeyedContainer(forKey: DynKey("row"))
                observedCountBox.value = b.count
                try b.encode(9)
            }
        }
        final class CountBox: @unchecked Sendable { var value: Int = -1 }

        for pad in [0, 20] {
            for useJSONValue in [false, true] {
                for replacement in [[123], [1234], [1, 2, 3]] {
                    let pBox = CountBox()
                    let pData = try pEnc.encode(ReplaceArrayThenReopen(pad: pad, useJSONValue: useJSONValue, replacement: replacement, observedCountBox: pBox))
                    #expect(pBox.value == replacement.count)
                    let pDecoded = try PopJSONDecoder().decode([String: JSONValue].self, from: pData)
                    let expectedArr = JSONValue.array((replacement + [9]).map { .number(Double($0)) })
                    #expect(pDecoded["row"] == expectedArr)
                    if useJSONValue {
                        let fBox = CountBox()
                        let fData = try fEnc.encode(ReplaceArrayThenReopen(pad: pad, useJSONValue: true, replacement: replacement, observedCountBox: fBox))
                        #expect(pBox.value == fBox.value)
                        #expect(try JSONValue.decode(from: pData) == JSONValue.decode(from: fData))
                    }
                }
            }
        }

        struct ReplaceObjectThenReopen: Encodable {
            let pad: Int
            let useJSONValue: Bool
            let replacementKey: String
            func encode(to encoder: Encoder) throws {
                var root = encoder.container(keyedBy: DynKey.self)
                for i in 0..<pad { try root.encode(i, forKey: DynKey("p\(i)")) }
                var a = root.nestedContainer(keyedBy: DynKey.self, forKey: DynKey("row"))
                try a.encode(1, forKey: DynKey("a"))
                if useJSONValue {
                    try root.encode(JSONValue.object([replacementKey: .number(2)]), forKey: DynKey("row"))
                } else {
                    try root.encode([replacementKey: 2], forKey: DynKey("row"))
                }
                var b = root.nestedContainer(keyedBy: DynKey.self, forKey: DynKey("row"))
                try b.encode(3, forKey: DynKey(replacementKey))
            }
        }
        for pad in [0, 20] {
            for useJSONValue in [false, true] {
                for replacementKey in ["b", "bb", "a"] {
                    let probe = ReplaceObjectThenReopen(pad: pad, useJSONValue: useJSONValue, replacementKey: replacementKey)
                    let pData = try pEnc.encode(probe)
                    if useJSONValue {
                        let fData = try fEnc.encode(probe)
                        #expect(try JSONValue.decode(from: pData) == JSONValue.decode(from: fData))
                    }
                    // Also ensure no duplicate keys inside raw JSON bytes (colon count proves uniqueness).
                    let decoded = try PopJSONDecoder().decode([String: JSONValue].self, from: pData)
                    if case .object(let inner) = decoded["row"] {
                        #expect(inner[replacementKey] == .number(3))
                        #expect(inner.count == 1)
                    } else {
                        Issue.record("Expected row object")
                    }
                    #expect(pData.filter { $0 == 0x3A }.count == pad + 2)
                }
            }
        }

        // 3. Repeated trailing wide-child reopen for plain key, escaped key, overwrite-then-reopen, and parent crossing 16 keys.
        struct WideChildReopen: Encodable {
            let keyName: String
            let count: Int
            let overwriteMidway: Bool
            func encode(to encoder: Encoder) throws {
                var root = encoder.container(keyedBy: DynKey.self)
                for i in 0..<count {
                    var child = root.nestedContainer(keyedBy: DynKey.self, forKey: DynKey(keyName))
                    try child.encode(i, forKey: DynKey("k\(i)"))
                    if overwriteMidway && i == 32 {
                        try child.encode(9999, forKey: DynKey("k0"))
                    }
                }
            }
        }
        for (keyName, overwrite) in [("child", false), ("child\nkey", false), ("child", true)] {
            let data = try pEnc.encode(WideChildReopen(keyName: keyName, count: 64, overwriteMidway: overwrite))
            #expect(data.filter { $0 == 0x3A }.count == 65) // 1 outer + 64 inner
            let decoded = try PopJSONDecoder().decode([String: [String: Int]].self, from: data)
            let inner = try #require(decoded[keyName])
            #expect(inner.count == 64)
            #expect(inner["k0"] == (overwrite ? 9999 : 0))
            #expect(inner["k63"] == 63)
        }

        // Parent crosses wideKeyTableThreshold (16) while a wide child's key table is parked.
        struct ParentCrossesThresholdWithParkedChild: Encodable {
            func encode(to encoder: Encoder) throws {
                var root = encoder.container(keyedBy: DynKey.self)
                for i in 0..<15 {
                    try root.encode(i, forKey: DynKey("p\(i)"))
                }
                for j in 0..<32 {
                    var child = root.nestedContainer(keyedBy: DynKey.self, forKey: DynKey("tail\nchild"))
                    try child.encode(j, forKey: DynKey("c\(j)"))
                }
                // Reopening escaped 16th key forces parent to build its key table while child's slot is parked.
                var childAgain = root.nestedContainer(keyedBy: DynKey.self, forKey: DynKey("tail\nchild"))
                try childAgain.encode(32, forKey: DynKey("c32"))
                try childAgain.encode(777, forKey: DynKey("c0"))
                try root.encode("done", forKey: DynKey("p16"))
            }
        }
        let crossData = try pEnc.encode(ParentCrossesThresholdWithParkedChild())
        let crossRef = try fEnc.encode(ParentCrossesThresholdWithParkedChild())
        #expect(try JSONValue.decode(from: crossData) == JSONValue.decode(from: crossRef))
        #expect(crossData.filter { $0 == 0x3A }.count == 15 + 1 + 33 + 1)

        // 4. DirectJSONParser rewinds cursor on failed readInt64 / readInt / readDouble / readString.
        let cursorCases: [(String, Double)] = [
            ("3.5", 3.5),
            ("-3.5", -3.5),
            ("12345678901234567890", 1.2345678901234567e+19),
            ("18446744073709551615", 1.8446744073709552e+19),
            ("-12345678901234567890", -1.2345678901234567e+19),
            ("9223372036854775808", 9.223372036854776e+18),
            ("12345678901234567890123", 1.2345678901234568e+22),
            ("0.0", 0.0),
            ("1e5", 100_000.0),
        ]
        for (rawToken, expected) in cursorCases {
            let bytes = Data(rawToken.utf8)
            let parsedDouble: Double = try bytes.withUnsafeBytes { raw in
                try DirectJSONParser.withRootParser(from: raw, maxDepth: DirectJSONParser.defaultMaxDepth) { parser in
                    let failedInt = try? parser.readInt64()
                    #expect(failedInt == nil)
                    #expect(parser.currentOffset == 0)
                    return try parser.readDouble()
                }
            }
            #expect(parsedDouble == expected)
        }
        // Array mixed Int64/UInt64 fallback without manual seek().
        let mixedArray = Data("[1, 18446744073709551615, 42]".utf8)
        let mixedOut: [Double] = try mixedArray.withUnsafeBytes { raw in
            try DirectJSONParser.withRootParser(from: raw, maxDepth: DirectJSONParser.defaultMaxDepth) { parser in
                var out: [Double] = []
                try parser.forEachArrayElement(depth: 0) { p in
                    if let i = try? p.readInt64() {
                        out.append(Double(i))
                    } else {
                        out.append(try p.readDouble())
                    }
                }
                return out
            }
        }
        #expect(mixedOut == [1.0, 1.8446744073709552e+19, 42.0])

        // readDouble overflow and readString failure also leave cursor at token start.
        let overflowToken = Data("1e400".utf8)
        _ = try? overflowToken.withUnsafeBytes { raw in
            try DirectJSONParser.withRootParser(from: raw, maxDepth: DirectJSONParser.defaultMaxDepth) { parser in
                #expect((try? parser.readDouble()) == nil)
                #expect(parser.currentOffset == 0)
            }
        }
        let badStringToken = Data("\"unterminated".utf8)
        _ = try? badStringToken.withUnsafeBytes { raw in
            try DirectJSONParser.withRootParser(from: raw, maxDepth: DirectJSONParser.defaultMaxDepth) { parser in
                #expect((try? parser.readString()) == nil)
                #expect(parser.currentOffset == 0)
            }
        }

        // 5. JSONValueDecoder Decimal 1e120...1e165 (and negative) round-trip, and overflow/underflow rejection.
        let treeEnc = JSONValueEncoder()
        let treeDec = JSONValueDecoder()
        for exp in 120...165 {
            for sign in [1.0, -1.0] {
                let d = sign * pow(10.0, Double(exp))
                let decoded = try treeDec.decode(Decimal.self, from: .number(d))
                #expect(!decoded.isNaN)
                let back = try treeEnc.encode(decoded)
                #expect(back == .number(d))
            }
        }
        let d10e127 = try #require(Decimal(string: "10e127", locale: Locale(identifier: "en_US_POSIX")))
        let tree10e127 = try treeEnc.encode(d10e127)
        #expect(try treeDec.decode(Decimal.self, from: tree10e127) == d10e127)
        let nearMax = try treeDec.decode(Decimal.self, from: .number(3.4e165))
        #expect(!nearMax.isNaN)
        for outOfRange in [3.5e165, 1e166, 1e200, -1e200, 1e-129, 1e-200] {
            #expect(throws: DecodingError.self) {
                _ = try treeDec.decode(Decimal.self, from: .number(outOfRange))
            }
        }

        // 6. Empty top-level Encodable throws EncodingError.invalidValue, while nested and synthesized empty structs emit {}.
        struct EmptyEnc: Encodable { func encode(to encoder: Encoder) throws {} }
        struct UnusedSVC: Encodable { func encode(to encoder: Encoder) throws { _ = encoder.singleValueContainer() } }
        struct SingleWrapper: Encodable {
            func encode(to encoder: Encoder) throws {
                var c = encoder.singleValueContainer()
                try c.encode(EmptyEnc())
            }
        }
        struct SynthesizedEmpty: Encodable {}
        struct NestedBox: Encodable { let item = EmptyEnc() }

        #expect(throws: EncodingError.self) { _ = try pEnc.encode(EmptyEnc()) }
        #expect(throws: EncodingError.self) { _ = try treeEnc.encode(EmptyEnc()) }
        #expect(throws: EncodingError.self) { _ = try pEnc.encode(UnusedSVC()) }
        #expect(throws: EncodingError.self) { _ = try treeEnc.encode(UnusedSVC()) }

        #expect(try String(decoding: pEnc.encode(SingleWrapper()), as: UTF8.self) == "{}")
        #expect(try treeEnc.encode(SingleWrapper()) == .object([:]))
        #expect(try String(decoding: pEnc.encode(SynthesizedEmpty()), as: UTF8.self) == "{}")
        #expect(try treeEnc.encode(SynthesizedEmpty()) == .object([:]))
        #expect(try String(decoding: pEnc.encode(NestedBox()), as: UTF8.self) == #"{"item":{}}"#)
        #expect(try treeEnc.encode(NestedBox()) == .object(["item": .object([:])]))
        #expect(try String(decoding: pEnc.encode([EmptyEnc()]), as: UTF8.self) == "[{}]")
        #expect(try treeEnc.encode([EmptyEnc()]) == .array([.object([:])]))
    }

    private static func captureEncodeInvalidPath(_ operation: () throws -> Data) -> String {
        do {
            _ = try operation()
            return "accepted"
        } catch EncodingError.invalidValue(_, let ctx) {
            return "invalid:" + ctx.codingPath.map(\.stringValue).joined(separator: "/")
        } catch {
            return "other:\(error)"
        }
    }
}
