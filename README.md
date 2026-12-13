# PopJSON

[![CI](https://github.com/tutu-studio/PopJSON/actions/workflows/ci.yml/badge.svg)](https://github.com/tutu-studio/PopJSON/actions/workflows/ci.yml)
[![Swift 6.3+](https://img.shields.io/badge/Swift-6.3%2B-0071E3.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%2015%20%7C%20iOS%2018%20%7C%20watchOS%2011%20%7C%20tvOS%2018%20%7C%20visionOS%202%20%7C%20Linux-6E6E73.svg)](#why-popjson)
[![License: MIT](https://img.shields.io/badge/License-MIT-6E6E73.svg)](LICENSE)

A **pure-Swift, zero-dependency**, high-performance UTF-8 JSON parser, writer, and `Codable` library built for Apple platforms and Linux.

> **Powered by PopJSON in Production**: PopJSON is the core JSON engine behind **[PopAgent](https://popagent.ai)** — a native Swift AI agent for macOS, iOS, watchOS, and Linux — driving real-time LLM streaming responses, multi-megabyte JSONL session journals, MCP JSON-RPC frames, and high-throughput transcript replay across Apple Silicon and Linux.

PopJSON is designed from the ground up for Swift value types and Swift's ABI. **You do not need `JSONValue` or any PopJSON-specific types to get its speed**: drop `PopJSONDecoder` and `PopJSONEncoder` onto ordinary, unmodified `Codable` structs and standard Swift collections for **2.4×–6.3×** speedups over `Foundation` (and up to **16×** when opting into schemaless `JSONValue` or single-pass cursor APIs).

## Why PopJSON?

- **Pure Swift, zero external dependencies**: No C libraries, no unsafe C-interop build/audit surface, zero transitive dependencies in consumers' `Package.resolved`.
- **Portable**: Supports macOS 15+, iOS 18+, tvOS 18+, watchOS 11+ (including `arm64_32`), visionOS 2+, and Linux (`swift-tools-version: 6.3`).
- **Three progressive API tiers** — pay only for the abstraction you need:
  1. **Drop-in Standard `Codable`**: `PopJSONDecoder` & `PopJSONEncoder` work with any existing `Codable` struct, enum, array, or dictionary — zero model changes required (**2.4×–6.3× vs Foundation**, up to **1.17 GB/s** encode / **1.10 GB/s** decode).
  2. **Schemaless AST & JSONL**: `JSONValue`, `DirectJSONTree`, `DirectJSONLines`, plus in-memory `JSONValueEncoder` / `JSONValueDecoder` (**424–678 MB/s**).
  3. **Single-Pass Cursor & Streaming Writer**: `DirectJSONParser` & `DirectJSONWriter` for hot paths that bypass `Codable` containers entirely (**up to 1.97 GB/s** sparse / **1.44 GB/s** full decode).
- **Strict RFC 8259 & UTF-8 compliance**: Full UTF-8 sequence validation, surrogate-pair handling, unescaped control-character rejection, configurable nesting depth limit, and bit-exact IEEE-754 float round-tripping.

---

## Benchmarks

Measured against [`mattt/swift-yyjson`](https://github.com/mattt/swift-yyjson) (`0.6.1`) and Apple `Foundation` using the standalone benchmark package in [`Benchmarks/`](Benchmarks/).

- **Environment**: Apple Silicon (`arm64` macOS), Swift `6.4.4`, Release build (`cd Benchmarks && make benchmark`)
- **Methodology**: Warmup + multi-iteration `ContinuousClock` timing, reporting median / min / p90 latency, throughput (`MB/s`), and **speedup normalized to `Foundation = 1.00×`** across every suite. Every decoder and encoder in every suite passes a strict pre-loop `==` equality check before timing begins.

---

### Part 1 — Neutral Pure-`Codable` Models (Zero `JSONValue` Required)

To prove PopJSON's real-world speedup does **not** depend on `JSONValue` or specialized `[[Double]]` fast paths, this suite benchmarks completely ordinary `Codable` business models (`NeutralProductRow` with `Int`, `String` including CJK/emoji/escapes, `Bool`, `Double`, and `String?`) and standard Swift `[String: Int]` dictionaries, with both in-order and alphabetically shuffled JSON keys.

![Neutral Pure-Codable Benchmarks](docs/benchmarks-neutral.svg)

| Workload | Method | Median | Throughput | vs Foundation |
|---|---|---:|---:|---:|
| **Single Object Decode** (`131 B`, 5,000 ops/sample) | **`PopJSONDecoder`** | **0.61 μs** | — | **3.62×** |
| | `YYJSONDecoder(.fast)` | 0.68 μs | — | 3.25× |
| | `Foundation.JSONDecoder` *(baseline)* | 2.20 μs | — | 1.00× |
| **Single Object Encode** (`131 B`, 5,000 ops/sample) | **`PopJSONEncoder`** | **0.37 μs** | — | **5.33×** |
| | `YYJSONEncoder` | 0.58 μs | — | 3.43× |
| | `Foundation.JSONEncoder` *(baseline)* | 1.99 μs | — | 1.00× |
| **10,000 Rows Decode — In-Order Keys** (`1.08 MiB`) | **`PopJSONDecoder`** | **5.76 ms** | **188.3 MB/s** | **2.96×** |
| | `YYJSONDecoder(.fast)` | 7.72 ms | 140.5 MB/s | 2.21× |
| | `Foundation.JSONDecoder` *(baseline)* | 17.07 ms | 63.6 MB/s | 1.00× |
| **10,000 Rows Decode — Shuffled Keys** (`1.08 MiB`) | **`PopJSONDecoder`** | **5.75 ms** | **188.5 MB/s** | **2.99×** |
| | `YYJSONDecoder(.fast)` | 7.82 ms | 138.8 MB/s | 2.20× |
| | `Foundation.JSONDecoder` *(baseline)* | 17.21 ms | 63.1 MB/s | 1.00× |
| **10,000 Rows Encode** (`1.08 MiB`) | **`PopJSONEncoder`** | **3.13 ms** | **346.2 MB/s** | **6.03×** |
| | `YYJSONEncoder` | 6.06 ms | 179.0 MB/s | 3.12× |
| | `Foundation.JSONEncoder` *(baseline)* | 18.88 ms | 57.5 MB/s | 1.00× |
| **10,000-Entry `[String: Int]` Decode** (`0.16 MiB`) | **`PopJSONDecoder`** | **2.56 ms** | **64.1 MB/s** | **1.85×** |
| | `Foundation.JSONDecoder` *(baseline)* | 4.74 ms | 34.7 MB/s | 1.00× |
| | `YYJSONDecoder(.fast)` | 131.64 ms | 1.2 MB/s | 0.04× |
| **10,000-Entry `[String: Int]` Encode** (`0.16 MiB`) | **`PopJSONEncoder`** | **0.65 ms** | **251.7 MB/s** | **6.26×** |
| | `Foundation.JSONEncoder` *(baseline)* | 4.09 ms | 40.2 MB/s | 1.00× |
| | `YYJSONEncoder` | 142.89 ms | 1.2 MB/s | 0.03× |

> **Zero key-order penalty & generic enum control**: Shuffling all JSON keys alphabetically produces identical decode speed (`5.75 ms` vs `5.76 ms`). On a **generic third-party recursive enum** (`[NeutralValue]` — identical in shape to `JSONValue`, renamed to completely bypass `PopJSONDecoder`'s `JSONValue` fast path) across the 4.66 MiB 3,500-row payload, `PopJSONDecoder` still runs in **`59.76 ms` (`3.37×` vs `Foundation`'s `201.59 ms`, and `2.65×` faster than `YYJSONDecoder`'s `158.37 ms`)**. Opting into PopJSON's built-in `JSONValue` fast path pushes that same workload from `59.76 ms` down to **`10.98 ms` (`13.74×` vs `Foundation.JSONDecoder`, `1.40×` vs `Foundation.JSONSerialization`)**.

---

### Part 2 — Official Public Fixtures (`nativejson-benchmark` + `tokenizer.json`)

Uses the exact same four public fixtures as [`swift-yyjson-benchmark`](https://github.com/mattt/swift-yyjson-benchmark): `twitter.json` (0.60 MiB), `citm_catalog.json` (1.65 MiB), `canada.json` (2.15 MiB), and HuggingFace Qwen3 `tokenizer.json` (10.89 MiB). All typed models (`TwitterFeed`, `CitmCatalog`, `CanadaGeoJSON`) are pure `Codable` structs with zero `JSONValue` fields.

![Official Public Fixtures Benchmarks](docs/benchmarks-public.svg)

#### `canada.json` (2.15 MiB — GeoJSON Float Coordinates)

| Benchmark | Method | Median (ms) | Throughput (MB/s) | vs Foundation |
|---|---|---:|---:|---:|
| **Codable Decode** (`CanadaGeoJSON`) | **`PopJSONDecoder`** | **6.37** | **336.8** | **5.71×** |
| | `Foundation.JSONDecoder` *(baseline)* | 36.42 | 58.9 | 1.00× |
| | `YYJSONDecoder(.fast)` | 57.16 | 37.6 | 0.64× |
| | `YYJSONDecoder(.lossless)` | 61.89 | 34.7 | 0.59× |
| **Codable Encode** (`CanadaGeoJSON`, 1.99 MiB) | **`PopJSONEncoder` (Ryu)** | **3.02** | **660.8** | **5.53×** |
| | `Foundation.JSONEncoder` *(baseline)* | 16.69 | 119.4 | 1.00× |
| | `YYJSONEncoder` | 54.59 | 36.5 | 0.31× |
| **Parse / Materialize** | `YYJSONDocument` *(C DOM parse only)* | 1.29 | 1,669.0 | 11.33× |
| | **`PopJSON.DirectJSONParser` (coords cursor)** | **2.36** | **908.3** | **6.16×** |
| | **`PopJSON.JSONValue.decode`** | **5.24** | **409.8** | **2.78×** |
| | `YYJSONDocument -> JSONValue` *(materialized)* | 6.06 | 354.3 | 2.40× |
| | `Foundation.JSONSerialization` *(baseline)* | 14.57 | 147.4 | 1.00× |

#### `citm_catalog.json` (1.65 MiB — Event Catalog)

| Benchmark | Method | Median (ms) | Throughput (MB/s) | vs Foundation |
|---|---|---:|---:|---:|
| **Codable Decode** (`CitmCatalog`) | **`PopJSONDecoder`** | **4.64** | **354.9** | **2.35×** |
| | `YYJSONDecoder(.fast)` | 8.65 | 190.4 | 1.26× |
| | `Foundation.JSONDecoder` *(baseline)* | 10.93 | 150.7 | 1.00× |
| **Codable Encode** (`CitmCatalog`, 0.46 MiB) | **`PopJSONEncoder`** | **2.32** | **197.6** | **5.07×** |
| | `YYJSONEncoder` | 8.24 | 55.5 | 1.42× |
| | `Foundation.JSONEncoder` *(baseline)* | 11.74 | 39.0 | 1.00× |
| **Parse / Materialize** | `YYJSONDocument` *(C DOM parse only)* | 0.41 | 3,996.4 | 10.98× |
| | **`PopJSON.JSONValue.decode`** | **3.48** | **473.8** | **1.30×** |
| | `YYJSONDocument -> JSONValue` *(materialized)* | 3.88 | 424.9 | 1.17× |
| | `Foundation.JSONSerialization` *(baseline)* | 4.52 | 364.0 | 1.00× |
| | `YYJSONSerialization` | 26.56 | 62.0 | 0.17× |
| **Parse + Sparse Access** *(performances/prices)* | `YYJSONDocument` (parse + access) | 0.44 | 3,726.7 | 13.33× |
| | **`PopJSON.DirectJSONParser` (cursor)** | **0.84** | **1,969.8** | **7.04×** |
| | `Foundation.JSONSerialization` *(baseline)* | 5.89 | 279.7 | 1.00× |

#### `twitter.json` (0.60 MiB — Nested API Response + CJK Text)

| Benchmark | Method | Median (ms) | Throughput (MB/s) | vs Foundation |
|---|---|---:|---:|---:|
| **Codable Decode** (`TwitterFeed`) | **`PopJSONDecoder`** | **0.55** | **1,100.8** | **3.52×** |
| | `YYJSONDecoder(.fast)` | 0.55 | 1,096.8 | 3.50× |
| | `Foundation.JSONDecoder` *(baseline)* | 1.92 | 313.1 | 1.00× |
| **Codable Encode** (`TwitterFeed`, 0.12 MiB) | **`PopJSONEncoder`** | **0.16** | **772.1** | **5.71×** |
| | `YYJSONEncoder` | 0.31 | 381.5 | 2.82× |
| | `Foundation.JSONEncoder` *(baseline)* | 0.89 | 135.3 | 1.00× |
| **Parse / Materialize** | `YYJSONDocument` *(C DOM parse only)* | 0.16 | 3,722.4 | 16.41× |
| | **`PopJSON.JSONValue.decode`** | **1.91** | **314.8** | **1.39×** |
| | `YYJSONDocument -> JSONValue` *(materialized)* | 2.04 | 294.6 | 1.30× |
| | `Foundation.JSONSerialization` *(baseline)* | 2.65 | 226.9 | 1.00× |
| | `YYJSONSerialization` | 12.79 | 47.1 | 0.21× |
| **Parse + Sparse Access** *(4 fields/status)* | `YYJSONDocument` (parse + access) | 0.21 | 2,875.9 | 20.33× |
| | **`PopJSON.DirectJSONParser` (cursor)** | **0.32** | **1,911.7** | **13.52×** |
| | `Foundation.JSONSerialization` *(baseline)* | 4.26 | 141.4 | 1.00× |

#### `tokenizer.json` (10.89 MiB — HuggingFace Qwen3 BPE, 151k Vocab)

| Benchmark | Method | Median (ms) | Throughput (MB/s) | vs Foundation |
|---|---|---:|---:|---:|
| **Parse / Materialize** | `YYJSONDocument` *(C DOM parse only)* | 7.49 | 1,454.8 | 9.65× |
| | **`PopJSON.JSONValue.decode`** | **46.02** | **236.7** | **1.57×** |
| | `YYJSONDocument -> JSONValue` *(materialized)* | 56.32 | 193.4 | 1.28× |
| | `Foundation.JSONSerialization` *(baseline)* | 72.25 | 150.8 | 1.00× |

---

### Part 3 — JSONL & Agent / Streaming Workloads

![JSONL & Agent Workloads Benchmarks](docs/benchmarks-streaming.svg)

#### Complex JSON Array (3,500 rows, 4.66 MiB) → Generic Tree

| Method | Median (ms) | Min (ms) | P90 (ms) | Throughput (MB/s) | vs Foundation |
|---|---:|---:|---:|---:|---:|
| `YYJSONDocument` *(C DOM parse only)* | 1.37 | 1.32 | 1.39 | 3,399.7 | 110.18× |
| **`PopJSONDecoder -> [JSONValue]`** | **10.98** | **10.90** | **11.11** | **423.9** | **13.74×** |
| **`PopJSON.JSONValue.decodeArray`** | **11.04** | **10.94** | **11.07** | **421.8** | **13.67×** |
| `YYJSONDocument -> [JSONValue]` *(materialized)* | 12.98 | 12.83 | 13.06 | 358.7 | 11.63× |
| `Foundation.JSONSerialization -> [Any]` | 15.34 | 15.15 | 15.40 | 303.5 | 9.84× |
| `YYJSONSerialization -> [Any]` | 83.52 | 82.97 | 84.37 | 55.8 | 1.81× |
| `YYJSONDecoder(.fast) -> [JSONValue]` | 125.63 | 125.17 | 126.08 | 37.1 | 1.20× |
| `Foundation.JSONDecoder -> [JSONValue]` *(baseline)* | 150.93 | 150.42 | 152.00 | 30.9 | 1.00× |

*Control (generic recursive enum `[NeutralValue]`, zero `JSONValue` fast path): `PopJSONDecoder` `59.76 ms` (`3.37×`) vs `YYJSONDecoder(.fast)` `158.37 ms` (`1.27×`) vs `Foundation.JSONDecoder` `201.59 ms` (`1.00×`).*

#### JSONL Transcript (2,501 lines, 3.00 MiB) → `[JSONValue]`

| Method | Median (ms) | Min (ms) | P90 (ms) | Throughput (MB/s) | vs Foundation |
|---|---:|---:|---:|---:|---:|
| `YYJSONDocument` per-line *(C DOM parse only)* | 1.20 | 1.17 | 1.23 | 2,508.0 | 49.63× |
| **`PopJSON.JSONValue.decodeLines`** | **4.43** | **4.36** | **4.49** | **677.8** | **13.41×** |
| **`PopJSONDecoder` per-line -> `[JSONValue]`** | **5.08** | **5.03** | **5.15** | **590.2** | **11.68×** |
| `YYJSONDocument` per-line -> `[JSONValue]` | 6.11 | 5.82 | 6.56 | 491.4 | 9.72× |
| `YYJSONDecoder(.fast)` per-line -> `[JSONValue]` | 45.86 | 45.34 | 46.12 | 65.4 | 1.29× |
| `Foundation.JSONDecoder` per-line *(baseline)* | 59.38 | 59.05 | 59.97 | 50.5 | 1.00× |

#### Strongly-Typed Transcript (1,500 `BenchMessage`s, 2.79 MiB — Decode & Encode)

| Benchmark | Method | Median (ms) | Throughput (MB/s) | vs Foundation |
|---|---|---:|---:|---:|
| **Decode** | **`PopJSON.DirectJSONParser` (cursor)** | **1.94** | **1,439.2** | **15.09×** |
| | `YYJSONDocument` (manual C DOM read) | 2.74 | 1,015.7 | 10.65× |
| | **`PopJSONDecoder` (`Codable`)** | **4.29** | **649.6** | **6.81×** |
| | `YYJSONDecoder(.fast)` (`Codable`) | 17.51 | 159.1 | 1.67× |
| | `Foundation.JSONDecoder` *(baseline)* | 29.20 | 95.4 | 1.00× |
| **Encode** | **`PopJSONEncoder -> Data`** | **2.39** | **1,167.8** | **6.25×** |
| | `PopJSON.JSONValueEncoder -> JSONValue` *(AST)* | 7.03 | 396.6 | 2.12× |
| | `YYJSONEncoder -> Data` | 9.08 | 307.0 | 1.64× |
| | `Foundation.JSONEncoder -> Data` *(baseline)* | 14.91 | 186.8 | 1.00× |

> **Where `swift-yyjson` wins**: When your workload is *sparse read-only querying* (e.g., parsing `twitter.json` or `citm_catalog.json` to inspect 3–4 fields without converting the rest into Swift objects), C `yyjson`'s arena-allocated DOM (`YYJSONDocument`, 1.45–4.00 GB/s parse-only) has a clear advantage (~1.5–1.9× faster than PopJSON's pure-Swift cursor, which still hits 1.91–1.97 GB/s). Once Swift `Codable` models, dictionaries, or trees are materialized or serialized, PopJSON eliminates the intermediate C DOM and Swift↔C bridging overhead — winning across every single `Codable` decode, `Codable` encode, and tree-materialization benchmark above.

---

## Architecture & Design Principles

PopJSON's performance comes from combining modern byte-level and numerical algorithms with Swift ABI–aware engineering across four layers:

### 1. Single-Pass Architecture (No Intermediate DOM)
- **Tree decoding (`DirectJSONParser` + `DirectJSONTree`)**: `@inlinable` generic entrypoints specialize directly into each target enum (`JSONValue` or custom domain ASTs) without allocating intermediate `Any`/DOM objects or throwing trial-and-error `DecodingError`s.
- **Cursor decoding (`DirectJSONParser`)**: Scans UTF-8 bytes in a single pass with `DirectJSONKeySlice` (zero key `String` allocations), dispatching by key byte length and inline byte comparison.
- **Zero-overhead streaming encoding (`PopJSONEncoder` + `RawJSONBuffer` / `DirectJSONWriter`)**: Hosts the encoding state (`RawJSONBuffer` + `UInt64` bitmask LIFO scope stack with overflow fallback past depth 64) on the stack and passes a raw pointer to ephemeral containers — zero class allocation, zero exclusivity checks, fused key + delimiter writes with speculative single-pass short-string escaping, and zero-copy `Data(bytesNoCopy:count:deallocator:.free)` handoff.

### 2. Byte-Level Scanning & Stack-Hosted Small-Object Paths
- **SWAR 8-byte scanning + tight multibyte UTF-8 runs**: Both parser and writer inspect 8 bytes at a time via `UInt64` bitmasks with `trailingZeroBitCount` jumps to detect `< 0x20`, `"`, `\`, or non-ASCII bytes, and stay in a single tight validation loop across consecutive CJK/multibyte UTF-8 characters.
- **Zero-heap small-object decoding**: `JSONTape` is a stack-hosted struct with stack-allocated `TapeEntry` buffers (for inputs `≤ 256` bytes), inline 32-depth stack hint slots, and stack scratch buffers for escaped strings `≤ 256` bytes — performing zero heap allocations inside the decoder for small JSON payloads.
- **Zero-copy JSONL slicing (`DirectJSONLines`)**: Uses `memchr('\n')` over contiguous input bytes to yield non-owning `UnsafeRawBufferPointer` line slices while reusing a single scratch buffer across all lines.
- **Compact 12-byte Flat Tape (`PopJSONDecoder`)**: Scans the document once into a contiguous raw `TapeEntry` buffer (`12` bytes/token, zero padding). Every `.array` and `.object` header stores its `endIndex`, making subtree skipping `O(1)`.

### 3. Swift `Codable` & ABI-Aware Optimizations
- **Per-object 16-bit Key Bloom Filter**: Uses the 2 auxiliary bytes of `.object` tape headers to store a 16-bit bloom mask of all keys present in that object (`0xFFFF` fallback whenever any key contains escapes, guaranteeing zero false negatives). Missing optional fields queried via `decodeIfPresent` return `nil` in two instructions without scanning the object.
- **Sequential Hint + Inline Key Comparison**: `.string` tape entries cache their first and last bytes; keys up to 16 bytes are compared with 1–2 unaligned `UInt32`/`UInt64` loads instead of crossing into libc `memcmp`. Each lookup advances a per-depth direct `hintPtr` so struct-ordered JSON keys match in `O(1)`.
- **Zero Hot-Path ARC, Exclusivity Checks, or Dynamic Casts**:
  - Both `JSONTape` (decoder) and `PopJSONEncodingState` (encoder) are stack-hosted structs passed via raw `UnsafeMutablePointer` to ephemeral `Codable` containers, eliminating class allocations, atomic retain/release traffic, and `swift_beginAccess`/`swift_endAccess` exclusivity checks.
  - Value unboxing branches on `TapeTag` first and uses exact metatype equality (`T.self == ...`) rather than `as` dynamic casts (`swift_dynamicCast`).

### 4. Modern IEEE-754 Number Algorithms (Pure Swift)
- **Parsing — Single-Rounding Eisel-Lemire (`EiselLemire.swift`)**: Uses native 64×64→128-bit widening multiplication (`UInt64.multipliedFullWidth(by:)`) with a split 128-bit power-of-5 table covering exponents `-342...308`. The 99.6% fast path touches only the 5.2 KiB `pow5Hi` table (L1-cache resident) and produces bit-exact, single-rounding IEEE-754 `Double` and `Float` values with zero heap allocations, delegating only rare subnormal/overflow/midpoint boundaries to an exact fallback. Fractional and scientific-notation `Int64`/`UInt64` literals (e.g. `9007199254740993.0`, `90071992547409930e-1`) are parsed directly from exact decimal bytes without routing through `Double`.
- **Formatting — Ryu `d2s` (`RyuDouble.swift`) + Two-Digit Integer Table**: Integers format directly into a stack buffer via a 200-byte `"00"..."99"` table. Finite `Double`s format directly into the writer's raw byte buffer using a pure-Swift implementation of Ulf Adams's Ryu algorithm, producing shortest exact round-trip ASCII representations with zero `String` heap allocations.

---

## Compliance & Numerical Accuracy Verification

In addition to its built-in Swift Testing suite, PopJSON is verified against independent RFC 8259 and IEEE-754 test suites in Release builds:

| Verification Suite | Scope | Result |
|---|---|---|
| **[JSONTestSuite](https://github.com/nst/JSONTestSuite)** *(Nicolas Seriot)* | All mandatory `y_*` (95) and `n_*` (188) tests across `JSONValue`, `PopJSONDecoder`, and `DirectJSONParser.skipValue` (954 isolated process runs) | **95/95 accepted**, **188/188 rejected**, **0 crashes**, **0 timeouts** |
| **[`parse-number-fxx-test-data`](https://github.com/nigeltao/parse-number-fxx-test-data)** *(Nigel Tao — Google double-conversion, Wuffs, IBM fpgen, Lemire fast-double-parser/fast-float, FreeType, float16)* | **811,141** RFC 8259–valid numbers — `Double` (`PopJSONDecoder` & `JSONValue`) | **780,697 / 780,697 finite bit-exact (0 wrong bits, 0 false rejections)**; **30,444 / 30,444 overflows rejected** |
| **[`parse-number-fxx-test-data`](https://github.com/nigeltao/parse-number-fxx-test-data)** | **811,141** RFC 8259–valid numbers — `Float` (`PopJSONDecoder`, single-rounding) | **684,825 / 684,825 finite bit-exact (0 wrong bits, 0 false rejections)**; **126,316 / 126,316 overflows rejected** |
| **Exact 64-bit Integers & Boundary Stress** | Large `Int64`/`UInt64` in decimal/exponent forms (`> 2⁵³`, `Int64.min` / `UInt64.max` boundaries), `-0.0` sign round-trip, 512/513 nesting depth enforcement, 1M-int arrays, 100k-key objects, 8 MiB strings, 100k-line corrupted JSONL, ~200k random float round-trips | **0 mismatches**, **0 crashes** |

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
    .package(url: "https://github.com/tutu-studio/PopJSON.git", from: "1.1.4"),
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
- JSON5 extensions (comments, trailing commas, unquoted keys)
- Non-LIFO interleaved multi-container writes in custom `Encodable.encode(to:)` implementations (throws `EncodingError` rather than emitting invalid JSON; sequential same-type containers on the same `Encoder` and duplicate keyed writes in a single or reopened container use last-write-wins semantics like `Foundation.JSONEncoder`)
- `JSONSerialization`-style Objective-C `Any`/`NSNumber` bridging
- **128-bit integers (`Int128` / `UInt128`)**: Full exact round-trip support on `PopJSONEncoder` / `PopJSONDecoder` (macOS 15+ / iOS 18+); the `Double`-backed `JSONValue` AST retains IEEE-754 53-bit integer precision.
- **Duplicate object keys**: Per RFC 8259 §4, object member names should be unique; on duplicate keys (`{"a":1,"a":2}`), `PopJSONDecoder` deterministically resolves the first occurrence across structs, `Dictionary`, `JSONValue`, and repeated keyed reads (matching `Foundation.JSONDecoder`), while `JSONValue.decode` retains the last occurrence (matching `Foundation.JSONSerialization`).
- **Object key matching**: Keys are matched by exact UTF-8 bytes (matching RFC 8259 §8.3, `swift-yyjson`, and `serde_json`), rather than Swift `String` Unicode canonical equivalence (NFC vs NFD).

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
