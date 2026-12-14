import Foundation
import PopJSON
import YYJSON

// MARK: - Public Fixture Loader

private func loadFixture(_ name: String) -> Data? {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures")
        .appendingPathComponent(name)
    return try? Data(contentsOf: url)
}

// MARK: - Typed Codable Models for Official Public Fixtures

struct TwitterFeed: Codable, Equatable {
    struct Metadata: Codable, Equatable {
        let result_type: String
        let iso_language_code: String
    }

    struct User: Codable, Equatable {
        let id: Int64
        let id_str: String
        let name: String
        let screen_name: String
        let location: String
        let description: String
        let url: String?
        let protected: Bool
        let followers_count: Int
        let friends_count: Int
        let listed_count: Int
        let created_at: String
        let favourites_count: Int
        let utc_offset: Int?
        let time_zone: String?
        let geo_enabled: Bool
        let verified: Bool
        let statuses_count: Int
        let lang: String
    }

    struct Status: Codable, Equatable {
        let metadata: Metadata
        let created_at: String
        let id: Int64
        let id_str: String
        let text: String
        let source: String
        let truncated: Bool
        let in_reply_to_status_id: Int64?
        let in_reply_to_user_id: Int64?
        let in_reply_to_screen_name: String?
        let user: User
        let retweet_count: Int
        let favorite_count: Int
        let favorited: Bool
        let retweeted: Bool
        let lang: String
    }

    struct SearchMetadata: Codable, Equatable {
        let completed_in: Double
        let max_id: Int64
        let max_id_str: String
        let next_results: String?
        let query: String
        let refresh_url: String
        let count: Int
        let since_id: Int64
        let since_id_str: String
    }

    let statuses: [Status]
    let search_metadata: SearchMetadata
}

struct CitmCatalog: Codable, Equatable {
    struct Event: Codable, Equatable {
        let description: String?
        let id: Int64
        let logo: String?
        let name: String
        let subTopicIds: [Int64]
        let subjectCode: String?
        let subtitle: String?
        let topicIds: [Int64]
    }

    struct Price: Codable, Equatable {
        let amount: Int
        let audienceSubCategoryId: Int64
        let seatCategoryId: Int64
    }

    struct Area: Codable, Equatable {
        let areaId: Int64
        let blockIds: [Int64]
    }

    struct SeatCategory: Codable, Equatable {
        let areas: [Area]
        let seatCategoryId: Int64
    }

    struct Performance: Codable, Equatable {
        let eventId: Int64
        let id: Int64
        let logo: String?
        let name: String?
        let prices: [Price]
        let seatCategories: [SeatCategory]
        let seatMapImage: String?
        let start: Int64
        let venueCode: String
    }

    let areaNames: [String: String]
    let audienceSubCategoryNames: [String: String]
    let blockNames: [String: String]
    let events: [String: Event]
    let performances: [Performance]
    let seatCategoryNames: [String: String]
    let subTopicNames: [String: String]
    let subjectNames: [String: String]
    let topicNames: [String: String]
    let topicSubTopics: [String: [Int64]]
    let venueNames: [String: String]
}

struct CanadaGeoJSON: Codable, Equatable {
    struct Properties: Codable, Equatable {
        let name: String
    }

    struct Geometry: Codable, Equatable {
        let type: String
        let coordinates: [[[Double]]]
    }

    struct Feature: Codable, Equatable {
        let type: String
        let properties: Properties
        let geometry: Geometry
    }

    let type: String
    let features: [Feature]
}

// MARK: - Single-Pass Cursor Sparse Extractors (matches swift-yyjson-benchmark Access)

private func extractTwitterSparseDirect(from data: Data) throws -> Int {
    try data.withUnsafeBytes { raw in
        var scratch = DirectJSONScratch()
        return try DirectJSONParser.withRootParser(from: raw, scratch: &scratch) { parser in
            var checksum = 0
            try parser.forEachObjectMember(depth: 0) { p, key in
                if key.utf8Count == 8, p.key(key, equals: "statuses") {
                    try p.forEachArrayElement(depth: 1) { sp in
                        try sp.forEachObjectMember(depth: 2) { fp, fkey in
                            switch fkey.utf8Count {
                            case 4:
                                if fp.key(fkey, equals: "text") {
                                    checksum &+= (try fp.readString()).utf8.count
                                    return
                                }
                                if fp.key(fkey, equals: "user") {
                                    try fp.forEachObjectMember(depth: 3) { up, ukey in
                                        if ukey.utf8Count == 11, up.key(ukey, equals: "screen_name") {
                                            checksum &+= (try up.readString()).utf8.count
                                        } else {
                                            try up.skipValue(depth: 4)
                                        }
                                    }
                                    return
                                }
                            case 6:
                                if fp.key(fkey, equals: "id_str") {
                                    checksum &+= (try fp.readString()).utf8.count
                                    return
                                }
                            case 13:
                                if fp.key(fkey, equals: "retweet_count") {
                                    checksum &+= try fp.readInt()
                                    return
                                }
                            default:
                                break
                            }
                            try fp.skipValue(depth: 3)
                        }
                    }
                } else {
                    try p.skipValue(depth: 1)
                }
            }
            return checksum
        }
    }
}

