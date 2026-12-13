# PopJSON

A **pure-Swift, zero-dependency**, high-performance UTF-8 JSON parser, writer, and `Codable` library built for Apple platforms and Linux.

PopJSON is designed from the ground up for Swift value types and Swift's ABI. Without any C dependencies or bridging overhead, it outperforms both `Foundation` and C-backed `swift-yyjson` across standard `Codable` decoding/encoding, schemaless JSON trees, JSONL transcripts, and float-heavy workloads whenever Swift values are materialized or serialized.

## Why PopJSON?

- **Pure Swift, zero external dependencies**: No C libraries, no unsafe C-interop build/audit surface, zero transitive dependencies in consumers' `Package.resolved`.
- **Portable**: Supports macOS 15+, iOS 18+, tvOS 18+, watchOS 11+ (including `arm64_32`), visionOS 2+, and Linux (`swift-tools-version: 6.4`).
- **Three progressive API tiers** — pay only for the abstraction you need:
  1. **Standard `Codable`**: `PopJSONDecoder` & `PopJSONEncoder` for drop-in use with existing `Codable` models (**527–670 MB/s**).
  2. **Schemaless AST & JSONL**: `JSONValue`, `DirectJSONTree`, `DirectJSONLines`, plus in-memory `JSONValueEncoder` / `JSONValueDecoder` (**438–717 MB/s**).
  3. **Single-Pass Cursor & Streaming Writer**: `DirectJSONParser` & `DirectJSONWriter` for hot paths that bypass `Codable` containers entirely (**up to 1.46 GB/s**).
- **Strict RFC 8259 & UTF-8 compliance**: Full UTF-8 sequence validation, surrogate-pair handling, unescaped control-character rejection, configurable nesting depth limit, and bit-exact IEEE-754 float round-tripping.

---

## Benchmarks

