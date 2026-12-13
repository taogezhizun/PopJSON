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
}
