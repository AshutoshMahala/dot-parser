# Performance

How fast the parsers are and how much memory they use. Measurements use one
machine and made-up test files. Use the numbers as a rough guide: your files,
hardware and settings will give different results.

Where the numbers come from:

- **0.5.0 sections.** From [Parse and validate](#parse-and-validate) to
  [DOT with label checking](#dot-with-label-checking), the numbers were
  measured for the 0.5.0 release with Zig 0.16.0. They haven't been
  re-measured as a set since.
- **Unreleased sections: development measurements.** Everything marked
  unreleased was measured while it was being built for 0.6.0. A line at the
  top of each section says when, with which compiler and, where it is one
  build, at which commit. Later changes, including optimizations, may have
  moved these numbers, so they are development measurements, not benchmark
  results for the 0.6.0 release. Compare numbers within one table, not across
  sections.
- **Compiler.** `main` builds with Zig 0.17.0. Numbers from Zig 0.16.0 builds
  are not claims about Zig 0.17.0. To compare two revisions yourself, build
  both with the same compiler; see [running the benchmarks](#running-the-benchmarks).

[How these were measured](#how-these-were-measured) has the details.

Reading the tables:

- **MB** means 1,000,000 bytes, and **MB/s** means MB per second. **KiB** means
  1,024 bytes, and **MiB** means 1,048,576 bytes.
- A timing cell like `7.85 / 348.2` means **7.85 ms, which is 348.2 MB/s**.
  Both numbers describe the same run.
- **Fast**, **Safe** and **Small** are optimized builds: `-Doptimize=fast`,
  `safe` and `small` with Zig 0.17.0, or `ReleaseFast`, `ReleaseSafe` and
  `ReleaseSmall` with Zig 0.16.0.
- Memory is the number of bytes the library asked its allocator for, unless a
  table says otherwise. It is not the program's total memory use (RSS).
- **Identical machine code** means the benchmark program compiled to
  byte-for-byte the same code with and without a feature. This is the best
  evidence here that a feature you don't use costs nothing. Two identical
  programs can still time a few percent apart; treat that as noise.

## At a glance

Measured for 0.5.0:

- **DOT:** parsing and validating a 2.7 MB file takes 7.9 ms (about 350 MB/s)
  in a Fast build, or 6.8 ms (about 400 MB/s) with size hints.
- **Memory:** the document takes about 34 bytes per statement, and your source
  is never copied. With an arena, size hints cut the memory for that file from
  37.6 MB to 8.4 MB.
- **Scanners:** the default scalar scanner is faster end to end. The block
  scanner wins on long runs of plain text.
- **Small steps:** with both metering and cancel checks on, parsing takes about
  1.6 times as long.
- **Markup:** about 300 to 430 MB/s for markup full of tags and attributes, and
  much faster for mostly plain text. These are structural-mode parsing numbers.
  Checking Graphviz tag and attribute names afterwards ran at about 1,700 MB/s
  on the test labels.
- **Labels in DOT:** a file with 1,000 small labels is parsed and checked at
  about 150 MB/s, with only 7 allocations (labels in structural mode).

Development measurements for 0.6.0 (unreleased; see
[where the numbers come from](#performance)):

- **DOT and markup.** Parsing and validating the same 2.7 MB DOT file took
  5.73 ms in a Fast build and 8.82 ms in a Small build. On comment-heavy DOT,
  Small builds reached 1,048 MB/s. In Safe builds, cancellable scalar markup
  parsing reached 291 MB/s on CDATA. See
  [parsing and validation in 0.6.0 development](#parsing-and-validation-in-060-development).
- **Graph IR:** building the IR for 10,000 connections took 1.111 ms in a Fast
  build. `{a b} -> {c d}` stays one connection: a 50,000 × 50,000 product keeps
  7,848,888 bytes, not 2.5 billion edges. See [the graph IR](#the-graph-ir).
- **Strings:** an exact check of a 19-byte UTF-8 value took 14.4 ns, with no
  heap allocation. See [standalone strings](#standalone-strings).
- **Optional features:** early outline events, token previews, attribute string
  checks, typed and Graphviz value reads, label port lookup and IR query indexes
  are off or unused by default. When they are off, the measured benchmark
  programs compiled to identical machine code. What they cost when on is in
  [cost of opt-in features](#cost-of-opt-in-features).

## Parse and validate

Measured for 0.5.0 (commit `2ea1311`, Zig 0.16.0).

The [DOT throughput benchmark](../bench/throughput.zig) uses a 2.733 MB file
with 200,000 statements: numbered nodes alternating with `--` edges. Settings
are the defaults. Times include `parseAndValidate` and its allocations into a
fresh arena, but not freeing the arena.

"Hinted" passes exact size hints, taken from the known contents of the file.
The time it would take `measure` to work them out is **not** included.

| Build | Scanner | Growing | Hinted |
| --- | --- | --- | --- |
| Fast | scalar | 7.85 / 348.2 | 6.82 / 400.8 |
| Fast | block | 8.04 / 340.0 | 7.04 / 388.3 |
| Safe | scalar | 8.91 / 306.8 | 7.36 / 371.4 |
| Safe | block | 10.06 / 271.7 | 8.42 / 324.6 |

## Memory

Measured for 0.5.0 (commit `2ea1311`, Zig 0.16.0).

For the same 200,000-statement file. The sizes were the same for both scanners
and both builds:

| What | Size |
| --- | ---: |
| Your source (borrowed, not copied) | 2.733 MB |
| The document | 6.800 MB (34 bytes per statement) |
| Arena memory, no size hints | 37.620 MB |
| Arena memory, exact size hints | 8.400 MB |

The document size doesn't include the source, because the source is never
copied. Arena memory also counts unused space and old copies left behind when
lists grow. It isn't the document's own size, and it isn't the program's total
memory use. See [arenas](MEMORY.md#option-2-an-arena).

Record sizes on this machine: node statement 16 bytes, edge statement 36 bytes,
subgraph 36 bytes, statement entry 8 bytes, nesting frame 116 bytes. Plan memory
for the source, diagnostics, sessions and nesting space separately.

## Type sizes

`@sizeOf` values on this machine (aarch64 macOS). They are the size of each
value itself, not memory used while parsing, and they can differ on other
targets or Zig versions. A [layout test](../tests/layouts.zig) checks the DOT
rows below in all four build modes, so they hold for both 0.5.0 and `main`.

| Type | Debug / Safe | Fast / Small |
| --- | ---: | ---: |
| `dot.Profile(.{}).Session` | 1,128 bytes | 1,120 bytes |
| DOT session with metering and cancellation | 1,192 bytes | 1,184 bytes |
| `dot.lexer.For(.scalar)` | 64 bytes | 56 bytes |
| `dot.lexer.For(.block)` | 152 bytes | 152 bytes |

The second row turns on `.execution = .{ .metering = true, .cancellation = true }`
and leaves every other setting at its default. Session sizes don't include the
source, document buffers, nesting space or diagnostics, which you supply
separately. Use `@sizeOf` on your own profile and target rather than copying
these numbers.

Keeping comments makes the document and storage types a little larger even
when it is off. With comment retention off, no comment records are allocated.
With it on, each comment takes 12 bytes, plus spare room in growing lists
unless you give exact sizes or fixed buffers. The comment text itself is never
copied.

More sizes, the same in Fast and Safe builds. The markup rows were measured for
0.5.0 with Zig 0.16.0:

| Type | Size (bytes) |
| --- | ---: |
| DOT session with run-time settings | 1,424 on `main` (1,408 in 0.5.0) |
| Markup node / attribute | 20 / 20 |
| Markup nesting frame / attribute-key scratch entry | 12 / 8 |
| Markup diagnostic / validation result | 36 / 32 |
| Markup session: default / bounded / run-time settings | 440 / 448 / 528 |
| Markup `Document` | 56 |
| Markup node / attribute view | 64 / 64 |
| Markup root/child iterator / attribute iterator | 64 / 64 |

**Zig 0.17.0 debug and safe builds.** Two list safety locks in the markup
builder add 16 bytes in `debug` and `safe`: default / bounded / run-time
sessions are **456 / 464 / 544 bytes**. With exact closing-tag recovery,
default / bounded are **448 / 456 bytes**. `fast` and `small` keep the sizes
above. These are fixed session costs, not per-node allocations; DOT's session
and scanner sizes are not affected. Other growable builders and workspaces
carry the same per-list locks in `debug` and `safe`. For example, DOT and
markup growable diagnostic bags are 56 bytes instead of 48, and
`markup.ParseResult` is 192 bytes instead of 176.

What adds to these sizes:

- **DOT completeness metadata** adds 40 bytes to the default fixed DOT
  session. Scanner sizes and per-statement records don't change.
- **Closing-tag typo recovery**, on by default, adds 8 bytes to markup sessions
  with fixed settings and 24 bytes to the run-time-settings session. With a
  fixed `closing_tag_recovery = .exact`, the default and bounded sessions are
  432 and 440 bytes; run-time settings keep room for every choice. No choice
  allocates or makes node or attribute records bigger.
- **Markup partial results** add 8 bytes to the run-time-settings session;
  other sessions are unchanged. They make the markup `Document` 56 bytes
  instead of 48, even with partial results off, so views and iterators that
  hold it are 8 bytes bigger too. Copying a view still copies no source or tree and doesn't
  allocate. Node and attribute records are still 20 bytes. Keeping the
  finished part after a failure reuses the same buffers, without allocating.
  Growing buffers keep their spare room after a failure: an owned result holds
  it until `deinit()`, and a workspace keeps it for the next call.
- **DOT partial results and kept label trees** have their own
  [memory costs](EDITORS.md#memory). They add 8 bytes to the default DOT
  session and 56 bytes to run-time-settings sessions, because those must be
  able to keep partial results too. Default node and edge allocations are
  unchanged, and no list of label results is allocated unless label trees are
  kept.

## Scanners

Measured for 0.5.0 (commit `2ea1311`, Zig 0.16.0).

The [lexer benchmark](../bench/lexer.zig) times the DOT scanner on its own, in
a Fast build. Each pattern is repeated 65,536 times. The `long HTML label` row
only measures how fast DOT finds where a `<...>` value ends, not checking what
is inside it.

| Pattern | Source (MB) | Scalar | Block |
| --- | ---: | --- | --- |
| short names and punctuation | 1.114 | 7.22 / 154.3 | 5.65 / 197.2 |
| short names, spaces and line breaks | 0.983 | 2.87 / 342.5 | 2.72 / 361.4 |
| keywords and numbers | 3.670 | 5.90 / 622.0 | 5.85 / 627.4 |
| quoted strings and comments | 2.228 | 2.78 / 801.5 | 4.55 / 489.7 |
| long HTML label | 80.806 | 40.98 / 1,971.8 | 8.62 / 9,374.2 |
| long name | 4.260 | 3.32 / 1,283.1 | 2.06 / 2,067.9 |

The block scanner wins on long runs, but scalar wins on quoted strings and
comments. A faster scanner alone doesn't mean a faster parse overall: end to
end, scalar is faster (see [parse and validate](#parse-and-validate)). Scalar
stays the default; see [two scanners](EXECUTION.md#two-scanners).

## Step-by-step sessions

Measured for 0.5.0 (commit `2ea1311`, Zig 0.16.0).

The [session benchmark](../bench/session.zig) parses 200,000 `a;` statements
(0.400 MB) in a fixed-buffer session with the scalar scanner, without
validation. Metered sessions spend 256 credits per `advance` call; the others
use `run()`.

| Metering | Cancellation | Fast | Safe | Cancel checks |
| --- | --- | --- | --- | ---: |
| off | off | 3.28 / 122.0 | 3.80 / 105.3 | 0 |
| on | off | 4.06 / 98.5 | 4.23 / 94.6 | 0 |
| off | on | 4.83 / 82.8 | 4.80 / 83.3 | 1,400,016 |
| on | on | 5.15 / 77.7 | 5.12 / 78.1 | 1,405,484 |

The cancel callback counts how often it is called but never asks to stop. So
these numbers show the cost of checking, not how quickly a cancel takes
effect. Your own callback's work adds to it. Setting up the session and its
memory isn't timed.

### Cancellation intervals

> **Unreleased.** Not in 0.5.0.

Measured during 0.6.0 development (Zig 0.16.0, October 2026).

The [interval benchmark](../bench/cancellation.zig) covers intervals 1, 4, 16,
64 and 256, both parsers and both scanners, fixed and run-time settings, and
metering on and off. It uses dense 30,000-statement inputs (DOT 0.210 MB,
markup 0.300 MB) and 1.350 MB of long quoted or text content. Markup uses
structural mode, and validation isn't timed. Buffers and session setup are
outside the timing. Each case warms up for at least 150 ms, then takes the
median of nine samples; the tables use the median of three interleaved runs.
Metered calls grant 4,096 credits. The callback counts checks and never asks
to stop.

**What a larger interval changes.** The work credits are the same at every
interval; only the number of cancel checks changes. For dense DOT, intervals 1
and 64 made 600,161 and 9,522 checks for the same **600,015 credits**. Dense
markup made 480,153 and 7,618 checks for **480,036 credits**. The extra checks
come from checking on entry to each call. The interval adds no heap allocation,
no per-record storage, and doesn't change session sizes.

Markup throughput against interval 1 in the same build (geometric mean across
both inputs, fixed and run-time settings, metering on and off; higher is
faster):

| Markup scanner | Build | 4 | 16 | 64 | 256 |
| --- | --- | ---: | ---: | ---: | ---: |
| scalar | Fast | +6.3% | +5.7% | +9.4% | +10.5% |
| scalar | Safe | +3.8% | +3.3% | +5.2% | +6.5% |
| block | Fast | +4.9% | +4.5% | +4.6% | +4.8% |
| block | Safe | +2.2% | +2.7% | +2.2% | +4.4% |

Markup timings, Fast build, scalar scanner, fixed settings, metered:

| Input | Interval 1 | Interval 64 |
| --- | --- | --- |
| Markup dense | 1.567 / 191.5 | 1.403 / 213.9 |
| Markup long text | 4.017 / 336.0 | 3.734 / 361.5 |

There are no DOT timings for intervals above 1 yet. Results depend on which
other settings are compiled into the same program, so measure your own
application.

Interval **1 stays the default**. Larger intervals trade responsiveness for
fewer checks; they neither increase work budgets nor guarantee faster parsing.
See the [interval contract](EXECUTION.md#cancellation-interval).

## Compile-time and run-time settings

Measured for 0.5.0 (commit `2ea1311`, Zig 0.16.0).

The [settings benchmark](../bench/policies.zig) parses three files into fixed
buffers, without validation:

- `nodes`: 50,000 lines of `a;` (0.150 MB)
- `edges`: 50,000 lines of `a -> b;` (0.400 MB)
- `subgraph ends`: 50,000 lines of `{a;} -> {b;};` (0.700 MB)

Each is parsed with four kinds of settings:

- `fixed` uses compile-time settings.
- `runtime_baseline` turns on run-time settings but changes nothing.
- `runtime_override` passes the same scanner choice as a run-time setting.
- `runtime_partial` also turns on [partial results](EDITORS.md#keep-the-finished-part-of-a-dot-file)
  at run time.

Fast build:

| Scanner | Settings | `nodes` | `edges` | `subgraph ends` |
| --- | --- | --- | --- | --- |
| scalar | fixed | 0.835 / 179.7 | 1.551 / 257.9 | 6.361 / 110.0 |
| scalar | runtime_baseline | 0.944 / 158.9 | 1.767 / 226.4 | 6.666 / 105.0 |
| scalar | runtime_override | 0.946 / 158.6 | 1.772 / 225.7 | 6.638 / 105.5 |
| scalar | runtime_partial | 0.952 / 157.6 | 1.771 / 225.9 | 6.740 / 103.9 |
| block | fixed | 0.858 / 174.8 | 1.687 / 237.1 | 6.309 / 111.0 |
| block | runtime_baseline | 1.345 / 111.5 | 2.779 / 143.9 | 9.150 / 76.5 |
| block | runtime_override | 1.333 / 112.5 | 2.777 / 144.0 | 9.154 / 76.5 |
| block | runtime_partial | 1.357 / 110.5 | 2.783 / 143.7 | 9.224 / 75.9 |

Safe build:

| Scanner | Settings | `nodes` | `edges` | `subgraph ends` |
| --- | --- | --- | --- | --- |
| scalar | fixed | 0.972 / 154.3 | 1.667 / 240.0 | 7.179 / 97.5 |
| scalar | runtime_baseline | 1.003 / 149.6 | 1.857 / 215.4 | 7.461 / 93.8 |
| scalar | runtime_override | 1.000 / 150.0 | 1.851 / 216.1 | 7.428 / 94.2 |
| scalar | runtime_partial | 1.016 / 147.6 | 1.871 / 213.8 | 7.419 / 94.4 |
| block | fixed | 1.183 / 126.8 | 2.003 / 199.7 | 7.765 / 90.1 |
| block | runtime_baseline | 1.223 / 122.7 | 2.384 / 167.8 | 8.368 / 83.7 |
| block | runtime_override | 1.222 / 122.8 | 2.387 / 167.6 | 8.314 / 84.2 |
| block | runtime_partial | 1.235 / 121.5 | 2.402 / 166.5 | 8.369 / 83.6 |

These time the whole parse, not just the cost of reading the settings. Each
row is compiled differently, so part of the difference is just different
machine code. The files are small, so this can't tell you the cost of run-time
settings in general. Measure the settings and files you actually use.

## Subgraphs

Measured for 0.5.0 (commit `2ea1311`, Zig 0.16.0).

The [subgraph benchmark](../bench/subgraphs.zig) parses empty subgraphs into
fixed buffers with the scalar scanner. Each `{}` is two bytes, plus eight bytes
for the surrounding graph. `siblings` puts them side by side; `nested` puts
each one inside the previous one.

| Shape | Count | Fast | Safe | Document (MB) | Nesting space (bytes) |
| --- | ---: | --- | --- | ---: | ---: |
| siblings | 1,000 | 0.029 / 69.2 | 0.028 / 71.7 | 0.044 | 116 |
| nested | 1,000 | 0.029 / 69.2 | 0.033 / 60.8 | 0.044 | 116,000 |
| siblings | 10,000 | 0.290 / 69.0 | 0.310 / 64.5 | 0.440 | 116 |
| nested | 10,000 | 0.307 / 65.2 | 0.341 / 58.7 | 0.440 | 1,160,000 |
| siblings | 100,000 | 2.930 / 68.3 | 3.169 / 63.1 | 4.400 | 116 |
| nested | 100,000 | 3.081 / 64.9 | 3.481 / 57.5 | 4.400 | 11,600,000 |

Deep nesting can't overflow the call stack, but it does need nesting space for
every open level. 100,000 nested subgraphs need **11.6 MB** of nesting space,
on top of the 4.4 MB document. Setting up that memory isn't timed, and an
allocator that grows as it goes may use more at its peak.

## Markup on its own

Measured for 0.5.0 (commit `2ea1311`, Zig 0.16.0).

The [markup benchmark](../bench/markup.zig) parses markup into fixed buffers of
exactly the right size, with compile-time settings in structural mode. Parsing
in Graphviz mode, the default since 0.5.0, hasn't been timed; its name checks
are timed under [Graphviz vocabulary checks](#graphviz-vocabulary-checks). Times
don't include sizing or setting up the buffers, or any validation.

| Fixture | Source (MB) | Fast, scalar | Fast, block | Safe, scalar | Safe, block |
| --- | ---: | --- | --- | --- | --- |
| flat | 0.200 | 0.575 / 347.8 | 0.601 / 332.5 | 0.638 / 313.3 | 0.668 / 299.5 |
| mixed | 0.750 | 2.344 / 319.9 | 2.568 / 292.0 | 2.553 / 293.8 | 2.672 / 280.6 |
| text | 1.000 | 0.567 / 1,764.5 | 0.080 / 12,466.8 | 0.725 / 1,380.0 | 0.079 / 12,717.8 |
| deep | 0.070 | 0.236 / 296.6 | 0.253 / 276.9 | 0.263 / 266.1 | 0.281 / 249.1 |
| attributes | 1.100 | 3.256 / 337.9 | 3.427 / 321.0 | 3.434 / 320.3 | 3.619 / 304.0 |
| duplicates | 1.100 | 3.232 / 340.4 | 3.447 / 319.1 | 3.445 / 319.3 | 3.657 / 300.8 |
| references | 1.700 | 3.926 / 433.0 | 4.090 / 415.7 | 4.170 / 407.6 | 4.241 / 400.8 |
| attribute_references | 1.800 | 4.149 / 433.8 | 4.167 / 432.0 | 4.178 / 430.9 | 4.281 / 420.5 |
| comments | 1.400 | 1.199 / 1,167.4 | 1.100 / 1,273.1 | 1.330 / 1,052.8 | 1.214 / 1,153.0 |
| cdata | 1.550 | 1.505 / 1,029.7 | 1.425 / 1,087.9 | 1.705 / 909.3 | 1.579 / 981.4 |
| prose | 1.835 | 0.996 / 1,843.2 | 0.284 / 6,470.4 | 1.378 / 1,331.2 | 0.317 / 5,795.5 |
| long_names | 0.655 | 0.247 / 2,647.9 | 0.095 / 6,919.1 | 0.334 / 1,960.6 | 0.115 / 5,706.3 |
| long_values | 1.965 | 1.109 / 1,771.4 | 0.304 / 6,457.9 | 1.528 / 1,285.8 | 0.332 / 5,914.6 |

The fixture names match the benchmark source:

- Most fixtures repeat an item 50,000 times. `prose`, `long_names` and
  `long_values` repeat theirs 5,000 times.
- `deep` is 10,000 nested elements, and `text` is one million bytes of plain
  text.
- `mixed` repeats `<a><b/>text</a>`.
- `attributes` and `duplicates` have three attributes per element. Parsing
  keeps both copies of a duplicate.
- References are checked for form only. They aren't expanded or looked up.

### Memory

The document and nesting space for each fixture. They were the same for both
scanners and both builds. They don't include the source, session state,
diagnostics, validation scratch or allocator overhead, and they aren't the peak
of a growing allocation.

| Fixture | Nodes | Attributes | Document (bytes) | Nesting space (bytes) |
| --- | ---: | ---: | ---: | ---: |
| flat | 50,000 | 0 | 1,000,000 | 12 |
| mixed | 150,000 | 0 | 3,000,000 | 24 |
| text | 1 | 0 | 20 | 0 |
| deep | 10,000 | 0 | 200,000 | 120,000 |
| attributes | 50,000 | 150,000 | 4,000,000 | 12 |
| duplicates | 50,000 | 150,000 | 4,000,000 | 12 |
| references | 100,000 | 0 | 2,000,000 | 12 |
| attribute_references | 50,000 | 50,000 | 2,000,000 | 12 |
| comments | 50,000 | 0 | 1,000,000 | 0 |
| cdata | 50,000 | 0 | 1,000,000 | 0 |
| prose | 10,000 | 0 | 200,000 | 12 |
| long_names | 5,000 | 0 | 100,000 | 12 |
| long_values | 5,000 | 5,000 | 200,000 | 12 |

### Execution options

Fast build, scalar scanner, on the `attributes` and `prose` fixtures:

| How it runs | `attributes` | `prose` |
| --- | --- | --- |
| fixed | 3.256 / 337.9 | 0.996 / 1,843.2 |
| runtime_baseline | 3.287 / 334.7 | 0.991 / 1,852.6 |
| runtime_override | 3.263 / 337.1 | 0.949 / 1,933.9 |
| count_only | 2.865 / 383.9 | 0.937 / 1,958.6 |
| cancellable | 6.070 / 181.2 | 6.091 / 301.2 |

- `runtime_baseline` and `runtime_override` use the same settings as `fixed`,
  passed at run time.
- `count_only` runs `measureIn`. It keeps no tree, but still needs nesting
  space.
- `cancellable` checks a cancel callback that never asks to stop. Metering
  stays off.
- The rows that keep a tree use the same memory as the table above.

### Validation on its own

Optional checks on a document that is already parsed, with compile-time
settings and scratch arrays set up in advance. Parsing, and storing or printing
diagnostics, are not timed. These fixtures are separate from the parsing ones.

| Check | Source (MB) | Fast | Safe | Scratch (bytes) |
| --- | ---: | --- | --- | ---: |
| Duplicate attributes | 1.100 | 0.922 / 1,193.1 | 1.431 / 768.7 | 24 |
| ASCII names | 1.400 | 1.514 / 924.7 | 1.876 / 746.1 | 0 |
| Unicode names | 1.100 | 1.020 / 1,078.9 | 1.395 / 788.6 | 0 |
| Reference list | 1.250 | 1.343 / 930.5 | 1.515 / 825.2 | 0 |
| Encoding, ASCII text in UTF-8 | 0.500 | 0.117 / 4,284.3 | 0.127 / 3,929.7 | 0 |
| Encoding, Unicode text in UTF-8 | 0.600 | 0.670 / 895.5 | 0.735 / 816.2 | 0 |
| Encoding, invalid UTF-8 | 0.350 | 0.366 / 956.7 | 0.513 / 682.4 | 0 |
| All checks together | 1.200 | 2.727 / 440.1 | 3.372 / 355.8 | 16 |

- The duplicate fixture has 50,000 repeated keys.
- Name checks use the XML 1.0 rules. The reference check uses the five XML
  names (`amp`, `lt`, `gt`, `quot`, `apos`).
- The encoding rows use `invalid_encoding` on UTF-8 input.
- "All checks together" turns on names, references, the encoding check and
  duplicate keys.
- Findings in the invalid inputs are counted and thrown away, not stored.

### Checking markup that failed to parse

[`validateSourceIn`](MARKUP.md#checking-a-fragment-that-failed-to-parse) checks
the parts it can recognise, without building a tree. This is the
`--scopes-only` run. Each fixture repeats an item 10,000 times and reports
20,000 validation errors.

| Fixture | Source (MB) | Fast, scalar | Safe, scalar | Scratch (bytes) |
| --- | ---: | --- | --- | ---: |
| complete | 0.260 | 1.093 / 237.9 | 1.301 / 199.8 | 72 |
| bad_closer | 0.300 | 1.118 / 268.2 | 1.307 / 229.6 | 72 |
| bad_header | 0.360 | 1.562 / 230.4 | 1.874 / 192.1 | 72 |

- `complete`: every tag is finished, though attributes and references still
  have errors.
- `bad_closer`: closing tags are wrong, but every tag can still be checked on
  its own. This says nothing about whether the tags nest correctly.
- `bad_header`: some tags are cut off, so checking skips ahead and reports that
  it couldn't check everything.

Don't compare these with full-document validation times; they do different
work.

### Graphviz vocabulary checks

This is the `--graphviz-only` run. It validates an already parsed document in
each mode, with duplicate checking on in both. Parsing and storing diagnostics
aren't timed.

- `tables`: 10,000 copies of a small valid Graphviz table, with `<TABLE>`,
  `<TR>`, `<TD>`, `<B>` and `<BR>` and their attributes.
- `invalid`: 10,000 copies of an unknown element and two disallowed
  attributes. Graphviz mode reports three errors per copy.

| Input | Mode | Settings | Source (MB) | Fast | Safe | Scratch (bytes) |
| --- | --- | --- | ---: | --- | --- | ---: |
| tables | structural | fixed | 0.980 | 0.142 / 6,898.6 | 0.228 / 4,303.6 | 16 |
| tables | structural | run-time | 0.980 | 0.143 / 6,854.8 | 0.230 / 4,259.0 | 16 |
| tables | graphviz | fixed | 0.980 | 0.575 / 1,705.3 | 0.772 / 1,270.1 | 16 |
| tables | graphviz | run-time | 0.980 | 0.658 / 1,489.0 | 0.913 / 1,073.0 | 16 |
| invalid | structural | fixed | 0.380 | 0.034 / 11,066.5 | 0.063 / 6,056.1 | 0 |
| invalid | structural | run-time | 0.380 | 0.035 / 10,728.7 | 0.068 / 5,625.3 | 0 |
| invalid | graphviz | fixed | 0.380 | 0.256 / 1,484.4 | 0.361 / 1,052.3 | 0 |
| invalid | graphviz | run-time | 0.380 | 0.340 / 1,119.2 | 0.469 / 809.8 | 0 |

- Each element and attribute is looked up with a few short comparisons. The
  checks keep nothing extra in the document and allocate nothing themselves.
- Validating a document still walks its elements and attributes once.
  Duplicate checking costs what it did before.
- `validateSource` needs no buffer for tags when duplicate checking is off.
- A profile fixed at compile time to structural mode leaves the Graphviz checks
  and case-insensitive matching out of the program. A profile with run-time
  settings includes both modes, which makes the program larger.
- Validation still can't run in small steps. Cancelling and stopping work as
  before.

## DOT with label checking

Measured for 0.5.0 (commit `2ea1311`, Zig 0.16.0).

The [composition benchmark](../bench/composition.zig) uses a DOT profile with
the markup parser bound as its
[label checker](LABELS.md#check-every-label-while-parsing), in structural mode,
and calls `parseAndValidate`. Times include parsing the DOT, checking the labels,
validating, and freeing the result. Both parsers use the scanner shown.
Diagnostics are thrown away.

The benchmark covers both fixed and run-time settings for both parsers, labelled
`fixed` and `runtime` in its output. The table below uses fixed settings.

- `plain`: 1,000 nodes and no labels. The label checker is bound but has
  nothing to do.
- `labels`: 1,000 labels of `<b x='1' y='2'>t</b>`.
- `invalid`: 1,000 labels, each with a repeated attribute and a wrong closing
  tag. The DOT itself is fine, but the file as a whole is invalid.
- `large_first`: one label with 10,000 elements, followed by 50,000 plain
  nodes.

| Fixture | Scanner | Source (bytes) | Fast | Safe | Peak (bytes) | Allocations / resizes / remaps |
| --- | --- | ---: | --- | --- | ---: | --- |
| plain | scalar | 2,010 | 0.024 / 84.2 | 0.024 / 82.7 | 27,064 | 2 / 0 / 19 |
| plain | block | 2,010 | 0.026 / 77.7 | 0.029 / 70.1 | 27,064 | 2 / 0 / 19 |
| labels | scalar | 32,010 | 0.216 / 148.2 | 0.228 / 140.1 | 44,260 | 7 / 0 / 29 |
| labels | block | 32,010 | 0.247 / 129.7 | 0.280 / 114.4 | 44,260 | 7 / 0 / 29 |
| invalid | scalar | 35,010 | 0.305 / 114.6 | 0.338 / 103.7 | 44,404 | 8 / 0 / 29 |
| invalid | block | 35,010 | 0.345 / 101.6 | 0.385 / 91.0 | 44,404 | 8 / 0 / 29 |
| large_first | scalar | 140,029 | 1.313 / 106.7 | 1.354 / 103.4 | 1,670,604 | 5 / 0 / 55 |
| large_first | block | 140,029 | 1.396 / 100.3 | 1.543 / 90.8 | 1,670,604 | 5 / 0 / 55 |

**Peak** is the most memory the library had asked for at any one moment
during a call, measured with a separate counting allocator. It doesn't include
the source, the allocator's own bookkeeping or the copies it makes while
resizing, or the program's total memory use. The last column counts calls to
the allocator, not requests to the operating system.

The label checker's buffers can stay allocated while DOT's own buffers grow;
`large_first` tests exactly that. After each call, the counting allocator
confirms that everything was freed.

<a id="scanner-and-validation-updates"></a>

## Parsing and validation in 0.6.0 development

> **Unreleased.** Not in 0.5.0.

Newer numbers for the DOT and markup parsers, measured with Zig 0.17.0 while
0.6.0 was being built. Unlike the 0.5.0 sections above, they include Small
builds.

### DOT parsing

Measured during 0.6.0 development (commit `01b0a8e`, Zig 0.17.0, November 2026).

The inputs are those of the 0.5.0 tables: the 2,733,345-byte file from
[parse and validate](#parse-and-validate), 200,000 node statements in a fixed
[session](#step-by-step-sessions) (metered sessions get 256-credit grants), and
100,000 empty [subgraphs](#subgraphs). Five alternating runs in each build;
each value is the median of the runs' medians. Small session runs warm up with
40 parses, then time 15. Building the source isn't timed. Milliseconds:

| Workload | Fast | Safe | Small |
| --- | ---: | ---: | ---: |
| Parse and validate, growing buffers | 5.73 | 6.75 | 8.82 |
| Parse and validate, exact size hints | 4.85 | 5.33 | 7.85 |
| Plain fixed session | 2.19 | 2.61 | 4.61 |
| Metered fixed session | 3.60 | 3.79 | 6.49 |
| Metered and cancellable fixed session | 4.17 | 4.33 | 7.65 |
| 100,000 sibling subgraphs | 2.411 | 2.854 | 3.811 |
| 100,000 nested subgraphs | 2.569 | 3.095 | 3.376 |

Memory, session sizes and cancel-check counts are the same as in the 0.5.0
tables. The document takes 6,800,000 bytes, and arena capacity is
37,620,470 bytes with growing buffers or 8,400,148 bytes with hints. Plain
fixed sessions are 1,120 bytes in Fast and Small and 1,128 in Safe. The
cancellable session makes 1,400,016 cancel checks, or 1,405,484 when it is also
metered.

### Comment-heavy DOT in Small builds

Measured during 0.6.0 development (commit `887bb71`, Zig 0.17.0, December 2026).

A comment-heavy DOT input of 100,000 statements (8.59 MB), Small build, with
the process order rotated between runs:

| Storage | MB/s |
| --- | ---: |
| Growable | 1,048.2 |
| Fixed | 1,033.5 |

### Markup parsing in Safe builds

Measured during 0.6.0 development (commit `680f802`, Zig 0.17.0, December 2026).

Structural mode into fixed buffers, Safe build, with the 13 fixtures of
[markup on its own](#markup-on-its-own). "Cancellable" checks a cancel callback
that never asks to stop. Medians of five processes; the "all 13 fixtures" rows
are geometric means across the fixtures:

| Scanner | Input | MB/s |
| --- | --- | ---: |
| Scalar | All 13 fixtures | 724.1 |
| Block | All 13 fixtures | 996.3 |
| Cancellable scalar | All 13 fixtures | 246.1 |
| Cancellable block | All 13 fixtures | 537.4 |
| Block | `long_names`: 5,000 elements with 128-byte names | 6,524.2 |
| Cancellable scalar | `cdata`: 1.55 MB of CDATA | 290.9 |

Results vary with the other profiles compiled into the same program, so
measure the build you ship.

### Markup validation

Measured during 0.6.0 development (commit `887bb71`, Zig 0.17.0, December 2026).

Checks on a document that is already parsed, Fast build. The first three rows
use the inputs of [validation on its own](#validation-on-its-own); the last is
a valid Graphviz table with 10,000 rows, checked with the default Graphviz
rules:

| Check | Input | Fast, ms |
| --- | --- | ---: |
| Encoding | 0.500 MB of ASCII text in UTF-8 | 0.016 |
| Encoding | 0.600 MB of multibyte UTF-8 | 0.550 |
| All checks together, with run-time settings | 1.200 MB | 2.679 |
| Default Graphviz checks | 10,000-row table | 1.604 |

The UTF-8 encoding check skips plain ASCII eight bytes at a time, never past
the end of the checked range or the next cancel check.

## Standalone strings

> **Unreleased.** Not in 0.5.0.

The [string processor](STRINGS.md) checks one value at a time: its encoding,
and optionally rules such as equality. It never allocates, and it never copies
or decodes the value into a buffer.

### Equality checks

Measured during 0.6.0 development (commit `608038f`, Zig 0.16.0, October 2026).

[`bench/string.zig`](../bench/string.zig) (`bench-string`), Fast build: each
cell is the median of three runs; each run uses seven measured batches after
two warm-ups. Source allocation is outside timing. Each call checks the
encoding, runs the equality check and consumes the result with a discard sink.
Profiles compile UTF-8, UTF-16 and UTF-32 readers, with fixed settings. Case
folding is on only in the folding columns.

For the same logical value, `Straße 中文 😀`:

| Source encoding | Physical bytes | Exact, ns/value (MB/s) | Unicode folding, ns/value (MB/s) |
| --- | ---: | ---: | ---: |
| UTF-8 | 19 | 14.4 (1,319) | 119.3 (159) |
| UTF-16LE | 24 | 55.5 (432) | 116.8 (205) |
| UTF-32LE | 44 | 40.6 (1,084) | 102.5 (429) |

MB/s counts physical bytes, so wider encodings can't be compared by throughput
alone; compare ns/value too. For the seven-byte ASCII value `Seattle`, UTF-8
exact checking took about 7.2 ns/value and folding 40.5 ns/value. On a
4,200-byte ASCII value, exact checking took about 235 ns/value
(17,895 MB/s), using the standard validator's ASCII fast path and a byte
comparison. Folding took about 25 µs/value, with large run-to-run variation
(19–29 µs). These microbenchmarks are not guarantees for arbitrary text or for
work that produces many diagnostics.

The same equality check bound as a custom validator does the same work, but
its code and timing can differ: for the 19-byte UTF-8 value it took about
17.6 ns/value, against 14.4 ns for the built-in one. Membership checks, run-time
settings, callbacks and kept diagnostics depend on their configuration and
aren't covered by this table.

**Memory.** The processor and comparators make **no** heap allocations. The
source stays borrowed, and there is no tree or decoded or folded copy. On this
target `Result` is 24 bytes and the default diagnostic is 72 bytes; custom
details can make diagnostics larger. Growable diagnostic bags and your own
callbacks can allocate. Folding uses small fixed buffers (three Unicode scalars
per side) plus cursors, not scratch that grows with the input.

### Code size

Measured during 0.6.0 development (Zig 0.16.0, October 2026).

Consumed, stripped Wasm32 `ReleaseSmall` probes, without console printing:

| Probe | Module bytes | Unicode folding table |
| --- | ---: | --- |
| Exact UTF-8 equality | 3,240 | absent |
| ASCII-insensitive equality | 3,370 | absent |
| Unicode-folded equality | 10,247 | present |
| Check other than comparison, with folding allowed but unused | 2,833 | absent |

Only the Unicode-folded probe keeps the folding table. `zig build check-wasm`
(needs Node; also part of `zig build check`) runs the probes' exports and
checks which probes keep the table; it doesn't check their size.
`zig build string-size-probes` installs the probes so you can measure them.

### Metering and cancellation

Measured during 0.6.0 development (Zig 0.16.0, October 2026).

**The default check** (encoding only; no rules, metering or cancellation) keeps
bulk encoding validation and has no session state or counters. Time per value:

| Input | Fast | Safe | Small |
| --- | ---: | ---: | ---: |
| 7-byte ASCII | 4.28 ns | 5.02 ns | — |
| 19-byte Unicode | 8.63 ns | 10.12 ns | — |
| 4,200-byte ASCII | 79.78 ns | 79.74 ns | 87.19 ns |

The 7- and 19-byte rows used 15 measured batches after four warm-ups; the
4,200-byte row used nine batches after two warm-ups, one million calls per
batch. With exact equality on but metering and cancellation off, the
4,200-byte check took 251.31 ns (Fast) and 312.18 ns (Safe).

**Sessions** ([metering and cancellation](STRINGS.md#metering-cancellation-and-sessions)) are opt-in. The
[session benchmark](../bench/string_sessions.zig) (`bench-string-sessions`)
uses the median of three runs, each with seven measured batches after two
warm-ups. Times include setting up the session, running it and consuming the
result. Inputs are allocated outside timing, diagnostics are thrown away, and
values use exact UTF-8 equality. 4,200-byte ASCII input, Fast build:

| Execution | µs | Session bytes |
| --- | ---: | ---: |
| Unmetered one-shot | 0.257 | none |
| Metered, budget 1 | 46.63 | 128 |
| Metered, budget 64 | 1.96 | 128 |
| Session run to completion | 2.03 | 128 |
| Budget 64, cancellation interval 1 | 46.74 | 152 |
| Budget 64, cancellation interval 64 | 2.33 | 152 |
| Budget 1, run-time settings | 51.11 | 256 |
| Budget 64, run-time settings | 2.55 | 256 |
| Budget 1, Equals bound as custom | 47.58 | 128 |
| Budget 64, Equals bound as custom | 1.95 | 128 |
| Budget 64, step-only custom equality | 33.84 | 128 |
| Budget 64, two-candidate membership | 2.28 | 136 |

In a Safe build the same input took 61.31 µs at budget 1, 68.09 µs at budget 1
with run-time settings, and 2.47 µs at budget 64. The seven-byte value at
budget 1 took 92.4 ns (Fast) and 128.0 ns (Safe).

Unicode input, µs:

| Contents | Fast, budget 1 | Fast, budget 64 | Safe, budget 64 |
| --- | ---: | ---: | ---: |
| 1,216-byte mixed Unicode | 11.27 | 11.44 | 12.67 |
| 384-byte Chinese | 2.87 | 2.92 | 3.27 |
| 256-byte emoji | 1.55 | 1.55 | 1.46 |
| 1,728-byte mostly ASCII with Chinese | 19.11 | 4.70 | 5.31 |

Why budget 64 is so much faster on ASCII: metered checking takes 16 ASCII
steps at a time and charges all 16 credits. It never goes past the
remaining budget or the next cancel check, so budget 1 and cancellation
interval 1 still go one step at a time. Dense Unicode and case folding always
go one step at a time, so metering stays much slower than unmetered checking
there. With both metering and cancellation off, no step counting happens at
all.

The seven-byte and 4,200-byte inputs cost 26 and 12,605 credits, whatever the
budget or cancellation interval. On the large value, interval 1 made 12,605
cancel checks and interval 64 made 197. Preparing run-time settings is
included in the timings but isn't charged as credits. Session size is a fixed
payload you own, not total stack use or RSS; custom states and folding can make
it larger. There are no processor heap allocations.

**Compiling many profiles together.** In a program that compiles many string
profiles at once, single cases can move by several percent between builds
even when the code they run is unchanged. Measure the combination you ship.

### Scanning DOT quotes, then checking the contents

Measured during 0.6.0 development (commit `16935f8`, Zig 0.16.0, October 2026).

`zig build bench-string-passthrough -Doptimize=fast` uses the **actual DOT
lexer** to scan one quoted name up to the end of the input, then optionally
hands the borrowed contents to the string processor. Every timed variant calls
the same scanner. This simulates the hand-off; it isn't the real DOT
integration. There is no tree, escape decoding, concatenation or kept
diagnostics. The inputs have no escapes or concatenations, so the raw and
logical contents are the same without a copy.

Median of three runs; each run has nine measured batches after two warm-ups
and alternates the variant order. Compiling and allocating the input are
outside timing. The default scalar scanner, Fast build:

| UTF-8 contents | Scan only | Scan + encoding | Scan + encoding/equality | Scan + metered encoding/equality, budget 64 |
| --- | ---: | ---: | ---: | ---: |
| 7-byte ASCII | 10.13 ns | 14.89 ns | 18.47 ns | 89.06 ns |
| 19-byte Unicode | 13.40 ns | 23.32 ns | 29.43 ns | 182.25 ns |
| 4,200-byte ASCII | 1.409 µs | 1.515 µs | 1.671 µs | 3.501 µs |
| 1,216-byte Unicode | 0.560 µs | 0.997 µs | 1.379 µs | 10.228 µs |

The ASCII inputs are `Seattle` and repeated `The quick brown fox. `; the
Unicode inputs are `Straße 中文 😀` once or repeated 64 times. Exact comparisons
match the whole value, without case folding. All processor paths are
allocation-free and use fixed settings, with cancellation off.

For the 4,200-byte ASCII contents these are about
**2,980 / 2,773 / 2,513 / 1,200 MB/s** (content bytes, excluding the two
quotes, which are still scanned in the timed work). Unmetered encoding and
equality add about 19% over scanning; metered equality takes about 2.5 times
the scan time. Long-ASCII scan medians varied from 1.332 to 1.929 µs across
runs, so treat these as rough hot-buffer measurements, not whole-file
throughput.

The opt-in block scanner, same harness:

| Contents | Block scan only | Block scan + encoding/equality | Block scan + metered encoding/equality |
| --- | ---: | ---: | ---: |
| 7-byte ASCII | 31.26 ns | 38.11 ns | 109.48 ns |
| 19-byte Unicode | 32.48 ns | 46.16 ns | 201.73 ns |
| 4,200-byte ASCII | 1.664 µs | 1.951 µs | 3.828 µs |
| 1,216-byte Unicode | 0.506 µs | 1.375 µs | 10.190 µs |

Scanning does look at the bytes for quotes, escapes and DOT's own rules, but it
is **not encoding validation**: the harness checks that a quoted `0xff` passes
the scanner and fails the string processor's encoding check. If you already
have the bounded contents, keeping that span needs no second scan; don't scan
twice. These figures can't predict whole DOT parse times.

## Attribute string processing

> **Unreleased.** Not in 0.5.0.

Measured during 0.6.0 development (Zig 0.16.0, October 2026).

DOT and markup can [pass chosen attribute values to the string
processor](STRINGS.md#attribute-processing-in-dot-and-markup) while parsing.
[`bench/string_integration.zig`](../bench/string_integration.zig)
(`bench-string-integration`) times whole documents: parsing, validation,
allocation and freeing are included, building the source isn't, and
diagnostics are thrown away. Each process takes nine timed batches after three
warm-ups.

**With no string check selected,** including a bound string processor that only
passes values through, the profile is the same type as the plain DOT or markup
profile; tests check this. The `host-defaults` benchmark programs compiled to
identical machine code with and without the feature, in Fast, Safe and Small.
A program that compiles both checked and unchecked profiles has a different
code layout, so measure your own combination, especially in Small builds.

**With checks on,** each document has 2,000 selected `label` values and 2,000
attributes that are left alone. The selected check verifies the logical
encoding and exact equality; markup uses structural mode. For long ASCII
values (4,654,007 source bytes for DOT, 4,660,013 for markup), three
alternating runs:

| Build | DOT | Markup |
| --- | --- | --- |
| Fast | 8.226 / 565.76 | 6.548 / 711.68 |
| Safe | 9.597 / 484.93 | 7.932 / 587.49 |
| Small | 13.173 / 353.30 | 11.761 / 396.21 |

Checks are not free: each check can read the value again. Unchanged ASCII runs
are checked 16 steps at a time, with the same credits, without crossing a
budget or cancel check. References, escapes, case-folding expansions and short
values are checked one step at a time.

**Memory.** Routing and the built-in checks add no heap storage and no decoded
copy, only fixed-size state. Allocation probes gave the same number of
allocator requests and the same requested bytes with checks off,
pass-through only, and checks on: 3 allocations and 147,632 bytes for every
DOT fixture, 4 and 138,228 for every markup fixture. Bound equality sessions
are 344 bytes for plain readers and 464 bytes for DOT and markup readers. This
isn't a peak-stack or RSS measurement; kept diagnostics and your own callbacks
have their own costs.

To compare two revisions on your machine, use
`zig build perf-string -- --suites host-defaults,integration` (see
[one-command string comparison](#one-command-string-comparison)).

## Names, outline events and previews

> **Unreleased.** Not in 0.5.0.

Event features for tools such as editors: binding names the parser has already
checked, the opt-in early outline events, previews of unfinished tokens, and
delimiter events with commit extents and coverage. See [events](EVENTS.md).

### Parser-recognized names

Measured during 0.6.0 development (commit `75ce950`, Zig 0.16.0, October 2026).

`zig build bench-identifiers -Doptimize=fast` (and `safe` / `small`). Each
input has 10,000 node statements and 1,000 different names. An event consumer
builds a hash-based index of name references, without a syntax tree. Building
the source and reserving equal tables are outside timing. Numbers are medians
of nine alternating samples of four parses.

| Name spelling | Fast, checked → trusted | Safe, checked → trusted | Small, checked → trusted |
| --- | ---: | ---: | ---: |
| Quoted | 0.647 → 0.460 ms | 0.728 → 0.502 ms | 1.254 → 0.776 ms |
| Concatenated | 0.944 → 0.639 ms | 1.029 → 0.700 ms | 1.621 → 1.029 ms |
| Unicode quoted | 0.914 → 0.647 ms | 0.981 → 0.677 ms | 1.651 → 1.001 ms |
| Long quoted (10.36 MB input) | 23.818 → 14.421 ms | 23.689 → 14.442 ms | 37.271 → 17.417 ms |

"Checked" re-checks each name's spelling with the standalone helpers.
"Trusted" binds the name the parser delivered with
`identifier.fromName(source, name)`, which skips the repeated syntax check but
still hashes and compares the logical value. Across all six inputs (also bare
and escaped names), parsing plus indexing took 24–40% less time in Fast, 29–40%
in Safe and 33–53% in Small. This is an indexing result, **not** a speedup of
ordinary parsing. Both paths reserved 43,032 bytes in one allocation for the
index and allocated nothing while parsing. A `Name` handle is 8 bytes, the same
as a `Span`, and adds no parser, event or document storage.

#### Linking the lexer and name helpers

Measured during 0.6.0 development (Zig 0.17.0, November 2026).

The public scalar lexer and the checked-name helpers use their own
compile-time copy of the scanner, so linking them into your program doesn't
change how the parser's own scanning code is compiled. That copy adds about
0.7–1 KiB of machine code to programs that link the public lexer.

Parse times with one helper linked and called **outside** the timed loop. The
input contains 50,000 quoted edge statements with attributes (1,450,008 bytes).
Times include `parseBorrowed`, allocation and teardown, but not validation or
source construction. These are medians of three alternating process runs;
each run takes 15 timed samples of four parses after three warm-up samples.

| Build | Linked helper | ms |
| --- | --- | ---: |
| Fast | Public scalar lexer | 2.369 |
| Safe | Public scalar lexer | 2.992 |
| Small | Public scalar lexer | 2.963 |
| Small | `identifier.hash` | 2.834 |
| Small | `Document.hashIdentifier` | 2.976 |

This is about linking only; checking each name's spelling has its own cost
(the table above).

Use the [linked-consumer benchmark](../bench/linking.zig) to check this on your
compiler and machine:

```sh
zig build bench-linking -Doptimize=small
```

Use `fast` or `safe` for the other modes. One command builds separate programs
for parser-only, scalar and block lexers, checked identifier and document
helpers, and trusted names. It runs them one after another once all builds
finish, and writes CSV with timings and decimal MB/s for node and quoted-edge
inputs. Helpers run outside timing.

### Early outline events

Measured during 0.6.0 development (commit `75ce950`, Zig 0.16.0, October 2026).

**Off (the default):** the [settings](../bench/policies.zig) and
[metering](../bench/metering.zig) benchmarks compiled to identical machine
code with and without the feature, in Fast, Safe and Small. That covers both
scanners, fixed and run-time settings, ordinary parsing, one-credit and batched
metering, and cancellation intervals 1 and 64. Early events that are off add no
session storage or allocation.

**On** (declare `pub const observations = dot.events.Observations.early;` in
your event consumer), the parser does more work. These numbers come from a
one-off harness that isn't in the repository: an event consumer with fixed
scratch counts callbacks on 10,000 `a[x=1];` statements (80,010 bytes,
including a named header). Fast build, nine alternating timed batches of four
parses after three warm-up batches; building the source isn't timed.

| Execution | Scalar off → on | Block off → on |
| --- | ---: | ---: |
| Unmetered | 0.552 → 0.586 ms | 0.528 → 0.823 ms |
| One-credit resumes | 1.286 → 1.423 ms | 1.297 → 1.511 ms |
| 4,096-credit resumes | 0.568 → 0.623 ms | 0.708 → 0.711 ms |
| 4,096-credit resumes, cancellation interval 1 | 0.644 → 0.690 ms | 0.693 → 0.729 ms |

With early events on, this input delivered 50,003 callbacks instead of 30,002.
Metered work grew by exactly the 20,001 extra callbacks: 230,020 → 250,021
scalar credits and 191,263 → 211,264 block credits, whatever the resume budget.
Your callback's own work isn't charged as parser credits, and it adds to the
time.

Session sizes on this target are the same with early events on or off: scalar
448 / 488 / 512 bytes (plain / metered / metered and cancellable), block
544 / 584 / 608. One event-consumer nesting frame is 100 bytes and `Event` is
116 bytes. The parser stores no event list or partial tree; keeping outline
entries costs whatever your consumer stores.

### Unfinished-token previews

Measured during 0.6.0 development (commit `8615e9f`, Zig 0.17.0, October 2026).

**Off (the default):** the settings, metering and string-integration benchmarks
compile to identical machine code with and without previews in `fast`, `safe`
and `small`. They cover both scanners, fixed and run-time settings, ordinary
and fixed-buffer parsing, small and large budgets, and cancellation. The
name-index benchmark also has identical Fast and Small code; Safe changes only
two constants for the two preview event tags.

**On,** previews allocate nothing and copy no source. Fixed event sessions are
16 bytes larger in a Fast build: scalar 464 (plain) and 504 (metered), block
560 and 600, against 448 / 488 and 544 / 584 with previews off. Outline storage
in your consumer is separate.

`zig build bench-previews -Doptimize=fast` (or `safe` / `small`) prints one CSV
report: time with previews off and on, MB/s, callback counts, exact credits and
session sizes. Building the source isn't timed. The event consumer allocates
nothing; it counts callbacks and reads the preview spans. Each case is the
median of seven alternating samples after two warm-up rounds, eight parses per
sample. Selected Fast results, ms per parse:

| Input / execution | Scalar off → on | Block off → on |
| --- | ---: | ---: |
| 5,000 `a[x=1];` statements, unmetered (35,007 bytes) | 0.207 → 0.220 | 0.236 → 0.238 |
| Same dense input, 4,096-credit resumes | 0.238 → 0.325 | 0.294 → 0.336 |
| Long Unicode quoted value, 4,096-credit resumes (95,018 bytes) | 0.0396 → 0.0392 | 0.0387 → 0.0391 |
| Same Unicode value, one-credit resumes | 0.470 → 1.382 | 0.0422 → 0.0687 |
| Unterminated Unicode value, unmetered (95,015 bytes) | 0.0461 → 0.0456 | 0.0395 → 0.0396 |

Previews cost something even when a pause lands on a token boundary and no
preview is delivered, because the parser still checks for them.
Sub-microsecond differences are noise, not speedups.

Unlike early events, the number of previews **depends on the resume budget and
the scanner**. Every preview update or end is a callback charged one credit; the
benchmark checks that credits with previews equal ordinary credits plus preview
callbacks. A one-credit scalar session can deliver an update for each extra
byte, which adds a lot of time and callbacks. Larger budgets combine updates
without making credits coarser or weakening cancellation. Use the report to
pick a resume budget for your UI.

### Delimiter events, commit extents and coverage

Measured during 0.6.0 development (commit `01b0a8e`, Zig 0.17.0, November 2026).

These selections are opt-in. **Off (the default):** ordinary parsing keeps the
same memory, session sizes and cancel-check counts, with no added allocations
or source passes; Fast and Safe timings moved by about 1–2%, within the
run-to-run spread. The [DOT parsing](#dot-parsing) table was measured with
them off.

For the opt-in costs, run:

```sh
zig build bench-event-boundaries -Doptimize=fast
```

The CSV compares no selections, metadata (extents + coverage), and metadata
plus delimiters, for scalar/block scanning and plain, one-credit and
4,096-credit execution. It reports time, decimal MB/s, callbacks, exact credits
and session sizes. Each variant runs in alternating order; its consumer only
counts events and reads spans. Application work in the callback is extra.

Five runs of that report gave these Fast medians, ms per parse:

| Input / scanner / execution | Off | Metadata | Metadata + delimiters |
| --- | ---: | ---: | ---: |
| 5,000 nodes, scalar, plain (15,009 bytes) | 0.0642 | 0.0664 | 0.0704 |
| Same nodes, block, plain | 0.0814 | 0.0895 | 0.0883 |
| Attributes + scopes, scalar, plain (215,009 bytes) | 0.817 | 0.827 | 0.851 |
| Same attributes + scopes, block, plain | 0.990 | 1.033 | 1.064 |
| Same attributes + scopes, scalar, one-credit resumes | 2.541 | 2.596 | 2.878 |
| Same attributes + scopes, scalar, 4,096-credit resumes | 1.063 | 1.117 | 1.336 |

These are separate compiled profiles; code layout and measurement variation can
make a more capable profile slightly faster in a small case. The extra
callbacks still have a cost, particularly when there are many attribute lists.

Metadata costs no callbacks or credits. Each delivered delimiter adds exactly
one dispatch credit. For the 215,009-byte attribute/subgraph fixture, callbacks
rise from 55,002 to 95,004, and credits rise by exactly 40,002 for either
scanner and either grant size. The scanner's credits and the cancellation
interval stay as fine-grained as without delimiters.

On this target, plain Fast scalar event sessions are 448 bytes with neither
selection, 472 with metadata, and 488 with metadata plus delimiters. Metered
sessions are 488 / 512 / 528 bytes; block sessions add 96 bytes to each.
`Event` is 116 bytes. These options add no parser allocations, source copies,
event queue or per-nesting-frame storage; what you keep belongs to your
consumer.

## The graph IR

> **Unreleased.** Not in 0.5.0.

The optional [graph IR](IR.md) (`dot.ir`) is built from a parsed Document or
directly from DOT events. Ordinary DOT parsing never runs IR code or allocates
IR storage. The words used in this section:

- **Lowering** builds the IR from a Document. The IR keeps nodes, scopes,
  attributes and connections as written: `{a b} -> {c d}` stays one connection
  rather than four edges (it is kept *symbolic*).
- **Streaming** visits the expanded edges one at a time, without keeping an
  array of them.
- **Materializing** expands the connections into an owned array of edges. With
  attributes, it also works out each edge's effective attributes once and keeps
  them (**folded** attributes). The alternative is **compact** reads: asking
  the IR for an edge's attributes each time.
- A **session** does the same work in steps: each call gets a work budget in
  credits and can check for cancellation, like the parser's
  [step-by-step sessions](#step-by-step-sessions). The ordinary calls without a
  session are called **direct**.

**How the IR was measured.** All IR numbers come from the same machine with
Zig 0.17.0, between October and December 2026, while the IR was being built;
it changed a lot in that time. Except for the whole-route and
event-construction benchmarks, parsing and building the input are outside IR
timing. Unless a table says otherwise, times are medians of process medians
over several alternating process runs. **Retained** bytes are still held when
the operation returns; **peak** bytes are the most held at once, including
temporary scratch and old copies while lists grow. Neither includes the source
or the Document in lowering-only tables; the whole-route tables explicitly
include the Document. Neither is RSS. **Arena capacity** is the total an
`ArenaAllocator` reserved; it includes unused space, can be much larger than
the requested bytes, and doesn't move in step with them.

**Not using the IR costs nothing.** Event-only parsing
(`bench/identifiers.zig`) and parsing and validating a document
(`examples/quick_start.zig`) compiled to byte-identical Fast machine code with
and without the IR.

### Lowering a Document

Measured during 0.6.0 development (Zig 0.17.0, October and November 2026).

`bench-ir` ([`bench/ir.zig`](../bench/ir.zig)): two warm-ups and nine samples
per process, five alternating processes per build. The inputs:

- **10,000 connections:** `n0->n1; n1->n2; …`
- **10,000 small sets:** `n0->{a b c}; …`
- **1,000 reopened scopes:** `subgraph s{n0} -> x; subgraph s{n1} -> x; …`,
  reopening the same subgraph each time.
- **Strict reopened scopes:** the same in a `strict digraph`.
- **10,000 nested scopes:** 10,000 levels of `{` around one node, then one
  connection.
- **Symbolic product:** `{n0 … n49999} -> {n50000 … n99999}`.

| Input | Fast, ms | Safe, ms | Small, ms |
| --- | ---: | ---: | ---: |
| 10,000 connections | 1.111 | 1.352 | 1.786 |
| 10,000 small sets | 2.125 | 2.642 | 2.889 |
| 1,000 reopened scopes | 0.150 | 0.180 | 0.201 |
| Strict reopened scopes | 0.151 | 0.183 | 0.209 |
| 10,000 nested scopes | 0.293 | 0.461 | 0.340 |
| 50,000 × 50,000 symbolic product | 5.441 | 6.861 | 8.090 |

The product keeps 100,000 nodes and **one** connection, not 2.5 billion edges.
Nothing expands it unless you ask.

Memory, Fast build. "Without attributes" is a profile with
`.capabilities.attributes = false`, which keeps topology only:

| Lowering input | Retained | Retained, without attributes | Arena capacity | Arena capacity, without attributes |
| --- | ---: | ---: | ---: | ---: |
| 10,000 connections | 1,257,404 B | 1,177,404 B | 1,982,156 B | 3,603,728 B |
| 10,000 nodes with attribute updates | 2,734,680 B | 862,344 B | 7,565,040 B | 1,251,428 B |
| 50,000 × 50,000 symbolic product | 7,848,888 B | 5,848,880 B | 21,827,544 B | 16,359,814 B |

Turning attributes off lowers the retained bytes. Arena capacity can go either
way, because allocation order changes how the arena's chunks grow and
get reused.

**Attributes.** Lowering stores each attribute key once, records the defaults
in force when each node or edge is created, and folds node and graph updates
into shared, unchangeable maps. It doesn't expand edge products or copy source
strings. Five alternating process runs, nine samples after two warm-ups
([`bench/ir_attributes.zig`](../bench/ir_attributes.zig), part of `bench-ir`):

| Attribute input | Fast, ms | Safe, ms |
| --- | ---: | ---: |
| 64 defaults shared by 10,000 nodes | 0.476 | 0.722 |
| 10,000 nodes, two keys then one update each | 1.696 | 2.329 |
| 1,000 reopened scopes with changing defaults | 0.254 | 0.346 |
| 10,000 nested scopes sharing defaults | 0.319 | 0.509 |
| 50,000 × 50,000 symbolic product with defaults | 5.228 | 6.512 |

Defaults are shared: working out effective attributes added only 472 retained
bytes to the product with defaults, not 2.5 billion attribute records.
Repeated updates to the same node are the expensive case: each update keeps a
copy of the changed part of that node's attribute map. Compare the update
input's retained bytes with and without attributes in the memory table above.
The `max_attribute_states`, work and allocation limits bound this.

### Whole route: parse, check and build

Measured during 0.6.0 development (commit `01b0a8e`, Zig 0.17.0, November 2026).

This splits the default route from DOT text to an IR into phases: parse,
validate, lower. It uses the defaults: full IR attributes, no optional indexes,
the scalar DOT scanner, no child processors, and no metering or cancellation.
Edges stay symbolic. The inputs are 14 generated files of about 100,000
statements each, and six built-in shapes that are harder to handle.

[`bench/ir_pipeline.zig`](../bench/ir_pipeline.zig) prints one CSV report:

```sh
zig build bench-ir-pipeline -Doptimize=fast -- --corpus /path/to/generated
```

Also run with `safe` or `small`. The generated files, named `<case>_M.dot`
(`nodes_M.dot`, `edge_chains_M.dot` and so on), aren't in the repository;
without `--corpus` the benchmark runs only its six built-in shapes.
`--case NAME` selects one file or one built-in shape. The CSV includes source
lengths and hashes, graph counts, each phase's time and live/peak bytes,
allocation and growth counts, Arena capacities and the phase where each peak
first occurred.

**Method.** Three warm-up rounds and nine timed samples, alternating growable
`std.heap.smp_allocator` and one shared Arena over that allocator. The backing
allocator is the same in every build mode. Timing has no tracking wrapper;
three separate untimed probes measure memory, and the CSV reports the largest
and the smallest live peak they saw. Cleanup must return live bytes to zero.

The route calls `parseBorrowed`, `validate` and `lowerComplete`, then releases
the Document. Total time ends when the owning IR is available, including
Document release but excluding IR destruction, Arena destruction, loading the
source and reporting. Calling `IR.parse` directly gave totals within 2% of
these. Medians of single phases need not add up exactly to the median total.

Fast, growable storage, milliseconds:

| Generated file | Parse | Validate | Lower | Total, including Document release |
| --- | ---: | ---: | ---: | ---: |
| nodes | 2.008 | <0.001 | 5.539 | 7.563 |
| edges | 3.789 | 0.149 | 11.186 | 15.179 |
| edge_chains | 16.035 | 0.749 | 60.896 | 77.432 |
| node_attrs | 11.534 | <0.001 | 16.418 | 27.978 |
| edge_attrs | 12.739 | 0.149 | 18.098 | 31.016 |
| attr_stmts | 6.103 | <0.001 | 7.244 | 13.365 |
| subgraphs_flat | 3.731 | 0.038 | 6.842 | 10.629 |
| subgraphs_nested | 5.068 | <0.001 | 6.056 | 11.154 |
| subgraph_endpoints | 3.304 | 0.066 | 6.842 | 10.233 |
| identifiers | 4.161 | 0.144 | 13.875 | 18.273 |
| comments | 6.229 | 0.144 | 11.194 | 17.713 |
| ports | 8.456 | 0.144 | 14.169 | 22.938 |
| minified | 3.406 | 0.149 | 10.789 | 14.474 |
| mixed | 10.054 | 0.165 | 16.460 | 26.821 |

Validation uses the default checks, not extra encoding or duplicate-attribute
checks. It allocates no heap memory here. Document release takes
0.014–0.147 ms. Lowering accounts for **54–79%** of total time: building from
events instead of a Document still has to resolve names, memberships and
attributes.

Memory below is in **MiB**. Borrowed source, stack state, diagnostic storage
and allocator metadata and rounding are excluded. Diagnostics use the discard
sink on accepted inputs. "Lower alone" includes IR output, scratch and old/new
growth buffers, excluding the still-live Document. "Whole peak" is measured
across the route, **not a sum of phase peaks**.

| Generated file | Document live at lowering | Parse peak | Lower alone peak | Whole peak | IR retained | Document / whole peak |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| nodes | 2.29 | 4.39 | 8.83 | 11.12 | 7.49 | 20.6% |
| edges | 4.20 | 8.78 | 12.44 | 16.64 | 11.48 | 25.2% |
| edge_chains | 16.40 | 31.11 | 81.24 | 97.64 | 71.32 | 16.8% |
| node_attrs | 6.87 | 9.90 | 26.00 | 32.87 | 22.37 | 20.9% |
| edge_attrs | 8.77 | 13.53 | 20.84 | 29.61 | 19.87 | 29.6% |
| attr_stmts | 4.35 | 5.85 | 11.58 | 15.93 | 9.86 | 27.3% |
| subgraphs_flat | 3.24 | 4.31 | 8.69 | 11.93 | 7.79 | 27.2% |
| subgraphs_nested | 3.24 | 5.33 | 8.69 | 11.94 | 7.06 | 27.2% |
| subgraph_endpoints | 4.45 | 6.90 | 10.22 | 14.68 | 9.61 | 30.3% |
| identifiers | 4.20 | 8.78 | 16.61 | 20.81 | 14.97 | 20.2% |
| comments | 4.20 | 8.78 | 12.44 | 16.64 | 11.48 | 25.2% |
| ports | 9.54 | 15.89 | 20.42 | 29.96 | 18.78 | 31.8% |
| minified | 4.20 | 8.78 | 12.44 | 16.64 | 11.48 | 25.2% |
| mixed | 6.34 | 8.78 | 18.08 | 24.42 | 17.45 | 25.9% |

All 14 reach their live peak **during lowering**. At that point the Document
has no requested spare capacity left, but earlier growth still costs time and
peak memory. For example, edge chains make 62 parse allocations and 54
lowering allocations; their largest allocate/copy/free growth pairs reach
25.76 MiB and 34.33 MiB. Those are single old+new pairs, not bytes to add to
the peaks above. The CSV also separates successful remaps and in-place resizes
from fresh allocations, and gives a conservative peak bound that counts both
buffers of a moving `remap`; in this run that bound equalled the observed
whole peak in every case.

Built-in shapes, Fast, growable storage; times are parse / validate / lower in
ms:

| Shape | Phase times | Document MiB | Parse peak MiB | Whole peak MiB / phase | IR retained MiB |
| --- | ---: | ---: | ---: | --- | ---: |
| 50,000 nested scopes around one node | 2.290 / <0.001 / 1.787 | 2.10 | 12.54 | 12.54 / parse | 3.32 |
| 1,000 reopened subgraph endpoints | 0.090 / 0.003 / 0.133 | 0.13 | 0.19 | 0.29 / lower | 0.17 |
| Same, strict | 0.090 / 0.003 / 0.133 | 0.13 | 0.19 | 0.29 / lower | 0.17 |
| One 100,000-node edge chain | 1.690 / 0.175 / 5.580 | 1.91 | 3.39 | 13.93 / lower | 9.39 |
| One statement with 100,000 attributes | 2.612 / <0.001 / 12.912 | 1.53 | 3.52 | 11.75 / lower | 8.87 |
| One 50,000 × 50,000 endpoint product | 1.923 / <0.001 / 5.495 | 2.29 | 4.39 | 11.12 / lower | 7.49 |

The last case keeps exactly **one connection**, never 2.5 billion edges. Deep
nesting reaches its peak while parsing. Reopened scopes have a larger
Document share (43%), but only about 129 KiB.

**An Arena behaves differently.** A shared Arena keeps its backing blocks after
the Document is released. Selected Fast capacities, MiB; in every measured case
the capacity after lowering stays the same after the Document is released:

| Input | After parse | After lowering / Document release | Backing peak first reached in |
| --- | ---: | ---: | --- |
| nodes | 16.94 | 34.27 | lower |
| edges | 37.81 | 37.81 | parse |
| edge_chains | 124.76 | 234.87 | lower |
| node_attrs | 25.36 | 90.10 | lower |
| subgraph_endpoints | 31.43 | 31.43 | parse |
| ports | 50.22 | 85.59 | lower |
| mixed | 28.66 | 90.48 | lower |
| 50,000 nested scopes | 24.79 | 44.22 | lower |

These capacities include unused room and abandoned allocations, but exclude
Arena bookkeeping; the CSV's backing peaks include the bookkeeping too.
Lowering can reuse room the parse left in existing blocks.

Safe and Small ran the same 20 inputs with both kinds of storage. Selected
growable whole-route times (ms), with the same backing allocator:

| Input | Fast | Safe | Small |
| --- | ---: | ---: | ---: |
| nodes | 7.563 | 8.227 | 9.775 |
| edges | 15.179 | 16.400 | 21.052 |
| edge_chains | 77.432 | 83.472 | 104.538 |
| node_attrs | 27.978 | 30.197 | 39.517 |
| subgraph_endpoints | 10.233 | 11.342 | 13.404 |
| mixed | 26.821 | 27.930 | 35.958 |

### Attribute queries and value access

Measured during 0.6.0 development (Zig 0.17.0, October 2026).

**One lookup**, repeating the same key so its data is in the CPU cache, without
name lookup, edge expansion or formatting the value. Lookups allocate nothing:

| Lookup | Fast | Safe | Small |
| --- | ---: | ---: | ---: |
| Node, through a view | 6.5–10.4 ns | 8.9–13.8 ns | — |
| Edge in a non-strict graph | 20–23 ns | 24–28 ns | — |
| Strict edge with 1,000 strict updates | 5.097 µs | 4.811 µs | 9.734 µs |
| Strict edge with reopened defaults | 7.558 µs | 8.002 µs | 18.916 µs |

Strict-graph lookups scan the edge's contributions, so asking for every edge's
attributes one by one is slow on strict graphs. To read them all, materialize
with [folded attributes](#streaming-and-materializing-edges).

**All attributes of one node or edge.** Includes setting up the iterator,
reading every entry and cleaning up; doesn't include formatting or edge
expansion:

| Effective attributes read | Fast | Safe | Peak scratch |
| --- | ---: | ---: | ---: |
| Node with 64 defaults | 723.8 ns | 820.9 ns | 0 B |
| Node with two updated keys | 28 ns | 33 ns | 0 B |
| Non-strict edge with one written key | 30 ns | 32 ns | 0 B |
| Strict edge, 1,000 explicit updates, 33 effective keys | 11.73 µs | 12.88 µs | 396 B |
| One edge of the 50,000 × 50,000 product, two keys | 36 ns | 44 ns | 0 B |

Strict edges use 12 bytes of scratch per distinct edge key, not per update or
expanded pair. The returned entries point into the IR, not into that scratch.

**Values.** [`bench/ir_values.zig`](../bench/ir_values.zig) (part of
`bench-ir`; three warm-ups, nine samples). Writing a value's joined text,
without the lookup or output I/O:

| Joined value | Fast, ns | Safe, ns |
| --- | ---: | ---: |
| Bare string | 3.85 | 4.36 |
| Quoted Unicode | 8.67 | 8.87 |
| Mixed concatenation | 23.40 | 24.16 |
| Short markup | 10.87 | 10.63 |
| 4 KiB quoted value | 1,422 | 1,002 |

- **Kind of a value** (quoted, HTML-like and so on) is worked out when you ask:
  roughly 3–9 ns for small values in Fast, 1.38 µs when the first part is a
  4 KiB quoted string, and 2.75 µs for a 4 KiB HTML-like part. The IR keeps no
  kind cache, so if you check long values repeatedly, check once and keep the
  kind.
- **`toString`** makes two bounded passes and one allocation of the exact size:
  about 2.98 µs for the 4 KiB quoted value in Fast, against about 1.00 µs to
  stream the same joined text to a writer. An empty value allocates nothing. The
  source bytes are never changed.
- Views of nodes, edges and attributes are returned by value and point into the
  IR; they add no heap allocation per node or attribute.
- The endpoint port readers (`tailPort()`, `headPort()` and the helpers that
  split a port at its first colon) read the value again from start to end,
  with fixed scratch and no allocation; their bounded `...With` forms keep the
  work limits and cancellation. They add no stored fields.

### Typed value reads

Measured during 0.6.0 development (Zig 0.17.0, December 2026).

[Typed reads](IR_VALUES.md#typed-value-reads) run only when requested.

**Unused, they cost nothing.** An application that parses and checks 20,000
pairs of node and edge statements, lowers the Document and looks up `priority`
on each node (reading its kind and raw spelling, but no typed value) compiled
to the same machine instructions with and without the typed readers, including
`f32` and `f64`, in Fast, Safe and Small. Its IR requested 5,857,584 bytes
retained and 5,974,744 at peak either way. A value view is 24 bytes, and the
graph 488 bytes in Fast and Small or 504 in Safe.

Adding a direct `read` to that Fast application's loop grows its machine code
(`__TEXT,__text`) by 7,376 bytes for `u32`, 8,748 bytes for a four-tag enum or
8,792 bytes for a 32-tag enum, each built separately; the executable file stays
305,736 bytes after alignment. These are application deltas, including call
and error handling. Enum data outside the code section isn't counted.

**Reading a selected value.** Run `zig build bench-ir-reads -Doptimize=fast`.
Times are ns per read in Fast. The benchmark rotates the operation order,
warms twice and takes the median of nine rounds within one process. Parsing
and lookup are outside the timer. The session columns include creation,
`advance` with the given grant and teardown. Owned text includes `toString`,
`std.fmt.parseInt` or `std.meta.stringToEnum`, and freeing the bytes. That
route gives the same answers on these examples but accepts different
spellings in general.

| Input and type | `read` | `readWith` | Grant 1 | Grant 4096 | Owned text |
| --- | ---: | ---: | ---: | ---: | ---: |
| `42` as `u32` | 8.6 | 8.7 | 22.4 | 23.5 | 28.1 |
| `"4" + "2"` as `u32` | 74.0 | 77.4 | 69.3 | 70.8 | 60.3 |
| 4,094 zeros then `42`, quoted, as `u32` | 1,008 | 1,012 | 23,770 | 937 | 5,664 |
| `"42x"` as `u32` | 43.5 | 44.9 | 40.1 | 41.0 | 39.7 |
| `rectangle` in 4 tags | 22.2 | 22.7 | 80.4 | 78.6 | 28.6 |
| `rectangle` in 32 tags | 33.8 | 33.3 | 80.5 | 89.3 | 32.1 |

All typed routes used zero allocations. The metered session occupied
200 bytes for `u32` and the larger enum, 192 for the smaller one. The
owned route requested one allocation of 2–4,096 bytes; it was quicker on the
short split and invalid inputs. A grant of one forces single steps. Larger
grants can process 16 unchanged ASCII bytes together when the work limit and
the next cancel check allow it; the long example benefits from checking blocks
of leading zeros.

**Floating-point reads.** The same command also measures `f32` and `f64`.
Fast, ns per value, medians of five process runs. The split value is
`"3.14" /* part */ + "159e-1"`. The long value is a quoted decimal with 4,096
bytes of contents. The owned column includes joining the text, calling
`std.fmt.parseFloat` and freeing the buffer.

| Input and type | `read` | `readWith` | Grant 1 | Grant 4096 | Owned text |
| --- | ---: | ---: | ---: | ---: | ---: |
| `-3.25` as `f32` | 5.7 | 5.7 | 37.0 | 26.4 | 33.6 |
| Split as `f32` | 39.3 | 47.5 | 162.5 | 52.5 | 89.8 |
| 4 KiB as `f32` | 125.0 | 140.0 | 12,186 | 147.8 | 3,775 |
| `-3.25` as `f64` | 5.6 | 5.6 | 51.3 | 40.8 | 34.6 |
| Split as `f64` | 38.5 | 47.4 | 164.7 | 54.1 | 88.1 |
| 4 KiB as `f64` | 287.8 | 302.1 | 12,749 | 324.2 | 3,395 |

The float readers used zero heap allocations. Metered sessions occupied
352 bytes for `f32` and 944 bytes for `f64`, independent of input length.
Grant 1 requires a call for every reader step, including each byte of the
long value. Decimals near a rounding boundary can require additional
[metered steps](IR_VALUES.md#typed-value-reads) after the final byte.

**Choosing the enum matcher.** Run `zig build bench-ir-enum -Doptimize=fast`,
or substitute `safe` or `small`. Each cell is direct / sorted ns per tag on
already decoded bytes. Each round repeats 128 inputs (102 hits and 26 misses)
2,048 times. The two strategies alternate order, with two warm-ups and nine
measured rounds per build. Both check their answers against exact string
comparisons.

| Tags | Fast | Safe | Small |
| ---: | ---: | ---: | ---: |
| 2 | 2.20 / 4.48 | 2.03 / 5.43 | 2.82 / 5.13 |
| 4 | 3.30 / 8.48 | 3.32 / 8.30 | 5.56 / 7.70 |
| 7 | 5.80 / 7.95 | 5.38 / 9.81 | 9.24 / 8.55 |
| 8 | 8.64 / 7.51 | 8.04 / 9.27 | 9.98 / 8.32 |
| 16 | 18.68 / 10.01 | 17.59 / 11.70 | 19.46 / 9.90 |
| 32 | 45.50 / 13.65 | 43.60 / 15.43 | 46.41 / 13.60 |
| 64 | 105.48 / 16.00 | 99.68 / 19.83 | 105.91 / 17.08 |

The crossover varies by build and tag spellings. The reader compares
directly up to seven tags. From eight it narrows a range in a table
sorted at compile time. Both cost the same reader credits.

### Custom value readers

Measured during 0.6.0 development (Zig 0.17.0, December 2026).

Run `zig build bench-ir-custom-reads -Doptimize=fast` or substitute `safe`
or `small`. The [benchmark](../bench/ir_custom_reads.zig) counts decimal digits
in one retained value and rejects other characters. The manual loop uses
the same decoder and reader on these UTF-8 strings. The IR calls also handle
other value forms, error precedence and the reader's finish bound.

The [two ways to select a reader](IR_VALUES.md#custom-value-readers) compile to the
same machine instructions, checked in two builds that each use direct, bounded
and session calls. The digit counter's metered session uses **192 bytes
inline** and no heap scratch. A different reader's state and result types can
change that size.

Times in **ns per value** exclude lookup and construction. Each cell is the
median of five runs, each taking the median of nine rounds after two warm-ups
and rotating the order of the operations. The split input is `"12" + "34"`.
The long comment sits between operands. The late failure comes from a
non-digit after 4,096 digits.

| Fast input | Manual | `read` | `readAs` | `readAsWith` | Grant 1 | Grant 4096 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `1234` | 25.5 | 31.0 | 30.5 | 30.9 | 35.3 | 31.0 |
| Split | 60.1 | 72.3 | 71.8 | 77.6 | 83.1 | 73.9 |
| 4 KiB comment | 9,120 | 16,083 | 16,124 | 13,309 | 16,370 | 14,118 |
| Late failure | 19,177 | 22,156 | 22,208 | 27,900 | 25,185 | 24,050 |

The largest relative cost here is skipping a long comment. Those steps
still walk the source and produce no scalar for the custom reader.
The manual loop is specialized to written UTF-8 strings.

**Unused, they cost nothing.** The 20,000-pair application from
[typed value reads](#typed-value-reads) and a separate built-in reader
benchmark compiled to identical code and constants (`__TEXT,__text` and
`__TEXT,__const`) with and without custom readers, in Fast, Safe and Small,
with the same IR bytes, session sizes and allocation counts. Separate integer
and float read probes also matched; enum and boolean probes differed only in
one error-number constant.

### Numeric Graphviz attributes

Measured during 0.6.0 development (commit `7496775`, Zig 0.17.0, December 2026).

Run `zig build bench-ir-graphviz -Doptimize=fast`; use `safe` or `small` for
the other modes. The [benchmark](../bench/ir_graphviz.zig) covers the
[five numeric reads](IR_VALUES.md#numeric-graphviz-attributes). It excludes
construction and edge selection, and includes session setup and cleanup.
Seven process runs; each run takes the median of nine timed rounds after two
warm-ups, rotating the call order. The table shows the median across runs.

**Cost when selected**, in ns per lookup and conversion. Manual uses
`attribute`, `value().read(f64)` and a comparison. Only the Graphviz
calls enforce one limit across both phases. `readWith` sets `max_bytes`
to zero. There is no hook in these timings.

| Mode and input | Manual | `read` | `readWith` | Grant 1 | Grant 4096 | Credits |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Fast, width 1.5 | 12.4 | 10.7 | 11.1 | 116.3 | 66.7 | 18 |
| Fast, height 2 | 11.5 | 9.8 | 9.9 | 112.3 | 61.7 | 16 |
| Fast, font size 12 | 11.9 | 10.3 | 10.7 | 126.9 | 62.0 | 20 |
| Fast, pen width 3 | 13.1 | 10.8 | 10.8 | 127.9 | 66.2 | 20 |
| Fast, split width | 28.3 | 37.6 | 37.1 | 128.2 | 70.1 | 22 |
| Fast, 4 KiB comment | 954 | 968 | 968 | 28,010 | 198 | 4,125 |
| Fast, invalid after 4,096 digits | 234 | 229 | 228 | 13,283 | 323 | 4,113 |
| Fast, strict arrow size | 26.9 | 21.8 | 21.6 | 180.6 | 99.4 | 33 |
| Fast, folded arrow size | 10.0 | 10.1 | 10.1 | 129.7 | 61.2 | 19 |
| Safe, width 1.5 | 23.4 | 20.3 | 20.1 | 135.6 | 82.2 | 18 |
| Small, width 1.5 | 30.2 | 32.8 | 33.0 | 178.2 | 140.1 | 18 |

For a complete graph with no cancellation hook, a direct read uses a
compile-time key hash, checks the actual name and passes the remaining work to
the bounded `f64` reader. Split values still have to cross operand boundaries,
and strict edges still inspect their contributions, so their cost depends on
graph size and the available indexes.

Sessions can batch an exact key match within a grant and polling interval.
Grant 1 prevents batching. The 4 KiB comment in `"1" /* … */ + ".5"`
crosses a 4,096-credit grant. This triggers a bounded search for the next
comment delimiter, which is faster here than the ordinary whole-expression
loop. Each consumed byte still costs one credit.

All measured queries allocated zero bytes. With metering enabled and
cancellation off, a complete width session occupies 992 bytes inline and a
partial one 1,032. Lookup and conversion reuse storage. Separate complete
attribute and `f64` sessions are 624 and 944 bytes respectively.

| Stripped arm64 object, `__TEXT,__text` bytes | Width only | All five keys |
| --- | ---: | ---: |
| Fast | 14,876 | 21,744 |
| Safe | 125,256 | 130,752 |
| Small | 13,760 | 18,948 |

These are whole object sections for exported `read` wrappers taking
borrowed views. They include lookup, conversion and any safety handlers.
The five-key probe uses four node reads and one edge read. The width-only
objects contained none of the other four key strings.

**Unused, they cost nothing.** Six programs that don't read Graphviz values
(parse-only, default IR, topology only, attribute sessions, built-in readers
and custom readers) compiled to byte-identical code and constant sections with
and without these reads, in Fast, Safe and Small.

### Graphviz enum attributes

Measured during 0.6.0 development (commit `ce5a9ea`, Zig 0.17.0, December 2026).

`zig build bench-ir-graphviz -Doptimize=fast` also measures the
[four enum reads](IR_VALUES.md#graphviz-enum-attributes). Each row gives the median
of five process runs in ns per lookup and conversion. Each run uses the
same warm-up and rotating order as the numeric benchmark above. Manual
lookup calls `attribute` followed by `value().read(T)`. The bounded call
uses `max_bytes = 0`. The two grants include session setup and cleanup.

| Mode and input | Manual | `read` | `readWith` | Grant 1 | Grant 4096 | Credits |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Fast, `rankdir=LR` | 18.1 | 13.9 | 13.5 | 114.9 | 63.2 | 19 |
| Fast, `outputorder=edgesfirst` | 30.0 | 25.8 | 25.8 | 204.6 | 143.0 | 30 |
| Fast, `clusterrank=local` | 22.7 | 19.0 | 18.0 | 157.9 | 90.5 | 26 |
| Fast, strict `dir=both` | 46.6 | 37.3 | 36.6 | 205.9 | 187.7 | 38 |
| Fast, folded `dir=both` | 23.8 | 19.3 | 19.1 | 107.6 | 79.1 | 16 |
| Fast, folded `dir="ba" + "ck"` | 117.4 | 115.2 | 115.2 | 161.1 | 147.1 | 23 |
| Fast, invalid `dir=BOTH` | 19.5 | 14.6 | 14.3 | 101.5 | 72.7 | 16 |
| Safe, `rankdir=LR` | 21.7 | 15.3 | 15.5 | 130.5 | 71.0 | 19 |
| Small, `rankdir=LR` | 52.3 | 47.5 | 47.6 | 227.5 | 167.1 | 19 |

No measured read allocated memory. With metering enabled and cancellation
off, the complete enum sessions occupied 688 bytes inline. The partial
`rankdir` session occupied 784 bytes. Splitting a value adds work to decode
the operands and skip the syntax between them. The strict edge needs a walk
over its contributions; the folded edge already has a map of winners. In Safe,
strict `dir` took 61.7 ns against 52.7 ns manually.

Direct reads without a cancellation hook use a single remaining-work counter;
calls with a hook use the polling session. The six programs listed under
[numeric Graphviz attributes](#numeric-graphviz-attributes) also compiled to
byte-identical code and constant sections with and without the enum reads.

### Label port lookup

Measured during 0.6.0 development (Zig 0.17.0, December 2026).

Run `zig build bench-ir-label-ports -Doptimize=fast` for the
[port lookup](IR_VALUES.md#resolve-label-ports). Use `safe` or `small` for the other
release modes. The harness prints whole-route time including destruction,
requested live and peak bytes, and allocation counts from an untimed run.
Query rows exclude construction and edge selection; they report ns per direct
lookup, credits, session bytes and allocations. Medians of five interleaved
runs per build, reversing the order between runs. Each construction case warms
for 10 ms and times for 20 ms. Each lookup case checks the answer with a
session, then times batches of eight direct lookups for 25 ms.

**Off (the default):** the same harness restricted to plain DOT, plain IR and
retained labels without port queries compiled to identical instructions
(`__TEXT,__text`) with and without port lookup in Fast, Safe and Small, with
the same live and peak bytes and allocation counts on every input.

**Turning ports on, before any lookup.** Fast results for one binary with both
profiles; the two profiles requested the same memory. The first three cases
have 2,000 edges. The symbolic case stores a 10,000 by 10,000 product as one
connection.

| Retained label case | Ports off (µs) | Ports on (µs) | Live bytes | Peak bytes | Allocations |
| --- | ---: | ---: | ---: | ---: | ---: |
| One label every 100 edges | 296.8 | 314.6 | 364,460 | 524,576 | 111 |
| One shared label | 280.3 | 298.1 | 354,004 | 513,812 | 52 |
| 2,000 separately written labels | 1,404.2 | 1,500.2 | 1,458,792 | 1,710,816 | 6,062 |
| 128 nested wrappers | 23.9 | 24.0 | 9,184 | 17,896 | 30 |
| Symbolic product | 1,155.2 | 1,219.5 | 1,623,600 | 2,381,020 | 62 |

Turning ports on cost 0.5% to 6.8% here in Fast; Safe ranged from −1.2% to
+3.9% and Small from −0.8% to +2.0%. Fixed-policy fragment, retained entry, DOT
owner and IR result sizes are 224 / 256 / 408 / 656 bytes in Fast and Small and
240 / 272 / 416 / 680 in Safe. Run-time policies can also keep decoding
settings once per batch. Ports add no graph or edge fields.

**Lookup cost.** Fast, µs per lookup. The first seven rows scan 64 cells:

| Request | µs |
| --- | ---: |
| Two characters, last hit | 7.44 |
| Two characters, miss | 7.43 |
| 128-character common prefix, last hit | 73.57 |
| Same prefix, miss | 72.75 |
| Every short name matches | 7.56 |
| Two quoted parts separated by a 4 KiB comment | 38.00 |
| Decoded ampersand, last hit | 11.24 |
| One shared declaration | 0.40 |
| First edge of the symbolic product | 0.47 |

A requested port name longer than eight source code units (counting quotes and
comments between its parts) is first compared by scalar count and a 64-bit
hash, which avoids replaying long prefixes and comments on misses. Shorter
names are compared directly, because replaying them is cheap. Every hash hit is
still confirmed by an exact comparison under the provider's case rule, so
repeated names and hash collisions keep the direct scan's worst case. In Safe,
the common-prefix hit took 80.79 µs and the comment case 42.51 µs; in Small,
112.98 µs and 57.95 µs. In Fast the comment case costs 9,950 credits. All
decoding and replays count toward the same limit.

All lookups used **zero heap allocations** with `max_bytes = 0` and
`max_pairs = 0` after obtaining the edge. The lookup session occupied
1,128 bytes in Fast and Small and 1,136 in Safe.

### Streaming and materializing edges

Measured during 0.6.0 development (Zig 0.17.0, October 2026); rows come from
more than one run.

**Topology only.** In `bench-ir`, `materialize(.{ .attributes = false })`
returns an owned edge array and `edgeIterator` streams the same edges:

| Operation | Edges | Fast, ms | Safe, ms | Peak bytes |
| --- | ---: | ---: | ---: | ---: |
| Materialize 10,000 connections | 10,000 | 0.075 | 0.141 | 323,072 |
| Materialize 1,000 reopened scopes | 500,500 | 2.502 | 4.178 | 18,672,020 |
| Stream 10,000 connections | 10,000 | 0.086 | 0.099 | 0 |
| Stream 10,000 small sets | 30,000 | 0.214 | 0.269 | 40,144 |
| Stream 1,000 reopened scopes | 500,500 | 3.557 | 4.124 | 11,036 |
| Stream strict reopened scopes | 1,000 | 2.857 | 2.792 | 33,564 |
| Stream the first 1,000 product edges | 1,000 | 0.383 | 0.362 | 1,096,892 |

- Streaming avoids the output array; it isn't automatically faster. Each pull
  and each per-pair limit check takes time.
- A strict stream still visits every candidate pair (500,500 for the strict
  reopened input) and keeps keys to remove duplicates for the 1,000 unique
  edges.
- The product row stops after 1,000 edges. It lists both endpoint sets but
  doesn't visit the other 2,499,999,000 pairs.
- A 2,500 × 2,500 product stays one connection until you expand it. Expanding
  it returns `PairLimit` under the default limit of four million pairs
  (`max_pairs`), without returning part of the array.

**Folded attributes versus compact reads.** `bench-ir-materialized`
([`bench/ir_materialized_attributes.zig`](../bench/ir_materialized_attributes.zig)).
Five process runs per build; each case takes nine measured rounds after two
warm-ups, alternating the two routes in each round. Each total covers building
the result, reading every effective attribute once, and freeing the result; it
doesn't time formatting. "Compact" is topology materialization plus compact
attribute reads; "folded" is `materialize(.{})`. The compact cells of the two
port rows come from a later run than the rest of the table.

| Input | Edges | Fast, compact / folded (ms) | Safe, compact / folded (ms) |
| --- | ---: | ---: | ---: |
| No attributes | 2,000 | 0.0329 / 0.0197 | 0.0468 / 0.0296 |
| 64 shared defaults | 2,000 | 0.7252 / 0.3585 | 1.1593 / 0.6109 |
| Eight explicit keys per edge | 2,000 | 0.1014 / 0.1771 | 0.1400 / 0.3380 |
| 32 overlapping strict products, eight keys | 1,024 | 0.8893 / 1.3273 | 1.2279 / 1.4052 |
| Reopened named subgraph, 31,375 pair contributions | 250 | 5.5093 / 0.2715 | 5.9959 / 0.3433 |
| Two endpoint ports per edge | 2,000 | 0.0512 / 0.0582 | 0.0727 / 0.1228 |
| 3,200 strict contributions with reversed ports and overrides | 100 | 0.6560 / 0.0696 | 0.7196 / 0.0913 |

Folding is **not always faster for one pass**. On input with many explicit
values it pays to build the winning values first, so compact reads can be
cheaper for a single read. Later reads skip that cost: reading the
explicit-heavy result again took 0.0169 ms in Fast (0.0840 ms through compact
reads), and the overlapping strict result 0.0094 ms (0.7592 ms). On the
reopened subgraph, folding was about 20 times faster in Fast and 17 times in
Safe. These are particular generated inputs, not a throughput guarantee.

Output memory, topology only against folded, in bytes:

| Input | Retained, topology / folded | Peak, topology / folded |
| --- | ---: | ---: |
| No attributes | 38,064 / 38,064 | 63,344 / 63,344 |
| 64 shared defaults | 38,064 / 38,396 | 63,344 / 63,344 |
| Eight explicit keys per edge | 38,064 / 484,796 | 63,344 / 759,476 |
| Overlapping strict products | 16,752 / 312,156 | 36,536 / 514,632 |
| Reopened subgraph | 4,752 / 13,236 | 11,956 / 21,988 |
| Two endpoint ports per edge | 38,064 / 177,308 | 63,344 / 263,192 |
| Strict port updates | 1,952 / 9,988 | 4,176 / 15,632 |

Peaks include pair and endpoint scratch and old copies while lists grow. Each
folded winning value takes a 24-byte cell, plus key indexes and spare list room.
Defaults stay shared with the IR; folding keeps only the winning values, not
all 3,200 updates. Arena capacity for lowering plus output, Fast: the
eight-key input used 1,443,728 bytes for topology and 3,079,880 for folded,
while the reopened input used 234,456 bytes on both routes. Folding doesn't
save arena memory in general.

**Choosing.** `materialize(.{})` folds attributes when the profile has them;
`materialize(.{ .attributes = false })` returns topology only and runs no
folding code (the topology-only benchmark's machine code was identical with and
without folding).

### Optional materialized adjacency

Measured during 0.6.0 development (Zig 0.17.0, November 2026).

Run `zig build bench-ir-adjacency -Doptimize=fast` (also `safe` / `small`).

Adjacency rows let you walk the edges at a node. You choose them when you
materialize (`.adjacency = .forward`, `.backward` or `.all`); the default is
`.none`. Parsing and lowering never build rows, and ordinary queries never
build adjacency or expand sets. The benchmark reports building and walking
separately, along with retained and peak bytes, arena capacity and session
work. Each case has three warm-ups and nine measured samples. Parsing,
lowering and freeing the result are outside timing.

**Building rows**, including topology materialization
(`.attributes = false, .adjacency = .all`), without walking or freeing, ms.
Most inputs have 100,000 edge statements; the set product expands to 250,000
edges. The row columns average two process medians per build; the "no rows"
column comes from a separate run:

| Input | Fast | Safe | Small | Fast, no rows |
| --- | ---: | ---: | ---: | ---: |
| 100,000-edge directed chain | 1.441 | 1.848 | 2.593 | 1.199 |
| 100,000 edges mixing `->` and `--` | 1.639 | 1.987 | 2.815 | 0.879 |
| 500 × 500 set product | 2.826 | 2.924 | 3.621 | 0.853 |
| 100,000 isolated nodes plus one edge | 0.074 | 0.114 | 0.192 | <0.001 |

The isolated input benefits from clearing rows in bulk. The set product still
pays for its 250,000 requested edges.

**Walking** every node and its incident edges in all directions took
0.124–1.236 ms in these Fast topology cases. A walk allocates nothing and
doesn't scan rejected edges. For partial input, counts keep their uncertainty
instead of implying an edge is absent.

**Memory.** Rows use allocations of the exact size. Extra retained bytes for
`.all`: 1,600,016 (directed chain), 2,000,024 (mixed), 2,008,008 (set product)
and 800,032 (isolated nodes). Rows add retained memory but don't always raise
the peak. Fast, excluding the IR and source:

| Output | Retained | Peak | Arena capacity |
| --- | ---: | ---: | ---: |
| Chain, no rows | 2,211,776 B | 3,686,192 B | 8,443,256 B |
| Chain, all rows | 3,811,792 B | 3,811,792 B | 8,443,256 B |
| Set product, all rows | 6,984,872 B | 8,304,192 B | 19,212,190 B |
| Isolated nodes, all rows | 800,176 B | 800,176 B | 1,200,724 B |

The set product's peak stays at 8,304,192 bytes while its retained output grows
from 4,976,864 to 6,984,872 bytes. In Fast, the chain's rows fit in space the
arena already had; in Safe, the set product's arena grew from 8,599,416 bytes
without rows to 19,212,190 bytes with all rows.

**Off (the default).** No rows are built. Retained and peak bytes, edge counts
and work totals are the same as without the feature. Against a build without
adjacency, ordinary and fixed-storage materialization timings moved between
−8.9% and +3.8% (three alternating pairs of runs); small slowdowns remained in
Small fixed output and Fast one-credit fixed sessions.

### Optional query indexes

Measured during 0.6.0 development (commit `11471fb`, Zig 0.17.0, October 2026).

`.indexes.connections` and `.indexes.scope_memberships` both default to
`false`. They speed up the existing symbolic queries; neither expands endpoint
sets or edge pairs. See [query indexes](IR.md#optional-query-indexes).

```sh
zig build bench-ir-query-indexes -Doptimize=fast
# Also -Doptimize=safe or -Doptimize=small.
```

The report compares the default profile with both indexes on. It reports
lowering time, retained and peak bytes, arena capacity, repeated `hasEdge`,
single and all-attribute queries, final scope lookup, query credits and inline
sizes. Query batches mix early and late hits and misses on existing nodes;
attribute queries use valid edges, including repeated updates. Each process
warms up, makes each query sample last at least 1 ms, and reports medians; an
optimizer barrier before every lookup stops repeated reads being folded
together. Three serial runs per build; query times are averaged over warm
batches, not single-call latency.

Selected **Fast** results, indexes off → on:

| Input | Lowering, ms | `hasEdge`, µs/query | Extra retained arrays | Extra peak |
| --- | ---: | ---: | ---: | ---: |
| 8,000-link chain | 0.991 → 1.120 | 7.004 → 0.005 | 125.0 KiB | 92.7 KiB |
| 8,000-edge star | 0.905 → 1.063 | 7.860 → 0.005 | 125.0 KiB | 92.7 KiB |
| 2,000 one-sided sets | 0.490 → 0.513 | 1.746 → 0.013 | 23.5 KiB | 23.5 KiB |
| 8,000 connections, 5% sets | 0.851 → 1.052 | 7.878 → 1.483 | 128.2 KiB | 98.9 KiB |
| Reopened subgraph, 1,000 contributions | 0.190 → 0.202 | 129.469 → 42.298 | 7.8 KiB | 7.1 KiB |
| 50,000 × 50,000 symbolic product | 4.955 → 4.926 | 0.008 → 0.008 | 12 B | 0 B |

- The chain pays back its extra lowering time after roughly 19 queries in this
  mix. One query may not pay for the index, and inputs with long symbolic
  histories may gain nothing.
- On the mixed-set input, `hasEdge` goes from 6.942 to 1.735 µs in Safe and
  10.230 to 3.820 µs in Small. One attribute query goes from 24.283 to
  2.922 µs in Fast, and reading all effective attributes from 11.590 to
  2.364 µs.
- Final scope lookup across 4,001 scopes goes from 670.86 to 0.64 ns in Fast,
  for 16,004 retained bytes and about 1 µs more lowering time.
- **Indexes aren't always faster.** For 4,000 updates to the **same pair**, one
  attribute query still reads the whole history: 16.014 → 18.133 µs (Fast),
  17.397 → 19.763 µs (Safe) and 44.872 → 44.077 µs (Small). Leave indexes off
  when such histories dominate or queries are rare.
- The product stays one connection, with no connection-index arrays; its 12
  bytes are three cached scope handles.

**Memory.** Arena capacity didn't change on these inputs because the new arrays
fit in existing arena space, but their bytes are still real storage. With both
indexes on, inline state grows by 96 bytes per graph, 120 per lowering session
and 88 per has-edge or attribute session; nothing grows per node, connection or
query. None of this exists with the indexes off. Fixed sizing adds five `u32`
capacity fields; no bounds are reserved automatically.

**Off (the default).** The ordinary lowering, symbolic-query and
attribute-access benchmark programs (including their session routes) have
identical machine code with and without the indexes in all three builds.
Credits, cancel checks, retained bytes and peaks match. **On, in code size:** a
consumed `ReleaseSmall` Wasm example (caller-buffer parsing and lowering, plus
`hasEdge` and final scope lookup) grows from 89,034 to 93,447 bytes with both
indexes on: **4,413 bytes**. That is one program, not a library-size estimate.

### Partial IR

Measured during 0.6.0 development (Zig 0.17.0, October and November 2026).

[Partial IR](IR.md#partial-graphs-for-editors) is built from a Document that
stopped at an error. It keeps the valid statements and records each gap, and
answers say whether they are known or unknown.

**Off.** Complete lowering doesn't do any partial-coverage work or allocation.
Its retained, peak and arena bytes are the same as without partial support, and
its time differed by +0.2% (Fast), +0.2% (Safe) and -0.3% (Small) as a
geometric mean over six inputs.

**Lowering.** `zig build bench-ir-partial -Doptimize=fast` warms each path for
100 ms, then takes two more warm-ups and nine samples. Medians from five
processes:

| Input | Complete lowering (ms) | Partial, complete input (ms) | Partial, with gaps (ms) |
| --- | ---: | ---: | ---: |
| 10,000 sparse nodes | 0.545 | 0.535 | 0.536 |
| 10,000 dense connections | 1.014 | 1.044 | 1.044 |
| Shared defaults and updates | 1.277 | 1.196 | 1.213 |
| Port-bearing edges | 1.160 | 1.196 | 1.213 |
| Reopened scopes | 0.160 | 0.166 | 0.165 |
| 10,000 nested scopes | 0.356 | 0.342 | 0.342 |
| 10,000 assignments / 10,000 gaps | 0.830 | 0.810 | 0.935 |
| 50,000 × 50,000 symbolic product | 6.149 | 6.010 | 6.048 |

The inputs with gaps add one gap after the valid statements, except the nested
input (a gap on the inside) and the many-gap input (one gap per node). Small
wins or losses don't mean partial lowering is faster.

**Memory.** On complete input, partial IR keeps exactly the same allocated
bytes as complete IR. The graph objects are 488 bytes (complete) and 520 bytes
(partial) in a Fast build, and 504 and 544 bytes in a Safe build. A partial
attribute view is 48 bytes, and `Knowledge(?AttributeView)` is 80 bytes. Each
gap takes a 32-byte record, in an ordinary growing list (the first allocation
holds five records, 160 bytes). With 1,000 gaps, the IR keeps 267,796 bytes
against 224,340 without them. Arena growth can add more: two gaps added 160
retained bytes but 8,754 bytes of arena capacity on the strict overlap input.
Queries for candidates and mentions allocate nothing.

**Queries.** On the 10,000-gap input, an attribute lookup that reports known or
unknown took 23.9 ns, against 5.8 ns without coverage: it searches a gap index,
not the history. Other such lookups took 4.2–6.9 ns, and listing mentions
0.7–1.0 ns per kept record. A pair query on the product took about 10 ns;
pair searches that traversed 10,000 connections took about 10 µs. These are
input-specific costs, not constant-time guarantees.

**Edges.** `zig build bench-ir-partial-edges -Doptimize=fast` (also `safe` /
`small`) warms each path for 100 ms and takes nine samples; five serial
process runs. The inputs with gaps have a gap at the start and end of the root
body. Each cell is **complete / partial on complete input / partial with
gaps**:

| Input | Edges | Folded materialization (ms) | Read all attributes (ms) |
| --- | ---: | ---: | ---: |
| Plain connections | 2,000 | 0.0205 / 0.0205 / 0.0205 | 0.0010 / 0.0010 / 0.0010 |
| 64 shared defaults | 2,000 | 0.0204 / 0.0192 / 0.0203 | 0.3740 / 0.4977 / 0.4975 |
| 8 explicit attributes | 2,000 | 0.1817 / 0.1828 / 0.1831 | 0.0223 / 0.0262 / 0.0258 |
| Strict overlapping sets | 1,024 | 1.4489 / 1.4349 / 1.4441 | 0.0113 / 0.0137 / 0.0212 |
| Reopened scopes | 250 | 0.3617 / 0.3612 / 0.3623 | 0.0004 / 0.0007 / 0.0009 |
| Endpoint ports | 2,000 | 0.0545 / 0.0547 / 0.0547 | 0.0040 / 0.0048 / 0.0055 |
| Strict port updates | 100 | 0.0689 / 0.0703 / 0.0696 | 0.0002 / 0.0003 / 0.0011 |

- Streaming plain connections took 0.0173 / 0.0172 / 0.0173 ms, and strict
  overlapping sets 0.1178 / 0.1180 / 0.1178 ms.
- **Partial attribute reads aren't free,** even on complete input: the
  shared-default case reads 128,000 values and adds about 0.124 ms (about
  1 ns per value). Strict winners also check the gap index.
- Retained output and peak bytes are the same on all three paths, for example
  484,796 retained and 759,476 peak for the explicit attributes. Streaming edge
  views are 24 bytes; folded partial edge views are 40 bytes against 32 for
  complete ones. Views are temporary and allocate nothing.
- A 2,500 × 2,500 product stays one connection. Every path streams a
  1,000-edge prefix with 60,040 bytes of iterator scratch; full materialization
  returns `PairLimit` without allocating the 6.25-million-edge output.

**Node and scope attributes**, Fast, five serial processes. Each cell is
**complete / partial on complete input / partial with gaps**; times include
building the view and reading every entry:

| Input | Node values | Node attributes (ms) | Scope attributes (ms) |
| --- | ---: | ---: | ---: |
| 1,000 empty nodes and scopes | 0 | 0.0053 / 0.0059 / 0.0059 | 0.0053 / 0.0061 / 0.0060 |
| 64 shared defaults | 64,000 | 0.7759 / 0.8250 / 0.8173 | 0.7548 / 0.7833 / 0.7865 |
| 8 explicit node attributes | 8,000 | 0.0933 / 0.0970 / 0.1022 | 0.0284 / 0.0306 / 0.0316 |
| 1,000 reopened contributions | 2,000 | 0.0217 / 0.0241 / 0.0247 | too short to time |
| 1,000 nested scopes | 1,000 | 0.0142 / 0.0142 / 0.0148 | 0.0134 / 0.0147 / 0.0147 |
| 1,000 assignments / gaps | 1,000 | 0.0135 / 0.0144 / 0.0346 | too short to time |

Scope reads include the root: 64,064 values for defaults, 2,002 for explicit
attributes and 1,001 for nesting. Partial answers are larger (known or unknown)
and check the gap index for explicit winners. Reading allocates nothing, even
with an allocation limit of zero. The iterators are 176 bytes (complete) and
192 bytes (partial). These numbers come from the program's `--attributes-only`
mode: `zig build bench-ir-partial -Doptimize=fast -- --attributes-only`.

### Resumable sessions

Sessions are opt-in, and **not** as fast as direct calls: use them when you
need bounded steps or cancellation, and direct calls otherwise. With metering
and cancellation off, a direct call runs its own fast driver. With either one
on, the direct lowering calls (`lowerComplete`, `lowerPartial` and their
fixed-storage forms) run the session machine internally, so they cost about
what a session does.

Two things count differently when you split the work into smaller budgets:

- **Work credits:** the total is the same however you split the budget. With
  growable storage, copy credits can vary slightly with the allocator's resize
  behaviour.
- **Cancellation checks:** every `advance` checks once when it starts, so many
  small budgets mean more checks than one large one.

No work unit was made coarser to improve these numbers. Only the edge
streaming table includes timings with a cancel hook installed; hooked lowering,
materialization, query and attribute sessions haven't been timed with the
current code.

#### Lowering sessions

Measured during 0.6.0 development (commit `d875891`, Zig 0.17.0, October 2026).

`zig build bench-ir-lowering-sessions -Doptimize=fast` compares direct
lowering with a lowering session on smaller inputs. Each process rotates the
routes over four warm-ups and eleven measured rounds. Direct lowering frees its
own scratch before returning, so that is timed; freeing the session isn't. All
session routes compile cancellation support but install no hook.

Fast, median ms:

| Input | Direct | Session `run()` | Budget 4096 | Budget 1 |
| --- | ---: | ---: | ---: | ---: |
| 2,000 connections | 0.2544 | 0.4690 | 0.4452 | 0.8939 |
| 2,000 nodes, three attributes each | 0.3067 | 0.8795 | 0.8771 | 1.7309 |
| 400 reopened scopes | 0.1123 | 0.2146 | 0.2146 | 0.4275 |
| 2,000 nested scopes | 0.0650 | 0.1003 | 0.0998 | 0.1860 |
| Concatenated name with a 64 KiB comment between its parts | 0.0173 | 0.1626 | 0.1618 | 0.3221 |
| 5,000 × 5,000 symbolic product | 0.5048 | 0.9046 | 0.9002 | 1.8391 |

Safe and Small, median ms:

| Input | Safe direct | Safe 4096 | Safe 1 | Small direct | Small 4096 | Small 1 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Connections | 0.2959 | 0.7359 | 1.0097 | 0.3859 | 0.7657 | 1.3949 |
| Attributes | 0.4877 | 1.3999 | 1.8973 | 0.5280 | 1.5048 | 2.5794 |
| Reopened | 0.1590 | 0.3608 | 0.4875 | 0.1713 | 0.3755 | 0.6641 |
| Nested | 0.0977 | 0.1710 | 0.2201 | 0.0813 | 0.1503 | 0.3239 |
| Long comment | 0.0167 | 0.2628 | 0.3550 | 0.0295 | 0.2621 | 0.5048 |
| Symbolic product | 0.7053 | 1.5851 | 2.0795 | 0.8943 | 1.4559 | 2.7600 |

Fast budget-4096 sessions take about 1.5–2.9 times as long as direct lowering
on ordinary inputs, and 9.4 times on the long-comment input (15.7 times in
Safe): the session counts every byte of the comment instead of skipping it in
one step that can't be interrupted. Budget 1 adds the cost of pausing and
resuming.

Heap bytes, direct → session, the same in every build and budget:

| Input | Retained | Peak |
| --- | ---: | ---: |
| Connections | 321,828 → 321,828 | 336,424 → 336,424 |
| Attributes | 766,560 → 678,000 | 1,012,972 → 846,136 |
| Reopened | 183,228 → 193,428 | 215,756 → 232,696 |
| Nested | 194,268 → 194,268 | 281,396 → 281,396 |
| Long comment | 536 → 536 | 1,076 → 1,076 |
| Symbolic product | 943,184 → 943,184 | 1,050,824 → 1,050,824 |

Sessions reserve room for one attribute-map update before doing it, which
changes how storage grows, so session memory can be lower **or higher**: the
reopened input's peak is 7.9% higher. The session object itself is 1,816 bytes
in Fast and Small, 1,880 in Safe. The symbolic product stays one connection and
10,000 nodes, not 25 million edges.

#### Materialization sessions

Measured during 0.6.0 development (commit `ac473db`, Zig 0.17.0, October 2026).

`zig build bench-ir-sessions -Doptimize=fast` (also `safe` / `small`) compares
direct materialization with sessions. One untimed folding pass warms the
process, then each route gets 12 warm-ups and 15 samples, rotating the routes.
Five serial processes per build. Parsing, lowering, reading the output and
freeing the final output are outside timing; freeing scratch is inside.

Sessions with attributes, **budget 4096, no hook**, median ms:

| Input | Fast | Safe | Small |
| --- | ---: | ---: | ---: |
| 2,000 plain edges | 0.0310 | 0.0339 | 0.0355 |
| 64 shared defaults | 0.0315 | 0.0356 | 0.0355 |
| 8 explicit attributes | 0.2847 | 0.3624 | 0.4559 |
| Strict overlapping sets | 2.0265 | 2.5162 | 2.6166 |
| Reopened scopes | 0.4323 | 0.5162 | 0.9660 |
| Endpoint ports | 0.0816 | 0.1087 | 0.1132 |
| Reversed strict port updates | 0.0852 | 0.0895 | 0.1344 |

In an earlier run of this harness, Fast budget-4096 sessions took 1.25–1.73
times the direct time, and budget 1 took 3.0–4.4 times. Use direct
`materialize` when you don't need steps.

- **Memory:** heap bytes match direct materialization in every build and
  budget, retained / peak: plain 38,064 / 63,344; explicit attributes
  484,796 / 759,476; strict overlap 312,156 / 514,632; reopened 13,236 / 21,988;
  ports 177,308 / 263,192.
- The session object is 448 bytes for topology only and 896 bytes with
  attributes in a Fast build, and 472 and 944 bytes in a Safe build. Nothing
  per node or edge is added to the IR or the output.
- The 2,500 × 2,500 product returns `PairLimit` on every route, without
  expanding its 6.25 million pairs.

#### Edge streaming sessions

Measured during 0.6.0 development (Zig 0.17.0, October 2026); columns come
from more than one run.

`zig build bench-ir-edge-sessions -Doptimize=fast` compares the ordinary edge
iterator with a pull session. Each input warms for at least 50 ms and four
rotated rounds, then records eleven rounds; medians of five process medians.
Parsing, lowering, attribute queries and freeing are outside timing; setting up
the iterator or session and reading every edge are inside. An `advance` returns
as soon as **one** edge is ready, even if credits remain.

Fast, median ms:

| Input | Direct | Budget 4096 | Budget 1 | Budget 4096 + hook |
| --- | ---: | ---: | ---: | ---: |
| 2,000 connections | 0.0138 | 0.0123 | 0.0655 | 0.0399 |
| 1,000 three-member sets, 3,000 edges | 0.0173 | 0.0194 | 0.0843 | 0.0511 |
| 400 overlapping strict products, 10 edges | 0.0241 | 0.0267 | 0.0938 | 0.0424 |
| 200 reopened scopes, 20,100 edges | 0.0975 | 0.1495 | 0.4777 | 0.3016 |
| 2,000 port-bearing edges | 0.0133 | 0.0122 | 0.0656 | 0.0368 |
| First 1,000 edges of a 5,000 × 5,000 product | 0.0449 | 0.0410 | 0.0905 | 0.0536 |

Safe and Small, median ms, without a hook:

| Input | Safe direct | Safe 4096 | Safe 1 | Small direct | Small 4096 | Small 1 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Connections | 0.0175 | 0.0126 | 0.0653 | 0.0210 | 0.0124 | 0.0625 |
| Three-member sets | — | 0.0213 | 0.0870 | — | 0.0195 | 0.0973 |
| Strict overlap | 0.0268 | 0.0309 | 0.0978 | 0.0785 | 0.0806 | 0.1525 |
| Reopened | 0.0886 | 0.1579 | 0.4669 | 0.1638 | 0.1548 | 0.4782 |
| Ports | 0.0173 | 0.0126 | 0.0652 | 0.0210 | 0.0123 | 0.0636 |
| Product prefix | 0.0306 | 0.0532 | 0.1004 | 0.0544 | 0.0325 | 0.0892 |

- Without a hook, the session takes a combined path for one-to-one connections,
  for edges between endpoints it has already prepared, and for small
  non-strict sets in a single body. It charges exactly the same credits. Budget
  1, an active hook, strict duplicate removal and scratch growth use the
  step-by-step path.
- On the three-member sets, the Fast budget-4096 session takes 1.12 times the
  direct time. The two-edge nested input is too short to time.
- **Memory:** direct and session peaks match: 0 bytes for one-to-one and port
  edges, 4,144 for small sets, 608 for strict overlap, 144 for nested scopes and
  100,456 for the product prefix. Reopened scopes use 2,516 bytes in Fast and
  Small, 1,884 in Safe. The session object is 488 bytes in Fast and Small, 512
  in Safe. Non-strict streams keep no output array; strict streams keep node
  pairs and a hash table, so they aren't constant-memory.

#### Query sessions

Measured during 0.6.0 development (commit `9cd30d2`, Zig 0.17.0, October 2026).

`IR.hasEdgeSession` and `IR.containsSession` answer edge-existence and
membership questions in steps. `zig build bench-ir-query-sessions -Doptimize=fast`
(also `safe` / `small`) compares direct calls, session `run()`, budgets 1, 64
and 4096, an active interval-1 hook and run-time settings. Each row is 32
queries that alternate a miss on an isolated node with a query on the input's
target, checked against the other routes. Medians of three processes per
build; each warms for at least four rotated rounds and 50 ms, then measures
eleven rotated rounds. Times are **ms per 32 queries**, direct → session at
budget 4096, no hook:

| Query input | Fast | Safe | Small |
| --- | ---: | ---: | ---: |
| 2,000 directed one-to-one connections, existence | 0.0764 → 0.1068 | 0.0795 → 0.13113 | 0.1269 → 0.1275 |
| 2,000 small-set connections, existence | 0.0749 → 0.1000 | 0.0643 → 0.12575 | 0.1118 → 0.1281 |
| 2,000 undirected connections, existence | 0.1000 → 0.1709 | 0.1076 → 0.23404 | 0.1790 → 0.2223 |
| 1,000 reopened scopes, existence | 15.3969 → 30.4107 | 16.94883 → 25.29417 | 62.9452 → 51.2665 |
| Final reopened membership, contains | 0.0306 → 0.0562 | 0.0423 → 0.05471 | 0.1231 → 0.0887 |

The Safe session times, and the Safe direct time for reopened existence, come
from a separate run.

- Fast budget-4096 sessions take about 1.3–2.0 times the direct time; Safe 1.49
  times on reopened existence and about 2.18 times on undirected connections;
  Small 0.7–1.2 times.
- Fast `run()` / budget 1, same rows: 0.1069 / 0.1929, 0.1060 / 0.1879,
  0.1898 / 0.2983, 30.9156 / 55.3299 and 0.0639 / 0.1034 ms.
- Safe reopened existence: `run()` 26.99279 ms, budget 64 26.98592 ms, budget 1
  54.66013 ms, run-time settings at budget 4096 27.27629 ms. Reopened
  membership: budget 1 0.08467 ms, run-time settings 0.05517 ms.
- One-to-one membership, deep membership and the single product query are too
  short to time. The product query checks 2.5 billion possible edges through
  membership indexes without visiting them.
- Without the [query indexes](#optional-query-indexes), a session repeats the
  direct search, so reopened scopes stay expensive. Sessions bound each call;
  they don't lower the total work.
- **Memory:** no heap scratch on any route. With fixed settings, metering and
  complete input, the session state is **72 bytes** for existence and **56
  bytes** for membership in all three builds. Partial, run-time or cancellable
  variants can be larger.

#### Attribute sessions

Measured during 0.6.0 development (Zig 0.17.0, October and November 2026);
some cells come from a later run.

`zig build bench-ir-attribute-sessions -Doptimize=fast` (also `safe` / `small`)
compares direct calls, session `run()`, budgets 1, 64 and 4096, an active
interval-1 hook and run-time settings. Building the source, parsing, lowering,
materializing and finding the handle are outside timing; setting up the
session, scratch and cleanup are inside. Medians of three processes per build,
each with at least four rotated warm-ups and 50 ms, then eleven measured
rounds. Times are **ms per 32 completed operations**; "all" reads the whole
effective attribute list:

| Operation / input | Fast, direct → budget 4096 | Safe, direct → budget 4096 | Session scratch bytes |
| --- | ---: | ---: | ---: |
| All 129 indexed node attributes | 0.05554 → 0.10083 | 0.06342 → 0.11192 | 0 |
| One attribute, 2 KiB quoted key | 0.02092 → 0.037 | 0.02175 → 0.033 | 0 |
| One attribute, 2,000 strict updates | 0.33204 → 0.87483 | 0.34783 → 0.88788 | 0 |
| All attributes, 2,000 strict updates | 0.290 → 1.333 | 0.35625 → 1.34171 | 24 |
| All attributes, 1,000 reversed port updates | 0.17100 → 0.62617 | 0.21121 → 0.63713 | 12 |
| All attributes, 1,000 reopened subgraph contributions | 0.31754 → 1.28608 | 0.43221 → 1.39608 | 12 |
| All two already-folded attributes | 0.00025 → 0.00154 | 0.00025 → 0.00158 | 0 |

- With fixed settings and no hook, a session compares plain key bytes in
  batches; the 32 long-key lookups take 66,848 credits. Budget 1 can't batch:
  Fast stays at about 0.42 ms. With run-time settings it takes about 0.27 ms
  in Fast. In Small, the long-key session took 0.360 ms.
- Large edge inputs cost roughly 2.6–4.7 times the direct operations. Strict
  edges still walk their contributions.
- Strict-update reads, Fast / Safe: `run()` 1.35267 / 1.33946 ms, budget 1
  4.09900 / 4.27033 ms, run-time settings at budget 4096 1.34883 / 1.44263 ms.
- Tiny indexed and folded calls are shown for context; their ratios aren't
  stable.
- **Memory:** with fixed settings and metering, session state is 624 bytes for
  one lookup and 696 for reading all attributes; partial versions are 680 and
  752. One-key lookups allocate nothing, and so does reading all attributes of
  a node, scope, non-strict edge or folded edge. Strict compact reads use 12
  bytes per distinct written edge key, as direct reads do. A
  50,001 × 50,001 symbolic product is queried without expanding it.
- Ordinary attribute access doesn't use these sessions.

### Fixed storage

Fixed storage lets you hand the IR caller-owned buffers instead of an
allocator. It is opt-in; ordinary calls do no sizing or reservation. See
[fixed buffers](IR_CONTROL.md#fixed-buffers-no-allocator).

#### Fixed lowering

Measured during 0.6.0 development (commit `a5ab7f8`, Zig 0.17.0, October 2026).

`zig build bench-ir-fixed -Doptimize=fast` (or `safe` / `small`). Nine process
runs per build, each with four warm-ups and eleven samples per rotating route.
Building the source, parsing, sizing, allocating the caller's buffers and
cleanup are outside timing. Allocation counts come from a separate untimed run.

`fixed used` reserves exactly what a previous run of the same input used. It
shows what fixed storage can save when you know the sizes; it isn't a cheap
sizing pass or a promise for edited input. `fixed bounds` reserves the full
bounds worked out from counts instead. No route expands the 25-million-pair
product.

| Input | Direct Fast: growable → fixed used (ms) | Direct Safe: growable → fixed used (ms) | Fixed session `run`: Fast / Safe (ms) |
| --- | ---: | ---: | ---: |
| 2,000 one-to-one connections | 0.2343 → 0.2006 | 0.3202 → 0.2212 | 0.3634 / 0.5978 |
| 2,000 nodes with attributes | 0.3237 → 0.2418 | 0.5583 → 0.3229 | 0.7471 / 1.1880 |
| 400 reopened-scope statements | 0.1202 → 0.1001 | 0.1991 → 0.1244 | 0.1855 / 0.2924 |
| 2,000 nested scopes | 0.0735 → 0.0637 | 0.1605 → 0.0685 | 0.0716 / 0.1268 |
| 64 KiB comment inside a concatenated name | 0.0175 → 0.0173 | 0.0168 → 0.0166 | 0.1645 / 0.2675 |
| 5,000 × 5,000 symbolic product | 0.5357 → 0.3930 | 1.0112 → 0.4196 | 0.5832 / 0.9953 |

Fixed storage removes copying while lists grow, not name reading or other
semantic work.

Memory, in bytes. Growable peak is live requested memory; fixed peak is the
whole graph-plus-scratch reservation, used or not. Fixed routes make no
allocator calls while building. Inline objects and the borrowed source and
Document are excluded:

| Input | Fast allocator calls: growable → fixed | Retained: growable → fixed used | Peak: growable → fixed used | Full-bounds peak |
| --- | ---: | ---: | ---: | ---: |
| 2,000 one-to-one connections | 33 → 0 | 321828 → 312488 | 336424 → 312776 | 768936 |
| 2,000 nodes with attributes | 66 → 0 | 766560 → 640624 | 1012972 → 640720 | 5810120 |
| 400 reopened-scope statements | 58 → 0 | 183228 → 173960 | 215756 → 174272 | 116088008 |
| 2,000 nested scopes | 44 → 0 | 194268 → 192504 | 281396 → 265112 | 505336 |
| 64 KiB comment inside a concatenated name | 13 → 0 | 536 → 312 | 1076 → 600 | 600 |
| 5,000 × 5,000 symbolic product | 57 → 0 | 943184 → 811360 | 1050824 → 811688 | 811800 |

Observed sizes cut the peak by about **6–44%** on these inputs. Full bounds can
be far larger: the reopened input reserves about **116 MB** with bounds, against
**174 KB** with observed sizes. Most of that is the safe upper bound for
attribute history, not live records. That is why bounds are an explicit choice,
not automatic.

The fixed session object is **2,304 bytes in Fast and 2,368 in Safe**, beside
its buffers. Supporting borrowed storage makes the ordinary graph handle 8
bytes larger; nothing is added per record.

#### Fixed scratch for streaming and queries

Measured during 0.6.0 development (Zig 0.17.0, October and November 2026);
the reopened row's fixed cells come from a later run.

The `...In` operations run the existing streaming and query algorithms on
caller-owned scratch. Ordinary operations don't reserve bounds, track scratch
high-water marks or check which storage they use, and no graph or record fields
were added.

`zig build bench-ir-fixed-queries -Doptimize=fast` (also `safe` or `small`)
compares growable scratch, observed sizes, explicit bounds, and fixed sessions
at budgets 1 and 4096. Five processes per build; eleven warmed, rotating samples
per process. Parsing, lowering, sizing and allocating the buffers are untimed;
setting up, walking and cleanup are timed. `fixed used` reuses a previous run's
high-water counts, as above.

| Input | Direct Fast: growable → fixed used (ms) | Direct Safe: growable → fixed used (ms) |
| --- | ---: | ---: |
| 2,000 one-to-one connections | 0.01321 → 0.01521 | 0.01608 → 0.01733 |
| 1,000 three-member sets | 0.01717 → 0.01963 | 0.01875 → 0.02350 |
| 400 overlapping strict products | 0.02292 → 0.02229 | 0.02604 → 0.02521 |
| 200 reopened-scope connections | 0.09208 → 0.112 | 0.08688 → 0.120 |
| First 1,000 edges of a 5,000 × 5,000 product | 0.04254 → 0.02408 | 0.03408 → 0.03925 |
| 32 reads of all attributes over 2,000 strict updates | 0.47063 → 0.43629 | 0.39963 → 0.38821 |

In Small, the reopened row took 0.226 ms with fixed scratch.

Fixed scratch is a guarantee about allocation and ownership, **not a speedup**:
the reopened input is slower with it. Fixed edge sessions at budget 4096 take
0.00800 / 0.00888 ms for one-to-one connections and 0.10758 / 0.11779 ms for
reopened scopes (Fast / Safe). Fixed attribute sessions take
1.26283 / 1.25738 ms at budget 4096 and 4.60138 / 4.86138 ms at budget 1 for the
32 reads.

Scratch memory, in bytes. Growable peak is live requested memory; fixed is the
whole reservation, including unused slots, marks and hash tables. Every `In`
operation makes no allocator calls:

| Input | Growable peak, Fast / Safe | Fixed, observed sizes | Fixed, full bounds |
| --- | ---: | ---: | ---: |
| One-to-one connections | 0 / 0 | 0 | 24,012 |
| Three-member sets | 4,144 / 4,144 | 4,024 | 12,036 |
| Strict overlap | 608 / 608 | 304 | 304 |
| Reopened scopes | 2,516 / 1,884 | 1,604 | 2,412 |
| Product prefix | 100,456 / 100,456 | 80,000 | 120,000 |
| Strict attribute reads | 192 / 192 | 192 | 192 |

The product stays symbolic: its query holds member lists, not 25 million
edges. Bounds can waste memory; they don't look for one-to-one-only streams or
leave out keys that no edge uses.

With metering on and cancellation compiled out, the complete edge iterator is
280 bytes (growable) or 328 (fixed) in Fast, 304 or 352 in Safe; the edge
session is 456 or 432 bytes in Fast, 480 or 456 in Safe. The attribute iterator
is 176 bytes and the attribute session 696 bytes.

#### Fixed materialization

Measured during 0.6.0 development (commit `eda87c7`, Zig 0.17.0, October 2026).

Caller-owned output and scratch cover complete and partial materialization,
with and without attributes, direct and in sessions. The input IR stays
symbolic. Run one report with:

```sh
zig build bench-ir-fixed-materialization -Doptimize=fast
# Also -Doptimize=safe or -Doptimize=small.
```

The report warms each route for 150 ms, then takes three more warm-ups and the
median of nine samples. Parsing, lowering, allocating the caller's buffers and
sizing are outside the build timing; sizing time is reported separately.
Building includes checking the buffer description and setting up tables. The
output is read and checked against the growable output. Routes: growable,
observed sizes, scanned bounds, and fixed sessions at budgets 4096 and 1.

Selected Fast results with attributes, **observed sizes**:

| Input | Edges | Growable ms | Fixed ms | Growable peak KiB | Fixed output + scratch KiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| One-to-one connections | 2,000 | 0.02075 | 0.01413 | 61.9 | 31.3 |
| Eight explicit keys per edge | 2,000 | 0.16371 | 0.11396 | 741.7 | 414.1 |
| Repeated strict set products | 1,024 | 1.24442 | 1.13642 | 502.6 | 220.5 |
| Reopened strict subgraphs | 250 | 0.29079 | 0.28288 | 21.5 | 14.7 |
| Endpoint ports | 2,000 | 0.05517 | 0.03629 | 257.0 | 132.8 |

- Observed sizes cut peak bytes by 31–56% here. Fixed building never allocates
  or falls back to an allocator, even after running out of room or being
  cancelled. Defaults stay shared with the IR; the output stores only explicit
  and derived winning values and its key list.
- **Bounds aren't sizing advice.** Scanning doesn't remove strict duplicates:
  the reopened input reserves 1,644,656 bytes with scanned bounds, against
  15,060 with observed sizes and a 21,988-byte growable peak. Strict overlap
  reserves 901,664 bytes scanned against 225,824 observed. One-to-one inputs
  have much tighter bounds. The scan took 0.024 ms on the reopened input and
  roughly 0.0002–0.0043 ms on the others, with its own work and cancellation
  allowance. Pass your own upper bounds or previous counts when memory
  matters.
- **Off:** ordinary lowering's machine code is byte-identical with and
  without fixed materialization in all three builds, and allocation peaks,
  credits and graph and session sizes are unchanged. Materialized results are
  56 bytes for topology and 176 bytes with attributes in Fast and Small (200
  in Safe).

### Event construction versus Document construction

Measured during 0.6.0 development (Zig 0.17.0, November 2026).

Both routes produce the same graph type and keep connections symbolic. The
Document route (`IR.parse`) is the default; building the IR directly from DOT
events is opt-in.

```sh
zig build bench-ir-events -Doptimize=fast -- --corpus /path/to/generated
```

The [comparison harness](../bench/ir_event_comparison.zig) uses the 14
generated files and six built-in shapes of the
[whole-route benchmark](#whole-route-parse-check-and-build). Run `safe` and
`small` too; `--case` selects one input, and without `--corpus` only the
built-in shapes run. The CSV includes source length and hash, graph counts and
allocation counts.

Each process alternates Document and event construction, with three warm-ups
and nine timed samples. Two process rounds reverse the order for each input;
the figures below average the two process medians. Timing covers parsing,
default validation and graph construction, including Document release on that
route, but not loading the source or destroying the result. Timing uses
unwrapped `std.heap.smp_allocator`, with growable and shared-Arena storage.

Three separate memory probes per process include parser scratch,
active-statement staging, validation scratch, growth, publication and IR
output. Peaks below are the largest observed **live requested bytes**,
excluding source, stack state and allocator metadata; they are not RSS. Arena
capacity is reported separately. Both routes keep the same final IR bytes on
every input, in every build.

**Time.** Over the 14 generated files (geometric mean, growable storage),
building from events took 9.0% more time than building through a Document in
Fast, 11.1% more in Safe and 16.5% more in Small.

Fast, growable storage; the last six rows are the built-in shapes:

| Input | Document ms | Events ms | Document peak MiB | Events peak MiB |
| --- | ---: | ---: | ---: | ---: |
| nodes | 6.867 | 8.467 | 11.12 | 9.81 |
| edges | 13.898 | 13.691 | 16.64 | 14.53 |
| edge_chains | 67.397 | 70.009 | 97.64 | 92.10 |
| node_attrs | 25.029 | 29.359 | 32.87 | 28.54 |
| edge_attrs | 27.675 | 29.588 | 29.61 | 25.90 |
| attr_stmts | 12.056 | 14.557 | 15.93 | 12.12 |
| subgraphs_flat | 9.719 | 11.129 | 11.93 | 9.62 |
| subgraphs_nested | 10.547 | 12.761 | 11.94 | 10.06 |
| subgraph_endpoints | 9.524 | 11.681 | 14.68 | 11.77 |
| identifiers | 17.460 | 16.398 | 20.81 | 17.82 |
| comments | 16.410 | 16.067 | 16.64 | 14.53 |
| ports | 20.640 | 21.479 | 29.96 | 26.41 |
| minified | 13.713 | 13.920 | 16.64 | 14.53 |
| mixed | 24.830 | 26.368 | 24.42 | 20.24 |
| deep_nesting | 4.205 | 6.249 | 12.54 | 21.71 |
| reopened | 0.223 | 0.262 | 0.29 | 0.20 |
| strict_reopened | 0.222 | 0.259 | 0.29 | 0.20 |
| giant_chain | 6.775 | 7.856 | 13.93 | 16.82 |
| giant_attributes | 14.965 | 15.526 | 11.75 | 13.67 |
| symbolic_product | 6.929 | 9.644 | 11.12 | 18.76 |

Building from events has a lower live peak on every generated file, but not
on every input. Giant enclosing statements keep their children until they can
be replayed, so deep nesting, the giant chain and attribute list, and the
symbolic product can use substantially more memory than Document construction.
The 50,000 × 50,000 product remains one connection, with no implicit edge
expansion.

The edge-chain input has 800,000 nodes and 700,000 symbolic connections; built
from events it makes 185 allocations with growable storage. Large mention and
connection pools grow in private pages of at most 16,384 records and are copied
once into the final contiguous graph. That can mean more allocations but fewer
copied bytes. Construction charges work and checks cancellation for every
record, including that final copy.

Selected Fast Arena capacities, including unused space and abandoned buffers:

| Input | Document Arena MiB | Events Arena MiB |
| --- | ---: | ---: |
| nodes | 34.27 | 24.86 |
| edges | 37.81 | 51.90 |
| edge_chains | 234.87 | 306.68 |
| node_attrs | 90.10 | 81.66 |
| edge_attrs | 94.47 | 103.56 |
| subgraph_endpoints | 31.43 | 42.08 |
| mixed | 90.48 | 69.14 |
| deep_nesting | 44.22 | 71.62 |
| giant_chain | 45.79 | 52.45 |
| symbolic_product | 23.19 | 61.23 |

A lower live peak doesn't guarantee lower Arena capacity: edge attributes, for
example, peak lower with events but reserve more Arena. Paging changes
allocation order and fragmentation. Compare both routes with the allocator and
inputs your application uses.

Partial staging and coverage bookkeeping compile out of complete
construction.

#### Observers

Measured during 0.6.0 development (commit `dc6f4f4`, Zig 0.17.0, November 2026).

**Off (the default):** with no observer bound, the ordinary builder is
selected at compile time. Fast and Safe code was byte-identical with and
without observer support, and retained bytes, live peaks, Arena capacity and
allocation counts matched exactly.

**On.** A counting observer that selects identifiers, statement heads,
delimiters and commit extents and keeps no outline entries, Fast build:

| Workload | Event route ms | With observer ms |
| --- | ---: | ---: |
| nodes | 8.399 | 9.240 |
| edges | 13.772 | 14.741 |
| edge chains | 67.286 | 69.546 |
| node attributes | 28.527 | 31.230 |
| subgraph endpoints | 11.652 | 12.870 |

This selection adds 3–10% time with equal live requested peaks. Your outline
storage and heavier callbacks have their own costs. Each forwarded callback
costs one more IR work credit and a cancellation check; the parser's metering
rules don't change.

### Shared-budget event construction

Measured during 0.6.0 development (Zig 0.17.0, November 2026).

```sh
zig build bench-ir-event-sessions -Doptimize=fast
zig build bench-ir-event-sessions -Doptimize=safe
zig build bench-ir-event-sessions -Doptimize=small
```

The reporter compares one-shot event construction with `Session.run()`, grants
of 4,096 and of 1, the block scanner, and cancellation intervals of 1 and 64
under compile-time and run-time policies. Cancellation rows use grants of
4,096 and attach a counting hook to both phases. Each report takes nine samples
after six warm-ups, rotating route order; the tables use the median of three
reports. No observer is attached.

Times include parsing, checking, graph construction and scratch cleanup. Source
generation and freeing the returned graph are outside the timer. Separate
untimed runs measure requested allocation peaks and verify retained bytes.
These are nine small synthetic shapes, not the 14 generated files above.

Fast, milliseconds; the session columns use the scalar scanner:

| Input | One-shot | Grant 4,096 | Grant 1 |
| --- | ---: | ---: | ---: |
| 2,000 edges | 0.231 | 0.635 | 1.591 |
| 2,000 nodes with attributes | 0.484 | 1.612 | 3.831 |
| 400 reopened subgraphs | 0.208 | 0.526 | 1.182 |
| 2,000 nested scopes | 0.184 | 0.401 | 0.759 |
| Concatenated name with a 64 KiB comment | 0.052 | 0.152 | 0.924 |
| 5,000 × 5,000 symbolic product | 0.732 | 1.901 | 4.491 |
| Sparse ports | 0.237 | 0.638 | 1.606 |
| Dense ports | 0.346 | 0.913 | 2.065 |
| 1,000 eight-node chains with ports | 0.738 | 1.895 | 4.167 |

The long-comment case, scalar scanner, grants of 4,096:

| Build | Session | One-shot | Session / one-shot |
| --- | ---: | ---: | ---: |
| Fast | 0.152 ms | 0.052 ms | 2.94× |
| Safe | 0.192 ms | 0.051 ms | 3.73× |
| Small | 0.268 ms | 0.082 ms | 3.27× |

Within one grant, a session runs scanner and name-hashing steps in a loop up to
the remaining grant, polling allowance and IR work limit, stopping at phase
changes and event handoffs. Credits stay one per step. The fixture is a comment
inside a concatenated name, not a Unicode-name benchmark.

Sessions are an explicit scheduling choice, not a faster replacement for
`parse`. One-credit grants return to the caller after each credit, and
interval-one cancellation can't batch across polls.

**Memory.** Final graph bytes match the one-shot route on every input. For
2,000 nested scopes the session peak is **893,228** requested bytes against
893,088 for one-shot (**140 bytes / +0.016%**), and the Arena reserves
2,351,978 bytes. The other eight shapes stay 0–140 bytes above one-shot.

The nesting stack grows only before an opening brace that may need another
frame, doubling like ordinary DOT parsing, and is freed before the graph is
returned; the 2,000-level case reserves 2,048 frames. Copies advance by at most
64 bytes per credit.

Doubling has a cost: peaks jump just past a growth boundary. In a sweep of 17
depths from 64 to 20,000, the session peak was 279,104 bytes at depth 513 and
9,561,488 bytes at depth 20,000, where the Arena reserved 27,634,756 bytes.
These are temporary capacity and copy costs; retained graph bytes don't change.
`max_bytes` still bounds peak live requested bytes, including old and new
buffers. It does not bound allocator-internal Arena retention or process RSS.

The inline session is 4,816 bytes in Fast and Small and 4,984 in Safe, separate
from the heap figures.

### Fixed-storage event construction

Measured during 0.6.0 development (commit `895dcee`, Zig 0.17.0, November 2026).

Fixed event construction is opt-in; ordinary `IR.parse` still builds through a
Document. Both routes keep edge sets symbolic.

```sh
zig build bench-ir-fixed-events -Doptimize=fast -- --corpus /path/to/generated
```

Repeat with `safe` and `small`; `--case NAME` selects one input. The reporter
alternates fixed Document → validation → fixed IR with fixed event
construction, using three warm-ups and nine samples. Allocations, source
loading and capacity probes are outside timing. The CSV gives total time,
separate Document-route phases, an optional counting pass, retained bytes,
scratch, source hash and graph counts. Event construction interleaves scanning,
checking and building, so its phase columns are zero rather than separate
passes.

Memory here is the **required caller-owned reservation**, not RSS. Document
pools and retained IR are counted; parser frames reuse lowering scratch once
parsing ends. Fixed-event totals include parser, active-statement, validation,
replay, grouping and lookup scratch. Source bytes, inline call and session
state, allocator overhead and caller-owned diagnostics and observers are
excluded on both sides. Construction makes no allocation and no implicit edge
expansion. Semantic checks, staging, work charges and cancellation polling all
stay in place.

Over the 14 generated files (geometric mean), with exact-fit reservations:

| Build | Event time versus fixed Document | Event memory versus fixed Document |
| --- | ---: | ---: |
| fast | +1.4% | -26.5% |
| safe | +1.7% | -26.5% |
| small | +3.4% | -26.5% |

The effect depends on the input. Small, exact-fit reservations:

| Input | Events ms | Fixed Document ms | Event peak MiB |
| --- | ---: | ---: | ---: |
| nodes | 11.163 | 8.914 | 7.49 |
| edges | 19.541 | 22.300 | 11.30 |
| edge chains | 99.533 | 99.495 | 71.32 |
| node attributes | 51.950 | 47.144 | 21.22 |
| subgraph endpoints | 15.135 | 12.459 | 10.83 |
| dense ports | 28.095 | 29.532 | 18.78 |
| mixed | 41.528 | 40.397 | 16.97 |
| deep nesting, 50,000 levels | 5.964 | 4.574 | 15.76 |
| giant chain, 100,000 nodes | 8.809 | 9.441 | 14.35 |
| 50,000 × 50,000 symbolic product | 10.521 | 8.479 | 15.88 |

Flat statement staging is reused; giant statements must stay staged until they
can be replayed safely. Avoiding a Document therefore doesn't guarantee lower
memory or faster construction: deep nesting reserves 10.87 MiB through a
Document and 15.76 MiB from events, and the symbolic product 9.77 and
15.88 MiB. The product remains one symbolic connection, not 2.5 billion edges.

Sizing is an explicit choice. Across the same generated files:

| Reservation | Event memory versus fixed Document |
| --- | ---: |
| Exact counts and observed high-water scratch | -26.5% |
| Twice those counts | -14.9% |
| Count-derived graph and scratch bounds | +24.2% |

`parseBounds` deliberately covers whole-input staging. It does not reserve
anything automatically, and can cost substantially more than an application
budget or previous peaks from the same constructor. In the ordinary edges case,
exact reservations are 15.50 / 11.30 MiB (Document / events); bounds reserve
33.66 / 33.28 MiB. Counting is not free either: in Fast, `measureIn` takes
2.978 ms there. If you need that pass first, add it to construction:
13.926 / 12.534 ms for Document / events. Callers with earlier counts or
explicit limits don't pay it.

**Partial bookkeeping.** A separate Fast probe uses identical valid input with
complete and partial constructors, reserving the larger one-shot or session
scratch peak for each. Flat 2,000-edge input adds 40 scratch bytes when partial
bookkeeping is selected (224 → 264 B); 2,000 nested scopes add 72,040 B, and
the 10,000-node symbolic-set input adds 280,056 B. Recovery records follow the
active statement, not the whole flat file. On a broken 2,000-edge input with 40
bad attribute statements, partial fixed events keep later edges and use
234,032 B of graph plus scratch. No storage failure publishes a partial graph.

**Sessions.** On nine small valid shapes with cancellation at interval one in
both stages, complete Small sessions cost 2.20×, 2.19× and 4.42× direct
cancellable event construction for `run()`, grants of 4,096 and one-credit
grants. The fixed route removes allocations, not the scheduling and checkpoint
work. Exact scratch counts can differ between one-shot and session
construction; use peaks from the same constructor. Fixed storage doesn't relax
metering or cancellation.

## Cost of opt-in features

**Partial DOT results** ([editors](EDITORS.md#keep-the-finished-part-of-a-dot-file)).
The compile-time-settings figures here were measured during 0.5.0 development,
on the same machine, and weren't re-run for the release:

- **Off:** with compile-time settings, no measurable change (−1.0% to +0.5%
  across scanners, storage and both builds). The off cost with run-time
  settings wasn't measured.
- **On:** parsing is a few percent slower. Scalar scanner, Fast build:

| Input | Fixed buffers | Growing buffers |
| --- | ---: | ---: |
| Nodes | −6.0% | −2.5% |
| Edges | −5.3% | −6.9% |
| Subgraph edge ends | −7.9% | −8.9% |

- **On, with run-time settings:** 0–2% slower than the same profile with it
  off (`runtime_partial` against `runtime_baseline` in the
  [settings tables](#compile-time-and-run-time-settings)).
- **Memory, on:** fixed buffers use nothing extra. Growing buffers use 104 bytes
  more at their peak, and keep 26–34% more memory afterwards, because the lists
  aren't trimmed when parsing ends. Exact size hints or fixed buffers avoid that.

**Keeping label trees** costs memory for every kept tree; how much depends on
the labels. It hasn't been timed yet.

**Other opt-in features**, in short:

| Feature | When off | When on | Details |
| --- | --- | --- | --- |
| Cancellation interval above 1 (unreleased) | Interval 1 is the default | Same credits, fewer cancel checks | [Cancellation intervals](#cancellation-intervals) |
| Attribute string checks (unreleased) | Same profile type; identical machine code | Each checked value can be read again; no extra allocation | [Attribute string processing](#attribute-string-processing) |
| Early outline events (unreleased) | Identical machine code; no storage | One credit per extra callback | [Early outline events](#early-outline-events) |
| Unfinished-token previews (unreleased) | Identical machine code | 16 bytes per event session; callbacks depend on the budget | [Unfinished-token previews](#unfinished-token-previews) |
| Delimiter events, commit extents and coverage (unreleased) | Same memory, session sizes and cancel checks | One credit per delimiter; 24 or 40 bytes per event session | [Delimiter events, commit extents and coverage](#delimiter-events-commit-extents-and-coverage) |
| Graph IR (unreleased) | Identical machine code when unused | Lowering time and memory | [Lowering a Document](#lowering-a-document) |
| Typed and custom value reads (unreleased) | Identical machine code when unused | Code for each read you call; no allocation | [Typed value reads](#typed-value-reads) |
| Graphviz attribute reads (unreleased) | Identical code when unused | No allocation; fixed-size sessions | [Numeric Graphviz attributes](#numeric-graphviz-attributes) |
| Label port lookup (unreleased) | Identical machine code | Some construction time; no allocation per lookup | [Label port lookup](#label-port-lookup) |
| Partial IR (unreleased) | No work in complete lowering | 32 bytes per gap; slower known/unknown lookups | [Partial IR](#partial-ir) |
| Folded attributes (unreleased) | Topology-only output runs no folding code | Builds winning values once; faster repeated reads | [Streaming and materializing edges](#streaming-and-materializing-edges) |
| Materialized adjacency (unreleased) | Default `.none`; nothing built | Rows take exact extra memory and build time | [Optional materialized adjacency](#optional-materialized-adjacency) |
| IR query indexes (unreleased) | Identical machine code | Extra arrays and lowering time; much faster `hasEdge` | [Optional query indexes](#optional-query-indexes) |
| IR sessions (unreleased) | Direct calls without metering or cancellation don't use them | Slower than direct; bounded steps and cancellation | [Resumable sessions](#resumable-sessions) |
| Fixed IR storage (unreleased) | Ordinary calls do no sizing | No allocator calls; reservation can exceed use | [Fixed storage](#fixed-storage) |
| Building the IR from events (unreleased) | `IR.parse` builds through a Document | More time on most inputs; often a lower live peak, not always | [Event construction versus Document construction](#event-construction-versus-document-construction) |
| Event observers (unreleased) | Ordinary builder; identical Fast and Safe code | 3–10% more time with a counting observer | [Observers](#observers) |

## How these were measured

- **Machine:** Apple M4 Pro, 14 CPU cores, 48 GiB RAM, native aarch64 macOS
  (27.0, 26A428, for the 0.5.0 sections). The CPU was not pinned and its speed
  was not fixed. Every section was measured on this machine.
- **Builds:** the 0.5.0 sections used Zig 0.16.0, `ReleaseFast` and
  `ReleaseSafe`. Unreleased sections used Zig 0.16.0 or Zig 0.17.0 as each
  section says, and often `ReleaseSmall` or `small` too.
- **Running:** the [benchmark programs](../bench/) were built before timing and
  ran one at a time, with no builds, tests or other benchmarks running.
- **Repeats:** in the 0.5.0 sections, each time is the median of five runs, and
  each run reports the median of its own timed rounds. The order of scanners
  and builds alternated between repeats, and no runs were thrown away.
  Unreleased sections say how many process runs they used (from two to nine),
  usually alternating the compared variants.
- **Rounding:** numbers are rounded as the benchmark programs print them. DOT
  speeds in the 0.5.0 sections are worked out from the source size and the
  time, rather than copied from the programs' MiB/s output.

Warm-up and timed rounds per benchmark, as set in the benchmark sources. When a
round does several operations, the time shown is per operation:

| Benchmark (step) | Warm-up per case | Timed rounds | Operations per round |
| --- | --- | ---: | --- |
| `bench`, `bench-lexer`, `bench-session`, `bench-subgraphs` | 2 rounds | 9 | 1 |
| `bench-policy` | at least 150 ms | 9 | 4 |
| `bench-cancellation` | at least 150 ms | 9 | 1 |
| `bench-markup` | 5 rounds | 9 | 16 |
| `bench-composition` | 3 rounds | 9 | 10 |
| `bench-identifiers` | 3 rounds | 9 | 4 |
| `bench-linking` | 3 rounds | 15 | 4 |
| `bench-metering` | 2 rounds | 7 | 4 |
| `bench-previews` | 2 rounds | 7 | 8 |
| `bench-event-boundaries` | 2 rounds | 7 | 4 |
| `bench-string` | 2 batches | 7 | at least 1,000 calls |
| `bench-string-sessions` | 2 batches | 7 | at least 100 calls |
| `bench-logical-strings` | 2 batches | 5 | at least 100 calls |
| `bench-string-integration` | 3 rounds | 9 | 3 |
| `bench-string-passthrough` | 2 rounds | 9 | at least 128 calls |
| `bench-ir` (lowering, attributes, bulk attributes) and `bench-ir-materialized` | 2 rounds | 9 | 1 |
| `bench-ir` (values) | 3 rounds | 9 | 1 |
| `bench-ir-pipeline`, `bench-ir-events` | 3 rounds | 9; 3 separate memory probes | 1 |
| `bench-ir-fixed-events` | 3 rounds | 9 | 1 |
| `bench-ir-event-sessions` | 6 rounds | 9 | 1 |
| `bench-ir-reads`, `bench-ir-custom-reads`, `bench-ir-graphviz` | 2 rounds | 9 | at least 64 reads |
| `bench-ir-enum` | 2 rounds | 9 | 2,048 × 128 lookups |
| `bench-ir-label-ports` | construction: 10 ms | construction: as many as fit in 20 ms; lookups: as many as fit in 25 ms | lookups: 8 |
| `bench-ir-partial` | at least 100 ms, then 2 rounds | 9 | 1 |
| `bench-ir-partial-edges` | at least 100 ms | 9 | 1 |
| `bench-ir-sessions` | 12 rounds | 15 | 1 |
| `bench-ir-lowering-sessions`, `bench-ir-fixed` | 4 rounds | 11 | 1 |
| `bench-ir-edge-sessions`, `bench-ir-fixed-queries` | at least 4 rounds and 50 ms | 11 | 1 |
| `bench-ir-query-sessions`, `bench-ir-attribute-sessions` | at least 4 rounds and 50 ms | 11 | 32 |
| `bench-ir-query-indexes` | lowering: at least 100 ms; queries: at least 80 ms | lowering 11, queries 9 | queries: enough for at least 1 ms |
| `bench-ir-fixed-materialization` | at least 150 ms, then 3 rounds | 9 | 1 |
| `bench-ir-adjacency` | 3 rounds | 9 | 1 |

The string benchmarks repeat each call many times per batch (more for shorter
inputs) and report the time per call. Several numbers on this page come from
custom runs of these programs (more processes, longer warm-ups); each section
says so.

**What isn't timed:** building the test input, reading files, and storing or
printing diagnostics. Diagnostics are counted but thrown away. Fixed-buffer
benchmarks also leave out sizing and setting up the buffers.

**What isn't covered:** real-world files, `ReleaseSmall` speed in the 0.5.0
sections, step-by-step markup parsing, the peak memory of markup trees built
with an allocator, and comparisons with older releases.

**How much runs varied.** The five DOT parse-and-validate runs for 0.5.0 fell
within these ranges. They are just the lowest and highest results, not
confidence intervals:

| Build / scanner | Growing (ms) | Hinted (ms) |
| --- | ---: | ---: |
| Fast / scalar | 7.81–8.26 | 6.50–6.88 |
| Fast / block | 8.01–8.30 | 6.77–7.27 |
| Safe / scalar | 8.74–9.25 | 7.30–7.45 |
| Safe / block | 9.90–10.17 | 8.14–8.51 |

Short tests varied more. The `plain` label-checking case ranged from 0.024 to
0.065 ms in the Fast build, and 1,000 sibling subgraphs from 0.026 to 0.035 ms.
Some markup cases also moved between runs: plain `text` with the scalar scanner
in a Safe build ranged from 0.636 to 0.849 ms. Even identical machine code can
time differently from one process to the next, depending on where the code
lands in memory. Treat small differences between settings or builds as noise,
not as dependable speedups.

In the settings benchmark, run-time settings are read in a way the compiler
can't see in advance, so it can't optimize them away. That reading happens
outside the timer.

## Running the benchmarks

Run one benchmark at a time, with no builds or other heavy work running. Pick
the build with `-Doptimize=fast`, `safe` or `small`, run each one several times
(five for the 0.5.0 tables) and take the median.

```sh
zig build bench -Doptimize=fast -Dlexer=scalar
zig build bench-markup -Doptimize=fast -- --graphviz-only
zig build bench-ir -Doptimize=safe
zig build check-benches  # only checks that they compile
```

`-Dlexer=scalar`, `block` or `auto` (the default, which means scalar) picks the
scanner for `bench`, `bench-lexer`, `bench-session` and `bench-subgraphs`.
The other benchmarks cover both scanners where it matters.

### Every benchmark step

| Step | What it measures | Options after `--` |
| --- | --- | --- |
| `bench` | DOT parse and validate, growing and hinted ([throughput.zig](../bench/throughput.zig)) | |
| `bench-lexer` | The DOT scanner on its own | |
| `bench-session` | DOT sessions with metering and cancellation | |
| `bench-subgraphs` | Sibling and nested subgraphs | |
| `bench-policy` | Compile-time against run-time settings | |
| `bench-markup` | Markup parsing, memory, execution options and validation | `--rules-only`, `--validation-only`, `--scopes-only`, `--graphviz-only` |
| `bench-composition` | DOT with markup label checking: time, allocator calls, peak bytes | |
| `bench-cancellation` (unreleased) | Cancellation intervals for both parsers | |
| `bench-metering` (unreleased) | DOT and markup parsing: default, tiny and batched budgets, cancellation, run-time settings | |
| `bench-identifiers` (unreleased) | Checked against parser-recognized names in an event-only index | |
| `bench-linking` (unreleased) | Default parsing with lexer or name helpers linked, each in a separate program; CSV | |
| `bench-previews` (unreleased) | Unfinished-token previews: time, callbacks, credits, session size | |
| `bench-event-boundaries` (unreleased) | DOT delimiters, commit extents and coverage: time, callbacks, credits and session size; CSV | |
| `bench-string` (unreleased) | Standalone exact, ASCII-insensitive, Unicode and custom checks | `--csv` |
| `bench-string-sessions` (unreleased) | String metering and cancellation | `--csv` |
| `bench-logical-strings` (unreleased) | String checks through DOT, markup and plain readers | `--csv` |
| `bench-string-integration` (unreleased) | Attribute string checks in DOT and markup, with allocator totals | `--csv` |
| `bench-string-passthrough` (unreleased) | Real DOT quote scanning, then simulated string checks | |
| `bench-ir` (unreleased) | IR lowering, expansion, attributes, values and bulk attributes (four programs, one after another) | |
| `bench-ir-pipeline` (unreleased) | Parse/check/lower phase times, whole-route live peaks, growth and Arena capacity; CSV | `--corpus PATH`, `--case NAME` |
| `bench-ir-events` (unreleased) | Whole-route Document and event construction: time, live peaks and Arena capacity; CSV | `--corpus PATH`, `--case NAME` |
| `bench-ir-fixed-events` (unreleased) | Fixed Document and event construction: exact, bounded and roomy reservations, counting cost and total memory; CSV | `--corpus PATH`, `--case NAME` |
| `bench-ir-event-sessions` (unreleased) | One-shot event construction against shared-budget sessions: time, memory, allocations and credits; CSV | |
| `bench-ir-materialized` (unreleased) | Folded attributes against compact reads | |
| `bench-ir-partial` (unreleased) | Partial IR lowering, lookups, mentions and pair queries | `--attributes-only` |
| `bench-ir-partial-edges` (unreleased) | Complete against partial edge streaming, folding and memory | |
| `bench-ir-sessions` (unreleased) | Direct against resumable materialization | |
| `bench-ir-lowering-sessions` (unreleased) | Direct against resumable lowering | |
| `bench-ir-edge-sessions` (unreleased) | Direct against resumable edge streaming | |
| `bench-ir-query-sessions` (unreleased) | Direct against resumable `hasEdge` and membership queries | |
| `bench-ir-attribute-sessions` (unreleased) | Direct against resumable attribute lookups and reads | |
| `bench-ir-reads` (unreleased) | Typed reads, bounded reads, sessions and conversion of owned text; CSV | |
| `bench-ir-custom-reads` (unreleased) | Both custom reader forms, bounded calls and sessions compared with a manual scalar loop; CSV | |
| `bench-ir-enum` (unreleased) | Direct and sorted incremental tag matching; CSV | |
| `bench-ir-graphviz` (unreleased) | Numeric and enum Graphviz reads against manual lookup and conversion; CSV | |
| `bench-ir-label-ports` (unreleased) | Retained-label construction cost with and without ports, and port lookups | |
| `bench-ir-query-indexes` (unreleased) | Optional query indexes: lowering, memory, repeated queries | |
| `bench-ir-adjacency` (unreleased) | Optional adjacency: building, walking, memory | |
| `bench-ir-fixed` (unreleased) | Fixed-storage lowering: sizing, allocator calls, memory, time | |
| `bench-ir-fixed-queries` (unreleased) | Fixed scratch for streaming and queries | |
| `bench-ir-fixed-materialization` (unreleased) | Growable against fixed materialization | |
| `test-phase-memory` (unreleased) | Tests the requested-byte and Arena accounting that several IR benchmarks use (also part of `zig build test`) | |
| `perf-string` (unreleased) | Compares string benchmarks against a Git revision; see below | see below |
| `string-size-probes` (unreleased) | Installs the Wasm size probes | |
| `check-wasm` (unreleased) | Runs the Wasm probes and checks which keep the folding table (needs Node) | |
| `check-benches` | Compiles the benchmarks without running them | |

Without an option, `bench-markup` runs the parsing, memory, execution-option
and validation measurements, but not the `--scopes-only` and `--graphviz-only`
runs, which need their option. `--rules-only` runs only the name and reference
checks; `--validation-only` runs those plus the encoding checks and validation
with cancel checks. `--csv` prints machine-readable rows.
`bench-ir-partial -- --attributes-only` runs only the attribute reads.
The generated files for `--corpus` (`<case>_M.dot`, about 100,000 statements
each) aren't in the repository; without `--corpus`, those three steps run their
built-in shapes only. Other benchmark steps don't take options: `zig build`
doesn't pass arguments to them. `-Dstring-default-only=true` compiles only the
default paths of `bench-string-integration`.

`bench-policy` warms each case for at least 150 ms and averages four parses per
sample, because two short warm-up parses didn't reliably settle the first case.

### One-command string comparison

> **Unreleased.** Not in 0.5.0.

`perf-string` compares the working tree with a Git revision:

```sh
zig build perf-string -- --baseline HEAD
zig build perf-string -- --baseline HEAD --modes fast,safe,small --runs 5
zig build perf-string -- --baseline HEAD --suites sessions --modes fast
```

| Option | Default | Meaning |
| --- | --- | --- |
| `--baseline REF` | `HEAD` | Git commit or ref to compare with |
| `--modes LIST` | `fast,safe` | Any of `fast`, `safe`, `small` (not the old `Release*` names) |
| `--suites LIST` | `native,sessions` | Any of `native`, `sessions`, `logical`, `integration`, `host-defaults` |
| `--runs N` | `3` | Process runs per side: an odd number from 3 to 31 |
| `--threshold PERCENT` | `5` | Flag median time increases above this |
| `--output DIRECTORY` | `zig-out/perf-string/<timestamp>/` | A new report directory; an existing one is refused |
| `--help` | | List the options |

The suites:

- `native`: UTF-8, UTF-16LE and UTF-32LE, the available comparison modes, and
  built-in and custom equality. Seven timed batches after two warm-ups.
- `sessions`: UTF-8 default encoding validation, exact equality, run-time
  settings, budgets 1 and 64, cancellation intervals 1 and 64, custom stepped
  and batched validators, and membership. Seven after two.
- `logical`: plain, DOT and markup readers on short, long, Unicode and
  glue- or reference-heavy values, including budgets 1 and 64 and exact
  credit and session-size accounting. Five after two.
- `integration` and `host-defaults`: DOT and markup attribute checks, and the
  default-only programs. Nine after three.

The reporter copies both source trees and the current benchmark harness,
builds everything with the **same compiler**, then runs one benchmark at a time,
alternating before and after. It reads Git objects without checking out or
changing a branch. Both revisions must build with that compiler: revisions that
still need Zig 0.16.0 can't be compared with Zig 0.17.0 without porting them
first. A baseline that lacks a required API fails the build; it isn't treated
as passing. Comparison modes that are new in the working tree are reported as
**new**, with no made-up baseline or percentage.

Each report includes:

- `summary.md`: group summaries, and timings and decimal MB/s for every case.
- `results.csv` and `raw/`: medians, observed ranges, per-run results, session
  sizes, credit totals and cancellation check counts.
- `metadata.txt`, source manifests and the captured harness and sources:
  compiler, architecture and OS, revision, dirty-tree status and the exact
  inputs needed to reproduce it.
- `binaries.csv`: sizes of the benchmark programs, **not the library size**.

A time increase above `--threshold` whose run ranges don't overlap is flagged
`slower`. An increase above the threshold with overlapping ranges is
`inconclusive`. Neither this rule nor a geometric mean replaces looking at
individual cases; `within_threshold` is not a promise of no slowdown. The
suites use hot buffers and throw diagnostics away. Zero processor heap
allocations in these inputs don't mean zero process memory, zero stack use, or
zero allocations with growable bags or your own callbacks. All builds finish
before timing; avoid other heavy work while the measurements run.

The reporter is tested by `zig build check-tools` and `zig build test`. It
doesn't run the DOT or markup parsing benchmarks, sample RSS or check Wasm
sizes.

## Examples

- [fixed_buffer.zig](../examples/fixed_buffer.zig): the whole pipeline with no
  allocator, printing the storage size
- [bounded.zig](../examples/bounded.zig): a work-budget loop, then cancelling a
  session
- [policies.zig](../examples/policies.zig): compile-time settings, run-time
  overrides and sessions bound to settings
- [resumable_graph.zig](../examples/resumable_graph.zig): lowering a Document
  into the IR in bounded steps
- [resumable_query.zig](../examples/resumable_query.zig): pausing an
  edge-existence query without expanding edges
- [fixed_graph.zig](../examples/fixed_graph.zig): IR storage you own
- [fixed_edge_stream.zig](../examples/fixed_edge_stream.zig): streaming edges
  with scratch you own
- [materialized_attributes.zig](../examples/materialized_attributes.zig):
  folding edge attributes once, then reading them directly
- [graph_adjacency.zig](../examples/graph_adjacency.zig): building adjacency
  only when you ask for it

Run them with `zig build examples`. The programs that produced the numbers on
this page are in [bench/](../bench/).