Measured against [`mattt/swift-yyjson`](https://github.com/mattt/swift-yyjson) (`0.6.1`) and Apple `Foundation` using the standalone benchmark package in [`Benchmarks/`](Benchmarks/).

- **Environment**: Apple Silicon (`arm64` macOS), Swift `6.4.4`, Release build (`swift run -c release PopJSONBenchmark`)
- **Methodology**: 2 warmup runs + 9 timed iterations (`ContinuousClock`), reporting median latency and throughput (`MiB/s`), with full output equality assertions across decoders/encoders.

### Suite 1 — Complex JSON Array (3,500 rows, 4.66 MiB) → Generic Tree

| Method | Median (ms) | Min (ms) | P90 (ms) | Throughput (MB/s) | vs `decodeArray` |
|---|---:|---:|---:|---:|---:|
| `YYJSONDocument` *(C DOM parse only, no Swift values)* | 1.36 | 1.33 | 1.40 | 3,426.6 | 7.85x |
| **`PopJSONDecoder -> [JSONValue]`** | **10.64** | **10.53** | **10.64** | **437.9** | **1.00x** |
| **`PopJSON.JSONValue.decodeArray`** | **10.67** | **10.49** | **11.13** | **436.4** | **1.00x** |
| `YYJSONDocument -> [JSONValue]` *(materialized)* | 12.86 | 12.79 | 12.94 | 362.1 | 0.83x |
| `Foundation.JSONSerialization -> [Any]` | 15.07 | 14.92 | 15.14 | 308.9 | 0.71x |
| `YYJSONSerialization -> [Any]` | 81.67 | 81.33 | 82.26 | 57.0 | 0.13x |
| `YYJSONDecoder(.fast) -> [JSONValue]` | 116.73 | 115.84 | 117.77 | 39.9 | 0.09x |
| `YYJSONDecoder(.lossless) -> [JSONValue]` | 118.26 | 117.22 | 118.98 | 39.4 | 0.09x |
| `Foundation.JSONDecoder -> [JSONValue]` | 137.96 | 137.28 | 138.13 | 33.8 | 0.08x |

### Suite 2 — JSONL Transcript (2,501 lines, 3.00 MiB) → `[JSONValue]`

| Method | Median (ms) | Min (ms) | P90 (ms) | Throughput (MB/s) | vs `decodeLines` |
|---|---:|---:|---:|---:|---:|
| `YYJSONDocument` per-line *(C DOM parse only)* | 1.20 | 1.15 | 1.24 | 2,499.5 | 3.59x |
| **`PopJSON.JSONValue.decodeLines`** | **4.31** | **4.24** | **4.42** | **696.5** | **1.00x** |
| **`PopJSONDecoder` per-line -> `[JSONValue]`** | **5.07** | **5.00** | **5.12** | **591.9** | **0.85x** |
| `YYJSONDocument` per-line -> `[JSONValue]` | 6.02 | 5.95 | 6.07 | 498.2 | 0.72x |
| `YYJSONDecoder(.fast)` per-line -> `[JSONValue]` | 43.88 | 43.39 | 43.97 | 68.4 | 0.10x |
| `Foundation.JSONDecoder` per-line | 56.33 | 55.96 | 56.59 | 53.3 | 0.08x |

### Suite 3 — Strongly-Typed Transcript (1,500 `BenchMessage`s, 2.79 MiB)

Standard `Codable` models with nested arrays, optionals, usage metrics, multi-line escaped strings, and arbitrary `JSONValue` payloads.

| Method | Median (ms) | Min (ms) | P90 (ms) | Throughput (MB/s) | Speedup |
|---|---:|---:|---:|---:|---:|
| **`PopJSON.DirectJSONParser` (cursor)** | **2.09** | **2.05** | **2.15** | **1,331.0** | **1.35x vs YYJSON DOM** |
| `YYJSONDocument` (manual C DOM read) | 2.82 | 2.78 | 2.90 | 988.4 | — |
| **`PopJSONDecoder` (`Codable`)** | **5.28** | **5.17** | **5.35** | **527.5** | **3.23x vs `YYJSONDecoder`, 5.27x vs `Foundation`** |
| `YYJSONDecoder(.fast)` (`Codable`) | 17.08 | 17.02 | 17.16 | 163.1 | — |
| `YYJSONDecoder(.lossless)` (`Codable`) | 17.37 | 17.26 | 17.40 | 160.4 | — |
| `Foundation.JSONDecoder` (`Codable`) | 27.84 | 27.69 | 28.01 | 100.1 | — |

### Suite 4 — Float-Heavy Coordinates (50,000 `[lon, lat]` pairs = 100,000 `Double`s, 1.64 MiB)

| Method | Median (ms) | Min (ms) | P90 (ms) | Throughput (MB/s) | Speedup |
|---|---:|---:|---:|---:|---:|
| `YYJSONDocument` *(C DOM parse only)* | 1.03 | 0.98 | 1.06 | 1,597.6 | — |
| **`PopJSON.DirectJSONParser -> [(Double, Double)]`** | **2.16** | **2.13** | **2.20** | **757.0** | **1.14x vs YYJSON DOM** |
| `YYJSONDocument -> [(Double, Double)]` | 2.47 | 2.45 | 2.51 | 663.3 | — |
| **`PopJSON.JSONValue.decodeArray`** | **4.74** | **4.67** | **4.83** | **345.6** | — |
| **`PopJSONDecoder -> [[Double]]`** | **5.96** | **5.88** | **5.98** | **274.9** | **5.41x vs `Foundation`, 7.41x vs `YYJSONDecoder`** |
| `Foundation.JSONDecoder -> [[Double]]` | 32.26 | 31.03 | 32.55 | 50.8 | — |
| `YYJSONDecoder(.fast) -> [[Double]]` | 44.19 | 43.62 | 44.63 | 37.1 | — |

### Suite 5 — Encoding 1,500 `BenchMessage`s (2.79 MiB)

| Method | Median (ms) | Min (ms) | P90 (ms) | Throughput (MB/s) | vs `Foundation` |
|---|---:|---:|---:|---:|---:|
| **`PopJSONEncoder -> Data`** | **4.16** | **4.09** | **4.24** | **670.1** | **3.64x** *(2.11x vs `YYJSONEncoder`)* |
| `YYJSONEncoder -> Data` | 8.77 | 8.69 | 8.86 | 317.6 | 1.72x |
| `Foundation.JSONEncoder -> Data` | 15.13 | 15.05 | 15.17 | 184.2 | 1.00x |
| `PopJSON.JSONValueEncoder -> JSONValue` *(in-memory AST)* | 6.90 | 6.79 | 6.99 | 403.7 | 2.19x |

### Suite 6 — Encoding Float-Heavy Coordinates (50,000 `[lon, lat]` pairs, 1.64 MiB)

| Method | Median (ms) | Min (ms) | P90 (ms) | Throughput (MB/s) | vs `Foundation` |
|---|---:|---:|---:|---:|---:|
| **`PopJSONEncoder -> Data` (pure-Swift Ryu)** | **3.58** | **3.53** | **3.62** | **457.7** | **3.64x** *(11.85x vs `YYJSONEncoder`)* |
| `Foundation.JSONEncoder -> Data` | 13.02 | 12.87 | 13.18 | 125.8 | 1.00x |
| `YYJSONEncoder -> Data` | 42.41 | 42.15 | 43.07 | 38.6 | 0.31x |

> **Fair comparison note**: When your workload is *sparse read-only querying* (e.g. parsing a 10 MB document to extract 2 fields without converting the rest into Swift objects), C `yyjson`'s arena-allocated DOM (`YYJSONDocument`, 2.5–3.4 GB/s parse-only) has a clear advantage because it avoids allocating Swift `String`s and collections for untouched subtrees. Once Swift objects or `Codable` models are materialized or serialized, PopJSON avoids the intermediate C DOM and Swift↔C bridging layer, winning across every suite above.

---

## Architecture & Design Principles

PopJSON's performance comes from combining modern byte-level and numerical algorithms with Swift ABI–aware engineering across four layers:

### 1. Single-Pass Architecture (No Intermediate DOM)
- **Tree decoding (`DirectJSONParser` + `DirectJSONTree`)**: `@inlinable` generic entrypoints specialize directly into each target enum (`JSONValue` or custom domain ASTs) without allocating intermediate `Any`/DOM objects or throwing trial-and-error `DecodingError`s.
- **Cursor decoding (`DirectJSONParser`)**: Scans UTF-8 bytes in a single pass with `DirectJSONKeySlice` (zero key `String` allocations), dispatching by key byte length and inline byte comparison.
- **Streaming encoding (`DirectJSONWriter` + `PopJSONEncoder`)**: Uses a lightweight LIFO scope stack to stream `Codable` fields straight into one contiguous raw byte buffer and hands ownership to `Data(bytesNoCopy:count:deallocator:.free)` with zero final copy — avoiding the two-pass mutable DOM construction used by tree-based encoders.

### 2. Byte-Level Scanning & Cache-Friendly Layout
- **SWAR 8-byte scanning**: Both parser and writer inspect 8 bytes at a time via `UInt64` bitmasks to detect `< 0x20`, `"`, `\`, or non-ASCII bytes, flushing entire plain spans in a single `memcpy`.
- **Chunked escape decoding**: Escaped strings locate backslashes via `memchr` and bulk-copy unescaped segments via `memcpy` into a reusable raw scratch buffer instead of appending byte by byte.
- **Zero-copy JSONL slicing (`DirectJSONLines`)**: Uses `memchr('\n')` over contiguous input bytes to yield non-owning `UnsafeRawBufferPointer` line slices while reusing a single scratch buffer across all lines.
- **Compact 12-byte Flat Tape (`PopJSONDecoder`)**: Scans the document once into a contiguous raw `TapeEntry` buffer (`12` bytes/token, zero padding). Every `.array` and `.object` header stores its `endIndex`, making subtree skipping `O(1)`.

### 3. Swift `Codable` & ABI-Aware Optimizations
- **Per-object 16-bit Key Bloom Filter**: Uses the 2 auxiliary bytes of `.object` tape headers to store a 16-bit bloom mask of all keys present in that object (`0xFFFF` fallback whenever any key contains escapes, guaranteeing zero false negatives). Missing optional fields queried via `decodeIfPresent` return `nil` in two instructions without scanning the object.
- **Sequential Hint + Inline Key Comparison**: `.string` tape entries cache their first and last bytes; keys up to 16 bytes are compared with 1–2 unaligned `UInt32`/`UInt64` loads instead of crossing into libc `memcmp`. Each lookup advances a per-depth `hints[depth]` cursor so struct-ordered JSON keys match in `O(1)`.
- **Zero Hot-Path ARC, Exclusivity Checks, or Dynamic Casts**:
  - Tape storage and hint tables are backed by fixed `let UnsafeMutablePointer` buffers, avoiding per-subscript `swift_beginAccess`/`swift_endAccess` checks and bounds checks.
  - Ephemeral `Codable` containers hold `unowned(unsafe)` references to the synchronous-lifetime `JSONTape`, eliminating atomic retain/release traffic.
  - Value unboxing branches on `TapeTag` first and uses exact metatype equality (`T.self == ...`) rather than `as` dynamic casts (`swift_dynamicCast`).

### 4. Modern IEEE-754 Number Algorithms (Pure Swift)
- **Parsing — Eisel-Lemire (`EiselLemire.swift`)**: Uses native 64×64→128-bit widening multiplication (`UInt64.multipliedFullWidth(by:)`) with a split 128-bit power-of-5 table covering exponents `-342...308`. The 99.6% fast path touches only the 5.2 KiB `pow5Hi` table (L1-cache resident) and produces bit-exact IEEE-754 round-to-nearest-even `Double`s with zero heap allocations, delegating only rare subnormal/overflow/midpoint boundaries to an exact fallback.
- **Formatting — Ryu `d2s` (`RyuDouble.swift`) + Two-Digit Integer Table**: Integers format directly into a stack buffer via a 200-byte `"00"..."99"` table. Finite `Double`s format directly into the writer's raw byte buffer using a pure-Swift implementation of Ulf Adams's Ryu algorithm, producing shortest exact round-trip ASCII representations with zero `String` heap allocations.

---

## Why Optimize JSON Instead of Using Protobuf?

PopJSON is not a replacement for binary RPC formats when you control both endpoints (use binary protocols when you own both sides of a high-throughput wire). PopJSON exists for the vast surface area where **the wire or storage format must remain standard RFC 8259 JSON**:

- External HTTP/SSE/JSON-RPC APIs (LLM providers, MCP servers, REST webhooks) where you do not control the protocol.
- Human-readable, append-only local JSONL logs and transcripts that stay inspectable with `jq`/`rg` and resilient to partial-line corruption.
- Schemaless or rapidly evolving payloads (`JSONValue`) and zero-codegen Swift `Codable` models without `.proto` schemas or `protoc` toolchains.

---

## Usage

### Installation

Add `PopJSON` to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/tutu-studio/PopJSON.git", exact: "0.1.1"),
]
```

Then depend on `"PopJSON"` in your target.

### 1. Standard `Codable`

```swift
import PopJSON

struct Event: Codable, Equatable {
    let id: Int
    let kind: String
    let tags: [String]
}

let data = try PopJSONEncoder().encode(Event(id: 1, kind: "ok", tags: ["swift", "json"]))
let decoded = try PopJSONDecoder().decode(Event.self, from: data)
```

### 2. Schemaless `JSONValue` & JSONL

```swift
import PopJSON

// Single document or top-level array/object
let value = try JSONValue.decode(from: jsonData)
let rows = try JSONValue.decodeArray(from: jsonArrayData)

// Zero-copy JSONL parsing (skips empty/malformed lines)
let lines = JSONValue.decodeLines(from: jsonlData)

// Direct serialization to UTF-8 bytes
let bytes = try value.encodeDirect(sortedKeys: true)

// Custom AST target via DirectJSONTree
// Conform any enum to `DirectJSONTree` to get `decodeDirect(from:)` and `decodeDirectLines(from:)`.
```

### 3. Single-Pass Cursor API (Maximum Throughput)

```swift
import PopJSON

let coords: [(Double, Double)] = try data.withUnsafeBytes { raw in
    var scratch = DirectJSONScratch()
    return try DirectJSONParser.withRootParser(from: raw, scratch: &scratch) { parser in
        var result: [(Double, Double)] = []
        try parser.forEachArrayElement(depth: 0) { p in
            var x = 0.0, y = 0.0, idx = 0
            try p.forEachArrayElement(depth: 1) { ep in
                let v = try ep.readDouble()
                if idx == 0 { x = v } else { y = v }
                idx &+= 1
            }
            result.append((x, y))
        }
        return result
    }
}
```

### 4. In-Memory `Codable` ↔ `JSONValue`

```swift
import PopJSON

let ast = try JSONValueEncoder().encode(myCodableValue)
let roundTripped = try JSONValueDecoder().decode(MyType.self, from: ast)
```

---

## Current Scope & Foundation Parity Notes

PopJSON currently focuses on strict RFC 8259 JSON and high-throughput default `Codable` paths. Compared to `Foundation.JSONDecoder` / `JSONEncoder`, the following options are not yet implemented:

- `keyDecodingStrategy` / `keyEncodingStrategy` (`.convertFromSnakeCase` / `.convertToSnakeCase` / `.custom`)
- `outputFormatting` options `.prettyPrinted` and `.sortedKeys` on `PopJSONEncoder` (`.sortedKeys` is available on `JSONValue.encodeDirect(sortedKeys: true)`)
- `nonConformingFloatDecodingStrategy` / `nonConformingFloatEncodingStrategy`
- `.formatted(DateFormatter)` and `.custom` strategies for `Date` / `Data`, and `userInfo` propagation
- Full nested `codingPath` reconstruction on thrown errors and JSON5 extensions
- Non-LIFO interleaved multi-container writes in custom `Encodable.encode(to:)` implementations
- `JSONSerialization`-style Objective-C `Any`/`NSNumber` bridging

---

## Running Tests & Benchmarks

```sh
# Unit tests (RFC 8259 validation, Codable parity, 10,000-float Eisel-Lemire & Ryu round-trips)
swift test

# Release benchmark suite vs mattt/swift-yyjson and Foundation
cd Benchmarks && swift run -c release PopJSONBenchmark
```
