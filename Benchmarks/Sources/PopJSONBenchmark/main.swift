import Foundation
import PopJSON
import YYJSON

// MARK: - Benchmark Harness

struct BenchStats {
    let name: String
    let minMs: Double
    let medianMs: Double
    let p90Ms: Double
    let throughputMBps: Double
}

func verifyEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ message: String = "Benchmark equality mismatch") {
    precondition(lhs == rhs, message)
}

func format(_ value: Double, digits: Int = 2) -> String {
    String(format: "%.\(digits)f", value)
}

func measure(
    _ name: String,
    bytes: Int,
    warmup: Int = 2,
    iterations: Int = 9,
    _ body: () throws -> Int
) rethrows -> (BenchStats, Int) {
    var sink = 0
    for _ in 0..<warmup {
        sink &+= try body()
    }
    var samples: [Duration] = []
    samples.reserveCapacity(iterations)
    let clock = ContinuousClock()
    for _ in 0..<iterations {
        let started = clock.now
        sink &+= try body()
        samples.append(started.duration(to: clock.now))
    }
    samples.sort()
    func ms(_ d: Duration) -> Double {
        let c = d.components
        return Double(c.seconds) * 1_000.0 + Double(c.attoseconds) / 1e15
    }
    let minMs = ms(samples[0])
    let medianMs = ms(samples[samples.count / 2])
    let p90Index = min(samples.count - 1, Int(Double(samples.count - 1) * 0.9))
    let p90Ms = ms(samples[p90Index])
    let mb = Double(bytes) / (1024.0 * 1024.0)
    let throughput = medianMs > 0 ? mb / (medianMs / 1_000.0) : 0
    return (
        BenchStats(
            name: name,
            minMs: minMs,
            medianMs: medianMs,
            p90Ms: p90Ms,
            throughputMBps: throughput
        ),
        sink
    )
}

func printTable(title: String, bytes: Int, rows: [BenchStats], baselineName: String) {
    let mb = Double(bytes) / (1024.0 * 1024.0)
    print("\n=== \(title) (\(format(mb)) MiB) ===")
    let baselineMs = rows.first(where: { $0.name == baselineName })?.medianMs ?? rows.first?.medianMs ?? 1.0
    print(
        "Method".padding(toLength: 44, withPad: " ", startingAt: 0)
        + "Median(ms)".leftPad(12)
        + "Min(ms)".leftPad(10)
        + "P90(ms)".leftPad(10)
        + "MB/s".leftPad(10)
        + "vs Found.".leftPad(11)
    )
    print(String(repeating: "-", count: 97))
    for r in rows {
        let ratio = r.medianMs > 0 ? baselineMs / r.medianMs : 0
        print(
            r.name.padding(toLength: 44, withPad: " ", startingAt: 0)
            + format(r.medianMs).leftPad(12)
            + format(r.minMs).leftPad(10)
            + format(r.p90Ms).leftPad(10)
            + format(r.throughputMBps, digits: 1).leftPad(10)
            + (format(ratio) + "x").leftPad(11)
        )
    }
}

extension String {
    func leftPad(_ width: Int) -> String {
        if count >= width { return self }
        return String(repeating: " ", count: width - count) + self
    }
}

// MARK: - YYJSONValue -> PopJSON.JSONValue Materializer

func materializeJSONValue(from value: YYJSONValue) -> JSONValue {
    if value.isNull {
        return .null
    }
    if let b = value.bool {
        return .bool(b)
    }
    if let n = value.number {
        return .number(n)
    }
    if let s = value.string {
        return .string(s)
    }
    if let obj = value.object {
        var dict: [String: JSONValue] = [:]
        for (k, v) in obj {
            dict[k] = materializeJSONValue(from: v)
        }
        return .object(dict)
    }
    if let arr = value.array {
        var result: [JSONValue] = []
        result.reserveCapacity(arr.count)
        for item in arr {
            result.append(materializeJSONValue(from: item))
        }
        return .array(result)
    }
    return .null
}

// MARK: - Fixture 1: Generic JSON Array (matches PopAI JSONDecodingBenchmarkTests)

func makeJSONValuePayload(itemCount: Int) -> Data {
    var lines: [String] = []
    lines.reserveCapacity(itemCount + 2)
    lines.append("[")
    let snippet = String(repeating: "func process(item: Int) -> Bool { return item > 0 }\\n", count: 8)
    for i in 0..<itemCount {
        let comma = (i + 1 == itemCount) ? "" : ","
        let row = """
        {"step_index":\(i),"type":"PLANNER_RESPONSE","status":"DONE","is_final":\(i.isMultiple(of: 2) ? "true" : "false"),"error":null,"model":"claude-sonnet-4-6","usage":{"input_tokens":\(1200 + i),"output_tokens":\(250 + (i % 90)),"cache_read":\(400 + i),"cost":0.00425},"tags":["swift","decoding","perf","session"],"tool_calls":[{"id":"call_\(i)_a","name":"read_file","args":{"Path":"/Users/dev/Projects/PopAgent/Sources/PopAI/Types.swift","StartLine":\(i % 500 + 1),"EndLine":\(i % 500 + 200)}},{"id":"call_\(i)_b","name":"edit_file","args":{"Path":"/Users/dev/Projects/PopAgent/Sources/PopAI/Types.swift","Target":"\(snippet)","Replacement":"\(snippet)"}}]}
        """
        lines.append(row + comma)
    }
    lines.append("]")
    return Data(lines.joined(separator: "\n").utf8)
}

