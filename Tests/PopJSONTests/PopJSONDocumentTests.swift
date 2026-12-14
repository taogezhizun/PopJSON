import Foundation
import Testing
@testable import PopJSON

@Suite("PopJSONDocument")
struct PopJSONDocumentTests {
    // MARK: - Parsing, Input Sources, Validation & Lifetime

    @Test func parsesFromDataUTF8BytesSlicesAndTopLevelScalars() throws {
        // Data, UTF-8 String, UnsafeRawBufferPointer
        let json = #"  { "ok": true, "n": 42, "msg": "你好🚀" }  "#
        let data = Data(json.utf8)

        let docFromData = try PopJSONDocument(data: data)
        let docFromString = try PopJSONDocument(utf8: json)
        let docFromBytes = try data.withUnsafeBytes { raw in
            try PopJSONDocument(bytes: raw)
        }

        for doc in [docFromData, docFromString, docFromBytes] {
            #expect(doc.kind == .object)
            #expect(doc.count == 3)
            #expect(doc["ok"]?.boolValue == true)
            #expect(doc["n"]?.intValue == 42)
            #expect(doc["msg"]?.stringValue == "你好🚀")
        }

        // Sliced Data (non-zero startIndex)
        let padded = Data("XXXXX{\"x\":99}YYYYY".utf8)
        let slice = padded[5..<13]
        let sliceDoc = try PopJSONDocument(data: slice)
        #expect(sliceDoc["x"]?.intValue == 99)

        // All RFC 8259 top-level scalar roots
        let nullDoc = try PopJSONDocument(utf8: "null")
        #expect(nullDoc.kind == .null)
        #expect(nullDoc.root.isNull)
        #expect(nullDoc.count == nil)

        let boolDoc = try PopJSONDocument(utf8: "false")
        #expect(boolDoc.kind == .bool)
        #expect(boolDoc.root.boolValue == false)

        let numDoc = try PopJSONDocument(utf8: "-123.5")
        #expect(numDoc.kind == .number)
        #expect(numDoc.root.doubleValue == -123.5)

        let strDoc = try PopJSONDocument(utf8: #""hello\nworld""#)
        #expect(strDoc.kind == .string)
        #expect(strDoc.root.stringValue == "hello\nworld")

        let arrDoc = try PopJSONDocument(utf8: "[10,20]")
        #expect(arrDoc.kind == .array)
        #expect(arrDoc.count == 2)
        #expect(arrDoc[0]?.intValue == 10)
        #expect(arrDoc[1]?.intValue == 20)
    }

    @Test func rejectsMalformedRFC8259InvalidUTF8AndExcessiveDepth() throws {
        #expect(throws: DirectJSONError.emptyInput) {
            _ = try PopJSONDocument(data: Data())
        }
        #expect(throws: DirectJSONError.emptyInput) {
            _ = try PopJSONDocument(utf8: "   \t\r\n  ")
        }
        #expect(throws: DirectJSONError.self) {
            _ = try PopJSONDocument(utf8: "{} 123")
        }
        #expect(throws: DirectJSONError.self) {
            _ = try PopJSONDocument(utf8: "{\"a\":01}")
        }
        #expect(throws: DirectJSONError.self) {
            _ = try PopJSONDocument(utf8: "{\"a\":.5}")
        }
        #expect(throws: DirectJSONError.self) {
            _ = try PopJSONDocument(utf8: "{\"a\":1.}")
        }
        #expect(throws: DirectJSONError.self) {
            _ = try PopJSONDocument(utf8: "\"\\x\"")
        }
        #expect(throws: DirectJSONError.self) {
            _ = try PopJSONDocument(utf8: "\"\\uD800\"")
        }
        #expect(throws: DirectJSONError.self) {
            _ = try PopJSONDocument(utf8: "\"\\uDC00\"")
        }
        #expect(throws: DirectJSONError.self) {
            _ = try PopJSONDocument(utf8: "\"raw\u{01}ctrl\"")
        }
        #expect(throws: DirectJSONError.invalidUTF8) {
            _ = try PopJSONDocument(data: Data([0x22, 0xFF, 0x22]))
        }
        #expect(throws: DirectJSONError.invalidUTF8) {
            // Overlong UTF-8 for '/'
            _ = try PopJSONDocument(data: Data([0x22, 0xC0, 0xAF, 0x22]))
        }
        #expect(throws: DirectJSONError.invalidUTF8) {
            // UTF-8 encoded UTF-16 surrogate U+D800
            _ = try PopJSONDocument(data: Data([0x22, 0xED, 0xA0, 0x80, 0x22]))
        }

        // maxDepth boundary check
        let nested4 = "[[[[]]]]"
        _ = try PopJSONDocument(utf8: nested4, maxDepth: 4)
        #expect(throws: DirectJSONError.depthLimitExceeded) {
            _ = try PopJSONDocument(utf8: nested4, maxDepth: 3)
        }
    }

    @Test func valueSafelyOutlivesSmallInlineDataAndDocument() throws {
        // Inline Data (<= 14 bytes on 64-bit platforms) and mutated raw source buffer
        func makeEscapingValues() throws -> (PopJSONDocument.Value, PopJSONDocument.Value) {
            let tinyData = Data(#"{"a":"hi"}"#.utf8) // 10 bytes (inline Data)
            let tinyDoc = try PopJSONDocument(data: tinyData)
            let tinyChild = try #require(tinyDoc["a"])

            var rawBytes = Array(#"{"nested":{"num":123456,"text":"survives"}}"#.utf8)
            let rawDoc = try rawBytes.withUnsafeBytes { buf in
                try PopJSONDocument(bytes: buf)
            }
            // Overwrite source buffer immediately to prove storage owns an independent copy.
            for i in rawBytes.indices { rawBytes[i] = 0x58 }
            let rawChild = try #require(rawDoc["nested"])
            return (tinyChild, rawChild)
        }

        let (tinyChild, rawChild) = try makeEscapingValues()
        #expect(tinyChild.stringValue == "hi")
        #expect(tinyChild.utf8Equals("hi"))
        #expect(rawChild["num"]?.intValue == 123456)
        #expect(rawChild["text"]?.stringValue == "survives")
        #expect(String(decoding: rawChild.compactJSONData(), as: UTF8.self) == #"{"num":123456,"text":"survives"}"#)

        // Ephemeral temporary documents must keep storage alive through pointer-borrowing closures
        // even under aggressive -O ARC lifetime shortening.
        for i in 0..<64 {
            let expectedStr = "ephemeral_\(i)_payload"
            let strResult = try PopJSONDocument(utf8: #"{"s":"\#(expectedStr)","n":9876543210.25}"#)["s"]?.withUTF8Bytes { buf in
                String(decoding: buf, as: UTF8.self)
            }
            #expect(strResult == expectedStr)

            let numResult = try PopJSONDocument(utf8: #"{"s":"\#(expectedStr)","n":9876543210.25}"#)["n"]?.withRawNumberUTF8Bytes { buf in
                String(decoding: buf, as: UTF8.self)
            }
            #expect(numResult == "9876543210.25")
        }
    }

    // MARK: - Scalars & Numeric Precision

    @Test func decodesScalarsExactIntegersSingleRoundingFloatsAndDecimal() throws {
        let json = """
        {
          "null": null,
          "t": true,
          "f": false,
          "zero": 0,
          "negZero": -0.0,
          "int64Min": -9223372036854775808,
          "int64Max": 9223372036854775807,
          "uint64Max": 18446744073709551615,
          "int128Min": -170141183460469231731687303715884105728,
          "int128Max": 170141183460469231731687303715884105727,
          "uint128Max": 340282366920938463463374607431768211455,
          "exactFloatInt": 9007199254740993.0,
          "exactExpInt": 90071992547409930e-1,
          "negOne": -1,
          "frac": 1.5,
          "singleRoundFloat": 7038531e-32,
          "preciseDecimal": 12345678901234567890.123456789012345678,
          "floatOverflow": 1e50,
          "doubleOverflow": 1e400,
          "str": "true"
        }
        """
        let doc = try PopJSONDocument(utf8: json)

        // Null & strict booleans (no coercion)
        #expect(doc["null"]?.isNull == true)
        #expect(doc["null"]?.boolValue == nil)
        #expect(doc["t"]?.boolValue == true)
        #expect(doc["f"]?.boolValue == false)
        #expect(doc["zero"]?.boolValue == nil)
        #expect(doc["str"]?.boolValue == nil)

        // Exact integers & overflow boundaries
        #expect(doc["int64Min"]?.int64Value == Int64.min)
        #expect(doc["int64Min"]?.uint64Value == nil)
        #expect(doc["int64Max"]?.int64Value == Int64.max)
        #expect(doc["uint64Max"]?.int64Value == nil)
        #expect(doc["uint64Max"]?.uint64Value == UInt64.max)
        #expect(doc["negOne"]?.intValue == -1)
        #expect(doc["negOne"]?.uint64Value == nil)
        #expect(doc["frac"]?.int64Value == nil)
        #expect(doc["frac"]?.uint64Value == nil)
        #expect(doc["frac"]?.doubleValue == 1.5)

        // Exact decimal/exponent integer forms beyond 2^53
        #expect(doc["exactFloatInt"]?.int64Value == 9_007_199_254_740_993)
        #expect(doc["exactExpInt"]?.int64Value == 9_007_199_254_740_993)
        #expect(doc["exactExpInt"]?.uint64Value == 9_007_199_254_740_993)

        // Int128 / UInt128
        if #available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *) {
            #expect(doc["int128Min"]?.int128Value == Int128.min)
            #expect(doc["int128Min"]?.uint128Value == nil)
            #expect(doc["int128Max"]?.int128Value == Int128.max)
            #expect(doc["uint128Max"]?.int128Value == nil)
            #expect(doc["uint128Max"]?.uint128Value == UInt128.max)
        }

        // Negative zero sign bit preservation
        let negZeroDouble = try #require(doc["negZero"]?.doubleValue)
        #expect(negZeroDouble == 0.0 && negZeroDouble.sign == .minus)
        let negZeroFloat = try #require(doc["negZero"]?.floatValue)
        #expect(negZeroFloat == 0.0 && negZeroFloat.sign == .minus)
        #expect(doc["negZero"]?.int64Value == 0)
        #expect(doc["negZero"]?.uint64Value == 0)

        // Single-rounding Float vs stdlib
        let expectedFloat = try #require(Float("7038531e-32"))
        #expect(doc["singleRoundFloat"]?.floatValue?.bitPattern == expectedFloat.bitPattern)

        // Decimal precision
        let expectedDecimal = Decimal(string: "12345678901234567890.123456789012345678", locale: Locale(identifier: "en_US_POSIX"))
        #expect(doc["preciseDecimal"]?.decimalValue == expectedDecimal)

        // Overflows fail closed to nil while raw numeric bytes remain inspectable
        #expect(doc["floatOverflow"]?.floatValue == nil)
        #expect(doc["floatOverflow"]?.doubleValue == 1e50)
        #expect(doc["doubleOverflow"]?.doubleValue == nil)
        #expect(doc["doubleOverflow"]?.floatValue == nil)
        #expect(doc["doubleOverflow"]?.decimalValue == nil)
        let rawOverflow = doc["doubleOverflow"]?.withRawNumberUTF8Bytes { String(decoding: $0, as: UTF8.self) }
        #expect(rawOverflow == "1e400")
        #expect(doc["str"]?.withRawNumberUTF8Bytes { $0.count } == nil)
    }

    // MARK: - Zero-Allocation String Inspection

    @Test func supportsZeroCopyAndEscapedStringInspection() throws {
        let longEscapedChunk = String(repeating: #"line\n"#, count: 120) // > 512 bytes raw
        let longExpected = String(repeating: "line\n", count: 120)
        let json = """
        {
          "empty": "",
          "short": "ab",
          "plain": "hello 世界 🌍",
          "escaped": "a\\nb\\tc\\"d\\\\e\\/f\\u0041\\u4E2D\\uD83D\\uDE80",
          "longEscaped": "\(longEscapedChunk)",
          "num": 123
        }
        """
        let doc = try PopJSONDocument(utf8: json)

        #expect(doc["empty"]?.utf8Count == 0)
        #expect(doc["empty"]?.utf8Equals("") == true)
        #expect(doc["empty"]?.utf8Equals("a") == false)
        #expect(doc["empty"]?.withUTF8Bytes { $0.count } == 0)

        #expect(doc["short"]?.utf8Count == 2)
        #expect(doc["short"]?.utf8Equals("ab") == true)
        #expect(doc["short"]?.utf8Equals("ac") == false)

        #expect(doc["plain"]?.utf8Count == "hello 世界 🌍".utf8.count)
        #expect(doc["plain"]?.utf8Equals("hello 世界 🌍") == true)
        #expect(doc["plain"]?.utf8Equals("hello 世界 🌎") == false)
        let copiedPlain = doc["plain"]?.withUTF8Bytes { String(decoding: $0, as: UTF8.self) }
        #expect(copiedPlain == "hello 世界 🌍")

        let expectedEscaped = "a\nb\tc\"d\\e/fA中🚀"
        #expect(doc["escaped"]?.stringValue == expectedEscaped)
        #expect(doc["escaped"]?.utf8Count == expectedEscaped.utf8.count)
        #expect(doc["escaped"]?.utf8Equals(expectedEscaped) == true)
        #expect(doc["escaped"]?.utf8Equals("a\nb\tc\"d\\e/fA中🛸") == false)

        #expect(doc["longEscaped"]?.stringValue == longExpected)
        #expect(doc["longEscaped"]?.utf8Count == longExpected.utf8.count)
        #expect(doc["longEscaped"]?.utf8Equals(longExpected) == true)

        // Non-string fails closed
        #expect(doc["num"]?.utf8Count == nil)
        #expect(doc["num"]?.utf8Equals("123") == false)
        #expect(doc["num"]?.withUTF8Bytes { $0.count } == nil)
    }

    // MARK: - Arrays, Small & Wide Objects, Duplicate Keys

    @Test func navigatesArraysSmallObjectsDuplicatesAndWideObjects() throws {
        // ArrayView & ObjectView with duplicates and escaped keys
        let dupJSON = #"{"a":1,"a\u0062":10,"a":2,"ab":20,"":99,"arr":[10,[20,30],{"k":"v"}]}"#
        let doc = try PopJSONDocument(utf8: dupJSON)

        let obj = try #require(doc.object)
        #expect(obj.count == 6)
        #expect(!obj.isEmpty)
        #expect(obj.keys == ["a", "ab", "a", "ab", "", "arr"])
        #expect(obj.contains("a"))
        #expect(obj.contains("ab"))
        #expect(obj.contains(""))
        #expect(!obj.contains("missing"))

        // First-key-wins semantics on keyed lookup and jsonValue()
        #expect(obj["a"]?.intValue == 1)
        #expect(obj["ab"]?.intValue == 10)
        #expect(obj[""]?.intValue == 99)
        let materialized = try doc.jsonValue()
        #expect(materialized["a"] == .number(1))
        #expect(materialized["ab"] == .number(10))

        // ObjectView iteration yields every member in document order
        let pairs = obj.map { ($0.key, $0.value.intValue) }
        #expect(pairs.count == 6)
        #expect(pairs[0].0 == "a" && pairs[0].1 == 1)
        #expect(pairs[2].0 == "a" && pairs[2].1 == 2)
        #expect(pairs[3].0 == "ab" && pairs[3].1 == 20)

        // ArrayView
        let arr = try #require(doc["arr"]?.array)
        #expect(arr.count == 3)
        #expect(!arr.isEmpty)
        #expect(arr.first?.intValue == 10)
        #expect(arr[0]?.intValue == 10)
        #expect(arr[1]?[1]?.intValue == 30)
        #expect(arr[2]?["k"]?.stringValue == "v")
        #expect(arr[-1] == nil)
        #expect(arr[3] == nil)
        #expect(Array(arr).count == 3)

        // Wide object (> 48 keys): exercises 1st lookup (linear), 2nd lookup (build table), 3rd+ (probe table)
        var wideMembers: [String] = []
        wideMembers.reserveCapacity(140)
        wideMembers.append(#""\u0065sc_key": 777"#)
        wideMembers.append(#""dup": 1"#)
        for i in 0..<130 {
            wideMembers.append(#""field_\#(i)": \#(i)"#)
        }
        wideMembers.append(#""dup": 2"#)
        wideMembers.append(#""esc_key": 888"#)
        wideMembers.append(#""": 555"#)

        let wideDoc = try PopJSONDocument(utf8: "{\(wideMembers.joined(separator: ","))}")
        #expect(wideDoc.count == 135)

        // Lookup #1 (seenOnce -> linear scan)
        #expect(wideDoc["field_0"]?.intValue == 0)
        // Lookup #2 (builds wide hash table)
        #expect(wideDoc["field_129"]?.intValue == 129)
        // Lookups #3..N (cached O(1) hash table probes)
        for i in 0..<130 {
            #expect(wideDoc["field_\(i)"]?.intValue == i)
        }
        #expect(wideDoc["dup"]?.intValue == 1)
        #expect(wideDoc["esc_key"]?.intValue == 777)
        #expect(wideDoc[""]?.intValue == 555)
        #expect(wideDoc["not_there"] == nil)
    }

    // MARK: - RFC 6901 JSON Pointer

    @Test func evaluatesRFC6901JSONPointerStrictly() throws {
        // RFC 6901 Section 5 canonical test document plus edge cases
        let json = #"""
        {
          "foo": ["bar", "baz"],
          "": 0,
          "a/b": 1,
          "c%d": 2,
          "e^f": 3,
          "g|h": 4,
          "i\\j": 5,
          "k\"l": 6,
          " ": 7,
          "m~n": 8,
          "~1": 9,
          "01": "obj-leading-zero",
          "-": "obj-dash",
          "nested": { "": "empty-child" }
        }
        """#
        let doc = try PopJSONDocument(utf8: json)

        #expect(doc[pointer: ""]?.kind == .object)
        #expect(doc[pointer: "/foo"]?.count == 2)
        #expect(doc[pointer: "/foo/0"]?.stringValue == "bar")
        #expect(doc[pointer: "/foo/1"]?.stringValue == "baz")
        #expect(doc[pointer: "/"]?.intValue == 0)
        #expect(doc[pointer: "/a~1b"]?.intValue == 1)
        #expect(doc[pointer: "/c%d"]?.intValue == 2)
        #expect(doc[pointer: "/e^f"]?.intValue == 3)
        #expect(doc[pointer: "/g|h"]?.intValue == 4)
        #expect(doc[pointer: "/i\\j"]?.intValue == 5)
        #expect(doc[pointer: "/k\"l"]?.intValue == 6)
        #expect(doc[pointer: "/ "]?.intValue == 7)
        #expect(doc[pointer: "/m~0n"]?.intValue == 8)

        // ~01 must decode to "~1", NOT "/"
        #expect(doc[pointer: "/~01"]?.intValue == 9)

        // Trailing slash accesses empty-string key in nested object
        #expect(doc[pointer: "/nested/"]?.stringValue == "empty-child")

        // Relative pointer evaluation from a subtree Value
        let foo = try #require(doc["foo"])
        #expect(foo[pointer: ""]?.count == 2)
        #expect(foo[pointer: "/1"]?.stringValue == "baz")

        // Object keys "01" and "-" resolve normally on objects
        #expect(doc[pointer: "/01"]?.stringValue == "obj-leading-zero")
        #expect(doc[pointer: "/-"]?.stringValue == "obj-dash")

        // Invalid pointers & RFC 6901 §4 array index rejections fail closed to nil
        #expect(doc[pointer: "foo"] == nil)              // missing leading '/'
        #expect(doc[pointer: "/~2"] == nil)              // invalid escape
        #expect(doc[pointer: "/m~"] == nil)              // trailing tilde
        #expect(doc[pointer: "/foo/00"] == nil)          // leading zero
        #expect(doc[pointer: "/foo/01"] == nil)          // leading zero
        #expect(doc[pointer: "/foo/-"] == nil)           // end-of-array token
        #expect(doc[pointer: "/foo/-1"] == nil)          // negative index
        #expect(doc[pointer: "/foo/+0"] == nil)          // explicit plus
        #expect(doc[pointer: "/foo/2"] == nil)           // out of bounds
        #expect(doc[pointer: "/foo/99999999999999999999999"] == nil) // overflow
        #expect(doc[pointer: "/foo/0/bar"] == nil)       // traverse through scalar
    }

    // MARK: - Materialization & Lossless Compact Serialization

    @Test func materializesJSONValueAndSerializesCompactJSONLosslessly() throws {
        let json = """
        {
          "emptyArr": [],
          "emptyObj": {},
          "negZero": -0.0,
          "big": 170141183460469231731687303715884105727,
          "escaped": "a\\n\\"b\\"\\u0041",
          "nested": [1, {"k": [true, false, null]}]
        }
        """
        let data = Data(json.utf8)
        let doc = try PopJSONDocument(data: data)

        // jsonValue() parity with DirectJSONParser
        #expect(try doc.jsonValue() == JSONValue.decode(from: data))

        // compactJSONData() round-trips losslessly on root and subtrees
        let compact = doc.compactJSONData()
        #expect(
            String(decoding: compact, as: UTF8.self)
                == #"{"emptyArr":[],"emptyObj":{},"negZero":-0.0,"big":170141183460469231731687303715884105727,"escaped":"a\n\"b\"\u0041","nested":[1,{"k":[true,false,null]}]}"#
        )
        let reparsed = try PopJSONDocument(data: compact)
        #expect(try reparsed.jsonValue() == doc.jsonValue())
        #expect(reparsed["negZero"]?.doubleValue?.sign == .minus)

        let subtreeCompact = try #require(doc["nested"]?[1]).compactJSONData()
        #expect(String(decoding: subtreeCompact, as: UTF8.self) == #"{"k":[true,false,null]}"#)

        // jsonValue() fails closed on Double overflow while compactJSONData() stays lossless
        let overflowDoc = try PopJSONDocument(utf8: #"{"huge": 1e400}"#)
        #expect(throws: DirectJSONError.self) {
            _ = try overflowDoc.jsonValue()
        }
        #expect(String(decoding: overflowDoc.compactJSONData(), as: UTF8.self) == #"{"huge":1e400}"#)

        // Deep nesting iterative compactJSONData() (500 levels)
        let depth = 500
        let deepJSON = String(repeating: "[", count: depth) + "1" + String(repeating: "]", count: depth)
        let deepDoc = try PopJSONDocument(utf8: deepJSON, maxDepth: 512)
        #expect(String(decoding: deepDoc.compactJSONData(), as: UTF8.self) == deepJSON)
    }

    @Test func formatsDocumentAndSubtreesLosslesslyAcrossAllOptions() throws {
        let json = """
        {
          "z": "a/b",
          "big": 170141183460469231731687303715884105727,
          "huge": 1e400,
          "negZero": -0.0,
          "nested": { "b": 2, "a": 1, "emptyObj": {}, "emptyArr": [] },
          "arr": [3, { "d": true, "c": null }],
          "\\u0061_escaped": "ok"
        }
        """
        let doc = try PopJSONDocument(utf8: json)

        // Default options match compactJSONData()
        #expect(doc.formattedJSONData() == doc.compactJSONData())

        // .newlineAtEnd only (no pretty, no sort)
        let compactWithNL = doc.formattedJSONData(options: [.newlineAtEnd])
        #expect(compactWithNL == doc.compactJSONData() + Data([0x0A]))

        // .sortedKeys compact: sorts keys by unescaped UTF-8 value and keeps huge numbers lossless
        let sortedCompact = String(decoding: doc.formattedJSONData(options: [.sortedKeys]), as: UTF8.self)
        #expect(
            sortedCompact
                == #"{"\u0061_escaped":"ok","arr":[3,{"c":null,"d":true}],"big":170141183460469231731687303715884105727,"huge":1e400,"negZero":-0.0,"nested":{"a":1,"b":2,"emptyArr":[],"emptyObj":{}},"z":"a/b"}"#
        )

        // .indentationTwoSpaces + .sortedKeys + .newlineAtEnd (takes precedence over .prettyPrinted)
        let twoSpace = String(
            decoding: doc.formattedJSONData(
                options: [.prettyPrinted, .indentationTwoSpaces, .sortedKeys, .newlineAtEnd]
            ),
            as: UTF8.self
        )
        let expectedTwoSpace = """
        {
          "\\u0061_escaped": "ok",
          "arr": [
            3,
            {
              "c": null,
              "d": true
            }
          ],
          "big": 170141183460469231731687303715884105727,
          "huge": 1e400,
          "negZero": -0.0,
          "nested": {
            "a": 1,
            "b": 2,
            "emptyArr": [],
            "emptyObj": {}
          },
          "z": "a/b"
        }

        """
        #expect(twoSpace == expectedTwoSpace)

        // .prettyPrinted (4 spaces) on subtree
        let nestedPretty = String(
            decoding: try #require(doc["nested"]).formattedJSONData(options: [.prettyPrinted, .sortedKeys]),
            as: UTF8.self
        )
        let expectedNestedPretty = """
        {
            "a": 1,
            "b": 2,
            "emptyArr": [],
            "emptyObj": {}
        }
        """
        #expect(nestedPretty == expectedNestedPretty)

        // .escapeSlashes & .escapeUnicode re-escape strings while keeping numbers lossless
        let unicodeDoc = try PopJSONDocument(
            utf8: #"{"url":"https://popagent.ai/a\/b","text":"你好🚀","empty":"","big":170141183460469231731687303715884105727}"#
        )
        let escaped = String(
            decoding: unicodeDoc.formattedJSONData(options: [.sortedKeys, .escapeSlashes, .escapeUnicode]),
            as: UTF8.self
        )
        #expect(
            escaped
                == #"{"big":170141183460469231731687303715884105727,"empty":"","text":"\u4f60\u597d\ud83d\ude80","url":"https:\/\/popagent.ai\/a\/b"}"#
        )

        // Top-level scalar fragments with formatting flags
        let strFrag = try PopJSONDocument(utf8: #""hello/world""#)
        #expect(
            String(decoding: strFrag.formattedJSONData(options: [.indentationTwoSpaces, .sortedKeys]), as: UTF8.self)
                == #""hello/world""#
        )
        #expect(
            String(decoding: strFrag.formattedJSONData(options: [.escapeSlashes, .newlineAtEnd]), as: UTF8.self)
                == "\"hello\\/world\"\n"
        )
        let numFrag = try PopJSONDocument(utf8: "170141183460469231731687303715884105727")
        #expect(
            String(decoding: numFrag.formattedJSONData(options: [.indentationTwoSpaces, .sortedKeys]), as: UTF8.self)
                == "170141183460469231731687303715884105727"
        )
        let nullFrag = try PopJSONDocument(utf8: "null")
        #expect(
            String(decoding: nullFrag.formattedJSONData(options: [.prettyPrinted, .sortedKeys]), as: UTF8.self)
                == "null"
        )

        // JSON5 input formats cleanly to RFC 8259
        let json5Doc = try PopJSONDocument(utf8: "{ z: 'a/b', a: 0x10, }", allowsJSON5: true)
        #expect(
            String(decoding: json5Doc.formattedJSONData(options: [.sortedKeys]), as: UTF8.self)
                == #"{"a":16,"z":"a/b"}"#
        )

        // Duplicate keys preserve relative order under .sortedKeys (stable sort)
        let dupDoc = try PopJSONDocument(utf8: #"{"b":1,"a":2,"b":3}"#)
        #expect(
            String(decoding: dupDoc.formattedJSONData(options: [.sortedKeys]), as: UTF8.self)
                == #"{"a":2,"b":1,"b":3}"#
        )

        // Deep nesting iterative formattedJSONData() (500 levels)
        let depth = 500
        let deepJSON = String(repeating: "[", count: depth) + "1" + String(repeating: "]", count: depth)
        let deepDoc = try PopJSONDocument(utf8: deepJSON, maxDepth: 512)
        #expect(String(decoding: deepDoc.formattedJSONData(options: [.sortedKeys]), as: UTF8.self) == deepJSON)
    }

    @Test func directJSONWriterWritesRawJSONAndDocumentValues() throws {
        // Splicing raw JSON Data and UnsafeBufferPointer<UInt8> into a streaming array
        let writer = DirectJSONWriter()
        writer.writeByte(0x5B) // '['
        writer.writeRawJSON(Data()) // empty no-op
        let emptyBuf = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
        writer.writeRawJSON(emptyBuf) // empty no-op

        let raw1 = Data(#"{"id":1,"huge":170141183460469231731687303715884105727}"#.utf8)
        writer.writeRawJSON(raw1)
        writer.writeByte(0x2C) // ','
        var raw2Str = #"{"id":2,"note":"raw/slice"}"#
        raw2Str.withUTF8 { utf8 in
            writer.writeRawJSON(utf8)
        }
        writer.writeByte(0x2C) // ','

        let doc = try PopJSONDocument(
            utf8: #"{"keep":{"id":3,"big":1e400,"path":"a/b","emoji":"你好"}}"#
        )
        writer.writeDocumentValue(try #require(doc["keep"]))
        writer.writeByte(0x5D) // ']'

        let output = writer.finishData()
        #expect(
            String(decoding: output, as: UTF8.self)
                == #"[{"id":1,"huge":170141183460469231731687303715884105727},{"id":2,"note":"raw/slice"},{"id":3,"big":1e400,"path":"a/b","emoji":"你好"}]"#
        )

        // writeDocument honors escapeSlashes and escapeUnicode on the writer
        let escapedWriter = DirectJSONWriter(escapeSlashes: true, escapeUnicode: true)
        escapedWriter.writeDocument(doc)
        #expect(
            String(decoding: escapedWriter.finishData(), as: UTF8.self)
                == #"{"keep":{"id":3,"big":1e400,"path":"a\/b","emoji":"\u4f60\u597d"}}"#
        )

        // Safe writer reuse after finishData() for writeRawJSON and writeDocumentValue
        escapedWriter.writeByte(0x5B)
        escapedWriter.writeRawJSON(Data("1".utf8))
        escapedWriter.writeByte(0x2C)
        escapedWriter.writeDocumentValue(try #require(doc["keep"]))
        escapedWriter.writeByte(0x5D)
        #expect(
            String(decoding: escapedWriter.finishData(), as: UTF8.self)
                == #"[1,{"id":3,"big":1e400,"path":"a\/b","emoji":"\u4f60\u597d"}]"#
        )
    }

    // MARK: - Zero-Reparse Subtree Codable Decoding

    private struct EnvelopePayload: Codable, Equatable, Sendable {
        let userName: String
        let createdAt: Date
        let rawBytes: Data
        let score: Double
        let rawMeta: [String: Int]
    }

    private struct UserInfoCapture: Decodable {
        let tag: String
        let value: Int

        static let key = CodingUserInfoKey(rawValue: "test.tag")!

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.value = try c.decode(Int.self, forKey: .value)
            self.tag = (decoder.userInfo[Self.key] as? String) ?? "missing"
        }

        enum CodingKeys: String, CodingKey { case value }
    }

    @Test func decodesDocumentAndSubtreesWithoutReparsingAcrossStrategies() throws {
        let json = """
        {
          "status": "ok",
          "items": [
            {
              "user_name": "alice",
              "created_at": "2026-06-15T12:30:00Z",
              "raw_bytes": "SGVsbG8=",
              "score": "NaN",
              "raw_meta": { "snake_key": 7 }
            },
            {
              "user_name": "bob",
              "created_at": "2026-06-16T00:00:00Z",
              "raw_bytes": "V29ybGQ=",
              "score": "+Inf",
              "raw_meta": { "keep_raw": 9 }
            }
          ],
          "ctx": { "value": 42 },
          "bad": { "nested": { "count": "not-an-int" } }
        }
        """
        let doc = try PopJSONDocument(utf8: json)
        #expect(doc["status"]?.utf8Equals("ok") == true)

        var decoder = PopJSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        decoder.dataDecodingStrategy = .base64
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "+Inf",
            negativeInfinity: "-Inf",
            nan: "NaN"
        )

        // Subtree array decoding with strategies
        let items = try #require(doc["items"]).decode([EnvelopePayload].self, using: decoder)
        #expect(items.count == 2)
        #expect(items[0].userName == "alice")
        #expect(items[0].rawBytes == Data("Hello".utf8))
        #expect(items[0].score.isNaN)
        // Dictionary<String, Value> preserves raw keys under convertFromSnakeCase
        #expect(items[0].rawMeta == ["snake_key": 7])

        // Individual element subtree decoding
        let bob = try #require(doc["items"]?[1]).decode(EnvelopePayload.self, using: decoder)
        #expect(bob.userName == "bob")
        #expect(bob.rawBytes == Data("World".utf8))
        #expect(bob.score == .infinity)
        #expect(bob.rawMeta == ["keep_raw": 9])

        // userInfo propagation
        var ctxDecoder = PopJSONDecoder()
        ctxDecoder.userInfo = [UserInfoCapture.key: "from-doc"]
        let captured = try #require(doc["ctx"]).decode(UserInfoCapture.self, using: ctxDecoder)
        #expect(captured.tag == "from-doc")
        #expect(captured.value == 42)

        // Error codingPath starts relative to the decoded subtree
        struct BadOuter: Decodable {
            struct Inner: Decodable { let count: Int }
            let nested: Inner
        }
        do {
            _ = try #require(doc["bad"]).decode(BadOuter.self)
            Issue.record("Expected typeMismatch error")
        } catch DecodingError.typeMismatch(_, let context) {
            #expect(context.codingPath.map(\.stringValue) == ["nested", "count"])
        }
    }

    // MARK: - Concurrent Sendable Access & Wide Table Race Safety

    @Test func supportsConcurrentReadsAndWideObjectTableBuilding() async throws {
        var pairs: [String] = []
        pairs.reserveCapacity(200)
        for i in 0..<200 {
            if i % 25 == 0 {
                pairs.append(#""k\u005f\#(i)": {"id": \#(i), "label": "item_\#(i)"}"#)
            } else {
                pairs.append(#""k_\#(i)": {"id": \#(i), "label": "item_\#(i)"}"#)
            }
        }
        let doc = try PopJSONDocument(utf8: "{\(pairs.joined(separator: ","))}")

        struct Item: Decodable, Sendable, Equatable {
            let id: Int
            let label: String
        }

        try await withThrowingTaskGroup(of: Int.self) { group in
            for taskID in 0..<16 {
                group.addTask {
                    var sum = 0
                    for step in 0..<200 {
                        let idx = (step + taskID * 13) % 200
                        let key = "k_\(idx)"
                        guard let val = doc[key] else {
                            Issue.record("Missing key \(key)")
                            continue
                        }
                        #expect(val["id"]?.intValue == idx)
                        #expect(val["label"]?.utf8Equals("item_\(idx)") == true)
                        if step % 20 == 0 {
                            let decoded = try val.decode(Item.self)
                            #expect(decoded == Item(id: idx, label: "item_\(idx)"))
                        }
                        if step % 50 == 0 {
                            #expect(doc[pointer: "/\(key)/id"]?.intValue == idx)
                        }
                        sum &+= idx
                    }
                    return sum
                }
            }

            let expectedSum = (0..<200).reduce(0, +)
            var taskCount = 0
            for try await sum in group {
                #expect(sum == expectedSum)
                taskCount += 1
            }
            #expect(taskCount == 16)
        }
    }
}