private func extractCitmSparseDirect(from data: Data) throws -> Int {
    try data.withUnsafeBytes { raw in
        var scratch = DirectJSONScratch()
        return try DirectJSONParser.withRootParser(from: raw, scratch: &scratch) { parser in
            var checksum = 0
            try parser.forEachObjectMember(depth: 0) { p, key in
                if key.utf8Count == 12, p.key(key, equals: "performances") {
                    try p.forEachArrayElement(depth: 1) { pp in
                        try pp.forEachObjectMember(depth: 2) { fp, fkey in
                            switch fkey.utf8Count {
                            case 5:
                                if fp.key(fkey, equals: "start") {
                                    checksum &+= Int(truncatingIfNeeded: try fp.readInt64())
                                    return
                                }
                            case 6:
                                if fp.key(fkey, equals: "prices") {
                                    try fp.forEachArrayElement(depth: 3) { prp in
                                        try prp.forEachObjectMember(depth: 4) { prfp, prkey in
                                            if prkey.utf8Count == 6, prfp.key(prkey, equals: "amount") {
                                                checksum &+= try prfp.readInt()
                                            } else {
                                                try prfp.skipValue(depth: 5)
                                            }
                                        }
                                    }
                                    return
                                }
                            case 7:
                                if fp.key(fkey, equals: "eventId") {
                                    checksum &+= Int(truncatingIfNeeded: try fp.readInt64())
                                    return
                                }
                            default:
                                break
                            }
                            try fp.skipValue(depth: 3)
                        }
                    }
                } else {
                    try p.skipValue(depth: 1)
                }
            }
            return checksum
        }
    }
}

private func extractCanadaCoordinatesDirect(from data: Data) throws -> Int {
    try data.withUnsafeBytes { raw in
        var scratch = DirectJSONScratch()
        return try DirectJSONParser.withRootParser(from: raw, scratch: &scratch) { parser in
            var count = 0
            try parser.forEachObjectMember(depth: 0) { p, key in
                if key.utf8Count == 8, p.key(key, equals: "features") {
                    try p.forEachArrayElement(depth: 1) { fp in
                        try fp.forEachObjectMember(depth: 2) { fmp, fmkey in
                            if fmkey.utf8Count == 8, fmp.key(fmkey, equals: "geometry") {
                                try fmp.forEachObjectMember(depth: 3) { gp, gkey in
                                    if gkey.utf8Count == 11, gp.key(gkey, equals: "coordinates") {
                                        try gp.forEachArrayElement(depth: 4) { poly in
                                            try poly.forEachArrayElement(depth: 5) { pt in
                                                var x = 0.0, y = 0.0, idx = 0
                                                try pt.forEachArrayElement(depth: 6) { num in
                                                    let v = try num.readDouble()
                                                    if idx == 0 { x = v } else { y = v }
                                                    idx &+= 1
                                                }
                                                if x.isFinite && y.isFinite { count &+= 1 }
                                            }
                                        }
                                    } else {
                                        try gp.skipValue(depth: 4)
                                    }
                                }
                            } else {
                                try fmp.skipValue(depth: 3)
                            }
                        }
                    }
                } else {
                    try p.skipValue(depth: 1)
                }
            }
            return count
        }
    }
}

// MARK: - Run Public Fixture Benchmarks

