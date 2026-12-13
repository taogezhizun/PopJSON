import Foundation
import PopJSON
import Testing

/// `JSONValueEncoder` and `JSONValueDecoder` must agree with what a default
/// `JSONEncoder` / `JSONDecoder` produce through `JSONValue`, the round trip
/// they replace.
@Suite struct JSONValueCodingTests {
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
        var negative: Int8
        var float: Float
        var json: JSONValue
        var set: Set<String>
    }

    /// Encodes with nested containers and super encoders, which the synthesized
    /// conformances above never use.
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
            for tag in tags {
                try tagsContainer.encode(tag)
            }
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
            while !tagsContainer.isAtEnd {
                tags.append(try tagsContainer.decode(String.self))
            }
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

    private static func throughData<T: Encodable>(_ value: T) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }

    private static let sample = Sample(
        leaf: Leaf(name: "a", count: 3, ratio: 0.25, flag: true, optional: nil, explicitNil: nil),
        leaves: [
            Leaf(name: "b", count: -7, ratio: 1e300, flag: false, optional: "x", explicitNil: 4),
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
        unsigned: 1 << 52,
        negative: -128,
        float: 1.5,
        json: .object(["k": .array([.null, .bool(false), .number(2), .string("s")])]),
        set: ["only"]
    )

    @Test func encodesAsJSONEncoderDoes() throws {
        #expect(try JSONValueEncoder().encode(Self.sample) == Self.throughData(Self.sample))
        let manual = Manual(id: 1, tags: ["t1", "t2"], base: "base", point: (3, 4))
        #expect(try JSONValueEncoder().encode(manual) == Self.throughData(manual))
        #expect(try JSONValueEncoder().encode([Int]()) == Self.throughData([Int]()))
        #expect(try JSONValueEncoder().encode("top") == .string("top"))
        #expect(try JSONValueEncoder().encode(Optional<Int>.none) == .null)
    }

    @Test func decodesWhatItEncodes() throws {
        let encoded = try JSONValueEncoder().encode(Self.sample)
        #expect(try JSONValueDecoder().decode(Sample.self, from: encoded) == Self.sample)
        let manual = Manual(id: 1, tags: ["t1"], base: "base", point: (3, 4))
        #expect(try JSONValueDecoder().decode(Manual.self, from: JSONValueEncoder().encode(manual)) == manual)
    }

    @Test func decodesWhatJSONEncoderProduced() throws {
        #expect(try JSONValueDecoder().decode(Sample.self, from: Self.throughData(Self.sample)) == Self.sample)
    }

    @Test func refusesNonFiniteNumbers() {
        #expect(throws: EncodingError.self) { try JSONValueEncoder().encode(Double.nan) }
        #expect(throws: EncodingError.self) { try JSONValueEncoder().encode([Double.infinity]) }
    }

    @Test func rejectsMismatchedValues() {
        #expect(throws: DecodingError.self) { try JSONValueDecoder().decode(Int.self, from: .number(1.5)) }
        #expect(throws: DecodingError.self) { try JSONValueDecoder().decode(UInt8.self, from: .number(256)) }
        #expect(throws: DecodingError.self) { try JSONValueDecoder().decode(String.self, from: .number(1)) }
        #expect(throws: DecodingError.self) { try JSONValueDecoder().decode(Bool.self, from: .null) }
        #expect(throws: DecodingError.self) { try JSONValueDecoder().decode(Kind.self, from: .string("gamma")) }
        #expect(throws: DecodingError.self) { try JSONValueDecoder().decode(Data.self, from: .string("not base64!")) }
        #expect(throws: DecodingError.self) {
            try JSONValueDecoder().decode(Leaf.self, from: .object(["name": .string("a")]))
        }
        #expect(throws: DecodingError.self) { try JSONValueDecoder().decode([Int].self, from: .object([:])) }
    }
}
