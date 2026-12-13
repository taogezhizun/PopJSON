# PopJSON

A zero-dependency, pure-Swift, high-performance UTF-8 JSON parser, writer, and `Codable` library for Apple platforms and Linux.

## Highlights

- **Zero external / C dependencies**: Pure Swift + Foundation, portable across macOS, iOS, watchOS, tvOS, visionOS, and Linux.
- **Direct UTF-8 parsing (`DirectJSONParser` & `DirectJSONTree`)**: SWAR 8-byte string scanning, Eisel-Lemire exact IEEE-754 float parsing, zero-copy `memchr` JSONL line slicing (`DirectJSONLines`), and single-pass cursor primitives (`DirectJSONKeySlice`).
- **Direct UTF-8 writing (`DirectJSONWriter`)**: Single-pass streaming writer with SWAR escape scanning, two-digit integer formatting, pure-Swift Ryu (`d2s`) shortest round-trip float formatting, and zero-copy `Data` handoff.
- **Fast `Codable` (`PopJSONDecoder` / `PopJSONEncoder`)**:
  - `PopJSONDecoder`: Single-pass 12-byte flat UTF-8 tape, per-object 16-bit key bloom filters, sequential-hint inline key matching, and `memchr`/`memcpy` escape decoding.
  - `PopJSONEncoder`: Single-pass direct UTF-8 byte streaming with zero intermediate DOM allocation.
- **In-memory AST bridge**: `JSONValue`, `JSONValueEncoder`, and `JSONValueDecoder`.

## Running Tests & Benchmarks

```sh
swift test
cd Benchmarks && swift run -c release PopJSONBenchmark
```