func runPublicFixtureBenchmarks() throws {
    let foundationDecoder = JSONDecoder()
    let foundationEncoder = JSONEncoder()
    let popDecoder = PopJSONDecoder()
    let popEncoder = PopJSONEncoder()
    let yyEncoder = YYJSONEncoder()
    let yyDecoderLossless = YYJSONDecoder()
    var yyDecoderFast = YYJSONDecoder()
    yyDecoderFast.numberDecodingStrategy = .fast

    // -------------------------------------------------------------------------
    // Public Fixture 1: twitter.json (~617 KiB)
    // -------------------------------------------------------------------------
    if let data = loadFixture("twitter.json") {
        // Strict pre-loop Parse / Materialize equality check
        let refTwitterTree = try foundationDecoder.decode(JSONValue.self, from: data)
        verifyEqual(try JSONValue.decode(from: data), refTwitterTree)
        let popTwitterDoc = try PopJSONDocument(data: data)
        verifyEqual(try popTwitterDoc.jsonValue(), refTwitterTree)
        let yyTwitterDoc = try YYJSONDocument(data: data)
        verifyEqual(yyTwitterDoc.root.map(materializeJSONValue(from:)) ?? .null, refTwitterTree)

        // 1A: Parse / Materialize
        var parseRows: [BenchStats] = []
        let (p0, _) = try measure("PopJSONDocument (pure-Swift lazy DOM)", bytes: data.count, warmup: 3, iterations: 15) {
            let doc = try PopJSONDocument(data: data)
            return doc.count ?? 0
        }
        parseRows.append(p0)

        let (p1, _) = try measure("YYJSONDocument (C DOM parse only)", bytes: data.count, warmup: 3, iterations: 15) {
            let doc = try YYJSONDocument(data: data)
            return doc.rootObject != nil ? 1 : 0
        }
        parseRows.append(p1)

        let (p2, _) = try measure("PopJSON.JSONValue.decode", bytes: data.count, warmup: 3, iterations: 15) {
            let v = try JSONValue.decode(from: data)
            if case .object(let d) = v { return d.count }
            return 0
        }
        parseRows.append(p2)

        let (p3, _) = try measure("YYJSONDocument -> JSONValue", bytes: data.count, warmup: 3, iterations: 15) {
            let doc = try YYJSONDocument(data: data)
            let v = doc.root.map(materializeJSONValue(from:)) ?? .null
            if case .object(let d) = v { return d.count }
            return 0
        }
        parseRows.append(p3)

        let (p4, _) = try measure("Foundation.JSONSerialization", bytes: data.count, warmup: 3, iterations: 15) {
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            return obj?.count ?? 0
        }
        parseRows.append(p4)

        let (p5, _) = try measure("YYJSONSerialization", bytes: data.count, warmup: 3, iterations: 15) {
            let obj = try YYJSONSerialization.jsonObject(with: data) as? [String: Any]
            return obj?.count ?? 0
        }
        parseRows.append(p5)

        let (p6, _) = try measure("Foundation.JSONDecoder -> JSONValue", bytes: data.count, warmup: 2, iterations: 9) {
            let v = try foundationDecoder.decode(JSONValue.self, from: data)
            if case .object(let d) = v { return d.count }
            return 0
        }
        parseRows.append(p6)

        printTable(
            title: "Public Fixture: twitter.json — Parse / Materialize",
            bytes: data.count,
            rows: parseRows,
            baselineName: "Foundation.JSONSerialization"
        )

        // 1B: End-to-End Parse + Sparse Access (4 fields per status)
        let refChecksum = try extractTwitterSparseDirect(from: data)
        var sparseRows: [BenchStats] = []
        let (sp1, _) = try measure("PopJSON.DirectJSONParser (cursor)", bytes: data.count, warmup: 3, iterations: 15) {
            let c = try extractTwitterSparseDirect(from: data)
            precondition(c == refChecksum)
            return c
        }
        sparseRows.append(sp1)

        let (sp1a, _) = try measure("PopJSONDocument (parse + zero-copy utf8)", bytes: data.count, warmup: 3, iterations: 15) {
            let doc = try PopJSONDocument(data: data)
            var c = 0
            if let statuses = doc["statuses"]?.array {
                for s in statuses {
                    c &+= s["id_str"]?.utf8Count ?? 0
                    c &+= s["text"]?.utf8Count ?? 0
                    c &+= s["user"]?["screen_name"]?.utf8Count ?? 0
                    c &+= s["retweet_count"]?.intValue ?? 0
                }
            }
            precondition(c == refChecksum)
            return c
        }
        sparseRows.append(sp1a)

        let (sp1b, _) = try measure("PopJSONDocument (parse + String access)", bytes: data.count, warmup: 3, iterations: 15) {
            let doc = try PopJSONDocument(data: data)
            var c = 0
            if let statuses = doc["statuses"]?.array {
                for s in statuses {
                    c &+= s["id_str"]?.stringValue?.utf8.count ?? 0
                    c &+= s["text"]?.stringValue?.utf8.count ?? 0
                    c &+= s["user"]?["screen_name"]?.stringValue?.utf8.count ?? 0
                    c &+= s["retweet_count"]?.intValue ?? 0
                }
            }
            precondition(c == refChecksum)
            return c
        }
        sparseRows.append(sp1b)

        let (sp2, _) = try measure("YYJSONDocument (parse + access)", bytes: data.count, warmup: 3, iterations: 15) {
            let doc = try YYJSONDocument(data: data)
            var c = 0
            if let statuses = doc.root?["statuses"]?.array {
                for s in statuses {
                    c &+= s["id_str"]?.string?.utf8.count ?? 0
                    c &+= s["text"]?.string?.utf8.count ?? 0
                    c &+= s["user"]?["screen_name"]?.string?.utf8.count ?? 0
                    c &+= Int(s["retweet_count"]?.number ?? 0)
                }
            }
            precondition(c == refChecksum)
            return c
        }
        sparseRows.append(sp2)

        let (sp3, _) = try measure("Foundation.JSONSerialization (parse+access)", bytes: data.count, warmup: 3, iterations: 15) {
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            var c = 0
            if let statuses = obj?["statuses"] as? [[String: Any]] {
                for s in statuses {
                    c &+= (s["id_str"] as? String)?.utf8.count ?? 0
                    c &+= (s["text"] as? String)?.utf8.count ?? 0
                    c &+= ((s["user"] as? [String: Any])?["screen_name"] as? String)?.utf8.count ?? 0
                    c &+= (s["retweet_count"] as? Int) ?? 0
                }
            }
            precondition(c == refChecksum)
            return c
        }
        sparseRows.append(sp3)

        printTable(
            title: "Public Fixture: twitter.json — Parse + Sparse Access",
            bytes: data.count,
            rows: sparseRows,
            baselineName: "Foundation.JSONSerialization (parse+access)"
        )

        // 1C: Typed Codable Decode & Encode
        let refFeed = try foundationDecoder.decode(TwitterFeed.self, from: data)
        let popFeed = try popDecoder.decode(TwitterFeed.self, from: data)
        let yyFeed = try yyDecoderFast.decode(TwitterFeed.self, from: data)
        precondition(popFeed == refFeed)
        precondition(yyFeed == refFeed)

        var decRows: [BenchStats] = []
        let (d1, _) = try measure("PopJSONDecoder (Codable)", bytes: data.count, warmup: 3, iterations: 15) {
            let f = try popDecoder.decode(TwitterFeed.self, from: data)
            return f.statuses.count
        }
        decRows.append(d1)

        let (d2, _) = try measure("YYJSONDecoder(.fast) (Codable)", bytes: data.count, warmup: 3, iterations: 15) {
            let f = try yyDecoderFast.decode(TwitterFeed.self, from: data)
            return f.statuses.count
        }
        decRows.append(d2)

        let (d3, _) = try measure("Foundation.JSONDecoder (Codable)", bytes: data.count, warmup: 3, iterations: 15) {
            let f = try foundationDecoder.decode(TwitterFeed.self, from: data)
            return f.statuses.count
        }
        decRows.append(d3)

        printTable(
            title: "Public Fixture: twitter.json — Codable Decode (TwitterFeed)",
            bytes: data.count,
            rows: decRows,
            baselineName: "Foundation.JSONDecoder (Codable)"
        )

        let popFeedEncoded = try popEncoder.encode(refFeed)
        let yyFeedEncoded = try yyEncoder.encode(refFeed)
        verifyEqual(try foundationDecoder.decode(TwitterFeed.self, from: popFeedEncoded), refFeed)
        verifyEqual(try foundationDecoder.decode(TwitterFeed.self, from: yyFeedEncoded), refFeed)
        let encodedBytes = popFeedEncoded.count
        var encRows: [BenchStats] = []
        let (e1, _) = try measure("PopJSONEncoder -> Data", bytes: encodedBytes, warmup: 3, iterations: 15) {
            try popEncoder.encode(refFeed).count
        }
        encRows.append(e1)

        let (e2, _) = try measure("YYJSONEncoder -> Data", bytes: encodedBytes, warmup: 3, iterations: 15) {
            try yyEncoder.encode(refFeed).count
        }
        encRows.append(e2)

        let (e3, _) = try measure("Foundation.JSONEncoder -> Data", bytes: encodedBytes, warmup: 3, iterations: 15) {
            try foundationEncoder.encode(refFeed).count
        }
        encRows.append(e3)

        printTable(
            title: "Public Fixture: twitter.json — Codable Encode (TwitterFeed)",
            bytes: encodedBytes,
            rows: encRows,
            baselineName: "Foundation.JSONEncoder -> Data"
        )

        // Parse + Format (Pretty 2-space + Sorted Keys) vs Foundation.JSONSerialization
        let popFormatted = try PopJSONDocument(data: data).formattedJSONData(
            options: [.indentationTwoSpaces, .sortedKeys]
        )
        let foundationFormatted = try JSONSerialization.data(
            withJSONObject: try JSONSerialization.jsonObject(with: data),
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        verifyEqual(
            try JSONValue.decode(from: popFormatted),
            try JSONValue.decode(from: foundationFormatted),
            "twitter.json formatted output mismatch"
        )

        var fmtRows: [BenchStats] = []
        let (f1, _) = try measure("PopJSONDocument.formattedJSONData (2sp+sorted)", bytes: data.count, warmup: 3, iterations: 15) {
            try PopJSONDocument(data: data).formattedJSONData(
                options: [.indentationTwoSpaces, .sortedKeys]
            ).count
        }
        fmtRows.append(f1)

        let (f2, _) = try measure("Foundation.JSONSerialization (pretty+sorted)", bytes: data.count, warmup: 3, iterations: 15) {
            let obj = try JSONSerialization.jsonObject(with: data)
            return try JSONSerialization.data(
                withJSONObject: obj,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            ).count
        }
        fmtRows.append(f2)

        printTable(
            title: "Public Fixture: twitter.json — Parse + Format (Pretty + Sorted Keys)",
            bytes: data.count,
            rows: fmtRows,
            baselineName: "Foundation.JSONSerialization (pretty+sorted)"
        )
    }

    // -------------------------------------------------------------------------
    // Public Fixture 2: citm_catalog.json (~1.65 MiB)
    // -------------------------------------------------------------------------
    if let data = loadFixture("citm_catalog.json") {
        let popCitmTree = try JSONValue.decode(from: data)
        let popCitmDoc = try PopJSONDocument(data: data)
        verifyEqual(try popCitmDoc.jsonValue(), popCitmTree)
        let yyCitmDoc = try YYJSONDocument(data: data)
        precondition((yyCitmDoc.root.map(materializeJSONValue(from:)) ?? .null) == popCitmTree)

        var parseRows: [BenchStats] = []
        let (p0, _) = try measure("PopJSONDocument (pure-Swift lazy DOM)", bytes: data.count, warmup: 2, iterations: 11) {
            let doc = try PopJSONDocument(data: data)
            return doc.count ?? 0
        }
        parseRows.append(p0)

        let (p1, _) = try measure("YYJSONDocument (C DOM parse only)", bytes: data.count, warmup: 2, iterations: 11) {
            let doc = try YYJSONDocument(data: data)
            return doc.rootObject != nil ? 1 : 0
        }
        parseRows.append(p1)

        let (p2, _) = try measure("PopJSON.JSONValue.decode", bytes: data.count, warmup: 2, iterations: 11) {
            let v = try JSONValue.decode(from: data)
            if case .object(let d) = v { return d.count }
            return 0
        }
        parseRows.append(p2)

        let (p3, _) = try measure("YYJSONDocument -> JSONValue", bytes: data.count, warmup: 2, iterations: 11) {
            let doc = try YYJSONDocument(data: data)
            let v = doc.root.map(materializeJSONValue(from:)) ?? .null
            if case .object(let d) = v { return d.count }
            return 0
        }
        parseRows.append(p3)

        let (p4, _) = try measure("Foundation.JSONSerialization", bytes: data.count, warmup: 2, iterations: 11) {
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            return obj?.count ?? 0
        }
        parseRows.append(p4)

        let (p5, _) = try measure("YYJSONSerialization", bytes: data.count, warmup: 2, iterations: 11) {
            let obj = try YYJSONSerialization.jsonObject(with: data) as? [String: Any]
            return obj?.count ?? 0
        }
        parseRows.append(p5)

        printTable(
            title: "Public Fixture: citm_catalog.json — Parse / Materialize",
            bytes: data.count,
            rows: parseRows,
            baselineName: "Foundation.JSONSerialization"
        )

        // Sparse access
        let refCitmSum = try extractCitmSparseDirect(from: data)
        var sparseRows: [BenchStats] = []
        let (sp1, _) = try measure("PopJSON.DirectJSONParser (cursor)", bytes: data.count, warmup: 2, iterations: 11) {
            let c = try extractCitmSparseDirect(from: data)
            precondition(c == refCitmSum)
            return c
        }
        sparseRows.append(sp1)

        let (sp1b, _) = try measure("PopJSONDocument (parse + access)", bytes: data.count, warmup: 2, iterations: 11) {
            let doc = try PopJSONDocument(data: data)
            var c = 0
            if let perfs = doc["performances"]?.array {
                for perf in perfs {
                    c &+= perf["eventId"]?.intValue ?? 0
                    c &+= perf["start"]?.intValue ?? 0
                    if let prices = perf["prices"]?.array {
                        for price in prices {
                            c &+= price["amount"]?.intValue ?? 0
                        }
                    }
                }
            }
            precondition(c == refCitmSum)
            return c
        }
        sparseRows.append(sp1b)

        let (sp2, _) = try measure("YYJSONDocument (parse + access)", bytes: data.count, warmup: 2, iterations: 11) {
            let doc = try YYJSONDocument(data: data)
            var c = 0
            if let perfs = doc.root?["performances"]?.array {
                for perf in perfs {
                    c &+= Int(perf["eventId"]?.number ?? 0)
                    c &+= Int(perf["start"]?.number ?? 0)
                    if let prices = perf["prices"]?.array {
                        for price in prices {
                            c &+= Int(price["amount"]?.number ?? 0)
                        }
                    }
                }
            }
            precondition(c == refCitmSum)
            return c
        }
        sparseRows.append(sp2)

        let (sp3, _) = try measure("Foundation.JSONSerialization (parse+access)", bytes: data.count, warmup: 2, iterations: 11) {
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            var c = 0
            if let perfs = obj?["performances"] as? [[String: Any]] {
                for perf in perfs {
                    c &+= (perf["eventId"] as? Int) ?? 0
                    c &+= (perf["start"] as? Int) ?? 0
                    if let prices = perf["prices"] as? [[String: Any]] {
                        for price in prices {
                            c &+= (price["amount"] as? Int) ?? 0
                        }
                    }
                }
            }
            precondition(c == refCitmSum)
            return c
        }
        sparseRows.append(sp3)

        printTable(
            title: "Public Fixture: citm_catalog.json — Parse + Sparse Access",
            bytes: data.count,
            rows: sparseRows,
            baselineName: "Foundation.JSONSerialization (parse+access)"
        )

        // Codable Decode & Encode
        let refCatalog = try foundationDecoder.decode(CitmCatalog.self, from: data)
        let popCatalog = try popDecoder.decode(CitmCatalog.self, from: data)
        let yyCatalog = try yyDecoderFast.decode(CitmCatalog.self, from: data)
        precondition(popCatalog == refCatalog)
        precondition(yyCatalog == refCatalog)

        var decRows: [BenchStats] = []
        let (d1, _) = try measure("PopJSONDecoder (Codable)", bytes: data.count, warmup: 2, iterations: 11) {
            let c = try popDecoder.decode(CitmCatalog.self, from: data)
            return c.performances.count
        }
        decRows.append(d1)

        let (d2, _) = try measure("YYJSONDecoder(.fast) (Codable)", bytes: data.count, warmup: 2, iterations: 11) {
            let c = try yyDecoderFast.decode(CitmCatalog.self, from: data)
            return c.performances.count
        }
        decRows.append(d2)

        let (d3, _) = try measure("Foundation.JSONDecoder (Codable)", bytes: data.count, warmup: 2, iterations: 11) {
            let c = try foundationDecoder.decode(CitmCatalog.self, from: data)
            return c.performances.count
        }
        decRows.append(d3)

        printTable(
            title: "Public Fixture: citm_catalog.json — Codable Decode (CitmCatalog)",
            bytes: data.count,
            rows: decRows,
            baselineName: "Foundation.JSONDecoder (Codable)"
        )

        let popCitmEncoded = try popEncoder.encode(refCatalog)
        let yyCitmEncoded = try yyEncoder.encode(refCatalog)
        verifyEqual(try foundationDecoder.decode(CitmCatalog.self, from: popCitmEncoded), refCatalog)
        verifyEqual(try foundationDecoder.decode(CitmCatalog.self, from: yyCitmEncoded), refCatalog)
        let encodedBytes = popCitmEncoded.count
        var encRows: [BenchStats] = []
        let (e1, _) = try measure("PopJSONEncoder -> Data", bytes: encodedBytes, warmup: 2, iterations: 11) {
            try popEncoder.encode(refCatalog).count
        }
        encRows.append(e1)

        let (e2, _) = try measure("YYJSONEncoder -> Data", bytes: encodedBytes, warmup: 2, iterations: 11) {
            try yyEncoder.encode(refCatalog).count
        }
        encRows.append(e2)

        let (e3, _) = try measure("Foundation.JSONEncoder -> Data", bytes: encodedBytes, warmup: 2, iterations: 11) {
            try foundationEncoder.encode(refCatalog).count
        }
        encRows.append(e3)

        printTable(
            title: "Public Fixture: citm_catalog.json — Codable Encode (CitmCatalog)",
            bytes: encodedBytes,
            rows: encRows,
            baselineName: "Foundation.JSONEncoder -> Data"
        )
    }

    // -------------------------------------------------------------------------
    // Public Fixture 3: canada.json (~2.15 MiB, GeoJSON float-heavy)
    // -------------------------------------------------------------------------
    if let data = loadFixture("canada.json") {
        let popCanadaTree = try JSONValue.decode(from: data)
        let popCanadaDoc = try PopJSONDocument(data: data)
        verifyEqual(try popCanadaDoc.jsonValue(), popCanadaTree)
        let yyCanadaDoc = try YYJSONDocument(data: data)
        precondition((yyCanadaDoc.root.map(materializeJSONValue(from:)) ?? .null) == popCanadaTree)

        var parseRows: [BenchStats] = []
        let (p0, _) = try measure("PopJSONDocument (pure-Swift lazy DOM)", bytes: data.count, warmup: 2, iterations: 11) {
            let doc = try PopJSONDocument(data: data)
            return doc.count ?? 0
        }
        parseRows.append(p0)

        let (p1, _) = try measure("YYJSONDocument (C DOM parse only)", bytes: data.count, warmup: 2, iterations: 11) {
            let doc = try YYJSONDocument(data: data)
            return doc.rootObject != nil ? 1 : 0
        }
        parseRows.append(p1)

        let (p1b, _) = try measure("PopJSON.DirectJSONParser (coords cursor)", bytes: data.count, warmup: 2, iterations: 11) {
            try extractCanadaCoordinatesDirect(from: data)
        }
        parseRows.append(p1b)

        let (p2, _) = try measure("PopJSON.JSONValue.decode", bytes: data.count, warmup: 2, iterations: 11) {
            let v = try JSONValue.decode(from: data)
            if case .object(let d) = v { return d.count }
            return 0
        }
        parseRows.append(p2)

        let (p3, _) = try measure("YYJSONDocument -> JSONValue", bytes: data.count, warmup: 2, iterations: 11) {
            let doc = try YYJSONDocument(data: data)
            let v = doc.root.map(materializeJSONValue(from:)) ?? .null
            if case .object(let d) = v { return d.count }
            return 0
        }
        parseRows.append(p3)

        let (p4, _) = try measure("Foundation.JSONSerialization", bytes: data.count, warmup: 2, iterations: 11) {
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            return obj?.count ?? 0
        }
        parseRows.append(p4)

        printTable(
            title: "Public Fixture: canada.json — Parse / Materialize",
            bytes: data.count,
            rows: parseRows,
            baselineName: "Foundation.JSONSerialization"
        )

        // Codable Decode & Encode
        let refCanada = try foundationDecoder.decode(CanadaGeoJSON.self, from: data)
        let popCanada = try popDecoder.decode(CanadaGeoJSON.self, from: data)
        let yyCanada = try yyDecoderFast.decode(CanadaGeoJSON.self, from: data)
        precondition(popCanada == refCanada)
        precondition(yyCanada == refCanada)

        var decRows: [BenchStats] = []
        let (d1, _) = try measure("PopJSONDecoder (Codable)", bytes: data.count, warmup: 2, iterations: 9) {
            let c = try popDecoder.decode(CanadaGeoJSON.self, from: data)
            return c.features.count
        }
        decRows.append(d1)

        let (d2, _) = try measure("Foundation.JSONDecoder (Codable)", bytes: data.count, warmup: 2, iterations: 9) {
            let c = try foundationDecoder.decode(CanadaGeoJSON.self, from: data)
            return c.features.count
        }
        decRows.append(d2)

        let (d3, _) = try measure("YYJSONDecoder(.fast) (Codable)", bytes: data.count, warmup: 2, iterations: 9) {
            let c = try yyDecoderFast.decode(CanadaGeoJSON.self, from: data)
            return c.features.count
        }
        decRows.append(d3)

        let (d4, _) = try measure("YYJSONDecoder(.lossless) (Codable)", bytes: data.count, warmup: 1, iterations: 5) {
            let c = try yyDecoderLossless.decode(CanadaGeoJSON.self, from: data)
            return c.features.count
        }
        decRows.append(d4)

        printTable(
            title: "Public Fixture: canada.json — Codable Decode (CanadaGeoJSON)",
            bytes: data.count,
            rows: decRows,
            baselineName: "Foundation.JSONDecoder (Codable)"
        )

        let popCanadaEncoded = try popEncoder.encode(refCanada)
        let yyCanadaEncoded = try yyEncoder.encode(refCanada)
        verifyEqual(try foundationDecoder.decode(CanadaGeoJSON.self, from: popCanadaEncoded), refCanada)
        verifyEqual(try foundationDecoder.decode(CanadaGeoJSON.self, from: yyCanadaEncoded), refCanada)
        let encodedBytes = popCanadaEncoded.count
        var encRows: [BenchStats] = []
        let (e1, _) = try measure("PopJSONEncoder -> Data", bytes: encodedBytes, warmup: 2, iterations: 9) {
            try popEncoder.encode(refCanada).count
        }
        encRows.append(e1)

        let (e2, _) = try measure("Foundation.JSONEncoder -> Data", bytes: encodedBytes, warmup: 2, iterations: 9) {
            try foundationEncoder.encode(refCanada).count
        }
        encRows.append(e2)

        let (e3, _) = try measure("YYJSONEncoder -> Data", bytes: encodedBytes, warmup: 2, iterations: 9) {
            try yyEncoder.encode(refCanada).count
        }
        encRows.append(e3)

        printTable(
            title: "Public Fixture: canada.json — Codable Encode (CanadaGeoJSON)",
            bytes: encodedBytes,
            rows: encRows,
            baselineName: "Foundation.JSONEncoder -> Data"
        )
    }

    // -------------------------------------------------------------------------
    // Public Fixture 4: tokenizer.json (~10.9 MiB, HuggingFace Qwen3 BPE)
    // -------------------------------------------------------------------------
    if let data = loadFixture("tokenizer.json") {
        let popTokTree = try JSONValue.decode(from: data)
        let popTokDoc = try PopJSONDocument(data: data)
        verifyEqual(try popTokDoc.jsonValue(), popTokTree)
        let yyTokDoc = try YYJSONDocument(data: data)
        precondition((yyTokDoc.root.map(materializeJSONValue(from:)) ?? .null) == popTokTree)

        var parseRows: [BenchStats] = []
        let (p0, _) = try measure("PopJSONDocument (pure-Swift lazy DOM)", bytes: data.count, warmup: 1, iterations: 5) {
            let doc = try PopJSONDocument(data: data)
            return doc.count ?? 0
        }
        parseRows.append(p0)

        let (p1, _) = try measure("YYJSONDocument (C DOM parse only)", bytes: data.count, warmup: 1, iterations: 5) {
            let doc = try YYJSONDocument(data: data)
            return doc.rootObject != nil ? 1 : 0
        }
        parseRows.append(p1)

        let (p2, _) = try measure("PopJSON.JSONValue.decode", bytes: data.count, warmup: 1, iterations: 5) {
            let v = try JSONValue.decode(from: data)
            if case .object(let d) = v { return d.count }
            return 0
        }
        parseRows.append(p2)

        let (p3, _) = try measure("YYJSONDocument -> JSONValue", bytes: data.count, warmup: 1, iterations: 5) {
            let doc = try YYJSONDocument(data: data)
            let v = doc.root.map(materializeJSONValue(from:)) ?? .null
            if case .object(let d) = v { return d.count }
            return 0
        }
        parseRows.append(p3)

        let (p4, _) = try measure("Foundation.JSONSerialization", bytes: data.count, warmup: 1, iterations: 5) {
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            return obj?.count ?? 0
        }
        parseRows.append(p4)

        printTable(
            title: "Public Fixture: tokenizer.json — Parse / Materialize",
            bytes: data.count,
            rows: parseRows,
            baselineName: "Foundation.JSONSerialization"
        )
    }
}
