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

Native ABI 2 accepts transient JSON batches for structured commands. The
compiler keeps the verified graph and passes MLIR and execution plans
across the ABI as bytes. A request is never a saved simulation model.

| Request | Contract | Result |
| --- | --- | --- |
| `build` or `CIRCTIO_BUILDER` with `format: "circt.construction.v2"` | [Typed construction](schemas/construction-v2.schema.json) | FIRRTL 7.0.0 with inferred widths, aggregates, memories and optional verification services |
| `run` | [Session events](schemas/events.schema.json) | One decimal string per peek, in order |

The host and all workers require protocol 2. Rebuild clients and native
binaries together. ABI 2 accepts only `circt.construction.v2` graphs and
removes the separate specialization request. Frontends elaborate module
names, pin defaults and explicit width conversions before submission.
The saved model ABI and Rust plan envelope remain at version 1.

Complete a new design by passing the graph to `CIRCTIO_BUILDER`. Use
`build` to inspect generated FIRRTL. Both `build` and `wrap` report
`"construction": "circt.construction.v2"`. A wrapper contains one typed
module and may assert the imported instance's integer `parameters`.
FIRRTL and MLIR imports already supply compiler input directly.

For large designs, send child-first groups to `build` with `fragment: true`
and the same `format` and `top` on every request. Pass the earlier
`interfaces` used by a group as `dependencies`. Each response supplies
its FIRRTL `body`, exported interfaces, annotations, source files and
latch names. Send a final `header` object containing all module `names`
and their ordered `annotations`. Append the bodies to the returned header,
separating neighboring bodies with a newline. Keep the latch names for
compilation. Use a complete graph for layers, domains, tests, classes
and module choices.

In a v2 module, each element of `items` has a zero-based index. Operands
refer to earlier items. `body` preserves statement order, including nested
`when` blocks. Omit an integer width to infer it. A zero-width unsigned
value is explicit. Source locations use a file path and a one-based line.
Types and property metadata have separate namespaces. The host validates
each operation before printing FIRRTL. A `latch` annotation names a local
wire or output that carries level-sensitive feedback. The compiler checks
the feedback shape before allowing it through lowering.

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
defines handle ownership. The [typed construction fixtures](https://github.com/circtio/circt-conformance)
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
