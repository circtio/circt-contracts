# CIRCT artifact contracts

The compiler accepts HW/Comb/Seq MLIR text or bytecode. The current host
checks it with `firtool-1.162.0`. The top, verified bytecode and provenance
travel with the design. Each simulator decides how to lower it.

| Artifact | Contract | Consumer |
| --- | --- | --- |
| `manifest.json` | [Model ABI 1](schemas/model.schema.json) | Model loader and backend registry |
| `sources.json` | [Source map v1](schemas/source-map.schema.json) | Source hints, debugger and assertion diagnostics |
| `*.rhdp` | [Rust plan v1 envelope](runtime-plan.json) | Rust interpreter, JIT, compiler and WebAssembly |
| `counter.json` | [Clocked counter v1](schemas/counter.schema.json) | [Shared conformance vectors](https://github.com/circtio/circt-conformance/tree/main) |

## Native compiler requests

Native ABI 1 accepts transient JSON batches for structured commands. The
compiler keeps the verified graph and passes MLIR and execution plans
across the ABI as bytes. A request is never a saved simulation model.

| Request | Contract | Result |
| --- | --- | --- |
| `specialize` | [Module hierarchy](schemas/specialization.schema.json) | One stable symbol per child-first definition |
| `build` or `CIRCTIO_BUILDER` | [Construction](schemas/construction.schema.json) | Normalized typed operations, annotated FIRRTL 7.0.0 or an immutable compiled design |
| `build` or `CIRCTIO_BUILDER` with `format: "circt.construction.v2"` | [Typed construction](schemas/construction-v2.schema.json) | FIRRTL 7.0.0 with inferred widths, aggregates, memories and optional verification services |
| `run` | [Session events](schemas/events.schema.json) | One decimal string per peek, in order |

Both request formats build the same typed circuit. A `build` response reports
`"construction": "circt.construction.v2"`, including fragment and header
responses. The original input format keeps its fixed-width arithmetic rules.
The adapter inserts explicit conversions, uses `dshlw` to keep the width of
dynamic left shifts and records specialized integer bindings as `parameter`
annotations. A `wrap` response reports the same construction identifier for
the wrapper alone. Compiling existing FIRRTL or MLIR bypasses construction.

In a v2 module, each element of `items` has a zero-based index. Operands
refer to earlier items. `body` preserves statement order, including nested
`when` blocks. Omit an integer width to infer it. A zero-width unsigned
value is explicit. Source locations use a file path and a one-based line.
Types and property metadata have separate namespaces. The host validates
each operation before printing FIRRTL. Use the earlier construction
format to replay existing requests.

A register `preset` supplies a decimal string per integer leaf in field
declaration order and ascending vector index order. A scalar has one
leaf. A memory `initial` array supplies a decimal string per address.
Omit these arrays to leave startup unspecified. Each `domain` has a name,
a class and named string, integer or boolean properties. Signal IDs in
`domains[].signals` refer to ports and wires. A `domain_cast` records a
deliberate crossing and leaves its data unchanged.

A module may describe its hardware using `objects`. Object fields can hold
scalars, homogeneous lists, paths, references to earlier objects or typed
`expression` trees. Use `local_path` with a signal name for a component
whose final circuit or specialization name is unknown. The builder resolves
it after elaboration. Use `property_assertions` for static conditions with
a Boolean property and a string message. Hardware assertions still use
ordered statements in `body`.

The compiler checks graph references, name collisions, drivers and widths
after validating a request's shape. Use decimal strings to transport wide
values without losing precision in a JavaScript number. A failed event stops
the batch. Completed events keep their effects.

The [C header](https://github.com/circtio/circt-host/blob/main/include/circtio.h)
defines handle ownership. The [construction and specialization fixtures](https://github.com/circtio/circt-conformance)
provide examples that Rust and the Ruby SDK both consume.

## Identity and compatibility

* The model fingerprint binds verification inputs, the compiler release and
  the resulting bytecode. Model identity also covers the top, profile,
  lowering options, backend, target and ABI. Port directions and widths are
  part of the execution interface.
* The source map fingerprint is the SHA-256 digest of **verified bytecode**.
  Check the map against the same design. The manifest binds the optional
  sidecar through `source_sha256`. Operation locations describe the producer's
  source and give the raiser hints. Treat paths as labels.
* A Rust plan starts with a 76-byte little-endian header. Its checksum covers
  the first 44 bytes and the payload, excluding the checksum itself. The
  [encoder](https://github.com/circtio/circt-host/blob/main/crates/circt-backends/src/plan.rs)
  and [decoder](https://github.com/circtio/circt-runtime/blob/main/ir/common/runtime_plan.rs) define the
  versioned payload. Other backends are free to use their own format.
* Checksums detect stale files and accidental corruption. Use artifacts from
  trusted producers. Loading a native model can execute code.

## Test this checkout

With Ruby 3.3 and Bundler, validate every Draft 4 schema against both valid
and malformed records and check the contiguous 76-byte binary plan layout.

```sh
bundle install
bundle exec ruby test/schemas.rb
```

The standalone check uses the JSON Schema validator as a test dependency.
It requires no compiler or sibling repository.

## Change a contract

Update the producer, consumer and schema together. Bump
the corresponding format version for incompatible fields or encoding.
Preserve the previous version's reader while old artifacts are supported.
Regenerate affected plans and browser assets before changing the checked-in
stamp. A change to the Game Boy design also requires fresh checkpoints.

From a recursive [circt-workspace](https://github.com/circtio/circt-workspace/tree/main)
checkout with the pinned CIRCT tools, run `bundle exec rake packages:contracts`.
The integration test in [test/artifacts.rb](test/artifacts.rb) validates
emitted debug and non-debug manifests, source maps, plan headers, shared
vectors and malformed samples.
