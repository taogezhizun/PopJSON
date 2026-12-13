import Foundation
import PopJSON
import YYJSON

// MARK: - Neutral Pure-Codable Models (Zero JSONValue / Zero Specialized Types)

/// Neutral business struct containing Int, String (ASCII + CJK + Emoji + escapes),
/// Bool, Double, and Optional<String> — zero PopJSON-specific types.
struct NeutralProductRow: Codable, Equatable {
    let id: Int
    let name: String
    let active: Bool
    let price: Double
    let city: String
    let rank: Int
    let memo: String?
}

/// Independent generic JSON tree enum (identical shape to `JSONValue`, renamed so
/// it completely bypasses `PopJSONDecoder`'s `JSONValue` fast path).
enum NeutralValue: Codable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([NeutralValue])
    case object([String: NeutralValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([NeutralValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: NeutralValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid JSON value")
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .number(let n): try container.encode(n)
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }
}

private func makeNeutralRows(count: Int) -> [NeutralProductRow] {
    let cities = ["San Francisco", "Tokyo", "東京", "München", "São Paulo", "London"]
    var rows: [NeutralProductRow] = []
    rows.reserveCapacity(count)
    for i in 0..<count {
        rows.append(NeutralProductRow(
            id: 100_000 + i,
            name: "Product #\(i) 🚀",
            active: (i & 1) == 0,
            price: Double((i % 5000) + 1) * 0.37,
            city: cities[i % cities.count],
            rank: (i * 37) % 1000,
            memo: (i % 3 == 0) ? "note \"quote\" #\(i)\nline2" : nil
        ))
    }
    return rows
}

private func measureMicros(
    _ name: String,
    innerOps: Int,
    warmup: Int = 3,
    iterations: Int = 11,
    _ body: () throws -> Int
) rethrows -> (name: String, medianUs: Double, minUs: Double, p90Us: Double) {
    var sink = 0
    for _ in 0..<warmup {
        for _ in 0..<innerOps { sink &+= try body() }
    }
    var samples: [Double] = []
    samples.reserveCapacity(iterations)
    let clock = ContinuousClock()
    for _ in 0..<iterations {
        let started = clock.now
        for _ in 0..<innerOps {
            sink &+= try body()
        }
        let d = started.duration(to: clock.now).components
        let totalUs = Double(d.seconds) * 1_000_000.0 + Double(d.attoseconds) / 1e12
        samples.append(totalUs / Double(innerOps))
    }
    samples.sort()
    let minUs = samples[0]
    let medianUs = samples[samples.count / 2]
    let p90Us = samples[min(samples.count - 1, Int(Double(samples.count - 1) * 0.9))]
    _ = sink
    return (name, medianUs, minUs, p90Us)
}

private func printMicrosTable(
    title: String,
    bytes: Int,
    rows: [(name: String, medianUs: Double, minUs: Double, p90Us: Double)],
    baselineName: String
) {
    print("\n=== \(title) (\(bytes) B) ===")
    let baseline = rows.first(where: { $0.name == baselineName })?.medianUs ?? rows.first?.medianUs ?? 1.0
    print(
        "Method".padding(toLength: 44, withPad: " ", startingAt: 0)
        + "Median(us)".leftPad(12)
        + "Min(us)".leftPad(10)
        + "P90(us)".leftPad(10)
        + "vs Found.".leftPad(11)
    )
    print(String(repeating: "-", count: 87))
    for r in rows {
        let ratio = r.medianUs > 0 ? baseline / r.medianUs : 0
        print(
            r.name.padding(toLength: 44, withPad: " ", startingAt: 0)
            + format(r.medianUs).leftPad(12)
            + format(r.minUs).leftPad(10)
            + format(r.p90Us).leftPad(10)
            + (format(ratio) + "x").leftPad(11)
        )
    }
}

func runNeutralCodableBenchmarks() throws {
    let foundationDecoder = JSONDecoder()
    let foundationEncoder = JSONEncoder()
    let sortedFoundationEncoder = JSONEncoder()
    sortedFoundationEncoder.outputFormatting = [.sortedKeys]
    let popDecoder = PopJSONDecoder()
    let popEncoder = PopJSONEncoder()
    let yyEncoder = YYJSONEncoder()
    var yyDecoderFast = YYJSONDecoder()
    yyDecoderFast.numberDecodingStrategy = .fast

    // -------------------------------------------------------------------------
    // Neutral 1: Single Small Object (114 B) — Decode & Encode
    // -------------------------------------------------------------------------
    do {
        let single = NeutralProductRow(
            id: 100_000,
            name: "Product #0 🚀",
            active: true,
            price: 0.37,
            city: "San Francisco",
            rank: 0,
            memo: "note \"quote\" #0\nline2"
        )
        let payload = try foundationEncoder.encode(single)

        // Strict pre-loop equality checks (Decode & Encode)
        verifyEqual(try popDecoder.decode(NeutralProductRow.self, from: payload), single)
        verifyEqual(try yyDecoderFast.decode(NeutralProductRow.self, from: payload), single)
        verifyEqual(try foundationDecoder.decode(NeutralProductRow.self, from: payload), single)
        verifyEqual(try foundationDecoder.decode(NeutralProductRow.self, from: try popEncoder.encode(single)), single)
        verifyEqual(try foundationDecoder.decode(NeutralProductRow.self, from: try yyEncoder.encode(single)), single)

        let innerOps = 5_000
        let decRows = [
            try measureMicros("PopJSONDecoder (Codable)", innerOps: innerOps) {
                try popDecoder.decode(NeutralProductRow.self, from: payload).id
            },
            try measureMicros("YYJSONDecoder(.fast) (Codable)", innerOps: innerOps) {
                try yyDecoderFast.decode(NeutralProductRow.self, from: payload).id
            },
            try measureMicros("Foundation.JSONDecoder (Codable)", innerOps: innerOps) {
                try foundationDecoder.decode(NeutralProductRow.self, from: payload).id
            },
        ]
        printMicrosTable(
            title: "Neutral Pure-Codable: Single Object Decode (NeutralProductRow)",
            bytes: payload.count,
            rows: decRows,
            baselineName: "Foundation.JSONDecoder (Codable)"
        )

        let encRows = [
            try measureMicros("PopJSONEncoder -> Data", innerOps: innerOps) {
                try popEncoder.encode(single).count
            },
            try measureMicros("YYJSONEncoder -> Data", innerOps: innerOps) {
                try yyEncoder.encode(single).count
            },
            try measureMicros("Foundation.JSONEncoder -> Data", innerOps: innerOps) {
                try foundationEncoder.encode(single).count
            },
        ]
        printMicrosTable(
            title: "Neutral Pure-Codable: Single Object Encode (NeutralProductRow)",
            bytes: payload.count,
            rows: encRows,
            baselineName: "Foundation.JSONEncoder -> Data"
        )
    }

    // -------------------------------------------------------------------------
    // Neutral 2: 10,000 Pure-Codable Business Rows (~1.1 MiB)
    //   - Decode (in-order keys)
    //   - Decode (alphabetically shuffled keys)
    //   - Encode
    // -------------------------------------------------------------------------
    do {
        let rows = makeNeutralRows(count: 10_000)
        let orderedData = try foundationEncoder.encode(rows)
        let shuffledData = try sortedFoundationEncoder.encode(rows)

        // Strict pre-loop equality checks
        verifyEqual(try popDecoder.decode([NeutralProductRow].self, from: orderedData), rows)
        verifyEqual(try yyDecoderFast.decode([NeutralProductRow].self, from: orderedData), rows)
        verifyEqual(try foundationDecoder.decode([NeutralProductRow].self, from: orderedData), rows)
        verifyEqual(try popDecoder.decode([NeutralProductRow].self, from: shuffledData), rows)
        verifyEqual(try yyDecoderFast.decode([NeutralProductRow].self, from: shuffledData), rows)
        verifyEqual(try foundationDecoder.decode([NeutralProductRow].self, from: shuffledData), rows)
        verifyEqual(try foundationDecoder.decode([NeutralProductRow].self, from: try popEncoder.encode(rows)), rows)
        verifyEqual(try foundationDecoder.decode([NeutralProductRow].self, from: try yyEncoder.encode(rows)), rows)

        var decOrdered: [BenchStats] = []
        decOrdered.append(try measure("PopJSONDecoder (Codable)", bytes: orderedData.count, warmup: 2, iterations: 11) {
            try popDecoder.decode([NeutralProductRow].self, from: orderedData).count
        }.0)
        decOrdered.append(try measure("YYJSONDecoder(.fast) (Codable)", bytes: orderedData.count, warmup: 2, iterations: 11) {
            try yyDecoderFast.decode([NeutralProductRow].self, from: orderedData).count
        }.0)
        decOrdered.append(try measure("Foundation.JSONDecoder (Codable)", bytes: orderedData.count, warmup: 2, iterations: 11) {
            try foundationDecoder.decode([NeutralProductRow].self, from: orderedData).count
        }.0)
        printTable(
            title: "Neutral Pure-Codable: 10,000 Rows Decode (In-Order Keys)",
            bytes: orderedData.count,
            rows: decOrdered,
            baselineName: "Foundation.JSONDecoder (Codable)"
        )

        var decShuffled: [BenchStats] = []
        decShuffled.append(try measure("PopJSONDecoder (Codable)", bytes: shuffledData.count, warmup: 2, iterations: 11) {
            try popDecoder.decode([NeutralProductRow].self, from: shuffledData).count
        }.0)
        decShuffled.append(try measure("YYJSONDecoder(.fast) (Codable)", bytes: shuffledData.count, warmup: 2, iterations: 11) {
            try yyDecoderFast.decode([NeutralProductRow].self, from: shuffledData).count
        }.0)
        decShuffled.append(try measure("Foundation.JSONDecoder (Codable)", bytes: shuffledData.count, warmup: 2, iterations: 11) {
            try foundationDecoder.decode([NeutralProductRow].self, from: shuffledData).count
        }.0)
        printTable(
            title: "Neutral Pure-Codable: 10,000 Rows Decode (Shuffled Keys)",
            bytes: shuffledData.count,
            rows: decShuffled,
            baselineName: "Foundation.JSONDecoder (Codable)"
        )

        var encRows: [BenchStats] = []
        encRows.append(try measure("PopJSONEncoder -> Data", bytes: orderedData.count, warmup: 2, iterations: 11) {
            try popEncoder.encode(rows).count
        }.0)
        encRows.append(try measure("YYJSONEncoder -> Data", bytes: orderedData.count, warmup: 2, iterations: 11) {
            try yyEncoder.encode(rows).count
        }.0)
        encRows.append(try measure("Foundation.JSONEncoder -> Data", bytes: orderedData.count, warmup: 2, iterations: 11) {
            try foundationEncoder.encode(rows).count
        }.0)
        printTable(
            title: "Neutral Pure-Codable: 10,000 Rows Encode",
            bytes: orderedData.count,
            rows: encRows,
            baselineName: "Foundation.JSONEncoder -> Data"
        )
    }

    // -------------------------------------------------------------------------
    // Neutral 3: 10,000-Entry [String: Int] Dictionary (~119 KiB)
    // -------------------------------------------------------------------------
    do {
        var map: [String: Int] = Dictionary(minimumCapacity: 10_000)
        for i in 0..<10_000 {
            map["key_\(i)"] = i * 17
        }
        let mapData = try foundationEncoder.encode(map)

        verifyEqual(try popDecoder.decode([String: Int].self, from: mapData), map)
        verifyEqual(try yyDecoderFast.decode([String: Int].self, from: mapData), map)
        verifyEqual(try foundationDecoder.decode([String: Int].self, from: mapData), map)
        verifyEqual(try foundationDecoder.decode([String: Int].self, from: try popEncoder.encode(map)), map)
        verifyEqual(try foundationDecoder.decode([String: Int].self, from: try yyEncoder.encode(map)), map)

        var mapDec: [BenchStats] = []
        mapDec.append(try measure("PopJSONDecoder -> [String: Int]", bytes: mapData.count, warmup: 2, iterations: 9) {
            try popDecoder.decode([String: Int].self, from: mapData).count
        }.0)
        mapDec.append(try measure("Foundation.JSONDecoder -> [String: Int]", bytes: mapData.count, warmup: 2, iterations: 9) {
            try foundationDecoder.decode([String: Int].self, from: mapData).count
        }.0)
        mapDec.append(try measure("YYJSONDecoder(.fast) -> [String: Int]", bytes: mapData.count, warmup: 1, iterations: 5) {
            try yyDecoderFast.decode([String: Int].self, from: mapData).count
        }.0)
        printTable(
            title: "Neutral Pure-Codable: 10,000-Entry [String: Int] Decode",
            bytes: mapData.count,
            rows: mapDec,
            baselineName: "Foundation.JSONDecoder -> [String: Int]"
        )

        var mapEnc: [BenchStats] = []
        mapEnc.append(try measure("PopJSONEncoder -> Data", bytes: mapData.count, warmup: 2, iterations: 9) {
            try popEncoder.encode(map).count
        }.0)
        mapEnc.append(try measure("Foundation.JSONEncoder -> Data", bytes: mapData.count, warmup: 2, iterations: 9) {
            try foundationEncoder.encode(map).count
        }.0)
        mapEnc.append(try measure("YYJSONEncoder -> Data", bytes: mapData.count, warmup: 1, iterations: 5) {
            try yyEncoder.encode(map).count
        }.0)
        printTable(
            title: "Neutral Pure-Codable: 10,000-Entry [String: Int] Encode",
            bytes: mapData.count,
            rows: mapEnc,
            baselineName: "Foundation.JSONEncoder -> Data"
        )
    }

    // -------------------------------------------------------------------------
    // Neutral 4: Generic Recursive Enum Control ([NeutralValue] vs [JSONValue])
    // -------------------------------------------------------------------------
    do {
        let payload = makeJSONValuePayload(itemCount: 3_500)
        let refNeutral = try foundationDecoder.decode([NeutralValue].self, from: payload)
        verifyEqual(try popDecoder.decode([NeutralValue].self, from: payload), refNeutral)
        verifyEqual(try yyDecoderFast.decode([NeutralValue].self, from: payload), refNeutral)

        var rows: [BenchStats] = []
        rows.append(try measure("PopJSONDecoder -> [NeutralValue] (generic)", bytes: payload.count, warmup: 1, iterations: 7) {
            try popDecoder.decode([NeutralValue].self, from: payload).count
        }.0)
        rows.append(try measure("YYJSONDecoder(.fast) -> [NeutralValue]", bytes: payload.count, warmup: 1, iterations: 7) {
            try yyDecoderFast.decode([NeutralValue].self, from: payload).count
        }.0)
        rows.append(try measure("Foundation.JSONDecoder -> [NeutralValue]", bytes: payload.count, warmup: 1, iterations: 7) {
            try foundationDecoder.decode([NeutralValue].self, from: payload).count
        }.0)
        printTable(
            title: "Control: 3,500 Rows -> Generic [NeutralValue] (No JSONValue Fast-Path)",
            bytes: payload.count,
            rows: rows,
            baselineName: "Foundation.JSONDecoder -> [NeutralValue]"
        )
    }
}
