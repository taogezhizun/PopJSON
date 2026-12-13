# PopJSON

[![CI](https://github.com/tutu-studio/PopJSON/actions/workflows/ci.yml/badge.svg)](https://github.com/tualatrix/PopJSON/actions/workflows/ci.yml)
[![Swift 6.3+](https://img.shields.io/badge/Swift-6.3%2B-0071E3.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%2015%20%7C%20iOS%2018%20%7C%20watchOS%2011%20%7C%20tvOS%2018%20%7C%20visionOS%202%20%7C%20Linux-6E6E73.svg)](#why-popjson)
[![License: MIT](https://img.shields.io/badge/License-MIT-6E6E73.svg)](LICENSE)

A **pure-Swift, zero-dependency**, high-performance UTF-8 JSON parser, writer, and `Codable` library built for Apple platforms and Linux.

> **Powered by PopJSON in Production**: PopJSON is the core JSON engine behind **[PopAgent](https://popagent.ai)** — a native Swift AI agent for macOS, iOS, watchOS, and Linux — driving real-time LLM streaming responses, multi-megabyte JSONL session journals, MCP JSON-RPC frames, and high-throughput transcript replay across Apple Silicon and Linux.

PopJSON is designed from the ground up for Swift value types and Swift's ABI. Without any C dependencies or bridging overhead, it outperforms both `Foundation` and C-backed `swift-yyjson` across standard `Codable` decoding/encoding, schemaless JSON trees, JSONL transcripts, and float-heavy workloads whenever Swift values are materialized or serialized.

## Why PopJSON?

- **Pure Swift, zero external dependencies**: No C libraries, no unsafe C-interop build/audit surface, zero transitive dependencies in consumers' `Package.resolved`.
- **Portable**: Supports macOS 15+, iOS 18+, tvOS 18+, watchOS 11+ (including `arm64_32`), visionOS 2+, and Linux (`swift-tools-version: 6.3`).
- **Three progressive API tiers** — pay only for the abstraction you need:
  1. **Standard `Codable`**: `PopJSONDecoder` & `PopJSONEncoder` for drop-in use with existing `Codable` models (**527–670 MB/s**).
  2. **Schemaless AST & JSONL**: `JSONValue`, `DirectJSONTree`, `DirectJSONLines`, plus in-memory `JSONValueEncoder` / `JSONValueDecoder` (**438–717 MB/s**).
  3. **Single-Pass Cursor & Streaming Writer**: `DirectJSONParser` & `DirectJSONWriter` for hot paths that bypass `Codable` containers entirely (**up to 1.46 GB/s**).
- **Strict RFC 8259 & UTF-8 compliance**: Full UTF-8 sequence validation, surrogate-pair handling, unescaped control-character rejection, configurable nesting depth limit, and bit-exact IEEE-754 float round-tripping.

---

## Benchmarks

Measured against [`mattt/swift-yyjson`](https://github.com/mattt/swift-yyjson) (`0.6.1`) and Apple `Foundation` using the standalone benchmark package in [`Benchmarks/`](Benchmarks/).

- **Environment**: Apple Silicon (`arm64` macOS), Swift `6.4.4`, Release build (`cd Benchmarks && make benchmark`)
- **Methodology**: Warmup + multi-iteration `ContinuousClock` timing, reporting median / min / p90 latency, throughput (`MB/s`), and **speedup normalized to `Foundation = 1.00x`** across every suite, with equality assertions verifying every decoder and encoder output.

---

### Part 1 — Official Public Fixtures (`nativejson-benchmark` + `tokenizer.json`)

Uses the exact same four public fixtures as [`swift-yyjson-benchmark`](https://github.com/mattt/swift-yyjson-benchmark): `twitter.json` (0.60 MiB), `citm_catalog.json` (1.65 MiB), `canada.json` (2.15 MiB), and HuggingFace Qwen3 `tokenizer.json` (10.89 MiB).

![Official Public Fixtures Benchmarks](docs/benchmarks-public.svg)

#### `canada.json` (2.15 MiB — GeoJSON Float Coordinates)

| Benchmark | Method | Median (ms) | Throughput (MB/s) | vs Foundation |
|---|---|---:|---:|---:|
| **Codable Decode** (`CanadaGeoJSON`) | **`PopJSONDecoder`** | **6.83** | **314.4** | **5.29x** |
| | `Foundation.JSONDecoder` *(baseline)* | 36.12 | 59.4 | 1.00x |
| | `YYJSONDecoder(.fast)` | 57.02 | 37.6 | 0.63x |
| | `YYJSONDecoder(.lossless)` | 61.57 | 34.9 | 0.59x |
| **Codable Encode** (`CanadaGeoJSON`, 1.99 MiB) | **`PopJSONEncoder` (Ryu)** | **4.04** | **493.4** | **4.04x** |
| | `Foundation.JSONEncoder` *(baseline)* | 16.32 | 122.2 | 1.00x |
| | `YYJSONEncoder` | 53.54 | 37.2 | 0.30x |
| **Parse / Materialize** | `YYJSONDocument` *(C DOM parse only)* | 1.29 | 1,666.1 | 11.82x |
| | **`PopJSON.DirectJSONParser` (coords cursor)** | **2.53** | **849.4** | **6.03x** |
| | **`PopJSON.JSONValue.decode`** | **5.60** | **383.5** | **2.72x** |
| | `YYJSONDocument -> JSONValue` *(materialized)* | 6.24 | 343.9 | 2.44x |
| | `Foundation.JSONSerialization` *(baseline)* | 15.23 | 140.9 | 1.00x |

#### `citm_catalog.json` (1.65 MiB — Event Catalog)

| Benchmark | Method | Median (ms) | Throughput (MB/s) | vs Foundation |
|---|---|---:|---:|---:|
| **Codable Decode** (`CitmCatalog`) | **`PopJSONDecoder`** | **5.27** | **312.8** | **2.05x** |
| | `YYJSONDecoder(.fast)` | 8.67 | 190.0 | 1.24x |
| | `Foundation.JSONDecoder` *(baseline)* | 10.78 | 152.8 | 1.00x |
| **Codable Encode** (`CitmCatalog`, 0.46 MiB) | **`PopJSONEncoder`** | **4.82** | **95.0** | **2.40x** |
| | `YYJSONEncoder` | 8.22 | 55.7 | 1.41x |
| | `Foundation.JSONEncoder` *(baseline)* | 11.56 | 39.6 | 1.00x |
| **Parse / Materialize** | `YYJSONDocument` *(C DOM parse only)* | 0.42 | 3,883.4 | 10.90x |
| | **`PopJSON.JSONValue.decode`** | **3.37** | **489.4** | **1.37x** |
| | `YYJSONDocument -> JSONValue` *(materialized)* | 3.84 | 428.8 | 1.20x |
| | `Foundation.JSONSerialization` *(baseline)* | 4.62 | 356.4 | 1.00x |
| | `YYJSONSerialization` | 26.61 | 61.9 | 0.17x |
| **Parse + Sparse Access** *(performances/prices)* | `YYJSONDocument` (parse + access) | 0.45 | 3,668.6 | 13.07x |
| | **`PopJSON.DirectJSONParser` (cursor)** | **0.81** | **2,039.4** | **7.26x** |
| | `Foundation.JSONSerialization` *(baseline)* | 5.87 | 280.7 | 1.00x |

#### `twitter.json` (0.60 MiB — Nested API Response + CJK Text)

| Benchmark | Method | Median (ms) | Throughput (MB/s) | vs Foundation |
|---|---|---:|---:|---:|
| **Codable Decode** (`TwitterFeed`) | `YYJSONDecoder(.fast)` | 0.54 | 1,105.6 | 3.44x |
| | **`PopJSONDecoder`** | **0.67** | **900.1** | **2.80x** |
| | `Foundation.JSONDecoder` *(baseline)* | 1.87 | 321.6 | 1.00x |
| **Codable Encode** (`TwitterFeed`, 0.12 MiB) | `YYJSONEncoder` | 0.31 | 384.9 | 2.83x |
| | **`PopJSONEncoder`** | **0.34** | **357.5** | **2.63x** |
| | `Foundation.JSONEncoder` *(baseline)* | 0.88 | 135.8 | 1.00x |
| **Parse / Materialize** | `YYJSONDocument` *(C DOM parse only)* | 0.22 | 2,706.8 | 11.71x |
| | `YYJSONDocument -> JSONValue` *(materialized)* | 2.04 | 295.5 | 1.28x |
| | **`PopJSON.JSONValue.decode`** | **2.19** | **274.8** | **1.19x** |
| | `Foundation.JSONSerialization` *(baseline)* | 2.60 | 231.2 | 1.00x |
| | `YYJSONSerialization` | 12.52 | 48.1 | 0.21x |
| **Parse + Sparse Access** *(4 fields/status)* | `YYJSONDocument` (parse + access) | 0.21 | 2,906.0 | 19.79x |
| | **`PopJSON.DirectJSONParser` (cursor)** | **0.42** | **1,450.1** | **9.87x** |
| | `Foundation.JSONSerialization` *(baseline)* | 4.10 | 146.9 | 1.00x |

#### `tokenizer.json` (10.89 MiB — HuggingFace Qwen3 BPE, 151k Vocab)

| Benchmark | Method | Median (ms) | Throughput (MB/s) | vs Foundation |
|---|---|---:|---:|---:|
| **Parse / Materialize** | `YYJSONDocument` *(C DOM parse only)* | 7.36 | 1,479.4 | 9.66x |
| | **`PopJSON.JSONValue.decode`** | **47.81** | **227.9** | **1.49x** |
| | `YYJSONDocument -> JSONValue` *(materialized)* | 54.00 | 201.7 | 1.32x |
| | `Foundation.JSONSerialization` *(baseline)* | 71.11 | 153.2 | 1.00x |

---

### Part 2 — JSONL & Agent / Streaming Workloads

![JSONL & Agent Workloads Benchmarks](docs/benchmarks-streaming.svg)

#### Complex JSON Array (3,500 rows, 4.66 MiB) → Generic Tree

| Method | Median (ms) | Min (ms) | P90 (ms) | Throughput (MB/s) | vs Foundation |
|---|---:|---:|---:|---:|---:|
| `YYJSONDocument` *(C DOM parse only)* | 1.38 | 1.33 | 1.40 | 3,386.4 | 99.41x |
| **`PopJSONDecoder -> [JSONValue]`** | **10.60** | **10.50** | **10.63** | **439.2** | **12.89x** |
| **`PopJSON.JSONValue.decodeArray`** | **10.62** | **10.23** | **10.69** | **438.3** | **12.87x** |
| `YYJSONDocument -> [JSONValue]` *(materialized)* | 12.90 | 12.67 | 13.01 | 361.1 | 10.60x |
| `Foundation.JSONSerialization -> [Any]` | 15.39 | 15.22 | 15.46 | 302.7 | 8.89x |
| `YYJSONSerialization -> [Any]` | 83.45 | 82.59 | 83.59 | 55.8 | 1.64x |
| `YYJSONDecoder(.fast) -> [JSONValue]` | 116.02 | 115.51 | 116.65 | 40.1 | 1.18x |
| `Foundation.JSONDecoder -> [JSONValue]` *(baseline)* | 136.71 | 135.44 | 137.88 | 34.1 | 1.00x |

#### JSONL Transcript (2,501 lines, 3.00 MiB) → `[JSONValue]`

| Method | Median (ms) | Min (ms) | P90 (ms) | Throughput (MB/s) | vs Foundation |
|---|---:|---:|---:|---:|---:|
| `YYJSONDocument` per-line *(C DOM parse only)* | 1.23 | 1.21 | 1.28 | 2,442.8 | 46.26x |
| **`PopJSON.JSONValue.decodeLines`** | **4.36** | **4.28** | **4.45** | **688.1** | **13.03x** |
| **`PopJSONDecoder` per-line -> `[JSONValue]`** | **5.08** | **4.98** | **5.10** | **590.7** | **11.19x** |
| `YYJSONDocument` per-line -> `[JSONValue]` | 6.12 | 6.03 | 6.17 | 490.6 | 9.29x |
| `YYJSONDecoder(.fast)` per-line -> `[JSONValue]` | 44.99 | 43.99 | 45.28 | 66.7 | 1.26x |
| `Foundation.JSONDecoder` per-line *(baseline)* | 56.83 | 55.70 | 59.92 | 52.8 | 1.00x |

#### Strongly-Typed Transcript (1,500 `BenchMessage`s, 2.79 MiB — Decode & Encode)

| Benchmark | Method | Median (ms) | Throughput (MB/s) | vs Foundation |
|---|---|---:|---:|---:|
| **Decode** | **`PopJSON.DirectJSONParser` (cursor)** | **2.09** | **1,333.9** | **13.45x** |
| | `YYJSONDocument` (manual C DOM read) | 2.73 | 1,020.0 | 10.29x |
| | **`PopJSONDecoder` (`Codable`)** | **5.25** | **530.4** | **5.35x** |
| | `YYJSONDecoder(.fast)` (`Codable`) | 17.32 | 160.9 | 1.62x |
| | `Foundation.JSONDecoder` *(baseline)* | 28.10 | 99.2 | 1.00x |
| **Encode** | **`PopJSONEncoder -> Data`** | **4.15** | **670.6** | **3.57x** |
| | `PopJSON.JSONValueEncoder -> JSONValue` *(AST)* | 7.02 | 396.6 | 2.11x |
| | `YYJSONEncoder -> Data` | 9.28 | 300.2 | 1.60x |
| | `Foundation.JSONEncoder -> Data` *(baseline)* | 14.84 | 187.7 | 1.00x |

> **Fair comparison note**: When your workload is *sparse read-only querying* (e.g., parsing `twitter.json` or `citm_catalog.json` to inspect 3–4 fields without converting the rest into Swift objects), C `yyjson`'s arena-allocated DOM (`YYJSONDocument`, 2.5–3.9 GB/s parse-only) has a clear advantage (~2× faster than PopJSON's pure-Swift cursor, which still hits 1.45–2.04 GB/s). Once Swift objects, generic trees, or `Codable` models are materialized or serialized — especially on large documents (`canada.json`, `citm_catalog.json`, `tokenizer.json`, JSONL, and transcript workloads) — PopJSON avoids the intermediate C DOM and Swift↔C bridging overhead, winning across almost every materialized workload.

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
    .package(url: "https://github.com/tutu-studio/PopJSON.git", from: "1.0.0"),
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
# (downloads twitter.json, citm_catalog.json, canada.json, tokenizer.json automatically)
cd Benchmarks && make benchmark
```

---

## License

PopJSON is released under the [MIT License](LICENSE). Copyright © 2026 [Tutu Studio](https://popagent.ai).
