import Foundation
import Testing
@testable import PopJSON

@Suite("PopJSON5")
struct PopJSON5Tests {
    // MARK: - Strict RFC 8259 Default Isolation

    @Test func defaultStrictModeRejectsAllJSON5Extensions() throws {
        let json5Samples = [
            "// comment\n{}",
            "/* block */ {}",
            "{a: 1}",
            "{'a': 1}",
            "[1, 2,]",
            "{\"a\": 1,}",
            "+42",
            ".5",
            "5.",
            "0x10",
            "Infinity",
            "-Infinity",
            "NaN",
        ]
        let strictDecoder = PopJSONDecoder()
        #expect(!strictDecoder.allowsJSON5)
        for sample in json5Samples {
            let data = Data(sample.utf8)
            #expect(throws: Error.self) {
                _ = try strictDecoder.decode(JSONValue.self, from: data)
            }
            #expect(throws: Error.self) {
                _ = try PopJSONDocument(data: data)
            }
        }
        // UTF-8 BOM rejected in strict mode
        let bomData = Data([0xEF, 0xBB, 0xBF, 0x7B, 0x7D])
        #expect(throws: Error.self) {
            _ = try PopJSONDocument(data: bomData)
        }
    }

    // MARK: - Comments, Extended Whitespace & Trailing Commas

    @Test func parsesCommentsExtendedWhitespaceBOMAndTrailingCommas() throws {
        // UTF-8 BOM + NBSP + U+2028/U+2029 + U+3000 + \v + \f + line & block comments
        var raw = Data([0xEF, 0xBB, 0xBF]) // UTF-8 BOM
        let body = """
        // leading line comment\u{2028}
        /* multi-line
           block comment with /* nested marker and 中文 🚀 */
        \u{000B}\u{000C}\u{00A0}\u{3000}{
          // comment before key
          first: [
            1, // inline comment
            2, /* mid comment */
          ],
          second: { nested: true, },
        } // trailing comment without newline
        """
        raw.append(contentsOf: body.utf8)

        let doc = try PopJSONDocument(data: raw, allowsJSON5: true)
        #expect(doc["first"]?[0]?.intValue == 1)
        #expect(doc["first"]?[1]?.intValue == 2)
        #expect(doc["first"]?.count == 2)
        #expect(doc[pointer: "/second/nested"]?.boolValue == true)

        // Compact JSON output is valid strict RFC 8259 JSON
        let compact = doc.compactJSONData()
        let strictDoc = try PopJSONDocument(data: compact)
        #expect(try strictDoc.jsonValue() == doc.jsonValue())
        #expect(String(decoding: compact, as: UTF8.self) == #"{"first":[1,2],"second":{"nested":true}}"#)
    }

    // MARK: - Unquoted ES5 Identifier Keys & Duplicate Key Semantics

    @Test func parsesUnquotedES5IdentifierKeysUnicodeAndEscapes() throws {
        let json5 = #"""
        {
          ascii_1: 1,
          $dollar: 2,
          _under: 3,
          true: 4,
          null: 5,
          Infinity: 6,
          你好: 7,
          λ: 8,
          café: 9,
          a\u0062: 10,
          \u0063d: 11,
          a\u200Cb: 12,
          \uD801\uDC00: 13,
          dup: 'first',
          'dup': "second",
        }
        """#
        let doc = try PopJSONDocument(utf8: json5, allowsJSON5: true)
        #expect(doc["ascii_1"]?.intValue == 1)
        #expect(doc["$dollar"]?.intValue == 2)
        #expect(doc["_under"]?.intValue == 3)
        #expect(doc["true"]?.intValue == 4)
        #expect(doc["null"]?.intValue == 5)
        #expect(doc["Infinity"]?.intValue == 6)
        #expect(doc["你好"]?.intValue == 7)
        #expect(doc["λ"]?.intValue == 8)
        #expect(doc["café"]?.intValue == 9)
        #expect(doc["ab"]?.intValue == 10)
        #expect(doc["cd"]?.intValue == 11)
        #expect(doc["a\u{200C}b"]?.intValue == 12)
        #expect(doc["\u{10400}"]?.intValue == 13)
        // First-key-wins semantics preserved
        #expect(doc["dup"]?.stringValue == "first")

        var decoder = PopJSONDecoder()
        decoder.allowsJSON5 = true
        let decoded = try decoder.decode([String: JSONValue].self, from: Data(json5.utf8))
        #expect(decoded["你好"] == .number(7))
        #expect(decoded["ab"] == .number(10))
        #expect(decoded["dup"] == .string("first"))
    }

    // MARK: - Single-Quoted Strings, Line Continuations & JSON5 Escapes

    @Test func parsesJSON5StringsLineContinuationsAndEscapes() throws {
        // Explicit line continuations: \<LF>, \<CR><LF>, \<CR>, \<U+2028>, \<U+2029>
        let lfCont = Data([0x27, 0x61, 0x5C, 0x0A, 0x62, 0x27])                         // 'a\<LF>b'
        let crlfCont = Data([0x22, 0x61, 0x5C, 0x0D, 0x0A, 0x62, 0x22])                 // "a\<CR><LF>b"
        let crCont = Data([0x22, 0x61, 0x5C, 0x0D, 0x62, 0x22])                         // "a\<CR>b"
        let lsCont = Data([0x22, 0x61, 0x5C, 0xE2, 0x80, 0xA8, 0x62, 0x22])             // "a\<U+2028>b"
        let psCont = Data([0x22, 0x61, 0x5C, 0xE2, 0x80, 0xA9, 0x62, 0x22])             // "a\<U+2029>b"

        for sample in [lfCont, crlfCont, crCont, lsCont, psCont] {
            let doc = try PopJSONDocument(data: sample, allowsJSON5: true)
            #expect(doc.root.stringValue == "ab")
            #expect(doc.root.utf8Equals("ab"))
        }

        // Single quotes, unescaped double quotes inside single quotes, escapes, raw tab & U+2028
        let json5 = #"""
        {
          single: 'say "hi" \'ok\'',
          escapes: "\v\0\x41\xFF\u4E2D\uD83D\uDE80\a\-",
          nullThenLetter: "\0a",
          hexSpecials: "\x22\x5C\x0A",
          'a"b': 42,
          rawTab: "a	b",
          rawLS: "x\#("\u{2028}")y",
        }
        """#
        let doc = try PopJSONDocument(utf8: json5, allowsJSON5: true)
        #expect(doc["single"]?.stringValue == #"say "hi" 'ok'"#)
        #expect(doc["escapes"]?.stringValue == "\u{0B}\u{00}A\u{FF}中🚀a-")
        #expect(doc["nullThenLetter"]?.stringValue == "\u{00}a")
        #expect(doc["hexSpecials"]?.stringValue == "\"\\\n")
        #expect(doc["a\"b"]?.intValue == 42)
        #expect(doc["rawTab"]?.stringValue == "a\tb")
        #expect(doc["rawLS"]?.stringValue == "x\u{2028}y")

        // Compact RFC 8259 output must be parseable by strict RFC 8259 parser with identical decoded strings!
        let strictRoundTrip = try PopJSONDocument(data: doc.compactJSONData())
        #expect(strictRoundTrip["single"]?.stringValue == #"say "hi" 'ok'"#)
        #expect(strictRoundTrip["escapes"]?.stringValue == "\u{0B}\u{00}A\u{FF}中🚀a-")
        #expect(strictRoundTrip["nullThenLetter"]?.stringValue == "\u{00}a")
        #expect(strictRoundTrip["hexSpecials"]?.stringValue == "\"\\\n")
        #expect(strictRoundTrip["a\"b"]?.intValue == 42)
        #expect(strictRoundTrip["rawTab"]?.stringValue == "a\tb")
        #expect(strictRoundTrip["rawLS"]?.stringValue == "x\u{2028}y")
    }

    // MARK: - JSON5 Numbers (Hex, Leading/Trailing Dot, +, Infinity, NaN)

    @Test func parsesJSON5NumbersHexPrecisionAndNonFiniteLiterals() throws {
        let json5 = """
        {
          plusInt: +42,
          leadDot: .5,
          negLeadDot: -.25,
          plusLeadDot: +.125,
          trailDot: 5.,
          negTrailDot: -5.,
          trailDotExp: 5.e2,
          hexSmall: 0x10,
          hexUpper: +0XFF,
          hexNegZero: -0x0,
          hexInt64Max: 0x7fffffffffffffff,
          hexInt64Min: -0x8000000000000000,
          hexUInt64Max: 0xffffffffffffffff,
          hexInt128Max: 0x7fffffffffffffffffffffffffffffff,
          hexUInt128Max: 0xffffffffffffffffffffffffffffffff,
          hexHuge: 0x100000000000000000000000000000000,
          posInf: Infinity,
          plusInf: +Infinity,
          negInf: -Infinity,
          nanVal: NaN,
          plusNan: +NaN,
          negNan: -NaN,
        }
        """
        let doc = try PopJSONDocument(utf8: json5, allowsJSON5: true)

        #expect(doc["plusInt"]?.intValue == 42)
        #expect(doc["leadDot"]?.doubleValue == 0.5)
        #expect(doc["negLeadDot"]?.doubleValue == -0.25)
        #expect(doc["plusLeadDot"]?.doubleValue == 0.125)
        #expect(doc["trailDot"]?.intValue == 5)
        #expect(doc["trailDot"]?.doubleValue == 5.0)
        #expect(doc["negTrailDot"]?.intValue == -5)
        #expect(doc["trailDotExp"]?.intValue == 500)

        #expect(doc["hexSmall"]?.intValue == 16)
        #expect(doc["hexUpper"]?.intValue == 255)
        #expect(doc["hexNegZero"]?.int64Value == 0)
        let negZero = try #require(doc["hexNegZero"]?.doubleValue)
        #expect(negZero == 0.0 && negZero.sign == .minus)

        #expect(doc["hexInt64Max"]?.int64Value == Int64.max)
        #expect(doc["hexInt64Min"]?.int64Value == Int64.min)
        #expect(doc["hexUInt64Max"]?.uint64Value == UInt64.max)

        if #available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *) {
            #expect(doc["hexInt128Max"]?.int128Value == Int128.max)
            #expect(doc["hexUInt128Max"]?.uint128Value == UInt128.max)
        }
        // >128-bit hex (2^128) converts to exact 39-digit decimal string
        let hugeRaw = doc["hexHuge"]?.withRawNumberUTF8Bytes { String(decoding: $0, as: UTF8.self) }
        #expect(hugeRaw == "340282366920938463463374607431768211456")

        // Infinity & NaN on PopJSONDocument
        #expect(doc["posInf"]?.doubleValue == .infinity)
        #expect(doc["plusInf"]?.doubleValue == .infinity)
        #expect(doc["negInf"]?.doubleValue == -.infinity)
        #expect(doc["nanVal"]?.doubleValue?.isNaN == true)
        #expect(doc["plusNan"]?.floatValue?.isNaN == true)
        #expect(doc["negNan"]?.floatValue?.isNaN == true)
        #expect(doc["posInf"]?.floatValue == .infinity)
        #expect(doc["negInf"]?.floatValue == -.infinity)
        #expect(doc["posInf"]?.int64Value == nil)
        #expect(doc["posInf"]?.decimalValue == nil)
        #expect(doc["nanVal"]?.int64Value == nil)
        #expect(doc["nanVal"]?.decimalValue == nil)

        // JSONValue materialization fails closed on non-finite numbers
        #expect(throws: DirectJSONError.self) {
            _ = try doc.jsonValue()
        }

        // Codable Double/Float decoding accepts JSON5 Infinity/NaN natively
        var decoder = PopJSONDecoder()
        decoder.allowsJSON5 = true
        struct NonFiniteBox: Decodable {
            let posInf: Double
            let negInf: Float
            let nanVal: Double
        }
        let box = try decoder.decode(NonFiniteBox.self, from: Data(json5.utf8))
        #expect(box.posInf == .infinity)
        #expect(box.negInf == -.infinity)
        #expect(box.nanVal.isNaN)

        let arr = try decoder.decode([Double].self, from: Data("[Infinity, -Infinity, NaN,]".utf8))
        #expect(arr.count == 3)
        #expect(arr[0] == .infinity && arr[1] == -.infinity && arr[2].isNaN)

        // UnsafeRawBufferPointer JSON5 initializer
        let rawDoc = try Data("{a: 0x2A,}".utf8).withUnsafeBytes { raw in
            try PopJSONDocument(bytes: raw, allowsJSON5: true)
        }
        #expect(rawDoc["a"]?.intValue == 42)

        // Decoding JSON5 Infinity/NaN into Int or JSONValue fails closed with dataCorrupted
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(Int.self, from: Data("Infinity".utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(JSONValue.self, from: Data("[NaN]".utf8))
        }

        // Re-parsing compactJSONData() with allowsJSON5: true preserves Infinity/NaN losslessly
        let reparsed = try PopJSONDocument(data: doc.compactJSONData(), allowsJSON5: true)
        #expect(reparsed["posInf"]?.doubleValue == .infinity)
        #expect(reparsed["negInf"]?.doubleValue == -.infinity)
        #expect(reparsed["nanVal"]?.doubleValue?.isNaN == true)
    }

    // MARK: - Full Integration With PopJSONDecoder Strategies & Wide Objects

    @Test func integratesJSON5WithDecoderStrategiesSubtreeDecodingAndWideObjects() throws {
        struct AppConfig: Decodable, Equatable {
            let apiHost: String
            let retryCount: Int
            let launchedAt: Date
            let secretToken: Data
            let extraHeaders: [String: String]
        }

        let json5Config = #"""
        // App configuration (human-edited JSON5)
        {
          api_host: 'https://api.example.com',
          retry_count: 0x0A,
          launched_at: '2026-06-15T12:30:00Z',
          secret_token: 'SGVsbG8=',
          extra_headers: {
            x_custom_header: 'enabled', // raw dictionary key exempt from snake_case
          },
        }
        """#

        var decoder = PopJSONDecoder()
        decoder.allowsJSON5 = true
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        decoder.dataDecodingStrategy = .base64

        let direct = try decoder.decode(AppConfig.self, from: Data(json5Config.utf8))
        #expect(direct.apiHost == "https://api.example.com")
        #expect(direct.retryCount == 10)
        #expect(direct.secretToken == Data("Hello".utf8))
        #expect(direct.extraHeaders == ["x_custom_header": "enabled"])

        // Zero-reparse subtree Codable decoding from JSON5 PopJSONDocument
        let wrapped = "{ meta: { env: 'prod' }, cfg: \(json5Config) }"
        let doc = try PopJSONDocument(utf8: wrapped, allowsJSON5: true)
        #expect(doc[pointer: "/meta/env"]?.utf8Equals("prod") == true)
        let fromSubtree = try #require(doc["cfg"]).decode(AppConfig.self, using: decoder)
        #expect(fromSubtree == direct)

        // Wide object (> 48 unquoted keys) exercises lazy Mutex hash table
        var wideLines: [String] = []
        for i in 0..<80 {
            wideLines.append("key_\(i): 0x\(String(i, radix: 16)),")
        }
        let wideDoc = try PopJSONDocument(utf8: "{\n\(wideLines.joined(separator: "\n"))\n}", allowsJSON5: true)
        #expect(wideDoc.count == 80)
        for i in 0..<80 {
            #expect(wideDoc["key_\(i)"]?.intValue == i)
        }

        // Comment-heavy JSON5 exercises normalized buffer shrink without corrupting offsets
        let bigComment = "/* " + String(repeating: "comment ", count: 1024) + " */\n{ ok: true, id: 0x2A }"
        let commentDoc = try PopJSONDocument(utf8: bigComment, allowsJSON5: true)
        #expect(commentDoc["ok"]?.boolValue == true)
        #expect(commentDoc["id"]?.intValue == 42)

        // Nested JSONValue non-finite rejection preserves outer codingPath
        struct NestedJSONValueBox: Decodable { let payload: JSONValue }
        do {
            _ = try decoder.decode(NestedJSONValueBox.self, from: Data("{ payload: { score: Infinity } }".utf8))
            Issue.record("Expected dataCorrupted error for non-finite JSONValue")
        } catch DecodingError.dataCorrupted(let context) {
            #expect(context.codingPath.map(\.stringValue) == ["payload"])
        }

        // Combining allowsJSON5 with nonConformingFloatDecodingStrategy supports both bare and string forms
        var combinedDecoder = PopJSONDecoder()
        combinedDecoder.allowsJSON5 = true
        combinedDecoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "+INF",
            negativeInfinity: "-INF",
            nan: "NAN"
        )
        struct MixedFloats: Decodable {
            let bareInf: Double
            let strInf: Double
            let bareNaN: Double
            let strNaN: Double
        }
        let mixed = try combinedDecoder.decode(
            MixedFloats.self,
            from: Data("{ bareInf: Infinity, strInf: '+INF', bareNaN: NaN, strNaN: 'NAN' }".utf8)
        )
        #expect(mixed.bareInf == .infinity && mixed.strInf == .infinity)
        #expect(mixed.bareNaN.isNaN && mixed.strNaN.isNaN)
    }

    // MARK: - Malformed JSON5 Rejections

    @Test func rejectsMalformedJSON5InputsAndEnforcesMaxDepth() throws {
        let invalidInputs: [String] = [
            "",
            "   // only comment",
            "/* unterminated comment",
            "/ not a comment",
            "[,]",
            "[1,,]",
            "{,}",
            "{a: 1,,}",
            "{123: 1}",
            "{\\x61: 1}",
            "{\\u0022: 1}",
            "{\\u0030a: 1}",
            "{\\uD800: 1}",
            "01",
            "+01",
            "-01",
            "00",
            ".",
            ".e1",
            "+",
            "-",
            "0x",
            "0x1.5",
            "0x1g",
            "1e",
            "1e+",
            "Infinityx",
            "NaNx",
            "'unterminated",
            "\"raw\nnewline\"",
            "\"raw\rreturn\"",
            "\"\\01\"",
            "\"\\00\"",
            "\"\\1\"",
            "\"\\x1\"",
            "\"\\xZZ\"",
            "\"\\uD800\"",
            "\"\\uDC00\"",
            "{} trailing",
        ]

        var decoder = PopJSONDecoder()
        decoder.allowsJSON5 = true

        for bad in invalidInputs {
            #expect(throws: Error.self, "Expected JSON5 rejection for: \(bad)") {
                _ = try PopJSONDocument(utf8: bad, allowsJSON5: true)
            }
            #expect(throws: Error.self, "Expected PopJSONDecoder(allowsJSON5) rejection for: \(bad)") {
                _ = try decoder.decode(JSONValue.self, from: Data(bad.utf8))
            }
        }

        // Invalid UTF-8 inside comments and strings must be rejected
        #expect(throws: DirectJSONError.invalidUTF8) {
            _ = try PopJSONDocument(data: Data([0x2F, 0x2F, 0xFF, 0x0A, 0x31]), allowsJSON5: true)
        }
        #expect(throws: DirectJSONError.invalidUTF8) {
            _ = try PopJSONDocument(data: Data([0x2F, 0x2A, 0xFF, 0x2A, 0x2F, 0x31]), allowsJSON5: true)
        }
        #expect(throws: DirectJSONError.invalidUTF8) {
            _ = try PopJSONDocument(data: Data([0x27, 0xFF, 0x27]), allowsJSON5: true)
        }

        // maxDepth enforced on JSON5 too
        _ = try PopJSONDocument(utf8: "[[[[]]]]", maxDepth: 4, allowsJSON5: true)
        #expect(throws: DirectJSONError.depthLimitExceeded) {
            _ = try PopJSONDocument(utf8: "[[[[]]]]", maxDepth: 3, allowsJSON5: true)
        }

        // Verify allowsJSON5 fits in existing padding without growing PopJSONDecoder
        #expect(MemoryLayout<PopJSONDecoder>.size == 24)
    }
}
