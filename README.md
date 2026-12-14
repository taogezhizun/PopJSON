# PopJSON

[![CI](https://github.com/tutu-studio/PopJSON/actions/workflows/ci.yml/badge.svg)](https://github.com/tutu-studio/PopJSON/actions/workflows/ci.yml)
[![Swift 6.3+](https://img.shields.io/badge/Swift-6.3%2B-0071E3.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%2015%20%7C%20iOS%2018%20%7C%20watchOS%2011%20%7C%20tvOS%2018%20%7C%20visionOS%202%20%7C%20Linux-6E6E73.svg)](#why-popjson)
[![License: MIT](https://img.shields.io/badge/License-MIT-6E6E73.svg)](LICENSE)

A **pure-Swift, zero-dependency**, high-performance UTF-8 JSON parser, writer, and `Codable` library built for Apple platforms and Linux.

> **Powered by PopJSON in Production**: PopJSON is the core JSON engine behind **[PopAgent](https://popagent.ai)** — a native Swift AI agent for macOS, iOS, watchOS, and Linux — driving real-time LLM streaming responses, multi-megabyte JSONL session journals, MCP JSON-RPC frames, and high-throughput transcript replay across Apple Silicon and Linux.

PopJSON is designed from the ground up for Swift value types and Swift's ABI. **You do not need `JSONValue` or any PopJSON-specific types to get its speed**: drop `PopJSONDecoder` and `PopJSONEncoder` onto ordinary, unmodified `Codable` structs and standard Swift collections for **1.8×–6.8×** speedups over `Foundation` (and up to **16×** when opting into schemaless `JSONValue` or single-pass cursor APIs).

## Why PopJSON?

- **Pure Swift, zero external dependencies**: No C libraries, no unsafe C-interop build/audit surface, zero transitive dependencies in consumers' `Package.resolved`.
- **Portable & minimal footprint**: Supports macOS 15+, iOS 18+, tvOS 18+, watchOS 11+ (including `arm64_32`), visionOS 2+, and Linux (`swift-tools-version: 6.3`); uses `FoundationEssentials` where available (Linux / non-Darwin) with zero `CoreFoundation`, `FoundationInternationalization`, or ICU linkage.
- **Four progressive API tiers** — pay only for the abstraction you need:
  1. **Drop-in Standard `Codable`**: `PopJSONDecoder` & `PopJSONEncoder` work with any existing `Codable` struct, enum, array, or dictionary — zero model changes required (**1.8×–6.9× vs Foundation**, up to **1.15 GB/s** encode / **997 MB/s** decode), with `Sendable` support for `key*Strategy` (`snake_case` / `.custom`), `outputFormatting` (`.prettyPrinted`, `.indentationTwoSpaces`, `.sortedKeys`, `.escapeSlashes`, `.escapeUnicode`, `.newlineAtEnd`), `nonConformingFloat*Strategy`, pure-Swift `.iso8601` / `.base64` / `.custom` Date & Data strategies, and `userInfo`.
  2. **Read-Only Lazy DOM (`PopJSONDocument`)**: Zero-bridging, `Sendable` tape-backed DOM for fast sparse reads, RFC 6901 JSON Pointer (`doc[pointer: "/a~1b/0"]`), zero-copy UTF-8 string/number inspection, lossless `compactJSONData()`, and zero-reparse subtree `Codable` decoding (**up to 2.10 GB/s** parse-only, **2.04 GB/s** sparse access).
  3. **Schemaless AST & JSONL**: `JSONValue`, `DirectJSONTree`, `DirectJSONLines`, plus in-memory `JSONValueEncoder` / `JSONValueDecoder` (**418–664 MB/s**).
  4. **Single-Pass Cursor & Streaming Writer**: `DirectJSONParser` & `DirectJSONWriter` for hot paths that bypass `Codable` containers entirely (**up to 1.91 GB/s** sparse / **1.39 GB/s** full decode).
- **Strict RFC 8259 & UTF-8 compliance (plus opt-in JSON5 1.0.0)**: Full UTF-8 sequence validation, surrogate-pair handling, unescaped control-character rejection, configurable nesting depth limit, and bit-exact IEEE-754 float round-tripping by default; opt-in `allowsJSON5` (`PopJSONDecoder.allowsJSON5` and `PopJSONDocument(..., allowsJSON5: true)`) runs through an isolated single-pass JSON5 1.0.0 scanner with zero impact on strict RFC 8259 hot paths.

---

## Benchmarks

Measured against [`mattt/swift-yyjson`](https://github.com/mattt/swift-yyjson) (`0.6.1`) and Apple `Foundation` using the standalone benchmark package in [`Benchmarks/`](Benchmarks/).

- **Environment**: Apple Silicon (`arm64` macOS), Swift `6.4.4`, `PopJSON 1.1.9`, Release build (`cd Benchmarks && make benchmark`)
- **Methodology**: Warmup + multi-iteration `ContinuousClock` timing, reporting median / min / p90 latency, throughput (`MB/s`), and **speedup normalized to `Foundation = 1.00×`** across every suite. Every decoder and encoder in every suite passes a strict pre-loop `==` equality check before timing begins.

---

### Part 1 — Neutral Pure-`Codable` Models (Zero `JSONValue` Required)

To prove PopJSON's real-world speedup does **not** depend on `JSONValue` or specialized `[[Double]]` fast paths, this suite benchmarks completely ordinary `Codable` business models (`NeutralProductRow` with `Int`, `String` including CJK/emoji/escapes, `Bool`, `Double`, and `String?`) and standard Swift `[String: Int]` dictionaries, with both in-order and alphabetically shuffled JSON keys.

![Neutral Pure-Codable Benchmarks](docs/benchmarks-neutral.svg)

| Workload | Method | Median | Throughput | vs Foundation |
|---|---|---:|---:|---:|
| **Single Object Decode** (`131 B`, 5,000 ops/sample) | **`PopJSONDecoder`** | **0.61 μs** | — | **3.50×** |
| | `YYJSONDecoder(.fast)` | 0.67 μs | — | 3.21× |
| | `Foundation.JSONDecoder` *(baseline)* | 2.15 μs | — | 1.00× |
| **Single Object Encode** (`131 B`, 5,000 ops/sample) | **`PopJSONEncoder`** | **0.43 μs** | — | **4.60×** |
| | `YYJSONEncoder` | 0.57 μs | — | 3.46× |
| | `Foundation.JSONEncoder` *(baseline)* | 1.98 μs | — | 1.00× |
| **10,000 Rows Decode — In-Order Keys** (`1.08 MiB`) | **`PopJSONDecoder`** | **5.70 ms** | **190.4 MB/s** | **3.04×** |
| | `YYJSONDecoder(.fast)` | 7.61 ms | 142.6 MB/s | 2.28× |
| | `Foundation.JSONDecoder` *(baseline)* | 17.33 ms | 62.6 MB/s | 1.00× |
| **10,000 Rows Decode — Shuffled Keys** (`1.08 MiB`) | **`PopJSONDecoder`** | **5.70 ms** | **190.5 MB/s** | **2.95×** |
| | `YYJSONDecoder(.fast)` | 7.59 ms | 142.9 MB/s | 2.21× |
| | `Foundation.JSONDecoder` *(baseline)* | 16.80 ms | 64.6 MB/s | 1.00× |
| **10,000 Rows Encode** (`1.08 MiB`) | **`PopJSONEncoder`** | **3.25 ms** | **334.0 MB/s** | **5.65×** |
| | `YYJSONEncoder` | 6.08 ms | 178.5 MB/s | 3.02× |
| | `Foundation.JSONEncoder` *(baseline)* | 18.36 ms | 59.1 MB/s | 1.00× |
| **10,000-Entry `[String: Int]` Decode** (`0.16 MiB`) | **`PopJSONDecoder`** | **2.72 ms** | **60.5 MB/s** | **1.75×** |
| | `Foundation.JSONDecoder` *(baseline)* | 4.76 ms | 34.5 MB/s | 1.00× |
| | `YYJSONDecoder(.fast)` | 126.33 ms | 1.3 MB/s | 0.04× |
| **10,000-Entry `[String: Int]` Encode** (`0.16 MiB`) | **`PopJSONEncoder`** | **0.86 ms** | **190.5 MB/s** | **4.71×** |
| | `Foundation.JSONEncoder` *(baseline)* | 4.07 ms | 40.4 MB/s | 1.00× |
| | `YYJSONEncoder` | 140.15 ms | 1.2 MB/s | 0.03× |

> **Zero key-order penalty & generic enum control**: Shuffling all JSON keys alphabetically produces identical decode speed (`5.70 ms` vs `5.70 ms`). On a **generic third-party recursive enum** (`[NeutralValue]` — identical in shape to `JSONValue`, renamed to completely bypass `PopJSONDecoder`'s `JSONValue` fast path and exercise full `DecodingError` + `codingPath` backtracking) across the 4.66 MiB 3,500-row payload, `PopJSONDecoder` runs in **`125.74 ms` (`1.57×` vs `Foundation`'s `197.37 ms`, and `1.23×` faster than `YYJSONDecoder`'s `154.47 ms`)**. Opting into PopJSON's built-in `JSONValue` fast path pushes that same workload from `125.74 ms` down to **`10.89 ms` (`13.71×` vs `Foundation.JSONDecoder`, `1.40×` vs `Foundation.JSONSerialization`)**.

---

### Part 2 — Official Public Fixtures (`nativejson-benchmark` + `tokenizer.json`)

Uses the exact same four public fixtures as [`swift-yyjson-benchmark`](https://github.com/mattt/swift-yyjson-benchmark): `twitter.json` (0.60 MiB), `citm_catalog.json` (1.65 MiB), `canada.json` (2.15 MiB), and HuggingFace Qwen3 `tokenizer.json` (10.89 MiB). All typed models (`TwitterFeed`, `CitmCatalog`, `CanadaGeoJSON`) are pure `Codable` structs with zero `JSONValue` fields.

![Official Public Fixtures Benchmarks](docs/benchmarks-public.svg)

#### `canada.json` (2.15 MiB — GeoJSON Float Coordinates)

| Benchmark | Method | Median (ms) | Throughput (MB/s) | vs Foundation |
|---|---|---:|---:|---:|
| **Codable Decode** (`CanadaGeoJSON`) | **`PopJSONDecoder`** | **6.74** | **318.5** | **5.43×** |
| | `Foundation.JSONDecoder` *(baseline)* | 36.57 | 58.7 | 1.00× |
| | `YYJSONDecoder(.fast)` | 56.66 | 37.9 | 0.65× |
| | `YYJSONDecoder(.lossless)` | 60.93 | 35.2 | 0.60× |
| **Codable Encode** (`CanadaGeoJSON`, 1.99 MiB) | **`PopJSONEncoder` (Ryu)** | **2.94** | **677.3** | **5.63×** |
| | `Foundation.JSONEncoder` *(baseline)* | 16.56 | 120.4 | 1.00× |
| | `YYJSONEncoder` | 54.33 | 36.7 | 0.30× |
| **Parse / Materialize** | `YYJSONDocument` *(C DOM parse only)* | 1.31 | 1,638.7 | 11.18× |
| | **`PopJSONDocument` *(pure-Swift lazy DOM)*** | **1.76** | **1,216.5** | **8.30×** |
| | **`PopJSON.DirectJSONParser` (coords cursor)** | **2.38** | **901.4** | **6.15×** |
| | **`PopJSON.JSONValue.decode`** | **5.24** | **409.5** | **2.80×** |
| | `YYJSONDocument -> JSONValue` *(materialized)* | 6.14 | 349.5 | 2.39× |
| | `Foundation.JSONSerialization` *(baseline)* | 14.65 | 146.5 | 1.00× |

#### `citm_catalog.json` (1.65 MiB — Event Catalog)

| Benchmark | Method | Median (ms) | Throughput (MB/s) | vs Foundation |
|---|---|---:|---:|---:|
| **Codable Decode** (`CitmCatalog`) | **`PopJSONDecoder`** | **4.47** | **368.3** | **2.46×** |
| | `YYJSONDecoder(.fast)` | 8.62 | 191.0 | 1.27× |
| | `Foundation.JSONDecoder` *(baseline)* | 10.99 | 149.9 | 1.00× |
| **Codable Encode** (`CitmCatalog`, 0.46 MiB) | **`PopJSONEncoder`** | **2.44** | **187.6** | **4.80×** |
| | `YYJSONEncoder` | 8.36 | 54.8 | 1.40× |
| | `Foundation.JSONEncoder` *(baseline)* | 11.71 | 39.1 | 1.00× |
| **Parse / Materialize** | `YYJSONDocument` *(C DOM parse only)* | 0.42 | 3,927.3 | 10.82× |
| | **`PopJSONDocument` *(pure-Swift lazy DOM)*** | **0.78** | **2,100.0** | **5.79×** |
| | **`PopJSON.JSONValue.decode`** | **3.57** | **461.3** | **1.27×** |
| | `YYJSONDocument -> JSONValue` *(materialized)* | 3.89 | 423.5 | 1.17× |
| | `Foundation.JSONSerialization` *(baseline)* | 4.54 | 362.9 | 1.00× |
| | `YYJSONSerialization` | 26.78 | 61.5 | 0.17× |
| **Parse + Sparse Access** *(performances/prices)* | `YYJSONDocument` (parse + access) | 0.45 | 3,672.7 | 13.25× |
| | **`PopJSONDocument` (parse + access)** | **0.81** | **2,037.9** | **7.35×** |
| | **`PopJSON.DirectJSONParser` (cursor)** | **0.86** | **1,912.1** | **6.90×** |
| | `Foundation.JSONSerialization` *(baseline)* | 5.94 | 277.2 | 1.00× |

#### `twitter.json` (0.60 MiB — Nested API Response + CJK Text)

| Benchmark | Method | Median (ms) | Throughput (MB/s) | vs Foundation |
|---|---|---:|---:|---:|
| **Codable Decode** (`TwitterFeed`) | `YYJSONDecoder(.fast)` | 0.55 | 1,098.9 | 3.54× |
| | **`PopJSONDecoder`** | **0.60** | **996.9** | **3.21×** |
| | `Foundation.JSONDecoder` *(baseline)* | 1.94 | 310.3 | 1.00× |
| **Codable Encode** (`TwitterFeed`, 0.12 MiB) | **`PopJSONEncoder`** | **0.21** | **568.1** | **4.18×** |
| | `YYJSONEncoder` | 0.32 | 375.2 | 2.76× |
| | `Foundation.JSONEncoder` *(baseline)* | 0.88 | 135.9 | 1.00× |
| **Parse / Materialize** | `YYJSONDocument` *(C DOM parse only)* | 0.16 | 3,692.9 | 16.23× |
| | **`PopJSONDocument` *(pure-Swift lazy DOM)*** | **0.30** | **2,001.7** | **8.80×** |
| | **`PopJSON.JSONValue.decode`** | **1.96** | **307.4** | **1.35×** |
| | `YYJSONDocument -> JSONValue` *(materialized)* | 2.03 | 296.0 | 1.30× |
| | `Foundation.JSONSerialization` *(baseline)* | 2.65 | 227.6 | 1.00× |
| | `YYJSONSerialization` | 12.98 | 46.4 | 0.20× |
| **Parse + Sparse Access** *(4 fields/status)* | `YYJSONDocument` (parse + access) | 0.21 | 2,880.5 | 20.24× |
| | **`PopJSON.DirectJSONParser` (cursor)** | **0.32** | **1,864.6** | **13.10×** |
| | **`PopJSONDocument` (parse + zero-copy utf8)** | **0.33** | **1,837.3** | **12.91×** |
| | **`PopJSONDocument` (parse + `String` access)** | **0.36** | **1,686.0** | **11.85×** |
| | `Foundation.JSONSerialization` *(baseline)* | 4.23 | 142.3 | 1.00× |

#### `tokenizer.json` (10.89 MiB — HuggingFace Qwen3 BPE, 151k Vocab)

| Benchmark | Method | Median (ms) | Throughput (MB/s) | vs Foundation |
|---|---|---:|---:|---:|
| **Parse / Materialize** | `YYJSONDocument` *(C DOM parse only)* | 7.51 | 1,449.9 | 9.71× |
| | **`PopJSONDocument` *(pure-Swift lazy DOM)*** | **11.67** | **933.1** | **6.25×** |
| | **`PopJSON.JSONValue.decode`** | **46.21** | **235.7** | **1.58×** |
| | `YYJSONDocument -> JSONValue` *(materialized)* | 55.19 | 197.4 | 1.32× |
| | `Foundation.JSONSerialization` *(baseline)* | 72.93 | 149.4 | 1.00× |

---

### Part 3 — JSONL & Agent / Streaming Workloads

![JSONL & Agent Workloads Benchmarks](docs/benchmarks-streaming.svg)

#### Complex JSON Array (3,500 rows, 4.66 MiB) → Generic Tree

| Method | Median (ms) | Min (ms) | P90 (ms) | Throughput (MB/s) | vs Foundation |
|---|---:|---:|---:|---:|---:|
| `YYJSONDocument` *(C DOM parse only)* | 1.35 | 1.33 | 1.43 | 3,448.0 | 110.53× |
| **`PopJSONDecoder -> [JSONValue]`** | **10.89** | **10.79** | **10.93** | **427.6** | **13.71×** |
| **`PopJSON.JSONValue.decodeArray`** | **11.15** | **11.10** | **11.16** | **417.5** | **13.38×** |
| `YYJSONDocument -> [JSONValue]` *(materialized)* | 12.95 | 12.86 | 12.97 | 359.6 | 11.53× |
| `Foundation.JSONSerialization -> [Any]` | 15.20 | 15.15 | 15.25 | 306.3 | 9.82× |
| `YYJSONSerialization -> [Any]` | 82.33 | 81.77 | 82.86 | 56.6 | 1.81× |
| `YYJSONDecoder(.fast) -> [JSONValue]` | 123.62 | 121.88 | 125.67 | 37.7 | 1.21× |
| `Foundation.JSONDecoder -> [JSONValue]` *(baseline)* | 149.28 | 148.39 | 149.81 | 31.2 | 1.00× |

*Control (generic recursive enum `[NeutralValue]`, zero `JSONValue` fast path): `PopJSONDecoder` `125.74 ms` (`1.57×`) vs `YYJSONDecoder(.fast)` `154.47 ms` (`1.28×`) vs `Foundation.JSONDecoder` `197.37 ms` (`1.00×`).*

#### JSONL Transcript (2,501 lines, 3.00 MiB) → `[JSONValue]`

| Method | Median (ms) | Min (ms) | P90 (ms) | Throughput (MB/s) | vs Foundation |
|---|---:|---:|---:|---:|---:|
| `YYJSONDocument` per-line *(C DOM parse only)* | 1.21 | 1.20 | 1.22 | 2,476.0 | 48.21× |
| **`PopJSON.JSONValue.decodeLines`** | **4.52** | **4.50** | **4.55** | **663.6** | **12.92×** |
| **`PopJSONDecoder` per-line -> `[JSONValue]`** | **5.09** | **5.08** | **5.14** | **589.3** | **11.47×** |
| `YYJSONDocument` per-line -> `[JSONValue]` | 6.02 | 5.97 | 6.05 | 498.2 | 9.70× |
| `YYJSONDecoder(.fast)` per-line -> `[JSONValue]` | 44.76 | 44.61 | 44.92 | 67.0 | 1.31× |
| `Foundation.JSONDecoder` per-line *(baseline)* | 58.42 | 57.91 | 58.91 | 51.4 | 1.00× |

#### Strongly-Typed Transcript (1,500 `BenchMessage`s, 2.79 MiB — Decode & Encode)

| Benchmark | Method | Median (ms) | Throughput (MB/s) | vs Foundation |
|---|---|---:|---:|---:|
| **Decode** | **`PopJSON.DirectJSONParser` (cursor)** | **2.01** | **1,388.5** | **14.25×** |
| | `YYJSONDocument` (manual C DOM read) | 2.62 | 1,062.2 | 10.90× |
| | **`PopJSONDecoder` (`Codable`)** | **4.22** | **659.9** | **6.77×** |
| | `YYJSONDecoder(.fast)` (`Codable`) | 17.12 | 162.7 | 1.67× |
| | `Foundation.JSONDecoder` *(baseline)* | 28.60 | 97.4 | 1.00× |
| **Encode** | **`PopJSONEncoder -> Data`** | **2.41** | **1,153.7** | **6.05×** |
| | `PopJSON.JSONValueEncoder -> JSONValue` *(AST)* | 5.80 | 480.2 | 2.52× |
| | `YYJSONEncoder -> Data` | 8.90 | 312.9 | 1.64× |
| | `Foundation.JSONEncoder -> Data` *(baseline)* | 14.61 | 190.7 | 1.00× |

> **Where `swift-yyjson` wins**: When your workload is *sparse read-only querying* (e.g., parsing `twitter.json` or `citm_catalog.json` to inspect 3–4 fields without converting the rest into Swift objects), C `yyjson`'s arena-allocated DOM (`YYJSONDocument`, 1.45–3.93 GB/s parse-only) has a clear advantage (~1.5–1.9× faster than PopJSON's pure-Swift `PopJSONDocument`, which hits **0.93–2.10 GB/s** parse-only and **1.84–2.04 GB/s** sparse access — `5.8×–12.9×` faster than `Foundation.JSONSerialization`), and `YYJSONDecoder(.fast)` also edges out `PopJSONDecoder` on `twitter.json` Codable decode (`0.55 ms` vs `0.60 ms`). Once larger Swift `Codable` models, dictionaries, float arrays, or trees are materialized or serialized, PopJSON eliminates the intermediate C DOM and Swift↔C bridging overhead — winning across every other `Codable` decode, `Codable` encode, dictionary, and tree-materialization benchmark above.

---

## Architecture & Design Principles

PopJSON's performance comes from combining modern byte-level and numerical algorithms with Swift ABI–aware engineering across four layers:

### 1. Single-Pass Architecture (No Intermediate DOM)
- **Tree decoding (`DirectJSONParser` + `DirectJSONTree`)**: `@inlinable` generic entrypoints specialize directly into each target enum (`JSONValue` or custom domain ASTs) without allocating intermediate `Any`/DOM objects or throwing trial-and-error `DecodingError`s.
- **Cursor decoding (`DirectJSONParser`)**: Scans UTF-8 bytes in a single pass with `DirectJSONKeySlice` (zero key `String` allocations), dispatching by key byte length and inline byte comparison. Failed scalar reads (`readInt64`, `readInt`, `readDouble`, `readString`) leave the cursor atomically at the token start, enabling clean `try? parser.readInt64() ?? parser.readDouble()` fallbacks.
- **Zero-overhead streaming encoding (`PopJSONEncoder` + `RawJSONBuffer` / `DirectJSONWriter`)**: Hosts the encoding state (`RawJSONBuffer` + `UInt64` bitmask LIFO scope stack with overflow fallback past depth 64) on the stack and passes a raw pointer to ephemeral containers — zero class allocation, zero exclusivity checks, fused key + delimiter writes with speculative single-pass short-string escaping, reusable `O(1)` open-addressed key tables with deferred linear compaction and a 256 KiB memory watermark for wide-object overwrites, and zero-copy `Data(bytesNoCopy:count:deallocator:.free)` handoff.

### 2. Byte-Level Scanning & Stack-Hosted Small-Object Paths
- **SWAR 8-byte scanning + tight multibyte UTF-8 runs**: Both parser and writer inspect 8 bytes at a time via `UInt64` bitmasks with `trailingZeroBitCount` jumps to detect `< 0x20`, `"`, `\`, or non-ASCII bytes, and stay in a single tight validation loop across consecutive CJK/multibyte UTF-8 characters.
- **Zero-heap small-object decoding**: `JSONTape` is a stack-hosted struct with stack-allocated `TapeEntry` buffers (for inputs `≤ 256` bytes), a 32-slot inline lookup ring (with persistent overflow hash table for `> 32` simultaneously open wide containers), a zero-ARC parent-linked `PathNode` arena for exact `codingPath` reconstruction on error, and stack scratch buffers for escaped strings `≤ 256` bytes — performing zero heap allocations inside the decoder for small JSON payloads.
- **Zero-copy JSONL slicing (`DirectJSONLines`)**: Uses `memchr('\n')` over contiguous input bytes to yield non-owning `UnsafeRawBufferPointer` line slices while reusing a single scratch buffer across all lines.
- **Compact 12-byte Flat Tape (`JSONTapeCore` — `PopJSONDecoder` & `PopJSONDocument`)**: Scans the document once into a contiguous raw `TapeEntry` buffer (`12` bytes/token, zero padding). Every `.array` and `.object` header stores its `endIndex`, making subtree skipping `O(1)`. `PopJSONDocument` retains its own immutable UTF-8 + tape buffers behind a `Sendable` storage class (with `withExtendedLifetime` pointer guards), builds per-object open-addressed hash tables lazily for wide objects (`> 48` keys) via `Synchronization.Mutex` without thundering-herd allocation, evaluates RFC 6901 JSON Pointers with zero allocations, and feeds any subtree directly into `PopJSONDecoder` without re-scanning JSON bytes.

### 3. Swift `Codable` & ABI-Aware Optimizations
- **Per-object 16-bit Key Bloom Filter**: Uses the 2 auxiliary bytes of `.object` tape headers to store a 16-bit bloom mask of all keys present in that object (`0xFFFF` fallback whenever any key contains escapes, guaranteeing zero false negatives). Missing optional fields queried via `decodeIfPresent` return `nil` in two instructions without scanning the object.
- **Sequential Hint + Inline Key Comparison**: `.string` tape entries cache their first and last bytes; keys up to 16 bytes are compared with 1–2 unaligned `UInt32`/`UInt64` loads instead of crossing into libc `memcmp`. Each lookup advances a per-depth direct `hintPtr` so struct-ordered JSON keys match in `O(1)`.
- **Zero Hot-Path ARC, Exclusivity Checks, or Dynamic Casts**:
  - Both `JSONTape` (decoder) and `PopJSONEncodingState` (encoder) are stack-hosted structs passed via raw `UnsafeMutablePointer` to ephemeral `Codable` containers, eliminating class allocations, atomic retain/release traffic, and `swift_beginAccess`/`swift_endAccess` exclusivity checks.
  - Value unboxing branches on `TapeTag` first and uses exact metatype equality (`T.self == ...`) rather than `as` dynamic casts (`swift_dynamicCast`).
- **Pay-Only-If-Used Strategies & Zero ObjC Bridging**:
  - Rarely used options (`key*Strategy`, `nonConformingFloat*Strategy`, `.custom` closures, `userInfo`) live behind an immutable lazy box and dedicated cold keyed containers, leaving default `Codable` hot paths completely branch-free.
  - `.prettyPrinted`, `.indentationTwoSpaces`, `.sortedKeys`, and `.newlineAtEnd` run as an iterative raw-byte post-pass without building an intermediate AST, preserving `Decimal`, `Int128`/`UInt128`, `-0.0`, and string escapes verbatim.
  - Snake-case conversion, ISO-8601 calendar arithmetic (Howard Hinnant civil calendar), and strict RFC 4648 Base64 encoding/decoding are implemented in pure Swift with zero Objective-C/`NSString`/`DateFormatter` bridging for identical behavior and performance on Apple platforms and Linux.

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
| **Exact 64/128-bit Integers, `Decimal` & Boundary Stress** | Large `Int64`/`UInt64`/`Int128`/`UInt128` in decimal/exponent forms (`> 2⁵³`, min/max boundaries), 200k `Float` + 100k `Decimal` `JSONValue` tree parity (including `1e120...1e165` round-trip), `-0.0` sign round-trip, 512/513 nesting depth enforcement, 1M-int arrays, 100k-key objects, 8 MiB strings, 100k-line corrupted JSONL, ~200k random float round-trips | **0 mismatches**, **0 crashes** |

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
    .package(url: "https://github.com/tutu-studio/PopJSON.git", from: "1.4.0"),
]
```

Then depend on `"PopJSON"` in your target.

### 1. Standard `Codable`

```swift
import PopJSON

struct Event: Codable, Equatable {
    let eventID: Int
    let kind: String
    let createdAt: Date
    let tags: [String]
}

var encoder = PopJSONEncoder()
encoder.keyEncodingStrategy = .convertToSnakeCase
encoder.dateEncodingStrategy = .iso8601
encoder.outputFormatting = [.indentationTwoSpaces, .sortedKeys]

var decoder = PopJSONDecoder()
decoder.keyDecodingStrategy = .convertFromSnakeCase
decoder.dateDecodingStrategy = .iso8601

let data = try encoder.encode(
    Event(eventID: 1, kind: "ok", createdAt: Date(timeIntervalSince1970: 1_760_000_000), tags: ["swift", "json"])
)
let decoded = try decoder.decode(Event.self, from: data)
```

### 2. Read-Only Lazy DOM (`PopJSONDocument`)

```swift
import PopJSON

let doc = try PopJSONDocument(data: jsonData) // or PopJSONDocument(utf8: jsonString)

// Fast sparse reads without decoding the rest of the document
if doc["status"]?.utf8Equals("ok") == true,
   let screenName = doc[pointer: "/statuses/0/user/screen_name"]?.stringValue,
   let retweets = doc["statuses"]?[0]?["retweet_count"]?.intValue {
    print(screenName, retweets)
}

// Zero-copy UTF-8 inspection (no String allocation for unescaped strings)
let byteCount = doc["statuses"]?[0]?["text"]?.withUTF8Bytes { $0.count }

// Zero-reparse Codable decoding on any subtree with full PopJSONDecoder strategies
var decoder = PopJSONDecoder()
decoder.keyDecodingStrategy = .convertFromSnakeCase
decoder.dateDecodingStrategy = .iso8601
let payload = try doc["data"]?.decode(MyPayload.self, using: decoder)

// Lossless compact JSON serialization (preserves Decimal, Int128, -0.0, escapes)
let compactSubtree: Data? = doc["data"]?.compactJSONData()
```

### 3. Schemaless `JSONValue` & JSONL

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

### 4. Single-Pass Cursor API (Maximum Throughput)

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

### 5. In-Memory `Codable` ↔ `JSONValue`

```swift
import PopJSON

let ast = try JSONValueEncoder().encode(myCodableValue)
let roundTripped = try JSONValueDecoder().decode(MyType.self, from: ast)
```

### 6. Opt-In JSON5 (1.0.0)

```swift
import PopJSON

let json5 = """
{
  // Comments, trailing commas, unquoted keys, single quotes, hex & special floats
  name: 'PopAgent',
  maxTokens: 0x1000,
  temperature: .7,
  timeout: Infinity,
}
"""

var decoder = PopJSONDecoder()
decoder.allowsJSON5 = true
let config = try decoder.decode(Config.self, from: Data(json5.utf8))

let doc = try PopJSONDocument(utf8: json5, allowsJSON5: true)
let maxTokens = doc["maxTokens"]?.intValue // 4096
```

---

## Current Scope & Foundation Parity Notes

`PopJSONDecoder` and `PopJSONEncoder` are `Sendable`, pure-Swift, and follow a pay-only-if-used design (zero overhead on default `Codable` paths). Supported configuration options include:

- **`keyDecodingStrategy` / `keyEncodingStrategy`**: `.useDefaultKeys`, `.convertFromSnakeCase` / `.convertToSnakeCase` (pure-Swift Unicode implementation matching `Foundation`, with `Dictionary<String, Value>` keys exempt), and `.custom(@Sendable ([any CodingKey]) -> any CodingKey)`.
- **`outputFormatting`**: `.prettyPrinted` (4-space indent), `.indentationTwoSpaces` (2-space indent, implies pretty-printing), `.sortedKeys` (lexicographic by unescaped UTF-8 code units), `.escapeSlashes`, `.escapeUnicode` (`\uXXXX` / UTF-16 surrogate pairs for non-ASCII scalars), and `.newlineAtEnd`.
- **`nonConformingFloatDecodingStrategy` / `nonConformingFloatEncodingStrategy`**: `.throw` and `.convertFromString` / `.convertToString`.
- **`dateDecodingStrategy` / `dateEncodingStrategy` & `dataDecodingStrategy` / `dataEncodingStrategy`**: `.deferredToDate`, `.secondsSince1970`, `.millisecondsSince1970`, `.iso8601` (pure-Swift fast path), `.base64` (pure-Swift fast path), `.deferredToData`, and `.custom`.
- **`allowsJSON5`** (`PopJSONDecoder.allowsJSON5` and `PopJSONDocument(..., allowsJSON5: true)`, default `false`): Opt-in JSON5 1.0.0 reading via an isolated single-pass scanner (`//` & `/* */` comments, trailing commas, single-quoted strings, line continuations, `\xHH`/`\v`/`\0`/identity escapes, unquoted ES5 Unicode identifier keys, hex integers, leading/trailing decimal points, explicit `+`, UTF-8 BOM/ES5 whitespace, and `Infinity`/`NaN`) with zero runtime cost when disabled.
- **`userInfo`**: `[CodingUserInfoKey: any Sendable]`, propagated across all containers and `superDecoder` / `superEncoder` boundaries while preserving strict Swift 6 `Sendable` conformance.

Intentional differences and out-of-scope features compared to `Foundation.JSONDecoder` / `JSONEncoder`:

- `.formatted(DateFormatter)` (non-`Sendable` / ICU `NSFormatter` dependency; use `.custom` for custom date formatting)
- Non-LIFO interleaved multi-container writes in custom `Encodable.encode(to:)` implementations (throws `EncodingError` rather than emitting invalid JSON; sequential same-type containers on the same `Encoder`, duplicate keyed writes via last-write-wins, and reopening an existing nested container for the same key merge like `Foundation.JSONEncoder` — for tight loops, hold the nested container once rather than reopening it on every iteration; top-level `Encodable`s that encode nothing throw `EncodingError.invalidValue`, while nested and synthesized empty structs emit `{}`)
- `JSONSerialization`-style Objective-C `Any`/`NSNumber` bridging
- **128-bit integers (`Int128` / `UInt128`)**: Full exact round-trip support on `PopJSONEncoder`, `PopJSONDecoder`, and `PopJSONDocument` (`int128Value` / `uint128Value`, macOS 15+ / iOS 18+); the `Double`-backed `JSONValue` AST retains IEEE-754 53-bit integer precision.
- **Duplicate object keys**: Per RFC 8259 §4, object member names should be unique; on duplicate keys (`{"a":1,"a":2}`), `PopJSONDecoder` and `PopJSONDocument` keyed lookups / `jsonValue()` deterministically resolve the first occurrence (matching `Foundation.JSONDecoder`), `PopJSONDocument.ObjectView` iteration preserves all raw members in document order, and `JSONValue.decode` retains the last occurrence (matching `Foundation.JSONSerialization`).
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