// MARK: - Fixture 2: JSONL Transcript (matches ClaudeCodeTranscriptBenchmarkTests)

func makeSyntheticJSONLTranscript(turnCount: Int) -> Data {
    var lines: [String] = []
    lines.reserveCapacity(turnCount * 5 + 1)
    lines.append(#"{"type":"permission-mode","mode":"default"}"#)

    let thinking = String(repeating: "Analyzing ClaudeJSONValue decoding and tool payload structure. ", count: 14)
    let answer = String(repeating: "Completed inspection of transcript parsing and JSONL loading.\\n", count: 12)
    let toolOutput = String(repeating: "200: let value = try decoder.decode(JSONValue.self, from: data)\\n", count: 40)

    var prevUUID = "null"
    for turn in 0..<turnCount {
        let uID = "u-\(turn)"
        let a1ID = "a1-\(turn)"
        let rID = "r-\(turn)"
        let a2ID = "a2-\(turn)"
        let attID = "att-\(turn)"

        lines.append("""
        {"type":"user","uuid":"\(uID)","parentUuid":\(prevUUID),"message":{"role":"user","content":"Turn \(turn): profile JSONL decoding overhead."}}
        """)
        lines.append("""
        {"type":"assistant","uuid":"\(a1ID)","parentUuid":"\(uID)","message":{"id":"msg-\(turn)-1","model":"claude-sonnet-4-6","usage":{"input_tokens":\(5000 + turn * 10),"output_tokens":310,"cache_read_input_tokens":3200},"content":[{"type":"thinking","thinking":"\(thinking)","signature":"sig-\(turn)"},{"type":"text","text":"\(answer)"},{"type":"tool_use","id":"tu-\(turn)","name":"Read","input":{"file_path":"/Users/dev/Projects/PopAgent/Sources/PopClaudeCode/ClaudeJSONValue.swift","offset":1,"limit":200,"options":{"follow_symlinks":false,"tags":["perf","json"]}}}]}}
        """)
        lines.append("""
        {"type":"user","uuid":"\(rID)","parentUuid":"\(a1ID)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"tu-\(turn)","content":"\(toolOutput)"}]},"toolUseResult":{"type":"text","file":{"filePath":"/Users/dev/Projects/PopAgent/Sources/PopClaudeCode/ClaudeJSONValue.swift","numLines":121,"startLine":1,"totalLines":121}}}
        """)
        lines.append("""
        {"type":"attachment","uuid":"\(attID)","parentUuid":"\(rID)","attachment":{"type":"hook_success","durationMs":12,"ok":true}}
        """)
        lines.append("""
        {"type":"assistant","uuid":"\(a2ID)","parentUuid":"\(attID)","message":{"id":"msg-\(turn)-2","model":"claude-sonnet-4-6","usage":{"input_tokens":\(6100 + turn * 10),"output_tokens":180},"content":[{"type":"text","text":"\(answer)"}]}}
        """)
        prevUUID = "\"\(a2ID)\""
    }
    return Data((lines.joined(separator: "\n") + "\n").utf8)
}

// MARK: - Fixture 3: Typed Transcript Models (mirrors PopAI.AnyMessage + DirectMessageDecoder)

struct BenchCost: Codable, Equatable {
    let input: Double
    let output: Double
    let cacheRead: Double
    let cacheWrite: Double
    let total: Double
}

struct BenchUsage: Codable, Equatable {
    let input: Int
    let output: Int
    let cacheRead: Int
    let cacheWrite: Int
    let totalTokens: Int
    let cost: BenchCost
}

struct BenchContentBlock: Codable, Equatable {
    let type: String
    let text: String?
    let thinking: String?
    let thinkingSignature: String?
    let id: String?
    let name: String?
    let arguments: [String: JSONValue]?
}

struct BenchMessage: Codable, Equatable {
    let role: String
    let content: [BenchContentBlock]
    let api: String?
    let provider: String?
    let model: String?
    let usage: BenchUsage?
    let stopReason: String?
    let toolCallId: String?
    let toolName: String?
    let details: JSONValue?
    let isError: Bool?
    let timestamp: Int64
}

func makeTypedMessagesPayload(turnCount: Int) throws -> (Data, Int) {
    let thinkingText = String(repeating: "Inspecting the JSON decoding path and measuring overhead. ", count: 14)
    let answerText = String(repeating: "Here is the benchmark analysis with code blocks and metrics.\n", count: 16)
    let toolOutput = String(repeating: "123: public func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T\n", count: 36)

    var messages: [BenchMessage] = []
    messages.reserveCapacity(turnCount * 3)
    for i in 0..<turnCount {
        let ts = Int64(1_760_000_000_000 + i * 1_000)
        messages.append(BenchMessage(
            role: "user",
            content: [BenchContentBlock(type: "text", text: "Turn \(i): evaluate decoding performance.", thinking: nil, thinkingSignature: nil, id: nil, name: nil, arguments: nil)],
            api: nil, provider: nil, model: nil, usage: nil, stopReason: nil,
            toolCallId: nil, toolName: nil, details: nil, isError: nil, timestamp: ts
        ))
        messages.append(BenchMessage(
            role: "assistant",
            content: [
                BenchContentBlock(type: "thinking", text: nil, thinking: thinkingText, thinkingSignature: "sig_\(i)", id: nil, name: nil, arguments: nil),
                BenchContentBlock(type: "text", text: answerText, thinking: nil, thinkingSignature: nil, id: nil, name: nil, arguments: nil),
                BenchContentBlock(
                    type: "toolCall", text: nil, thinking: nil, thinkingSignature: nil,
                    id: "tool_\(i)", name: "edit_file",
                    arguments: [
                        "Path": .string("/Users/dev/Projects/PopAgent/Sources/PopAI/Types.swift"),
                        "StartLine": .number(Double(i + 1)),
                        "DryRun": .bool(false),
                        "Options": .object([
                            "verify": .bool(true),
                            "retries": .number(3),
                            "tags": .array([.string("perf"), .string("json"), .string("swift")]),
                        ]),
                    ]
                ),
            ],
            api: "anthropic-messages",
            provider: "anthropic",
            model: "claude-sonnet-4-6",
            usage: BenchUsage(
                input: 12_000 + i, output: 800, cacheRead: 8_000, cacheWrite: 1_000, totalTokens: 21_800 + i,
                cost: BenchCost(input: 0.036, output: 0.012, cacheRead: 0.0024, cacheWrite: 0.00375, total: 0.05415)
            ),
            stopReason: "toolUse",
            toolCallId: nil, toolName: nil, details: nil, isError: nil, timestamp: ts + 200
        ))
        messages.append(BenchMessage(
            role: "toolResult",
            content: [BenchContentBlock(type: "text", text: toolOutput, thinking: nil, thinkingSignature: nil, id: nil, name: nil, arguments: nil)],
            api: nil, provider: nil, model: nil, usage: nil, stopReason: nil,
            toolCallId: "tool_\(i)", toolName: "edit_file",
            details: .object([
                "exitCode": .number(0),
                "truncated": .bool(false),
                "bytes": .number(Double(toolOutput.utf8.count)),
                "lines": .array([.number(1), .number(36)]),
            ]),
            isError: false,
            timestamp: ts + 400
        ))
    }
    return (try JSONEncoder().encode(messages), messages.count)
}

// Single-pass PopJSON direct cursor decoder (same pattern as PopAI's DirectMessageDecoder)
func decodeBenchMessagesDirect(from data: Data) throws -> [BenchMessage] {
    try data.withUnsafeBytes { bytes in
        var scratch = DirectJSONScratch()
        return try DirectJSONParser.withRootParser(from: bytes, scratch: &scratch) { parser in
            var messages: [BenchMessage] = []
            try parser.forEachArrayElement(depth: 0) { p in
                messages.append(try decodeBenchMessage(from: &p, depth: 1))
            }
            return messages
        }
    }
}

func decodeBenchMessage(from parser: inout DirectJSONParser, depth: Int) throws -> BenchMessage {
    var role = ""
    var content: [BenchContentBlock] = []
    var api: String?
    var provider: String?
    var model: String?
    var usage: BenchUsage?
    var stopReason: String?
    var toolCallId: String?
    var toolName: String?
    var details: JSONValue?
    var isError: Bool?
    var timestamp: Int64 = 0

    try parser.forEachObjectMember(depth: depth) { p, key in
        switch key.utf8Count {
        case 3:
            if p.key(key, equals: "api") { api = try p.readOptionalString(); return }
        case 4:
            if p.key(key, equals: "role") { role = try p.readString(); return }
        case 5:
            if p.key(key, equals: "model") { model = try p.readOptionalString(); return }
            if p.key(key, equals: "usage") {
                if try p.tryConsumeNull() { usage = nil } else { usage = try decodeBenchUsage(from: &p, depth: depth &+ 1) }
                return
            }
        case 7:
            if p.key(key, equals: "content") {
                try p.forEachArrayElement(depth: depth &+ 1) { ep in
                    content.append(try decodeBenchContentBlock(from: &ep, depth: depth &+ 2))
                }
                return
            }
            if p.key(key, equals: "details") { details = try p.readOptionalJSONValue(depth: depth &+ 1); return }
            if p.key(key, equals: "isError") { isError = try p.readOptionalBool(); return }
        case 8:
            if p.key(key, equals: "provider") { provider = try p.readOptionalString(); return }
            if p.key(key, equals: "toolName") { toolName = try p.readOptionalString(); return }
        case 9:
            if p.key(key, equals: "timestamp") { timestamp = try p.readInt64(); return }
        case 10:
            if p.key(key, equals: "stopReason") { stopReason = try p.readOptionalString(); return }
            if p.key(key, equals: "toolCallId") { toolCallId = try p.readOptionalString(); return }
        default:
            break
        }
        try p.skipValue(depth: depth &+ 1)
    }

    return BenchMessage(
        role: role, content: content, api: api, provider: provider, model: model,
        usage: usage, stopReason: stopReason, toolCallId: toolCallId,
        toolName: toolName, details: details, isError: isError, timestamp: timestamp
    )
}

func decodeBenchContentBlock(from parser: inout DirectJSONParser, depth: Int) throws -> BenchContentBlock {
    var type = ""
    var text: String?
    var thinking: String?
    var thinkingSignature: String?
    var id: String?
    var name: String?
    var arguments: [String: JSONValue]?

    try parser.forEachObjectMember(depth: depth) { p, key in
        switch key.utf8Count {
        case 2:
            if p.key(key, equals: "id") { id = try p.readOptionalString(); return }
        case 4:
            if p.key(key, equals: "type") { type = try p.readString(); return }
            if p.key(key, equals: "text") { text = try p.readOptionalString(); return }
            if p.key(key, equals: "name") { name = try p.readOptionalString(); return }
        case 8:
            if p.key(key, equals: "thinking") { thinking = try p.readOptionalString(); return }
        case 9:
            if p.key(key, equals: "arguments") {
                if try p.tryConsumeNull() { arguments = nil } else { arguments = try p.readJSONObject(depth: depth &+ 1) }
                return
            }
        case 17:
            if p.key(key, equals: "thinkingSignature") { thinkingSignature = try p.readOptionalString(); return }
        default:
            break
        }
        try p.skipValue(depth: depth &+ 1)
    }

    return BenchContentBlock(
        type: type, text: text, thinking: thinking, thinkingSignature: thinkingSignature,
        id: id, name: name, arguments: arguments
    )
}

func decodeBenchUsage(from parser: inout DirectJSONParser, depth: Int) throws -> BenchUsage {
    var input = 0, output = 0, cacheRead = 0, cacheWrite = 0, totalTokens = 0
    var cost = BenchCost(input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0)
    try parser.forEachObjectMember(depth: depth) { p, key in
        switch key.utf8Count {
        case 4:
            if p.key(key, equals: "cost") { cost = try decodeBenchCost(from: &p, depth: depth &+ 1); return }
        case 5:
            if p.key(key, equals: "input") { input = try p.readInt(); return }
        case 6:
            if p.key(key, equals: "output") { output = try p.readInt(); return }
        case 9:
            if p.key(key, equals: "cacheRead") { cacheRead = try p.readInt(); return }
        case 10:
            if p.key(key, equals: "cacheWrite") { cacheWrite = try p.readInt(); return }
        case 11:
            if p.key(key, equals: "totalTokens") { totalTokens = try p.readInt(); return }
        default:
            break
        }
        try p.skipValue(depth: depth &+ 1)
    }
    return BenchUsage(input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite, totalTokens: totalTokens, cost: cost)
}

func decodeBenchCost(from parser: inout DirectJSONParser, depth: Int) throws -> BenchCost {
    var input = 0.0, output = 0.0, cacheRead = 0.0, cacheWrite = 0.0, total = 0.0
    try parser.forEachObjectMember(depth: depth) { p, key in
        switch key.utf8Count {
        case 5:
            if p.key(key, equals: "input") { input = try p.readDouble(); return }
            if p.key(key, equals: "total") { total = try p.readDouble(); return }
        case 6:
            if p.key(key, equals: "output") { output = try p.readDouble(); return }
        case 9:
            if p.key(key, equals: "cacheRead") { cacheRead = try p.readDouble(); return }
        case 10:
            if p.key(key, equals: "cacheWrite") { cacheWrite = try p.readDouble(); return }
        default:
            break
        }
        try p.skipValue(depth: depth &+ 1)
    }
    return BenchCost(input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite, total: total)
}

// Manual YYJSON DOM extraction for [BenchMessage]
func decodeBenchMessagesYYJSONDOM(from data: Data) throws -> [BenchMessage] {
    let doc = try YYJSONDocument(data: data)
    guard let rootArr = doc.rootArray else { return [] }
    var messages: [BenchMessage] = []
    messages.reserveCapacity(rootArr.count)
    for item in rootArr {
        guard let obj = item.object else { continue }
        let role = obj["role"]?.string ?? ""
        var blocks: [BenchContentBlock] = []
        if let contentArr = obj["content"]?.array {
            blocks.reserveCapacity(contentArr.count)
            for b in contentArr {
                guard let bo = b.object else { continue }
                var args: [String: JSONValue]?
                if let ao = bo["arguments"]?.object {
                    var dict: [String: JSONValue] = [:]
                    for (k, v) in ao {
                        dict[k] = materializeJSONValue(from: v)
                    }
                    args = dict
                }
                blocks.append(BenchContentBlock(
                    type: bo["type"]?.string ?? "",
                    text: bo["text"]?.string,
                    thinking: bo["thinking"]?.string,
                    thinkingSignature: bo["thinkingSignature"]?.string,
                    id: bo["id"]?.string,
                    name: bo["name"]?.string,
                    arguments: args
                ))
            }
        }
        var usage: BenchUsage?
        if let uo = obj["usage"]?.object, let co = uo["cost"]?.object {
            usage = BenchUsage(
                input: Int(uo["input"]?.number ?? 0),
                output: Int(uo["output"]?.number ?? 0),
                cacheRead: Int(uo["cacheRead"]?.number ?? 0),
                cacheWrite: Int(uo["cacheWrite"]?.number ?? 0),
                totalTokens: Int(uo["totalTokens"]?.number ?? 0),
                cost: BenchCost(
                    input: co["input"]?.number ?? 0,
                    output: co["output"]?.number ?? 0,
                    cacheRead: co["cacheRead"]?.number ?? 0,
                    cacheWrite: co["cacheWrite"]?.number ?? 0,
                    total: co["total"]?.number ?? 0
                )
            )
        }
        let details = obj["details"].map(materializeJSONValue(from:))
        messages.append(BenchMessage(
            role: role,
            content: blocks,
            api: obj["api"]?.string,
            provider: obj["provider"]?.string,
            model: obj["model"]?.string,
            usage: usage,
            stopReason: obj["stopReason"]?.string,
            toolCallId: obj["toolCallId"]?.string,
            toolName: obj["toolName"]?.string,
            details: details == .null ? nil : details,
            isError: obj["isError"]?.bool,
            timestamp: Int64(obj["timestamp"]?.number ?? 0)
        ))
    }
    return messages
}

// MARK: - Fixture 4: Float-Heavy GeoJSON Coordinates (canada.json-style)

func makeFloatHeavyPayload(pairCount: Int) -> Data {
    var out = String()
    out.reserveCapacity(pairCount * 28)
    out.append("[")
    for i in 0..<pairCount {
        if i > 0 { out.append(",") }
        let lon = -141.0012345678 + Double(i % 10_000) * 0.0087654321
        let lat = 41.6765559999 + Double(i % 7_500) * 0.0054321098
        out.append("[\(lon),\(lat)]")
    }
    out.append("]")
    return Data(out.utf8)
}

// MARK: - Run All Benchmarks

func main() throws {
    print("PopJSON vs mattt/swift-yyjson (0.6.1) vs Foundation Benchmark")
    print("Build: Release | Platform: arm64 macOS | Baseline: Foundation = 1.00x")

    try runNeutralCodableBenchmarks()
    try runPublicFixtureBenchmarks()

    let foundationDecoder = JSONDecoder()
    let popDecoder = PopJSONDecoder()
    let yyDecoderLossless = YYJSONDecoder()
    var yyDecoderFast = YYJSONDecoder()
    yyDecoderFast.numberDecodingStrategy = .fast

    // -------------------------------------------------------------------------
    // Suite 1: Generic JSON Array -> Swift Tree (~4.7 MiB)
    // -------------------------------------------------------------------------
    do {
        let payload = makeJSONValuePayload(itemCount: 3_500)
        // Strict pre-loop equality checks across all decoders
        let refArr = try foundationDecoder.decode([JSONValue].self, from: payload)
        verifyEqual(try JSONValue.decodeArray(from: payload), refArr)
        verifyEqual(try popDecoder.decode([JSONValue].self, from: payload), refArr)
        verifyEqual(try yyDecoderFast.decode([JSONValue].self, from: payload), refArr)
        let yyDocCheck = try YYJSONDocument(data: payload)
        let yyMatCheck = yyDocCheck.rootArray.map { $0.map(materializeJSONValue(from:)) } ?? []
        verifyEqual(yyMatCheck, refArr)

        var rows: [BenchStats] = []

        let (s1, _) = try measure("PopJSON.JSONValue.decodeArray", bytes: payload.count) {
            let arr = try JSONValue.decodeArray(from: payload)
            precondition(arr.count == 3_500)
            return arr.count
        }
        rows.append(s1)

        let (s1b, _) = try measure("PopJSONDecoder -> [JSONValue]", bytes: payload.count) {
            let arr = try popDecoder.decode([JSONValue].self, from: payload)
            precondition(arr.count == 3_500)
            return arr.count
        }
        rows.append(s1b)

        let (s2, _) = try measure("YYJSON.Document (C DOM parse only)", bytes: payload.count) {
            let doc = try YYJSONDocument(data: payload)
            let count = doc.rootArray?.count ?? 0
            precondition(count == 3_500)
            return count
        }
        rows.append(s2)

        let (s3, _) = try measure("YYJSON.Document -> [JSONValue]", bytes: payload.count) {
            let doc = try YYJSONDocument(data: payload)
            var out: [JSONValue] = []
            if let arr = doc.rootArray {
                out.reserveCapacity(arr.count)
                for item in arr {
                    out.append(materializeJSONValue(from: item))
                }
            }
            precondition(out.count == 3_500)
            return out.count
        }
        rows.append(s3)

        let (s4, _) = try measure("YYJSONDecoder(.fast) -> [JSONValue]", bytes: payload.count) {
            let arr = try yyDecoderFast.decode([JSONValue].self, from: payload)
            precondition(arr.count == 3_500)
            return arr.count
        }
        rows.append(s4)

        let (s5, _) = try measure("YYJSONDecoder(.lossless) -> [JSONValue]", bytes: payload.count) {
            let arr = try yyDecoderLossless.decode([JSONValue].self, from: payload)
            precondition(arr.count == 3_500)
            return arr.count
        }
        rows.append(s5)

        let (s6, _) = try measure("YYJSONSerialization -> [Any]", bytes: payload.count) {
            let arr = try YYJSONSerialization.jsonObject(with: payload) as? [Any]
            precondition(arr?.count == 3_500)
            return arr?.count ?? 0
        }
        rows.append(s6)

        let (s7, _) = try measure("Foundation.JSONSerialization -> [Any]", bytes: payload.count) {
            let arr = try JSONSerialization.jsonObject(with: payload) as? [Any]
            precondition(arr?.count == 3_500)
            return arr?.count ?? 0
        }
        rows.append(s7)

        let (s8, _) = try measure("Foundation.JSONDecoder -> [JSONValue]", bytes: payload.count) {
            let arr = try foundationDecoder.decode([JSONValue].self, from: payload)
            precondition(arr.count == 3_500)
            return arr.count
        }
        rows.append(s8)

        printTable(
            title: "Suite 1: Complex JSON Array (3,500 rows) -> Generic Tree",
            bytes: payload.count,
            rows: rows,
            baselineName: "Foundation.JSONDecoder -> [JSONValue]"
        )
    }

    // -------------------------------------------------------------------------
    // Suite 2: JSONL Transcript (500 turns = 2,501 lines)
    // -------------------------------------------------------------------------
    do {
        let payload = makeSyntheticJSONLTranscript(turnCount: 500)
        // Strict pre-loop equality checks across all JSONL decoders
        let refLines: [JSONValue] = {
            var out: [JSONValue] = []
            DirectJSONLines.forEachLine(in: payload) { slice in
                let lineData = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: slice.baseAddress!), count: slice.count, deallocator: .none)
                if let val = try? foundationDecoder.decode(JSONValue.self, from: lineData) {
                    out.append(val)
                }
            }
            return out
        }()
        precondition(JSONValue.decodeLines(from: payload) == refLines)
        do {
            var popLines: [JSONValue] = []
            var yyDocLines: [JSONValue] = []
            var yyDecLines: [JSONValue] = []
            DirectJSONLines.forEachLine(in: payload) { slice in
                let lineData = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: slice.baseAddress!), count: slice.count, deallocator: .none)
                if let val = try? popDecoder.decode(JSONValue.self, from: lineData) { popLines.append(val) }
                if let doc = try? YYJSONDocument(data: lineData), let root = doc.root { yyDocLines.append(materializeJSONValue(from: root)) }
                if let val = try? yyDecoderFast.decode(JSONValue.self, from: lineData) { yyDecLines.append(val) }
            }
            precondition(popLines == refLines)
            precondition(yyDocLines == refLines)
            precondition(yyDecLines == refLines)
        }

        var rows: [BenchStats] = []

        let (s1, _) = measure("PopJSON.JSONValue.decodeLines", bytes: payload.count) {
            let lines = JSONValue.decodeLines(from: payload)
            precondition(lines.count == 2_501)
            return lines.count
        }
        rows.append(s1)

        let (s1b, _) = measure("PopJSONDecoder per-line -> [JSONValue]", bytes: payload.count) {
            var out: [JSONValue] = []
            DirectJSONLines.forEachLine(in: payload) { slice in
                let lineData = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: slice.baseAddress!), count: slice.count, deallocator: .none)
                if let val = try? popDecoder.decode(JSONValue.self, from: lineData) {
                    out.append(val)
                }
            }
            precondition(out.count == 2_501)
            return out.count
        }
        rows.append(s1b)

        let (s2, _) = measure("YYJSON.Document per-line (parse only)", bytes: payload.count) {
            var count = 0
            DirectJSONLines.forEachLine(in: payload) { slice in
                let lineData = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: slice.baseAddress!), count: slice.count, deallocator: .none)
                if let doc = try? YYJSONDocument(data: lineData), doc.root != nil {
                    count += 1
                }
            }
            precondition(count == 2_501)
            return count
        }
        rows.append(s2)

        let (s3, _) = measure("YYJSON.Document per-line -> [JSONValue]", bytes: payload.count) {
            var out: [JSONValue] = []
            DirectJSONLines.forEachLine(in: payload) { slice in
                let lineData = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: slice.baseAddress!), count: slice.count, deallocator: .none)
                if let doc = try? YYJSONDocument(data: lineData), let root = doc.root {
                    out.append(materializeJSONValue(from: root))
                }
            }
            precondition(out.count == 2_501)
            return out.count
        }
        rows.append(s3)

        let (s4, _) = measure("YYJSONDecoder(.fast) per-line -> [JSONValue]", bytes: payload.count) {
            var out: [JSONValue] = []
            DirectJSONLines.forEachLine(in: payload) { slice in
                let lineData = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: slice.baseAddress!), count: slice.count, deallocator: .none)
                if let val = try? yyDecoderFast.decode(JSONValue.self, from: lineData) {
                    out.append(val)
                }
            }
            precondition(out.count == 2_501)
            return out.count
        }
        rows.append(s4)

        let (s5, _) = measure("Foundation.JSONDecoder per-line", bytes: payload.count) {
            var out: [JSONValue] = []
            DirectJSONLines.forEachLine(in: payload) { slice in
                let lineData = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: slice.baseAddress!), count: slice.count, deallocator: .none)
                if let val = try? foundationDecoder.decode(JSONValue.self, from: lineData) {
                    out.append(val)
                }
            }
            precondition(out.count == 2_501)
            return out.count
        }
        rows.append(s5)

        printTable(
            title: "Suite 2: JSONL Transcript (2,501 lines) -> [JSONValue]",
            bytes: payload.count,
            rows: rows,
            baselineName: "Foundation.JSONDecoder per-line"
        )
    }

    // -------------------------------------------------------------------------
    // Suite 3: Strongly-Typed Transcript [BenchMessage] (1,500 messages)
    // -------------------------------------------------------------------------
    do {
        let (payload, expectedCount) = try makeTypedMessagesPayload(turnCount: 500)
        // Verify exact equality between Direct, PopJSONDecoder, YYJSON DOM, YYJSONDecoder, and Foundation
        let refMessages = try foundationDecoder.decode([BenchMessage].self, from: payload)
        let directMessages = try decodeBenchMessagesDirect(from: payload)
        let popCodableMessages = try popDecoder.decode([BenchMessage].self, from: payload)
        let yyDomMessages = try decodeBenchMessagesYYJSONDOM(from: payload)
        let yyCodableMessages = try yyDecoderFast.decode([BenchMessage].self, from: payload)
        precondition(directMessages == refMessages, "PopJSON direct decoder mismatch!")
        precondition(popCodableMessages == refMessages, "PopJSONDecoder mismatch!")
        precondition(yyDomMessages == refMessages, "YYJSON DOM decoder mismatch!")
        precondition(yyCodableMessages == refMessages, "YYJSONDecoder mismatch!")

        var rows: [BenchStats] = []

        let (s1, _) = try measure("PopJSON.DirectJSONParser (cursor)", bytes: payload.count) {
            let decoded = try decodeBenchMessagesDirect(from: payload)
            precondition(decoded.count == expectedCount)
            return decoded.count
        }
        rows.append(s1)

        let (s1b, _) = try measure("PopJSONDecoder (Codable)", bytes: payload.count) {
            let decoded = try popDecoder.decode([BenchMessage].self, from: payload)
            precondition(decoded.count == expectedCount)
            return decoded.count
        }
        rows.append(s1b)

        let (s2, _) = try measure("YYJSON.Document (manual DOM read)", bytes: payload.count) {
            let decoded = try decodeBenchMessagesYYJSONDOM(from: payload)
            precondition(decoded.count == expectedCount)
            return decoded.count
        }
        rows.append(s2)

        let (s3, _) = try measure("YYJSONDecoder(.fast) (Codable)", bytes: payload.count) {
            let decoded = try yyDecoderFast.decode([BenchMessage].self, from: payload)
            precondition(decoded.count == expectedCount)
            return decoded.count
        }
        rows.append(s3)

        let (s4, _) = try measure("YYJSONDecoder(.lossless) (Codable)", bytes: payload.count) {
            let decoded = try yyDecoderLossless.decode([BenchMessage].self, from: payload)
            precondition(decoded.count == expectedCount)
            return decoded.count
        }
        rows.append(s4)

        let (s5, _) = try measure("Foundation.JSONDecoder (Codable)", bytes: payload.count) {
            let decoded = try foundationDecoder.decode([BenchMessage].self, from: payload)
            precondition(decoded.count == expectedCount)
            return decoded.count
        }
        rows.append(s5)

        printTable(
            title: "Suite 3: Strongly-Typed Transcript (1,500 BenchMessages)",
            bytes: payload.count,
            rows: rows,
            baselineName: "Foundation.JSONDecoder (Codable)"
        )

        // ---------------------------------------------------------------------
        // Suite 5: Encoding [BenchMessage] -> JSON Data
        // ---------------------------------------------------------------------
        var encRows: [BenchStats] = []
        let foundationEncoder = JSONEncoder()
        let popEncoder = PopJSONEncoder()
        let yyEncoder = YYJSONEncoder()
        let valueEncoder = JSONValueEncoder()

        // Verify round-trip of PopJSONEncoder and YYJSONEncoder
        let popEncodedSample = try popEncoder.encode(refMessages)
        verifyEqual(try foundationDecoder.decode([BenchMessage].self, from: popEncodedSample), refMessages, "PopJSONEncoder mismatch!")
        let yyEncodedSample = try yyEncoder.encode(refMessages)
        verifyEqual(try foundationDecoder.decode([BenchMessage].self, from: yyEncodedSample), refMessages, "YYJSONEncoder mismatch!")

        let (e0, _) = try measure("PopJSONEncoder -> Data", bytes: payload.count) {
            let data = try popEncoder.encode(refMessages)
            return data.count
        }
        encRows.append(e0)

        let (e1, _) = try measure("YYJSONEncoder -> Data", bytes: payload.count) {
            let data = try yyEncoder.encode(refMessages)
            return data.count
        }
        encRows.append(e1)

        let (e2, _) = try measure("Foundation.JSONEncoder -> Data", bytes: payload.count) {
            let data = try foundationEncoder.encode(refMessages)
            return data.count
        }
        encRows.append(e2)

        let (e3, _) = try measure("PopJSON.JSONValueEncoder -> JSONValue", bytes: payload.count) {
            let val = try valueEncoder.encode(refMessages)
            if case .array(let arr) = val { return arr.count }
            return 0
        }
        encRows.append(e3)

        printTable(
            title: "Suite 5: Encoding 1,500 BenchMessages",
            bytes: payload.count,
            rows: encRows,
            baselineName: "Foundation.JSONEncoder -> Data"
        )
    }

    // -------------------------------------------------------------------------
    // Suite 4: Float-Heavy GeoJSON Coordinates (100,000 doubles)
    // -------------------------------------------------------------------------
    do {
        let pairCount = 50_000
        let payload = makeFloatHeavyPayload(pairCount: pairCount)
        let refCoords = try foundationDecoder.decode([[Double]].self, from: payload)
        verifyEqual(try popDecoder.decode([[Double]].self, from: payload), refCoords)
        verifyEqual(try yyDecoderFast.decode([[Double]].self, from: payload), refCoords)
        verifyEqual(try yyDecoderLossless.decode([[Double]].self, from: payload), refCoords)

        var rows: [BenchStats] = []

        let (s1, _) = try measure("PopJSON.DirectJSONParser -> [(Double,Double)]", bytes: payload.count) {
            try payload.withUnsafeBytes { bytes in
                var scratch = DirectJSONScratch()
                return try DirectJSONParser.withRootParser(from: bytes, scratch: &scratch) { parser in
                    var coords: [(Double, Double)] = []
                    coords.reserveCapacity(pairCount)
                    try parser.forEachArrayElement(depth: 0) { p in
                        var x = 0.0, y = 0.0
                        var idx = 0
                        try p.forEachArrayElement(depth: 1) { ep in
                            let v = try ep.readDouble()
                            if idx == 0 { x = v } else { y = v }
                            idx &+= 1
                        }
                        coords.append((x, y))
                    }
                    precondition(coords.count == pairCount)
                    return coords.count
                }
            }
        }
        rows.append(s1)

        let (s2, _) = try measure("PopJSON.JSONValue.decodeArray", bytes: payload.count) {
            let arr = try JSONValue.decodeArray(from: payload)
            precondition(arr.count == pairCount)
            return arr.count
        }
        rows.append(s2)

        let (s2b, _) = try measure("PopJSONDecoder -> [[Double]]", bytes: payload.count) {
            let coords = try popDecoder.decode([[Double]].self, from: payload)
            precondition(coords.count == pairCount)
            return coords.count
        }
        rows.append(s2b)

        let (s3, _) = try measure("YYJSON.Document (C DOM parse only)", bytes: payload.count) {
            let doc = try YYJSONDocument(data: payload)
            let c = doc.rootArray?.count ?? 0
            precondition(c == pairCount)
            return c
        }
        rows.append(s3)

        let (s4, _) = try measure("YYJSON.Document -> [(Double,Double)]", bytes: payload.count) {
            let doc = try YYJSONDocument(data: payload)
            var coords: [(Double, Double)] = []
            coords.reserveCapacity(pairCount)
            if let root = doc.rootArray {
                for pair in root {
                    if let pairArr = pair.array {
                        var x = 0.0, y = 0.0
                        var idx = 0
                        for elem in pairArr {
                            let v = elem.number ?? 0.0
                            if idx == 0 { x = v } else { y = v }
                            idx &+= 1
                        }
                        coords.append((x, y))
                    }
                }
            }
            precondition(coords.count == pairCount)
            return coords.count
        }
        rows.append(s4)

        let (s5, _) = try measure("YYJSONDecoder(.fast) -> [[Double]]", bytes: payload.count) {
            let coords = try yyDecoderFast.decode([[Double]].self, from: payload)
            precondition(coords.count == pairCount)
            return coords.count
        }
        rows.append(s5)

        let (s6, _) = try measure("YYJSONDecoder(.lossless) -> [[Double]]", bytes: payload.count) {
            let coords = try yyDecoderLossless.decode([[Double]].self, from: payload)
            precondition(coords.count == pairCount)
            return coords.count
        }
        rows.append(s6)

        let (s7, _) = try measure("Foundation.JSONDecoder -> [[Double]]", bytes: payload.count) {
            let coords = try foundationDecoder.decode([[Double]].self, from: payload)
            precondition(coords.count == pairCount)
            return coords.count
        }
        rows.append(s7)

        printTable(
            title: "Suite 4: Float-Heavy Coordinates (50,000 [lon,lat] pairs)",
            bytes: payload.count,
            rows: rows,
            baselineName: "Foundation.JSONDecoder -> [[Double]]"
        )

        // ---------------------------------------------------------------------
        // Suite 6: Encoding Float-Heavy Coordinates (50,000 [lon, lat] pairs)
        // ---------------------------------------------------------------------
        let coordsMatrix = refCoords
        let popEncoder = PopJSONEncoder()
        let yyEncoder = YYJSONEncoder()
        let foundationEncoder = JSONEncoder()
        verifyEqual(try foundationDecoder.decode([[Double]].self, from: try popEncoder.encode(coordsMatrix)), coordsMatrix)
        verifyEqual(try foundationDecoder.decode([[Double]].self, from: try yyEncoder.encode(coordsMatrix)), coordsMatrix)
        var fEncRows: [BenchStats] = []

        let (fe1, _) = try measure("PopJSONEncoder -> Data", bytes: payload.count) {
            let d = try popEncoder.encode(coordsMatrix)
            return d.count
        }
        fEncRows.append(fe1)

        let (fe2, _) = try measure("YYJSONEncoder -> Data", bytes: payload.count) {
            let d = try yyEncoder.encode(coordsMatrix)
            return d.count
        }
        fEncRows.append(fe2)

        let (fe3, _) = try measure("Foundation.JSONEncoder -> Data", bytes: payload.count) {
            let d = try foundationEncoder.encode(coordsMatrix)
            return d.count
        }
        fEncRows.append(fe3)

        printTable(
            title: "Suite 6: Encoding Float-Heavy Coordinates (50,000 pairs)",
            bytes: payload.count,
            rows: fEncRows,
            baselineName: "Foundation.JSONEncoder -> Data"
        )
    }
}

try main()
