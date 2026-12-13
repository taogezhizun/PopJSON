import Foundation
import PopJSON
import Testing

@Suite struct DirectJSONValueParserTests {
    @Test func matchesJSONDecoderAcrossComplexTypesStringsAndNumbers() throws {
        let longASCII = String(repeating: "abcdefghijklmnopqrstuvwxyz0123456789", count: 4)
        let json = """
        {
          "empty": "",
          "short": "ok",
          "longASCII": "\(longASCII)",
          "cjk": "中文测试与性能评估 🚀",
          "escapes": "line1\\nline2\\t\\"quoted\\"\\\\slash\\/bs\\bff\\fcr\\r",
          "unicodeEscapes": "\\u0041\\u4E2D\\uD83D\\uDE80_after_long_ascii_chunk_1234567890123456",
          "mixedUTF8AndEscapes": "前缀\\n中间内容超过十六字节的ASCII片段_0123456789abcdef\\t后缀😀",
          "zero": 0,
          "negZero": -0,
          "negFloatZero": -0.0,
          "smallInt": 42,
          "negInt": -1234567890,
          "int64Max": 9223372036854775807,
          "int64Min": -9223372036854775808,
          "bigInt": 99999999999999999999,
          "floatSimple": 0.036,
          "floatWhole": 1.0,
          "floatNegExp": 1.25e-18,
          "floatPosExp": 3.5E+12,
          "floatLeadingZeros": 0.0000000000000000000000001e30,
          "floatHighPrecision": 3.14159265358979323846,
          "floatLargeExp": 1.7976931348623157e308,
          "floatSubnormal": 5e-324,
          "boolTrue": true,
          "boolFalse": false,
          "nullValue": null,
          "emptyArr": [],
          "emptyObj": {},
          "nested": [{"a": [1, true, null, {"b": "c"}]}, []]
        }
        """
        let data = Data(json.utf8)
        let direct = try JSONValue.decode(from: data)
        let reference = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(direct == reference)

        let directFromString = try JSONValue.decode(fromUTF8: json)
        #expect(directFromString == reference)

        // Duplicate keys: last key wins (matching Dictionary / JSONSerialization).
        let dup = try JSONValue.decode(fromUTF8: #"{"dup": 1, "dup": 2}"#)
        #expect(dup == .object(["dup": .number(2)]))
    }

    @Test func rejectsMalformedRFC8259Inputs() {
        let invalidCases: [String] = [
            "",
            "   \n\t  ",
            "{}",
            "{",
            "}",
            "[",
            "]",
            "[,]",
            "[1,]",
            #"{"a":1,}"#,
            #"{"a" 1}"#,
            #"{a:1}"#,
            "true false",
            "tru",
            "fals",
            "nul",
            "True",
            "01",
            "-01",
            "+1",
            ".5",
            "1.",
            "1e",
            "1e+",
            "1e-",
            "-",
            "NaN",
            "Infinity",
            "-Infinity",
            "1e400",
            #""unterminated"#,
            #""bad\xescape""#,
            #""bad\u123""#,
            #""bad\uZZZZ""#,
            #""loneHigh\uD800""#,
            #""loneLow\uDC00""#,
            #""highThenASCII\uD800\u0041""#,
            "\"raw\nnewline\"",
            "\"raw\tTab\"",
            "\"raw\u{0000}nul\"",
            "123 trailing",
        ].filter { $0 != "{}" }

        for sample in invalidCases {
            let result = try? JSONValue.decode(fromUTF8: sample)
            #expect(result == nil, "Expected rejection for malformed JSON: \(sample.debugDescription)")
        }
    }

    @Test func rejectsInvalidUTF8BytesInsideStrings() {
        let badPayloads: [[UInt8]] = [
            [0x22, 0x80, 0x22],                         // lone continuation byte
            [0x22, 0xC0, 0xAF, 0x22],                   // overlong '/'
            [0x22, 0xE0, 0x80, 0xAF, 0x22],             // overlong 3-byte
            [0x22, 0xED, 0xA0, 0x80, 0x22],             // UTF-16 surrogate in UTF-8
            [0x22, 0xF4, 0x90, 0x80, 0x80, 0x22],       // > U+10FFFF
            [0x22, 0xE2, 0x82, 0x22],                   // truncated 3-byte sequence
        ]
        for bytes in badPayloads {
            let data = Data(bytes)
            #expect(throws: DirectJSONError.self) {
                _ = try JSONValue.decode(from: data)
            }
        }
    }

    @Test func enforcesNestingDepthLimit() {
        let tooDeep = String(repeating: "[", count: 600) + String(repeating: "]", count: 600)
        #expect(throws: DirectJSONError.depthLimitExceeded) {
            _ = try JSONValue.decode(fromUTF8: tooDeep)
        }
    }

    @Test func decodeArrayAndDecodeObjectCheckRootType() throws {
        let arr = try JSONValue.decodeArray(from: Data("[1, 2, 3]".utf8))
        #expect(arr == [.number(1), .number(2), .number(3)])
        #expect(throws: DirectJSONError.typeMismatch(expected: "array")) {
            _ = try JSONValue.decodeArray(from: Data("{}".utf8))
        }

        let obj = try JSONValue.decodeObject(from: Data(#"{"k":"v"}"#.utf8))
        #expect(obj == ["k": .string("v")])
        #expect(throws: DirectJSONError.typeMismatch(expected: "object")) {
            _ = try JSONValue.decodeObject(from: Data("[]".utf8))
        }
    }

    @Test func decodeLinesHandlesCRLFEmptyMalformedAndUnterminatedTail() {
        let payload = Data(
            "{\"a\":1}\r\n\nnot json\n[1,2]\n{\"b\":2}".utf8
        )

        let all = JSONValue.decodeLines(from: payload, ignoreUnterminatedLastLine: false, objectsOnly: false)
        #expect(all == [
            .object(["a": .number(1)]),
            .array([.number(1), .number(2)]),
            .object(["b": .number(2)]),
        ])

        let terminatedOnly = JSONValue.decodeLines(from: payload, ignoreUnterminatedLastLine: true, objectsOnly: false)
        #expect(terminatedOnly == [
            .object(["a": .number(1)]),
            .array([.number(1), .number(2)]),
        ])

        let objectsOnly = JSONValue.decodeLines(from: payload, ignoreUnterminatedLastLine: false, objectsOnly: true)
        #expect(objectsOnly == [
            .object(["a": .number(1)]),
            .object(["b": .number(2)]),
        ])
    }
}
