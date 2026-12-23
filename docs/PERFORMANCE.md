# Performance

How fast the parsers are and how much memory they use. Measurements use one
machine and made-up test files. Use the numbers as a rough guide: your files,
hardware and settings will give different results.

Where the numbers come from:

- **Measured for 0.6.0.** Unless a line says otherwise, every number was
  measured on the 0.6.0 code (commit `c22c0f6`) with Zig 0.17.0 in December
  2026. Each one is the median of five separate runs on a quiet machine.
- **Development measurements.** A few numbers need a special build or a test
  program that isn't in the repository, so they weren't repeated for the
  release. They are marked **development measurement**, with the date. Later
  changes may have moved them.
- **Comparing with 0.5.0.** The numbers published for 0.5.0 used Zig 0.16.0, so
  part of any difference comes from the compiler. To compare two revisions
  yourself, build both with the same compiler; see [running the
  benchmarks](#running-the-benchmarks).

[How these were measured](#how-these-were-measured) has the details.

Reading the tables:

- **MB** means 1,000,000 bytes, and **MB/s** means MB per second. **KiB** means
  1,024 bytes, and **MiB** means 1,048,576 bytes.
- A timing cell like `7.85 / 348.2` means **7.85 ms, which is 348.2 MB/s**.
  Both numbers describe the same run.
- **Fast**, **Safe** and **Small** are optimized builds: `-Doptimize=fast`,
  `safe` and `small`.
- Memory is the number of bytes the library asked its allocator for, unless a
  table says otherwise. It is not the program's total memory use (RSS).
- **Identical machine code** means the benchmark program compiled to
  byte-for-byte the same code with and without a feature. This is the best
  evidence here that a feature you don't use costs nothing. These comparisons
  need a build without the feature, so they were made when each feature was
  added and weren't repeated for the release. Two identical programs can still
  time a few percent apart; treat that as noise.

## At a glance

- **DOT:** parsing and validating a 2.7 MB file takes 5.9 ms (about 460 MB/s)
  in a Fast build, or 5.0 ms (about 540 MB/s) with size hints. See [parse and
  validate](#parse-and-validate).
- **Memory:** the document takes about 34 bytes per statement, and your source
  is never copied. With an arena, size hints cut the memory for that file from
  37.6 MB to 8.4 MB. See [memory](#memory).
- **Scanners:** the default scalar scanner is faster end to end. The block
  scanner wins on long names and labels. See [scanners](#scanners).
- **Small steps:** with both metering and cancel checks on, parsing takes about
  1.9 times as long. See [step-by-step sessions](#step-by-step-sessions).
- **Markup:** about 310 to 460 MB/s for markup full of tags and attributes, and
  much faster for mostly plain text. These are structural-mode parsing numbers.
  Checking Graphviz tag and attribute names afterwards ran at about 2,900 MB/s
  on the test labels. See [markup on its own](#markup-on-its-own).
- **Labels in DOT:** a file with 1,000 small labels is parsed and checked at
  about 190 MB/s, with only 7 allocations (labels in structural mode). See [DOT
  with label checking](#dot-with-label-checking).
- **Strings:** an exact check of a 19-byte UTF-8 value takes 10.7 ns, with no
  heap allocation. See [standalone strings](#standalone-strings).
- **Graph IR:** building the IR for 10,000 connections takes 0.83 ms.
  `{a b} -> {c d}` stays one connection: a 50,000 × 50,000 product keeps
  7,848,888 bytes, not 2.5 billion edges. See [the graph IR](#the-graph-ir).
- **Optional features:** early outline events, token previews, attribute string
  checks, typed and Graphviz value reads, label port lookup and IR query indexes
  are off or unused by default. When they are off, the measured benchmark
  programs compiled to identical machine code. What they cost when on is in
  [cost of opt-in features](#cost-of-opt-in-features).

<a id="scanner-and-validation-updates"></a>

## Parse and validate

The [DOT throughput benchmark](../bench/throughput.zig) uses a 2.733 MB file
with 200,000 statements: numbered nodes alternating with `--` edges. Settings
are the defaults. Times include `parseAndValidate` and its allocations into a
fresh arena, but not freeing the arena.

"Hinted" passes exact size hints, taken from the known contents of the file.
The time it would take `measure` to work them out is **not** included.

| Build | Scanner | Growing | Hinted |
| --- | --- | --- | --- |
| Fast | scalar | 5.94 / 460.2 | 5.04 / 542.3 |
| Fast | block | 7.39 / 369.9 | 6.71 / 407.4 |
| Safe | scalar | 6.76 / 404.3 | 5.46 / 500.6 |
| Safe | block | 8.65 / 316.0 | 7.24 / 377.5 |
| Small | scalar | 8.56 / 319.3 | 7.68 / 355.9 |
| Small | block | 10.59 / 258.1 | 9.77 / 279.8 |

Comments are cheap to skip: a comment-heavy file with 100,000 statements (8.6
MB) parses at 1,400 MB/s in a Fast build, 1,400 MB/s in Safe and 1,230 MB/s in
Small, without validation.

## Memory

For the same 200,000-statement file. The sizes were the same for both scanners
and all three builds:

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
rows below in all four build modes.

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

More sizes, in Fast and Small builds:

| Type | Size (bytes) |
| --- | ---: |
| DOT session with run-time settings | 1,424 |
| Markup node / attribute | 20 / 20 |
| Markup nesting frame / attribute-key scratch entry | 12 / 8 |
| Markup diagnostic / validation result | 36 / 32 |
| Markup session: default / bounded / run-time settings | 440 / 448 / 528 |
| Markup `Document` | 56 |
| Markup node / attribute view | 64 / 64 |
| Markup root/child iterator / attribute iterator | 64 / 64 |

**Debug and Safe builds.** Two list safety locks in the markup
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
  hold it are 8 bytes bigger too. Copying a view still copies no source or tree
  and doesn't allocate. Node and attribute records are still 20 bytes. Keeping
  the finished part after a failure reuses the same buffers, without
  allocating. Growing buffers keep their spare room after a failure: an owned
  result holds it until `deinit()`, and a workspace keeps it for the next call.
- **DOT partial results and kept label trees** have their own
  [memory costs](EDITORS.md#memory). They add 8 bytes to the default DOT
  session and 56 bytes to run-time-settings sessions, because those must be
  able to keep partial results too. Default node and edge allocations are
  unchanged, and no list of label results is allocated unless label trees are
  kept.

## Scanners

The [lexer benchmark](../bench/lexer.zig) times the DOT scanner on its own, in
a Fast build. Each pattern is repeated 65,536 times. The `long HTML label` row
only measures how fast DOT finds where a `<...>` value ends, not checking what
is inside it.

| Pattern | Source (MB) | Scalar | Block |
| --- | ---: | --- | --- |
| short names and punctuation | 1.114 | 3.15 / 353.7 | 5.48 / 203.3 |
| short names, spaces and line breaks | 0.983 | 1.56 / 630.2 | 3.23 / 304.3 |
| keywords and numbers | 3.670 | 3.00 / 1,223.3 | 5.80 / 632.8 |
| quoted strings and comments | 2.228 | 1.55 / 1,437.6 | 4.44 / 501.9 |
| long HTML label | 80.806 | 25.65 / 3,150.3 | 8.46 / 9,551.5 |
| long name | 4.260 | 2.67 / 1,595.4 | 2.04 / 2,088.2 |

The block scanner wins on long runs, but scalar wins on quoted strings and
comments. A faster scanner alone doesn't mean a faster parse overall: end to
end, scalar is faster (see [parse and validate](#parse-and-validate)). Scalar
stays the default; see [two scanners](EXECUTION.md#two-scanners).

## Step-by-step sessions

The [session benchmark](../bench/session.zig) parses 200,000 `a;` statements
(0.400 MB) in a fixed-buffer session with the scalar scanner, without
validation. Metered sessions spend 256 credits per `advance` call; the others
use `run()`.

| Metering | Cancellation | Fast | Safe | Small | Cancel checks |
| --- | --- | --- | --- | --- | ---: |
| off | off | 2.19 / 182.6 | 2.60 / 153.8 | 4.31 / 92.8 | 0 |
| on | off | 3.58 / 111.7 | 3.80 / 105.3 | 5.73 / 69.8 | 0 |
| off | on | 4.04 / 99.0 | 3.98 / 100.5 | 7.23 / 55.3 | 1,400,016 |
| on | on | 4.13 / 96.9 | 4.38 / 91.3 | 7.96 / 50.3 | 1,405,484 |

The cancel callback counts how often it is called but never asks to stop. So
these numbers show the cost of checking, not how quickly a cancel takes
effect. Your own callback's work adds to it. Setting up the session and its
memory isn't timed.

### Cancellation intervals

> **Available since 0.6.0.**

The [interval benchmark](../bench/cancellation.zig) covers intervals 1, 4, 16,
64 and 256, both parsers and both scanners, fixed and run-time settings, and
metering on and off. It uses dense 30,000-statement inputs (DOT 0.210 MB,
markup 0.300 MB) and 1.350 MB of long quoted or text content. Markup uses
structural mode, and validation isn't timed. Buffers and session setup are
outside the timing. Metered calls grant 4,096 credits. The callback counts
checks and never asks to stop.

**What a larger interval changes.** The work credits are the same at every
interval; only the number of cancel checks changes. For dense DOT, intervals 1
and 64 made 600,161 and 9,522 checks for the same **600,015 credits**. Dense
markup made 480,153 and 7,618 checks for **480,036 credits**. The extra checks
come from checking on entry to each call. The interval adds no heap allocation,
no per-record storage, and doesn't change session sizes.

Throughput against interval 1 in the same build (geometric mean across
both inputs, fixed and run-time settings, metering on and off; higher is
faster):

| Parser | Scanner | Build | 4 | 16 | 64 | 256 |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| DOT | scalar | Fast | +49.3% | +70.3% | +89.9% | +76.3% |
| DOT | scalar | Safe | +48.7% | +72.4% | +97.6% | +114.9% |
| DOT | scalar | Small | +22.1% | +48.0% | +61.2% | +59.4% |
| DOT | block | Fast | +20.1% | +22.9% | +26.0% | +28.3% |
| DOT | block | Safe | +1.6% | +2.6% | +6.5% | +7.6% |
| DOT | block | Small | −1.4% | +3.2% | +4.8% | +5.7% |
| Markup | scalar | Fast | +39.1% | +53.4% | +116.5% | +108.9% |
| Markup | scalar | Safe | +37.7% | +50.8% | +114.5% | +121.2% |
| Markup | scalar | Small | +17.3% | +26.3% | +88.5% | +90.1% |
| Markup | block | Fast | +6.2% | +8.3% | +8.2% | +9.3% |
| Markup | block | Safe | +3.5% | +6.2% | +6.2% | +6.9% |
| Markup | block | Small | +1.1% | +4.2% | +5.0% | +4.8% |

Fast build, scalar scanner, fixed settings, metered:

| Input | Interval 1 | Interval 64 |
| --- | --- | --- |
| DOT dense | 1.719 / 122.1 | 1.424 / 147.5 |
| DOT long quoted text | 2.995 / 450.8 | 1.442 / 935.9 |
| Markup dense | 1.517 / 197.8 | 0.864 / 347.4 |
| Markup long text | 3.954 / 341.4 | 0.471 / 2,863.2 |

Long text gains the most: at interval 1, the scanner can take only one step
between checks. Results depend on which other settings are compiled into the
same program, so measure your own application.

Interval **1 stays the default**. Larger intervals trade responsiveness for
fewer checks; they neither increase work budgets nor guarantee faster parsing.
See the [interval contract](EXECUTION.md#cancellation-interval).

## Compile-time and run-time settings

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
| scalar | fixed | 0.634 / 236.8 | 1.218 / 328.3 | 4.836 / 144.7 |
| scalar | runtime_baseline | 0.750 / 200.1 | 1.359 / 294.3 | 5.424 / 129.1 |
| scalar | runtime_override | 0.772 / 194.3 | 1.365 / 293.0 | 5.358 / 130.6 |
| scalar | runtime_partial | 0.771 / 194.5 | 1.382 / 289.4 | 5.447 / 128.5 |
| block | fixed | 0.753 / 199.1 | 1.552 / 257.8 | 5.693 / 123.0 |
| block | runtime_baseline | 1.232 / 121.8 | 2.863 / 139.7 | 9.121 / 76.7 |
| block | runtime_override | 1.233 / 121.7 | 2.860 / 139.9 | 9.121 / 76.7 |
| block | runtime_partial | 1.261 / 118.9 | 2.893 / 138.3 | 9.299 / 75.3 |

Safe build:

| Scanner | Settings | `nodes` | `edges` | `subgraph ends` |
| --- | --- | --- | --- | --- |
| scalar | fixed | 0.790 / 189.8 | 1.371 / 291.8 | 5.595 / 125.1 |
| scalar | runtime_baseline | 0.870 / 172.3 | 1.460 / 274.0 | 5.857 / 119.5 |
| scalar | runtime_override | 0.879 / 170.6 | 1.499 / 266.9 | 5.912 / 118.4 |
| scalar | runtime_partial | 0.846 / 177.4 | 1.468 / 272.6 | 5.890 / 118.8 |
| block | fixed | 0.954 / 157.2 | 1.744 / 229.4 | 6.685 / 104.7 |
| block | runtime_baseline | 1.167 / 128.5 | 2.346 / 170.5 | 8.075 / 86.7 |
| block | runtime_override | 1.169 / 128.3 | 2.327 / 171.9 | 8.087 / 86.6 |
| block | runtime_partial | 1.169 / 128.3 | 2.313 / 173.0 | 8.142 / 86.0 |

These time the whole parse, not just the cost of reading the settings. Each
row is compiled differently, so part of the difference is just different
machine code. The files are small, so this can't tell you the cost of run-time
settings in general. Measure the settings and files you actually use.

## Subgraphs

The [subgraph benchmark](../bench/subgraphs.zig) parses empty subgraphs into
fixed buffers with the scalar scanner. Each `{}` is two bytes, plus eight bytes
for the surrounding graph. `siblings` puts them side by side; `nested` puts
each one inside the previous one.

| Shape | Count | Fast | Safe | Small | Document (MB) | Nesting space (bytes) |
| --- | ---: | --- | --- | --- | ---: | ---: |
| siblings | 1,000 | 0.023 / 87.3 | 0.028 / 71.7 | 0.037 / 54.3 | 0.044 | 116 |
| nested | 1,000 | 0.026 / 77.2 | 0.031 / 64.8 | 0.035 / 57.4 | 0.044 | 116,000 |
| siblings | 10,000 | 0.240 / 83.4 | 0.285 / 70.2 | 0.381 / 52.5 | 0.440 | 116 |
| nested | 10,000 | 0.258 / 77.6 | 0.311 / 64.3 | 0.343 / 58.3 | 0.440 | 1,160,000 |
| siblings | 100,000 | 2.469 / 81.0 | 2.881 / 69.4 | 4.039 / 49.5 | 4.400 | 116 |
| nested | 100,000 | 2.593 / 77.1 | 3.084 / 64.9 | 3.416 / 58.6 | 4.400 | 11,600,000 |

Deep nesting can't overflow the call stack, but it does need nesting space for
every open level. 100,000 nested subgraphs need **11.6 MB** of nesting space,
on top of the 4.4 MB document. Setting up that memory isn't timed, and an
allocator that grows as it goes may use more at its peak.

## Markup on its own

The [markup benchmark](../bench/markup.zig) parses markup into fixed buffers of
exactly the right size, with compile-time settings in structural mode. Parsing
in Graphviz mode, the default, hasn't been timed; its name checks are timed
under [Graphviz vocabulary checks](#graphviz-vocabulary-checks). Times don't
include sizing or setting up the buffers, or any validation.

| Fixture | Source (MB) | Fast, scalar | Fast, block | Safe, scalar | Safe, block |
| --- | ---: | --- | --- | --- | --- |
| flat | 0.200 | 0.562 / 355.9 | 0.596 / 335.4 | 0.635 / 315.1 | 0.665 / 300.8 |
| mixed | 0.750 | 2.200 / 340.9 | 2.380 / 315.2 | 2.448 / 306.4 | 2.580 / 290.7 |
| text | 1.000 | 0.222 / 4,502.8 | 0.078 / 12,870.5 | 0.222 / 4,495.8 | 0.079 / 12,717.0 |
| deep | 0.070 | 0.227 / 308.4 | 0.241 / 289.9 | 0.256 / 273.7 | 0.269 / 260.4 |
| attributes | 1.100 | 3.043 / 361.5 | 3.565 / 308.6 | 3.234 / 340.2 | 3.469 / 317.1 |
| duplicates | 1.100 | 3.062 / 359.3 | 3.565 / 308.5 | 3.245 / 339.0 | 3.469 / 317.1 |
| references | 1.700 | 3.827 / 444.2 | 4.111 / 413.5 | 3.920 / 433.6 | 4.118 / 412.8 |
| attribute_references | 1.800 | 3.901 / 461.4 | 4.306 / 418.0 | 3.917 / 459.5 | 4.107 / 438.3 |
| comments | 1.400 | 1.171 / 1,195.6 | 1.111 / 1,259.7 | 1.202 / 1,164.8 | 1.192 / 1,174.6 |
| cdata | 1.550 | 1.516 / 1,022.3 | 1.504 / 1,030.8 | 1.600 / 968.8 | 1.550 / 1,000.3 |
| prose | 1.835 | 0.701 / 2,619.5 | 0.264 / 6,951.5 | 0.728 / 2,522.0 | 0.304 / 6,042.1 |
| long_names | 0.655 | 0.240 / 2,729.9 | 0.091 / 7,213.3 | 0.254 / 2,582.5 | 0.104 / 6,309.0 |
| long_values | 1.965 | 1.081 / 1,817.0 | 0.296 / 6,645.7 | 1.098 / 1,789.1 | 0.319 / 6,156.5 |

The fixture names match the benchmark source:

- Most fixtures repeat an item 50,000 times. `prose`, `long_names` and
  `long_values` repeat theirs 5,000 times.
- `deep` is 10,000 nested elements, and `text` is one million bytes of plain
  text.
- `mixed` repeats `<a><b/>text</a>`.
- `attributes` and `duplicates` have three attributes per element. Parsing
  keeps both copies of a duplicate.
- References are checked for form only. They aren't expanded or looked up.

Average speed over the 13 fixtures (geometric mean), in MB/s. "With
cancellation" checks a cancel callback that never asks to stop:

| Scanner | Fast | Safe | Small |
| --- | ---: | ---: | ---: |
| Scalar | 816.1 | 774.2 | 439.9 |
| Block | 1,082.7 | 1,029.1 | 669.1 |
| Scalar, with cancellation | 255.6 | 255.9 | 160.4 |
| Block, with cancellation | 635.8 | 547.6 | 303.1 |

### Memory

The document and nesting space for each fixture. They were the same for both
scanners and all three builds. They don't include the source, session state,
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
| fixed | 3.043 / 361.5 | 0.701 / 2,619.5 |
| runtime_baseline | 3.070 / 358.3 | 0.707 / 2,594.5 |
| runtime_override | 3.068 / 358.5 | 0.709 / 2,589.0 |
| count_only | 2.659 / 413.8 | 0.685 / 2,679.3 |
| cancellable | 5.165 / 213.0 | 5.433 / 337.7 |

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
| Duplicate attributes | 1.100 | 0.753 / 1,461.5 | 1.359 / 809.2 | 24 |
| ASCII names | 1.400 | 1.361 / 1,028.5 | 1.803 / 776.3 | 0 |
| Unicode names | 1.100 | 0.911 / 1,207.4 | 1.343 / 819.3 | 0 |
| Reference list | 1.250 | 1.193 / 1,048.1 | 1.378 / 907.0 | 0 |
| Encoding, ASCII text in UTF-8 | 0.500 | 0.015 / 33,579.6 | 0.030 / 16,587.6 | 0 |
| Encoding, Unicode text in UTF-8 | 0.600 | 0.539 / 1,113.5 | 0.555 / 1,080.9 | 0 |
| Encoding, invalid UTF-8 | 0.350 | 0.273 / 1,281.2 | 0.286 / 1,225.3 | 0 |
| All checks together | 1.200 | 2.107 / 569.5 | 2.993 / 401.0 | 16 |
| All checks together, run-time settings | 1.200 | 2.647 / 453.3 | 3.494 / 343.4 | 16 |

- The duplicate fixture has 50,000 repeated keys.
- Name checks use the XML 1.0 rules. The reference check uses the five XML
  names (`amp`, `lt`, `gt`, `quot`, `apos`).
- The encoding rows use `invalid_encoding` on UTF-8 input.
- "All checks together" turns on names, references, the encoding check and
  duplicate keys.
- The UTF-8 encoding check skips plain ASCII eight bytes at a time, never past
  the end of the checked range or the next cancel check. That is why the ASCII
  row is so much faster.
- Findings in the invalid inputs are counted and thrown away, not stored.

### Checking markup that failed to parse

[`validateSourceIn`](MARKUP.md#checking-a-fragment-that-failed-to-parse) checks
the parts it can recognise, without building a tree. This is the
`--scopes-only` run. Each fixture repeats an item 10,000 times and reports
20,000 validation errors.

| Fixture | Source (MB) | Fast, scalar | Safe, scalar | Scratch (bytes) |
| --- | ---: | --- | --- | ---: |
| complete | 0.260 | 1.024 / 253.9 | 1.210 / 214.8 | 72 |
| bad_closer | 0.300 | 1.023 / 293.3 | 1.225 / 245.0 | 72 |
| bad_header | 0.360 | 1.432 / 251.5 | 1.745 / 206.3 | 72 |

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
| tables | structural | fixed | 0.980 | 0.093 / 10,568.4 | 0.217 / 4,524.5 | 16 |
| tables | structural | run-time | 0.980 | 0.111 / 8,830.5 | 0.216 / 4,528.4 | 16 |
| tables | graphviz | fixed | 0.980 | 0.340 / 2,882.1 | 0.556 / 1,762.8 | 16 |
| tables | graphviz | run-time | 0.980 | 0.487 / 2,014.0 | 0.664 / 1,476.2 | 16 |
| invalid | structural | fixed | 0.380 | 0.019 / 19,753.6 | 0.060 / 6,317.7 | 0 |
| invalid | structural | run-time | 0.380 | 0.025 / 15,471.1 | 0.064 / 5,894.4 | 0 |
| invalid | graphviz | fixed | 0.380 | 0.152 / 2,491.9 | 0.255 / 1,489.2 | 0 |
| invalid | graphviz | run-time | 0.380 | 0.257 / 1,476.7 | 0.347 / 1,095.7 | 0 |

Those rows check names only. The default Graphviz rules also check the content
and the attribute values. On a valid table with 10,000 rows (0.730 MB):

| Rules | Fast | Safe |
| --- | --- | --- |
| Names only | 0.192 / 3,793.8 | 0.386 / 1,892.1 |
| All default rules | 1.566 / 466.3 | 2.445 / 298.6 |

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
| plain | scalar | 2,010 | 0.018 / 113.8 | 0.027 / 75.5 | 27,064 | 2 / 0 / 19 |
| plain | block | 2,010 | 0.022 / 90.0 | 0.033 / 61.2 | 27,064 | 2 / 0 / 19 |
| labels | scalar | 32,010 | 0.168 / 190.5 | 0.204 / 157.1 | 44,260 | 7 / 0 / 29 |
| labels | block | 32,010 | 0.224 / 142.9 | 0.269 / 119.0 | 44,260 | 7 / 0 / 29 |
| invalid | scalar | 35,010 | 0.239 / 146.5 | 0.293 / 119.7 | 44,404 | 8 / 0 / 29 |
| invalid | block | 35,010 | 0.311 / 112.6 | 0.362 / 96.6 | 44,404 | 8 / 0 / 29 |
| large_first | scalar | 140,029 | 0.968 / 144.6 | 1.389 / 100.8 | 1,670,604 | 5 / 0 / 55 |
| large_first | block | 140,029 | 1.224 / 114.4 | 1.694 / 82.6 | 1,670,604 | 5 / 0 / 55 |

**Peak** is the most memory the library had asked for at any one moment
during a call, measured with a separate counting allocator. It doesn't include
the source, the allocator's own bookkeeping or the copies it makes while
resizing, or the program's total memory use. The last column counts calls to
the allocator, not requests to the operating system.

The label checker's buffers can stay allocated while DOT's own buffers grow;
`large_first` tests exactly that. After each call, the counting allocator
confirms that everything was freed.

## Standalone strings

> **Available since 0.6.0.**

The [string processor](STRINGS.md) checks one value at a time: its encoding,
and optionally rules such as equality. It never allocates, and it never copies
or decodes the value into a buffer.

### Equality checks

[`bench/string.zig`](../bench/string.zig) (`bench-string`), Fast build. Source
allocation is outside timing. Each call checks the encoding, runs the equality
check and consumes the result with a discard sink. Profiles compile UTF-8,
UTF-16 and UTF-32 readers, with fixed settings. Case folding is on only in the
folding columns.

For the same logical value, `Straße 中文 😀`:

| Source encoding | Physical bytes | Exact, ns/value (MB/s) | Unicode folding, ns/value (MB/s) |
| --- | ---: | ---: | ---: |
| UTF-8 | 19 | 10.7 (1,780) | 100.9 (188) |
| UTF-16LE | 24 | 48.0 (500) | 92.0 (261) |
| UTF-32LE | 44 | 42.3 (1,039) | 83.3 (528) |

MB/s counts physical bytes, so wider encodings can't be compared by throughput
alone; compare ns/value too. For the seven-byte ASCII value `Seattle`, UTF-8
exact checking took 7.0 ns/value and folding 15.4 ns/value. On a 4,200-byte
ASCII value, exact checking took 165 ns/value (25,467 MB/s), using the standard
validator's ASCII fast path and a byte comparison. Folding took 6.9 µs/value.
These microbenchmarks are not guarantees for arbitrary text or for work that
produces many diagnostics.

The same equality check bound as a custom validator does the same work, but its
code and timing can differ: for the 19-byte UTF-8 value it took 10.7 ns/value,
against 10.7 ns for the built-in one. Membership checks, run-time settings,
callbacks and kept diagnostics depend on their configuration and aren't covered
by this table.

**Memory.** The processor and comparators make **no** heap allocations. The
source stays borrowed, and there is no tree or decoded or folded copy. On this
target `Result` is 24 bytes and the default diagnostic is 72 bytes; custom
details can make diagnostics larger. Growable diagnostic bags and your own
callbacks can allocate. Folding uses small fixed buffers (three Unicode scalars
per side) plus cursors, not scratch that grows with the input.

### Code size

Consumed, stripped Wasm32 `ReleaseSmall` probes, without console printing:

| Probe | Module bytes | Unicode folding table |
| --- | ---: | --- |
| Exact UTF-8 equality | 2,845 | absent |
| ASCII-insensitive equality | 2,738 | absent |
| Unicode-folded equality | 9,272 | present |
| Check other than comparison, with folding allowed but unused | 2,500 | absent |

Only the Unicode-folded probe keeps the folding table. `zig build check-wasm`
(needs Node; also part of `zig build check`) runs the probes' exports and
checks which probes keep the table; it doesn't check their size.
`zig build string-size-probes` installs the probes so you can measure them.

### Metering and cancellation

**The default check** (encoding only; no rules, metering or cancellation) keeps
bulk encoding validation and has no session state or counters. Time per value:

| Input | Fast | Safe | Small |
| --- | ---: | ---: | ---: |
| 7-byte ASCII | 4.00 ns | 4.24 ns | 6.18 ns |
| 4,200-byte ASCII | 81.41 ns | 85.08 ns | 91.39 ns |
| 1,216-byte mixed Unicode | 417.43 ns | 458.94 ns | 402.88 ns |

With exact equality on but metering and cancellation off, the 4,200-byte check
took 166 ns (Fast) and 184 ns (Safe).

**Sessions** ([metering and
cancellation](STRINGS.md#metering-cancellation-and-sessions)) are opt-in. The
[session benchmark](../bench/string_sessions.zig) (`bench-string-sessions`)
includes setting up the session, running it and consuming the result. Inputs
are allocated outside timing, diagnostics are thrown away, and values use exact
UTF-8 equality. 4,200-byte ASCII input, Fast build:

| Execution | µs | Session bytes |
| --- | ---: | ---: |
| Unmetered one-shot | 0.166 | none |
| Metered, budget 1 | 32.82 | 128 |
| Metered, budget 64 | 1.39 | 128 |
| Session run to completion | 1.38 | 128 |
| Budget 64, cancellation interval 1 | 23.88 | 152 |
| Budget 64, cancellation interval 64 | 1.46 | 152 |
| Budget 1, run-time settings | 37.56 | 256 |
| Budget 64, run-time settings | 2.22 | 256 |
| Budget 1, Equals bound as custom | 32.81 | 128 |
| Budget 64, Equals bound as custom | 1.36 | 128 |
| Budget 64, step-only custom equality | 15.02 | 128 |
| Budget 64, two-candidate membership | 1.25 | 136 |

In a Safe build the same input took 61.40 µs at budget 1, 69.68 µs at budget 1
with run-time settings, and 2.35 µs at budget 64. The seven-byte value at
budget 1 took 69.5 ns (Fast) and 119.9 ns (Safe).

Unicode input, µs:

| Contents | Fast, budget 1 | Fast, budget 64 | Safe, budget 64 |
| --- | ---: | ---: | ---: |
| 1,216-byte mixed Unicode | 8.46 | 8.50 | 12.85 |
| 384-byte Chinese | 1.93 | 1.88 | 2.59 |
| 256-byte emoji | 1.12 | 1.12 | 1.30 |
| 1,728-byte mostly ASCII with Chinese | 12.85 | 3.38 | 5.12 |

Why budget 64 is so much faster on ASCII: metered checking takes 16 ASCII
steps at a time and charges all 16 credits. It never goes past the
remaining budget or the next cancel check, so budget 1 and cancellation
interval 1 still go one step at a time. Dense Unicode and case folding always
go one step at a time, so metering stays much slower than unmetered checking
there. With both metering and cancellation off, no step counting happens at
all.

The seven-byte and 4,200-byte inputs cost 26 and 12,605 credits, whatever the
budget or cancellation interval. On the large value, interval 1 made 12,605
cancel checks and interval 64 made 197. Preparing run-time settings is included
in the timings but isn't charged as credits. Session size is a fixed payload
you own, not total stack use or RSS; custom states and folding can make it
larger. There are no processor heap allocations.

**Compiling many profiles together.** In a program that compiles many string
profiles at once, single cases can move by several percent between builds
even when the code they run is unchanged. Measure the combination you ship.

### Scanning DOT quotes, then checking the contents

`zig build bench-string-passthrough -Doptimize=fast` uses the **actual DOT
lexer** to scan one quoted name up to the end of the input, then optionally
hands the borrowed contents to the string processor. Every timed variant calls
the same scanner. This simulates the hand-off; it isn't the real DOT
integration. There is no tree, escape decoding, concatenation or kept
diagnostics. The inputs have no escapes or concatenations, so the raw and
logical contents are the same without a copy.

Allocating the input is outside timing. The default scalar scanner, Fast build:

| UTF-8 contents | Scan only | Scan + encoding | Scan + encoding/equality | Scan + metered encoding/equality, budget 64 |
| --- | ---: | ---: | ---: | ---: |
| 7-byte ASCII | 9.71 ns | 14.44 ns | 15.89 ns | 49.94 ns |
| 19-byte Unicode | 14.64 ns | 24.45 ns | 25.47 ns | 136.42 ns |
| 4,200-byte ASCII | 1.874 µs | 1.969 µs | 2.062 µs | 3.909 µs |
| 1,216-byte Unicode | 0.401 µs | 0.820 µs | 0.845 µs | 7.342 µs |

The ASCII inputs are `Seattle` and repeated `The quick brown fox. `; the
Unicode inputs are `Straße 中文 😀` once or repeated 64 times. Exact comparisons
match the whole value, without case folding. All processor paths are
allocation-free and use fixed settings, with cancellation off.

For the 4,200-byte ASCII contents these are about **2,240 / 2,130 / 2,040 /
1,070 MB/s** (content bytes, excluding the two quotes, which are still scanned
in the timed work). Unmetered encoding and equality add about 10% over
scanning; metered equality takes about 2.1 times the scan time. The long-ASCII
scan varied from 1.484 to 1.920 µs across runs, so treat these as rough
hot-buffer measurements, not whole-file throughput.

The opt-in block scanner, same harness:

| Contents | Block scan only | Block scan + encoding/equality | Block scan + metered encoding/equality |
| --- | ---: | ---: | ---: |
| 7-byte ASCII | 29.55 ns | 35.23 ns | 70.67 ns |
| 19-byte Unicode | 30.57 ns | 40.35 ns | 148.90 ns |
| 4,200-byte ASCII | 1.645 µs | 1.838 µs | 3.687 µs |
| 1,216-byte Unicode | 0.505 µs | 0.953 µs | 7.589 µs |

Scanning does look at the bytes for quotes, escapes and DOT's own rules, but it
is **not encoding validation**: the harness checks that a quoted `0xff` passes
the scanner and fails the string processor's encoding check. If you already
have the bounded contents, keeping that span needs no second scan; don't scan
twice. These figures can't predict whole DOT parse times.

## Attribute string processing

> **Available since 0.6.0.**

DOT and markup can [pass chosen attribute values to the string
processor](STRINGS.md#attribute-processing-in-dot-and-markup) while parsing.
[`bench/string_integration.zig`](../bench/string_integration.zig)
(`bench-string-integration`) times whole documents: parsing, validation,
allocation and freeing are included, building the source isn't, and
diagnostics are thrown away.

**With no string check selected,** including a bound string processor that only
passes values through, the profile is the same type as the plain DOT or markup
profile; tests check this. The `host-defaults` benchmark programs compiled to
identical machine code with and without the feature, in Fast, Safe and Small.
A program that compiles both checked and unchecked profiles has a different
code layout, so measure your own combination, especially in Small builds.

**With checks on,** each document has 2,000 selected `label` values and 2,000
attributes that are left alone. The selected check verifies the logical
encoding and exact equality; markup uses structural mode. For long ASCII values
(4,654,007 source bytes for DOT, 4,660,013 for markup):

| Build | DOT, no checks | DOT, checked | Markup, no checks | Markup, checked |
| --- | --- | --- | --- | --- |
| Fast | 2.255 / 2,063.62 | 8.624 / 539.69 | 2.363 / 1,971.75 | 6.360 / 732.71 |
| Safe | 2.224 / 2,092.90 | 8.960 / 519.44 | 2.570 / 1,813.01 | 6.899 / 675.49 |
| Small | 1.642 / 2,834.43 | 13.304 / 349.82 | 3.533 / 1,319.06 | 11.552 / 403.39 |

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

> **Available since 0.6.0.**

Event features for tools such as editors: binding names the parser has already
checked, the opt-in early outline events, previews of unfinished tokens, and
delimiter events with commit extents and coverage. See [events](EVENTS.md).

### Parser-recognized names

`zig build bench-identifiers -Doptimize=fast` (and `safe` / `small`). Each
input has 10,000 node statements and 1,000 different names. An event consumer
builds a hash-based index of name references, without a syntax tree. Building
the source and reserving equal tables are outside timing.

| Name spelling | Fast, checked → trusted | Safe, checked → trusted | Small, checked → trusted |
| --- | ---: | ---: | ---: |
| Quoted | 0.625 → 0.459 ms | 0.682 → 0.505 ms | 0.981 → 0.777 ms |
| Concatenated | 0.927 → 0.655 ms | 0.987 → 0.711 ms | 1.344 → 1.022 ms |
| Unicode quoted | 0.933 → 0.663 ms | 0.976 → 0.694 ms | 1.395 → 1.043 ms |
| Long quoted (10.36 MB input) | 27.110 → 13.710 ms | 27.101 → 13.837 ms | 33.395 → 20.012 ms |

"Checked" re-checks each name's spelling with the standalone helpers. "Trusted"
binds the name the parser delivered with `identifier.fromName(source, name)`,
which skips the repeated syntax check but still hashes and compares the logical
value. Across all six inputs (also bare and escaped names), parsing plus
indexing took 23–49% less time in Fast, 22–49% in Safe and 20–40% in Small.
This is an indexing result, **not** a speedup of ordinary parsing. Both paths
reserved 43,032 bytes in one allocation for the index and allocated nothing
while parsing. A `Name` handle is 8 bytes, the same as a `Span`, and adds no
parser, event or document storage.

#### Linking the lexer and name helpers

The public scalar lexer and the checked-name helpers use their own
compile-time copy of the scanner, so linking them into your program doesn't
change how the parser's own scanning code is compiled. That copy adds about
0.7–1 KiB of machine code to programs that link the public lexer (development
measurement, November 2026).

Parse times with one helper linked and called **outside** the timed loop. The
input contains 50,000 quoted edge statements with attributes (1,450,008 bytes).
Times include `parseBorrowed`, allocation and teardown, but not validation or
source construction.

| Linked helper | Fast, ms | Safe, ms | Small, ms |
| --- | ---: | ---: | ---: |
| Nothing (parser only) | 2.389 | 3.027 | 3.074 |
| Public scalar lexer | 2.355 | 3.085 | 3.033 |
| Public block lexer | 2.325 | 3.045 | 3.057 |
| `identifier.hash` | 2.314 | 3.089 | 3.074 |
| `Document.hashIdentifier` | 2.417 | 2.972 | 3.071 |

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

**Off (the default):** the [settings](../bench/policies.zig) and
[metering](../bench/metering.zig) benchmarks compiled to identical machine
code with and without the feature, in Fast, Safe and Small. That covers both
scanners, fixed and run-time settings, ordinary parsing, one-credit and batched
metering, and cancellation intervals 1 and 64. Early events that are off add no
session storage or allocation.

**On** (declare `pub const observations = dot.events.Observations.early;` in
your event consumer), the parser does more work. **Development measurement**
(October 2026, commit `75ce950`, Zig 0.16.0), from a test program that isn't in
the repository: an event consumer with fixed scratch counts callbacks on 10,000
`a[x=1];` statements (80,010 bytes, including a named header). Fast build, nine
alternating timed batches of four parses after three warm-up batches; building
the source isn't timed.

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

**Off (the default):** the settings, metering and string-integration benchmarks
compile to identical machine code with and without previews in `fast`, `safe`
and `small`. They cover both scanners, fixed and run-time settings, ordinary
and fixed-buffer parsing, small and large budgets, and cancellation.

**On,** previews allocate nothing and copy no source. Fixed event sessions are
16 bytes larger in a Fast build: scalar 464 (plain) and 504 (metered), block
560 and 600, against 448 / 488 and 544 / 584 with previews off. Outline storage
in your consumer is separate.

`zig build bench-previews -Doptimize=fast` (or `safe` / `small`) prints one CSV
report: time with previews off and on, MB/s, callback counts, exact credits and
session sizes. Building the source isn't timed. The event consumer allocates
nothing; it counts callbacks and reads the preview spans. Selected Fast
results, ms per parse:

| Input / execution | Scalar off → on | Block off → on |
| --- | ---: | ---: |
| 5,000 `a[x=1];` statements, unmetered (35,007 bytes) | 0.150 → 0.152 | 0.207 → 0.203 |
| Same dense input, 4,096-credit resumes | 0.233 → 0.308 | 0.259 → 0.327 |
| Long Unicode quoted value, 4,096-credit resumes (95,018 bytes) | 0.0380 → 0.0358 | 0.0374 → 0.0375 |
| Same Unicode value, one-credit resumes | 0.436 → 1.348 | 0.0386 → 0.0581 |
| Unterminated Unicode value, unmetered (95,015 bytes) | 0.0436 → 0.0423 | 0.0372 → 0.0371 |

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

These selections are opt-in. **Off (the default):** ordinary parsing keeps the
same memory, session sizes and cancel-check counts, with no added allocations
or source passes. The [parse and validate](#parse-and-validate) numbers were
measured with them off.

For the opt-in costs, run:

```sh
zig build bench-event-boundaries -Doptimize=fast
```

The CSV compares no selections, metadata (extents + coverage), and metadata
plus delimiters, for scalar/block scanning and plain, one-credit and
4,096-credit execution. It reports time, decimal MB/s, callbacks, exact credits
and session sizes. Each variant runs in alternating order; its consumer only
counts events and reads spans. Application work in the callback is extra.

Fast build, ms per parse:

| Input / scanner / execution | Off | Metadata | Metadata + delimiters |
| --- | ---: | ---: | ---: |
| 5,000 nodes, scalar, plain (15,009 bytes) | 0.0663 | 0.0660 | 0.0735 |
| Same nodes, block, plain | 0.0809 | 0.0899 | 0.0884 |
| Attributes + scopes, scalar, plain (215,009 bytes) | 0.780 | 0.791 | 0.824 |
| Same attributes + scopes, block, plain | 0.982 | 1.023 | 1.066 |
| Same attributes + scopes, scalar, one-credit resumes | 2.498 | 2.570 | 2.829 |
| Same attributes + scopes, scalar, 4,096-credit resumes | 1.082 | 1.123 | 1.337 |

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

> **Available since 0.6.0.**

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

**Reading the IR tables.** Except for the whole-route and event-construction
benchmarks, parsing and building the input are outside IR timing. **Retained**
bytes are still held when the operation returns; **peak** bytes are the most
held at once, including temporary scratch and old copies while lists grow.
Neither includes the source or the Document in lowering-only tables; the
whole-route tables explicitly include the Document. Neither is RSS. **Arena
capacity** is the total an `ArenaAllocator` reserved; it includes unused space,
can be much larger than the requested bytes, and doesn't move in step with
them.

**Not using the IR costs nothing.** Event-only parsing
(`bench/identifiers.zig`) and parsing and validating a document
(`examples/quick_start.zig`) compiled to byte-identical Fast machine code with
and without the IR.

### Lowering a Document

`bench-ir` ([`bench/ir.zig`](../bench/ir.zig)). The inputs:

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
| 10,000 connections | 0.829 | 1.059 | 1.381 |
| 10,000 small sets | 1.628 | 2.055 | 2.355 |
| 1,000 reopened scopes | 0.120 | 0.146 | 0.174 |
| Strict reopened scopes | 0.121 | 0.147 | 0.175 |
| 10,000 nested scopes | 0.269 | 0.421 | 0.338 |
| 50,000 × 50,000 symbolic product | 4.116 | 5.156 | 5.635 |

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
strings ([`bench/ir_attributes.zig`](../bench/ir_attributes.zig), part of
`bench-ir`):

| Attribute input | Fast, ms | Safe, ms |
| --- | ---: | ---: |
| 64 defaults shared by 10,000 nodes | 0.350 | 0.497 |
| 10,000 nodes, two keys then one update each | 1.346 | 1.897 |
| 1,000 reopened scopes with changing defaults | 0.221 | 0.296 |
| 10,000 nested scopes sharing defaults | 0.296 | 0.482 |
| 50,000 × 50,000 symbolic product with defaults | 4.164 | 5.235 |

Defaults are shared: the product with defaults keeps 7,849,448 bytes, against
7,848,888 without them, not 2.5 billion attribute records. Repeated updates to
the same node are the expensive case: each update keeps a copy of the changed
part of that node's attribute map. Compare the update input's retained bytes
with and without attributes in the memory table above. The
`max_attribute_states`, work and allocation limits bound this.

### Whole route: parse, check and build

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

**Method.** The benchmark alternates growable `std.heap.smp_allocator` and one
shared Arena over that allocator. The backing allocator is the same in every
build mode. Timing has no tracking wrapper; three separate untimed probes
measure memory, and the CSV reports the largest and the smallest live peak they
saw. Cleanup must return live bytes to zero.

The route calls `parseBorrowed`, `validate` and `lowerComplete`, then releases
the Document. Total time ends when the owning IR is available, including
Document release but excluding IR destruction, Arena destruction, loading the
source and reporting. Calling `IR.parse` directly gave totals within 1% of
these. Medians of single phases need not add up exactly to the median total.

Fast, growable storage, milliseconds:

| Generated file | Parse | Validate | Lower | Total, including Document release |
| --- | ---: | ---: | ---: | ---: |
| nodes | 2.059 | <0.001 | 4.711 | 6.816 |
| edges | 3.905 | 0.147 | 9.642 | 13.733 |
| edge_chains | 16.893 | 0.718 | 48.103 | 65.773 |
| node_attrs | 11.405 | <0.001 | 13.884 | 25.296 |
| edge_attrs | 12.720 | 0.145 | 14.845 | 27.740 |
| attr_stmts | 6.184 | <0.001 | 6.174 | 12.317 |
| subgraphs_flat | 3.824 | 0.038 | 5.968 | 9.821 |
| subgraphs_nested | 5.234 | <0.001 | 5.324 | 10.565 |
| subgraph_endpoints | 3.339 | 0.061 | 6.085 | 9.519 |
| identifiers | 3.957 | 0.146 | 12.808 | 16.872 |
| comments | 6.116 | 0.147 | 9.808 | 16.049 |
| ports | 8.555 | 0.144 | 12.144 | 20.899 |
| minified | 3.540 | 0.147 | 9.752 | 13.451 |
| mixed | 9.982 | 0.160 | 14.212 | 24.417 |

Validation uses the default checks, not extra encoding or duplicate-attribute
checks. It allocates no heap memory here. Document release takes 0.011–0.109
ms. Lowering accounts for **50–76%** of total time: building from events
instead of a Document still has to resolve names, memberships and attributes.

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
peak memory. For example, edge chains make 62 parse allocations and 54 lowering
allocations; their largest allocate/copy/free growth pairs reach 25.76 MiB and
34.33 MiB. Those are single old+new pairs, not bytes to add to the peaks above.
The CSV also separates successful remaps and in-place resizes from fresh
allocations, and gives a conservative peak bound that counts both buffers of a
moving `remap`; in this run that bound equalled the observed whole peak in
every case.

Built-in shapes, Fast, growable storage; times are parse / validate / lower in
ms:

| Shape | Phase times | Document MiB | Parse peak MiB | Whole peak MiB / phase | IR retained MiB |
| --- | ---: | ---: | ---: | --- | ---: |
| 50,000 nested scopes around one node | 2.208 / <0.001 / 1.729 | 2.10 | 12.54 | 12.54 / parse | 3.32 |
| 1,000 reopened subgraph endpoints | 0.090 / 0.003 / 0.120 | 0.13 | 0.19 | 0.29 / lower | 0.17 |
| Same, strict | 0.088 / 0.003 / 0.120 | 0.13 | 0.19 | 0.29 / lower | 0.17 |
| One 100,000-node edge chain | 1.762 / 0.181 / 4.661 | 1.91 | 3.39 | 13.93 / lower | 9.39 |
| One statement with 100,000 attributes | 2.772 / <0.001 / 12.066 | 1.53 | 3.52 | 11.75 / lower | 8.87 |
| One 50,000 × 50,000 endpoint product | 1.990 / <0.001 / 4.795 | 2.29 | 4.39 | 11.12 / lower | 7.49 |

The last case keeps exactly **one connection**, never 2.5 billion edges. Deep
nesting reaches its peak while parsing. Reopened scopes have a larger Document
share (43%), but only about 129 KiB.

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
| nodes | 6.816 | 7.402 | 9.116 |
| edges | 13.733 | 14.832 | 19.295 |
| edge_chains | 65.773 | 68.292 | 91.480 |
| node_attrs | 25.296 | 26.756 | 35.947 |
| subgraph_endpoints | 9.519 | 10.506 | 12.498 |
| mixed | 24.417 | 25.472 | 32.533 |

### Attribute queries and value access

**One lookup**, repeating the same key so its data is in the CPU cache, without
name lookup, edge expansion or formatting the value. Lookups allocate nothing:

| Lookup | Fast | Safe | Small |
| --- | ---: | ---: | ---: |
| Node, through a view | 6.7–10.8 ns | 9.2–13.6 ns | 24.0–26.6 ns |
| Edge in a non-strict graph | 19–26 ns | 21–30 ns | 43–61 ns |
| Strict edge with 1,000 strict updates | 4.046 µs | 4.389 µs | 8.182 µs |
| Strict edge with reopened defaults | 7.177 µs | 7.675 µs | 16.758 µs |

Strict-graph lookups scan the edge's contributions, so asking for every edge's
attributes one by one is slow on strict graphs. To read them all, materialize
with [folded attributes](#streaming-and-materializing-edges).

**All attributes of one node or edge.** Includes setting up the iterator,
reading every entry and cleaning up; doesn't include formatting or edge
expansion:

| Effective attributes read | Fast | Safe | Peak scratch |
| --- | ---: | ---: | ---: |
| Node with 64 defaults | 708.6 ns | 792.3 ns | 0 B |
| Node with two updated keys | 29 ns | 33 ns | 0 B |
| Non-strict edge with one written key | 23 ns | 25 ns | 0 B |
| Strict edge, 1,000 explicit updates, 33 effective keys | 10.04 µs | 7.59 µs | 396 B |
| One edge of the 50,000 × 50,000 product, two keys | 35 ns | 40 ns | 0 B |

Strict edges use 12 bytes of scratch per distinct edge key, not per update or
expanded pair. The returned entries point into the IR, not into that scratch.

**Values.** [`bench/ir_values.zig`](../bench/ir_values.zig) (part of
`bench-ir`). Writing a value's joined text, without the lookup or output I/O:

| Joined value | Fast, ns | Safe, ns |
| --- | ---: | ---: |
| Bare string | 3.55 | 4.99 |
| Quoted Unicode | 8.15 | 10.45 |
| Mixed concatenation | 22.83 | 26.97 |
| Short markup | 10.58 | 12.70 |
| 4 KiB quoted value | 1,015 | 1,401 |

- **Kind of a value** (quoted, HTML-like and so on) is worked out when you ask:
  4–10 ns for small values in Fast, 0.98 µs when the first part is a 4 KiB
  quoted string, and 2.74 µs for a 4 KiB HTML-like part. The IR keeps no kind
  cache, so if you check long values repeatedly, check once and keep the kind.
- **`toString`** makes two bounded passes and one allocation of the exact size:
  3.88 µs for the 4 KiB quoted value in Fast, against 1.01 µs to stream the
  same joined text to a writer. An empty value allocates nothing. The source
  bytes are never changed.
- Views of nodes, edges and attributes are returned by value and point into the
  IR; they add no heap allocation per node or attribute.
- The endpoint port readers (`tailPort()`, `headPort()` and the helpers that
  split a port at its first colon) read the value again from start to end,
  with fixed scratch and no allocation; their bounded `...With` forms keep the
  work limits and cancellation. They add no stored fields.

### Typed value reads

[Typed reads](IR_VALUES.md#typed-value-reads) run only when requested.

**Unused, they cost nothing.** An application that parses and checks 20,000
pairs of node and edge statements, lowers the Document and looks up `priority`
on each node (reading its kind and raw spelling, but no typed value) compiled
to the same machine instructions with and without the typed readers, including
`f32` and `f64`, in Fast, Safe and Small. A value view is 24 bytes, and the
graph 488 bytes in Fast and Small or 504 in Safe.

Adding a direct `read` to that Fast application's loop grows its machine code
by about 7–9 KiB (**development measurement**, December 2026): 7,376 bytes for
`u32`, 8,748 for a four-tag enum and 8,792 for a 32-tag enum, each built
separately and including call and error handling.

**Reading a selected value.** Run `zig build bench-ir-reads -Doptimize=fast`.
Times are ns per read in Fast. Parsing and lookup are outside the timer. The
session columns include creation, `advance` with the given grant and teardown.
Owned text includes `toString`, `std.fmt.parseInt` or `std.meta.stringToEnum`,
and freeing the bytes. That route gives the same answers on these examples but
accepts different spellings in general.

| Input and type | `read` | `readWith` | Grant 1 | Grant 4096 | Owned text |
| --- | ---: | ---: | ---: | ---: | ---: |
| `42` as `u32` | 8.2 | 8.2 | 22.4 | 23.5 | 28.5 |
| `"4" + "2"` as `u32` | 70.1 | 72.2 | 68.0 | 68.8 | 58.1 |
| 4,094 zeros then `42`, quoted, as `u32` | 897.1 | 951.8 | 26,232 | 916.0 | 6,170 |
| `"42x"` as `u32` | 44.5 | 46.6 | 42.2 | 43.2 | 39.4 |
| `rectangle` in 4 tags | 21.2 | 22.2 | 76.5 | 76.8 | 28.7 |
| `rectangle` in 32 tags | 31.6 | 31.8 | 85.4 | 83.5 | 31.1 |

All typed routes used zero allocations. The metered session occupied
200 bytes for `u32` and the larger enum, 192 for the smaller one. The
owned route requested one allocation of 2–4,096 bytes; it was quicker on the
short split and invalid inputs. A grant of one forces single steps. Larger
grants can process 16 unchanged ASCII bytes together when the work limit and
the next cancel check allow it; the long example benefits from checking blocks
of leading zeros.

**Floating-point reads.** The same command also measures `f32` and `f64`. Fast,
ns per value. The split value is `"3.14" /* part */ + "159e-1"`. The long value
is a quoted decimal with 4,096 bytes of contents. The owned column includes
joining the text, calling `std.fmt.parseFloat` and freeing the buffer.

| Input and type | `read` | `readWith` | Grant 1 | Grant 4096 | Owned text |
| --- | ---: | ---: | ---: | ---: | ---: |
| `-3.25` as `f32` | 5.6 | 5.6 | 36.9 | 25.7 | 32.5 |
| Split as `f32` | 37.2 | 44.8 | 146.2 | 46.2 | 84.0 |
| 4 KiB as `f32` | 110.7 | 125.0 | 11,701 | 133.5 | 4,179 |
| `-3.25` as `f64` | 5.5 | 5.5 | 49.4 | 34.5 | 32.2 |
| Split as `f64` | 36.7 | 45.2 | 158.5 | 52.3 | 85.3 |
| 4 KiB as `f64` | 254.6 | 278.0 | 12,419 | 288.4 | 3,298 |

The float readers used zero heap allocations. Metered sessions occupied
352 bytes for `f32` and 944 bytes for `f64`, independent of input length.
Grant 1 requires a call for every reader step, including each byte of the
long value. Decimals near a rounding boundary can require additional
[metered steps](IR_VALUES.md#typed-value-reads) after the final byte.

**Choosing the enum matcher.** Run `zig build bench-ir-enum -Doptimize=fast`,
or substitute `safe` or `small`. Each cell is direct / sorted ns per tag on
already decoded bytes. Each round repeats 128 inputs (102 hits and 26 misses)
2,048 times. Both check their answers against exact string comparisons.

| Tags | Fast | Safe | Small |
| ---: | ---: | ---: | ---: |
| 2 | 2.02 / 4.35 | 2.08 / 5.41 | 2.94 / 5.18 |
| 4 | 2.98 / 8.15 | 3.25 / 7.99 | 5.55 / 7.58 |
| 7 | 5.23 / 7.49 | 5.33 / 9.26 | 9.22 / 8.59 |
| 8 | 8.26 / 7.05 | 8.00 / 9.16 | 9.87 / 8.16 |
| 16 | 17.02 / 9.19 | 16.96 / 11.39 | 19.30 / 9.83 |
| 32 | 41.61 / 12.63 | 41.66 / 15.12 | 45.34 / 13.72 |
| 64 | 97.80 / 15.09 | 98.42 / 18.60 | 102.99 / 16.83 |

The crossover varies by build and tag spellings. The reader compares
directly up to seven tags. From eight it narrows a range in a table
sorted at compile time. Both cost the same reader credits.

### Custom value readers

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

Times in **ns per value** exclude lookup and construction. The split input is
`"12" + "34"`. The long comment sits between operands. The late failure comes
from a non-digit after 4,096 digits.

| Fast input | Manual | `read` | `readAs` | `readAsWith` | Grant 1 | Grant 4096 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `1234` | 25.6 | 31.0 | 30.5 | 30.8 | 34.6 | 30.3 |
| Split | 58.7 | 71.8 | 71.7 | 85.1 | 83.2 | 76.1 |
| 4 KiB comment | 9,047 | 13,456 | 13,420 | 13,222 | 16,093 | 13,242 |
| Late failure | 19,532 | 21,753 | 21,739 | 27,572 | 24,882 | 21,813 |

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

Run `zig build bench-ir-graphviz -Doptimize=fast`; use `safe` or `small` for
the other modes. The [benchmark](../bench/ir_graphviz.zig) covers the
[five numeric reads](IR_VALUES.md#numeric-graphviz-attributes). It excludes
construction and edge selection, and includes session setup and cleanup.

**Cost when selected**, in ns per lookup and conversion. Manual uses
`attribute`, `value().read(f64)` and a comparison. Only the Graphviz
calls enforce one limit across both phases. `readWith` sets `max_bytes`
to zero. There is no hook in these timings.

| Mode and input | Manual | `read` | `readWith` | Grant 1 | Grant 4096 | Credits |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Fast, width 1.5 | 13.2 | 11.2 | 10.8 | 122.5 | 71.0 | 18 |
| Fast, height 2 | 12.4 | 10.2 | 9.8 | 120.0 | 65.9 | 16 |
| Fast, font size 12 | 13.1 | 10.6 | 10.5 | 137.2 | 68.8 | 20 |
| Fast, pen width 3 | 13.3 | 10.6 | 10.6 | 135.8 | 71.2 | 20 |
| Fast, split width | 29.8 | 39.1 | 37.4 | 135.6 | 73.6 | 22 |
| Fast, 4 KiB comment | 1,061 | 1,050 | 975 | 27,886 | 217 | 4,125 |
| Fast, invalid after 4,096 digits | 259 | 256 | 255 | 14,623 | 354 | 4,113 |
| Fast, strict arrow size | 31.1 | 20.1 | 19.7 | 175.8 | 115.6 | 33 |
| Fast, folded arrow size | 14.0 | 9.4 | 9.2 | 139.6 | 67.3 | 19 |
| Safe, width 1.5 | 23.9 | 21.1 | 20.7 | 139.9 | 86.2 | 18 |
| Small, width 1.5 | 36.8 | 28.9 | 29.1 | 195.9 | 152.6 | 18 |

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

Machine code size (**development measurement**, December 2026, commit
`7496775`):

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

`zig build bench-ir-graphviz -Doptimize=fast` also measures the [four enum
reads](IR_VALUES.md#graphviz-enum-attributes), in ns per lookup and conversion.
Manual lookup calls `attribute` followed by `value().read(T)`. The bounded call
uses `max_bytes = 0`. The two grants include session setup and cleanup.

| Mode and input | Manual | `read` | `readWith` | Grant 1 | Grant 4096 | Credits |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Fast, `rankdir=LR` | 18.2 | 14.0 | 13.5 | 108.8 | 60.0 | 19 |
| Fast, `outputorder=edgesfirst` | 29.7 | 26.4 | 26.2 | 186.7 | 136.2 | 30 |
| Fast, `clusterrank=local` | 22.0 | 17.9 | 17.5 | 151.5 | 86.9 | 26 |
| Fast, strict `dir=both` | 45.4 | 36.1 | 35.5 | 201.9 | 167.9 | 38 |
| Fast, folded `dir=both` | 23.1 | 18.8 | 18.1 | 101.0 | 73.7 | 16 |
| Fast, folded `dir="ba" + "ck"` | 107.1 | 103.0 | 102.8 | 150.0 | 137.6 | 23 |
| Fast, invalid `dir=BOTH` | 18.8 | 14.0 | 13.4 | 98.8 | 69.5 | 16 |
| Safe, `rankdir=LR` | 21.1 | 14.6 | 14.8 | 125.5 | 69.5 | 19 |
| Small, `rankdir=LR` | 50.3 | 46.5 | 46.3 | 216.5 | 159.4 | 19 |

No measured read allocated memory. With metering enabled and cancellation off,
the complete enum sessions occupied 688 bytes inline. The partial `rankdir`
session occupied 784 bytes. Splitting a value adds work to decode the operands
and skip the syntax between them. The strict edge needs a walk over its
contributions; the folded edge already has a map of winners. In Safe, strict
`dir` took 61.1 ns against 50.8 ns manually.

Direct reads without a cancellation hook use a single remaining-work counter;
calls with a hook use the polling session. The six programs listed under
[numeric Graphviz attributes](#numeric-graphviz-attributes) also compiled to
byte-identical code and constant sections with and without the enum reads.

### Label port lookup

Run `zig build bench-ir-label-ports -Doptimize=fast` for the [port
lookup](IR_VALUES.md#resolve-label-ports). Use `safe` or `small` for the other
release modes. The harness prints whole-route time including destruction,
requested live and peak bytes, and allocation counts from an untimed run. Query
rows exclude construction and edge selection; they report ns per direct lookup,
credits, session bytes and allocations.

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
| One label every 100 edges | 284.3 | 301.6 | 364,460 | 524,576 | 111 |
| One shared label | 270.8 | 288.8 | 354,004 | 513,812 | 52 |
| 2,000 separately written labels | 1,324.3 | 1,398.5 | 1,458,792 | 1,710,816 | 6,062 |
| 128 nested wrappers | 22.0 | 22.6 | 9,184 | 17,896 | 30 |
| Symbolic product | 1,143.9 | 1,191.3 | 1,623,600 | 2,381,020 | 62 |

Turning ports on changed the time by +2.8% to +6.7% here in Fast, −1.5% to
+3.0% in Safe and −1.3% to +0.7% in Small. Fixed-policy fragment, retained
entry, DOT owner and IR result sizes are 224 / 256 / 408 / 656 bytes in Fast
and Small and 240 / 272 / 416 / 680 in Safe. Run-time policies can also keep
decoding settings once per batch. Ports add no graph or edge fields.

**Lookup cost.** Fast, µs per lookup. The first seven rows scan 64 cells:

| Request | µs |
| --- | ---: |
| Two characters, last hit | 7.51 |
| Two characters, miss | 7.33 |
| 128-character common prefix, last hit | 72.47 |
| Same prefix, miss | 71.35 |
| Every short name matches | 7.44 |
| Two quoted parts separated by a 4 KiB comment | 37.48 |
| Decoded ampersand, last hit | 10.56 |
| One shared declaration | 0.40 |
| First edge of the symbolic product | 0.47 |

A requested port name longer than eight source code units (counting quotes and
comments between its parts) is first compared by scalar count and a 64-bit
hash, which avoids replaying long prefixes and comments on misses. Shorter
names are compared directly, because replaying them is cheap. Every hash hit is
still confirmed by an exact comparison under the provider's case rule, so
repeated names and hash collisions keep the direct scan's worst case. In Safe,
the common-prefix hit took 80.20 µs and the comment case 41.75 µs; in Small,
107.26 µs and 55.01 µs. In Fast the comment case costs 9,950 credits. All
decoding and replays count toward the same limit.

All lookups used **zero heap allocations** with `max_bytes = 0` and
`max_pairs = 0` after obtaining the edge. The lookup session occupied
1,128 bytes in Fast and Small and 1,136 in Safe.

### Streaming and materializing edges

**Topology only.** In `bench-ir`, `materialize(.{ .attributes = false })`
returns an owned edge array and `edgeIterator` streams the same edges:

| Operation | Edges | Fast, ms | Safe, ms | Peak bytes |
| --- | ---: | ---: | ---: | ---: |
| Materialize 10,000 connections | 10,000 | 0.077 | 0.127 | 323,072 |
| Materialize 1,000 reopened scopes | 500,500 | 2.590 | 4.195 | 18,672,020 |
| Stream 10,000 connections | 10,000 | 0.087 | 0.092 | 0 |
| Stream 10,000 small sets | 30,000 | 0.215 | 0.265 | 40,144 |
| Stream 1,000 reopened scopes | 500,500 | 3.309 | 3.630 | 11,036 |
| Stream strict reopened scopes | 1,000 | 2.738 | 2.869 | 33,564 |
| Stream the first 1,000 product edges | 1,000 | 0.382 | 0.358 | 1,096,892 |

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
Each total covers building the result, reading every effective attribute once,
and freeing the result; it doesn't time formatting. "Compact" is topology
materialization plus compact attribute reads; "folded" is `materialize(.{})`.

| Input | Edges | Fast, compact / folded (ms) | Safe, compact / folded (ms) |
| --- | ---: | ---: | ---: |
| No attributes | 2,000 | 0.0314 / 0.0225 | 0.0427 / 0.0310 |
| 64 shared defaults | 2,000 | 0.8202 / 0.3989 | 1.0805 / 0.6758 |
| Eight explicit keys per edge | 2,000 | 0.1134 / 0.1859 | 0.1340 / 0.3330 |
| 32 overlapping strict products, eight keys | 1,024 | 0.9479 / 1.3153 | 1.2488 / 1.5224 |
| Reopened named subgraph, 31,375 pair contributions | 250 | 5.5868 / 0.2995 | 6.0496 / 0.3502 |
| Two endpoint ports per edge | 2,000 | 0.0499 / 0.0589 | 0.0719 / 0.1138 |
| 3,200 strict contributions with reversed ports and overrides | 100 | 0.6263 / 0.0718 | 0.6995 / 0.0865 |

Folding is **not always faster for one pass**. On input with many explicit
values it pays to build the winning values first, so compact reads can be
cheaper for a single read. Later reads skip that cost: reading the
explicit-heavy result again took 0.0228 ms in Fast (0.0950 ms through compact
reads), and the overlapping strict result 0.0114 ms (0.8175 ms). On the
reopened subgraph, folding was about 19 times faster in Fast and 17 times in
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
folded winning value takes a 24-byte cell, plus key indexes and spare list
room. Defaults stay shared with the IR; folding keeps only the winning values,
not all 3,200 updates. Arena capacity for lowering plus output, Fast: the
eight-key input used 1,197,728 bytes for topology and 4,468,016 for folded,
while the reopened input used 202,696 bytes for topology and 202,696 for
folded. Folding doesn't save arena memory in general.

**Choosing.** `materialize(.{})` folds attributes when the profile has them;
`materialize(.{ .attributes = false })` returns topology only and runs no
folding code (the topology-only benchmark's machine code was identical with and
without folding).

### Optional materialized adjacency

Run `zig build bench-ir-adjacency -Doptimize=fast` (also `safe` / `small`).

Adjacency rows let you walk the edges at a node. You choose them when you
materialize (`.adjacency = .forward`, `.backward` or `.all`); the default is
`.none`. Parsing and lowering never build rows, and ordinary queries never
build adjacency or expand sets. The benchmark reports building and walking
separately, along with retained and peak bytes, arena capacity and session
work. Parsing, lowering and freeing the result are outside timing.

**Building rows**, including topology materialization
(`.attributes = false, .adjacency = .all`), without walking or freeing, ms.
Most inputs have 100,000 edge statements; the set product expands to 250,000
edges:

| Input | Fast | Safe | Small | Fast, no rows |
| --- | ---: | ---: | ---: | ---: |
| 100,000-edge directed chain | 1.417 | 1.890 | 2.498 | 0.832 |
| 100,000 edges mixing `->` and `--` | 1.596 | 1.978 | 2.683 | 0.859 |
| 500 × 500 set product | 2.749 | 2.819 | 3.522 | 0.842 |
| 100,000 isolated nodes plus one edge | 0.082 | 0.108 | 0.190 | <0.001 |

The isolated input benefits from clearing rows in bulk. The set product still
pays for its 250,000 requested edges.

**Walking** every node and its incident edges in all directions took
0.120–1.139 ms in these Fast topology cases. A walk allocates nothing and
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

The set product's peak stays at 8,304,192 bytes, while its retained output
grows from 4,976,864 to 6,984,872 bytes. In Fast, the chain's rows fit in space
the arena already had; in Safe, the set product's arena takes 8,599,416 bytes
without rows and 19,212,190 with all rows.

**Off (the default).** No rows are built. Retained and peak bytes, edge counts
and work totals are the same as without the feature.

### Optional query indexes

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
attribute queries use valid edges, including repeated updates. An optimizer
barrier before every lookup stops repeated reads being folded together. Query
times are averaged over warm batches, not single-call latency.

Selected **Fast** results, indexes off → on:

| Input | Lowering, ms | `hasEdge`, µs/query | Extra retained arrays | Extra peak |
| --- | ---: | ---: | ---: | ---: |
| 8,000-link chain | 0.818 → 1.004 | 7.281 → 0.005 | 125.0 KiB | 92.7 KiB |
| 8,000-edge star | 0.817 → 0.990 | 9.490 → 0.005 | 125.0 KiB | 92.7 KiB |
| 2,000 one-sided sets | 0.441 → 0.466 | 1.806 → 0.014 | 23.5 KiB | 23.5 KiB |
| 8,000 connections, 5% sets | 0.787 → 0.979 | 7.487 → 1.522 | 128.2 KiB | 98.9 KiB |
| Reopened subgraph, 1,000 contributions | 0.167 → 0.180 | 132.510 → 43.744 | 7.8 KiB | 7.1 KiB |
| 50,000 × 50,000 symbolic product | 4.368 → 4.246 | 0.008 → 0.008 | 12 B | 0 B |

- The chain pays back its extra lowering time after roughly 26 queries in this
  mix. One query may not pay for the index, and inputs with long symbolic
  histories may gain nothing.
- On the mixed-set input, `hasEdge` goes from 7.134 to 1.816 µs in Safe and
  10.720 to 3.808 µs in Small. One attribute query goes from 24.275 to 2.890 µs
  in Fast, and reading all effective attributes from 11.644 to 2.431 µs.
- Final scope lookup across 4,001 scopes goes from 473.33 to 0.66 ns in Fast,
  for 16,004 more retained bytes.
- **Indexes aren't always faster.** For 4,000 updates to the **same pair**, one
  attribute query still reads the whole history: 16.303 → 18.229 µs (Fast),
  17.910 → 20.033 µs (Safe) and 47.860 → 49.781 µs (Small). Leave indexes off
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
Credits, cancel checks, retained bytes and peaks match. **On, in code size**
(development measurement, October 2026): a consumed `ReleaseSmall` Wasm example
(caller-buffer parsing and lowering, plus `hasEdge` and final scope lookup)
grows from 89,034 to 93,447 bytes with both indexes on: **4,413 bytes**. That
is one program, not a library-size estimate.

### Partial IR

[Partial IR](IR.md#partial-graphs-for-editors) is built from a Document that
stopped at an error. It keeps the valid statements and records each gap, and
answers say whether they are known or unknown.

**Off.** Complete lowering doesn't do any partial-coverage work or allocation.

**Lowering.** `zig build bench-ir-partial -Doptimize=fast`:

| Input | Complete lowering (ms) | Partial, complete input (ms) | Partial, with gaps (ms) |
| --- | ---: | ---: | ---: |
| 10,000 sparse nodes | 0.378 | 0.395 | 0.399 |
| 10,000 dense connections | 0.838 | 0.872 | 0.866 |
| Shared defaults and updates | 0.917 | 0.960 | 0.968 |
| Port-bearing edges | 0.926 | 0.976 | 0.976 |
| Reopened scopes | 0.127 | 0.135 | 0.135 |
| 10,000 nested scopes | 0.311 | 0.316 | 0.316 |
| 10,000 assignments / 10,000 gaps | 0.603 | 0.630 | 0.766 |
| 50,000 × 50,000 symbolic product | 4.349 | 4.576 | 4.578 |

The inputs with gaps add one gap after the valid statements, except the nested
input (a gap on the inside) and the many-gap input (one gap per node). Small
wins or losses don't mean partial lowering is faster.

**Memory.** On complete input, partial IR keeps exactly the same allocated
bytes as complete IR. The graph objects are 488 bytes (complete) and 520 bytes
(partial) in a Fast build, and 504 and 544 bytes in a Safe build. A partial
attribute view is 48 bytes, and `Knowledge(?AttributeView)` is 80 bytes. Each
gap takes a 32-byte record, in an ordinary growing list (the first allocation
holds five records, 160 bytes). With 1,000 gaps, the IR keeps 251,304 bytes
against 207,848 without them. Arena capacity can grow by more than that.
Queries for candidates and mentions allocate nothing.

**Queries.** On the 10,000-gap input, an attribute lookup that reports known or
unknown took 20.3 ns, against 6.3 ns without coverage: it searches a gap index,
not the history. Other such lookups took 4.1–6.5 ns, and listing mentions
0.7–1.1 ns per kept record. A pair query on the product took 10 ns; pair
searches that traversed 10,000 connections took about 12 µs. These are
input-specific costs, not constant-time guarantees.

**Edges.** `zig build bench-ir-partial-edges -Doptimize=fast` (also `safe` /
`small`). The inputs with gaps have a gap at the start and end of the root
body. Each cell is **complete / partial on complete input / partial with
gaps**:

| Input | Edges | Folded materialization (ms) | Read all attributes (ms) |
| --- | ---: | ---: | ---: |
| Plain connections | 2,000 | 0.0210 / 0.0210 / 0.0210 | 0.0010 / 0.0010 / 0.0010 |
| 64 shared defaults | 2,000 | 0.0210 / 0.0211 / 0.0211 | 0.3711 / 0.5099 / 0.5098 |
| 8 explicit attributes | 2,000 | 0.1819 / 0.1825 / 0.1822 | 0.0218 / 0.0228 / 0.0238 |
| Strict overlapping sets | 1,024 | 1.4511 / 1.4479 / 1.4479 | 0.0120 / 0.0121 / 0.0226 |
| Reopened scopes | 250 | 0.3243 / 0.3225 / 0.3217 | 0.0005 / 0.0007 / 0.0010 |
| Endpoint ports | 2,000 | 0.0541 / 0.0541 / 0.0544 | 0.0040 / 0.0051 / 0.0060 |
| Strict port updates | 100 | 0.0700 / 0.0696 / 0.0698 | 0.0002 / 0.0003 / 0.0012 |

- Streaming plain connections took 0.0174 / 0.0170 / 0.0170 ms, and strict
  overlapping sets 0.1139 / 0.1138 / 0.1146 ms.
- **Partial attribute reads aren't free,** even on complete input: the
  shared-default case reads 128,000 values and adds about 0.139 ms (about 1 ns
  per value). Strict winners also check the gap index.
- Retained output and peak bytes are the same on all three paths, for example
  484,796 retained and 759,476 peak for the explicit attributes. Streaming edge
  views are 24 bytes; folded partial edge views are 40 bytes against 32 for
  complete ones. Views are temporary and allocate nothing.
- A 2,500 × 2,500 product stays one connection. Every path streams a
  1,000-edge prefix with 60,040 bytes of iterator scratch; full materialization
  returns `PairLimit` without allocating the 6.25-million-edge output.

**Node and scope attributes**, Fast. Each cell is **complete / partial on
complete input / partial with gaps**; times include building the view and
reading every entry:

| Input | Node values | Node attributes (ms) | Scope attributes (ms) |
| --- | ---: | ---: | ---: |
| 1,000 empty nodes and scopes | 0 | 0.0053 / 0.0063 / 0.0060 | 0.0050 / 0.0061 / 0.0060 |
| 64 shared defaults | 64,000 | 0.7546 / 0.7956 / 0.7965 | 0.7372 / 0.7950 / 0.7717 |
| 8 explicit node attributes | 8,000 | 0.0738 / 0.0804 / 0.0851 | 0.0259 / 0.0278 / 0.0295 |
| 1,000 reopened contributions | 2,000 | 0.0220 / 0.0218 / 0.0228 | too short to time |
| 1,000 nested scopes | 1,000 | 0.0145 / 0.0151 / 0.0150 | 0.0144 / 0.0148 / 0.0158 |
| 1,000 assignments / gaps | 1,000 | 0.0142 / 0.0157 / 0.0310 | too short to time |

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

**With a cancel hook** that is checked at every step (interval 1), a session
with budget 4,096 takes this many times as long as the same session without a
hook, from the least to the most affected input:

| Session | Fast | Safe | Small |
| --- | ---: | ---: | ---: |
| Lowering | 1.11–1.19× | 1.11–1.19× | 1.17–1.22× |
| Materialization, with attributes | 1.14–2.03× | 1.16–1.85× | 1.54–1.97× |
| Edge streaming | 1.22–2.81× | 1.18–2.94× | 1.50–4.86× |
| Queries | 0.75–1.08× | 0.98–1.97× | 0.80–1.02× |
| Reading attributes | 1.00–6.77× | 0.98–7.20× | 1.34–2.16× |

The tables below don't use a hook unless they say so.

#### Lowering sessions

`zig build bench-ir-lowering-sessions -Doptimize=fast` compares direct
lowering with a lowering session on smaller inputs. Direct lowering frees its
own scratch before returning, so that is timed; freeing the session isn't. All
session routes compile cancellation support but install no hook.

Fast, median ms:

| Input | Direct | Session `run()` | Budget 4096 | Budget 1 |
| --- | ---: | ---: | ---: | ---: |
| 2,000 connections | 0.1610 | 0.4043 | 0.4041 | 0.4374 |
| 2,000 nodes, three attributes each | 0.2253 | 0.8230 | 0.8188 | 0.9553 |
| 400 reopened scopes | 0.0960 | 0.2211 | 0.2206 | 0.2431 |
| 2,000 nested scopes | 0.0600 | 0.1013 | 0.1005 | 0.0938 |
| Concatenated name with a 64 KiB comment between its parts | 0.0173 | 0.1302 | 0.1303 | 0.1465 |
| 5,000 × 5,000 symbolic product | 0.3834 | 0.8488 | 0.8483 | 0.9628 |

Safe and Small, median ms:

| Input | Safe direct | Safe 4096 | Safe 1 | Small direct | Small 4096 | Small 1 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Connections | 0.2072 | 0.4774 | 0.5212 | 0.2750 | 0.6578 | 1.1735 |
| Attributes | 0.3204 | 0.9715 | 1.1120 | 0.4119 | 1.3550 | 2.4104 |
| Reopened | 0.1370 | 0.2681 | 0.2925 | 0.1469 | 0.3592 | 0.6330 |
| Nested | 0.0980 | 0.1270 | 0.1355 | 0.0704 | 0.1513 | 0.2938 |
| Long comment | 0.0168 | 0.1465 | 0.1790 | 0.0329 | 0.2046 | 0.4188 |
| Symbolic product | 0.5119 | 1.0569 | 1.2099 | 0.5690 | 1.3708 | 2.5551 |

Fast budget-4096 sessions take about 1.7–3.6 times as long as direct lowering
on ordinary inputs, and 7.5 times on the long-comment input (8.7 times in
Safe): the session counts every byte of the comment instead of skipping it in
one step that can't be interrupted. Budget 1 usually adds the cost of pausing
and resuming.

Heap bytes, direct → session, the same in every build and budget:

| Input | Retained | Peak |
| --- | ---: | ---: |
| Connections | 241,828 → 241,828 | 256,396 → 256,396 |
| Attributes | 445,440 → 445,440 | 502,636 → 502,636 |
| Reopened | 166,848 → 166,848 | 199,348 → 199,348 |
| Nested | 194,012 → 194,012 | 281,236 → 281,236 |
| Long comment | 400 → 400 | 912 → 912 |
| Symbolic product | 811,384 → 811,384 | 860,276 → 860,276 |

Sessions use the same heap memory as direct lowering on these inputs. The
session object itself is 1,816 bytes in Fast and Small, 1,880 in Safe. The
symbolic product stays one connection and 10,000 nodes, not 25 million edges.

#### Materialization sessions

`zig build bench-ir-sessions -Doptimize=fast` (also `safe` / `small`) compares
direct materialization with sessions. Parsing, lowering, reading the output and
freeing the final output are outside timing; freeing scratch is inside.

Sessions with attributes, **budget 4096, no hook**, median ms:

| Input | Fast | Safe | Small |
| --- | ---: | ---: | ---: |
| 2,000 plain edges | 0.0313 | 0.0301 | 0.0330 |
| 64 shared defaults | 0.0318 | 0.0308 | 0.0367 |
| 8 explicit attributes | 0.2772 | 0.3583 | 0.4476 |
| Strict overlapping sets | 2.0813 | 2.3941 | 2.6175 |
| Reopened scopes | 0.4223 | 0.5174 | 0.9571 |
| Endpoint ports | 0.0808 | 0.1037 | 0.1123 |
| Reversed strict port updates | 0.0864 | 0.0884 | 0.1400 |

On these inputs, Fast budget-4096 sessions take 1.25–1.69 times the direct
time, and budget 1 takes 2.5–3.8 times. Use direct `materialize` when you don't
need steps.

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

`zig build bench-ir-edge-sessions -Doptimize=fast` compares the ordinary edge
iterator with a pull session. Parsing, lowering, attribute queries and freeing
are outside timing; setting up the iterator or session and reading every edge
are inside. An `advance` returns as soon as **one** edge is ready, even if
credits remain.

Fast, median ms:

| Input | Direct | Budget 4096 | Budget 1 | Budget 4096 + hook |
| --- | ---: | ---: | ---: | ---: |
| 2,000 connections | 0.0128 | 0.0130 | 0.0711 | 0.0363 |
| 1,000 three-member sets, 3,000 edges | 0.0154 | 0.0203 | 0.0929 | 0.0524 |
| 400 overlapping strict products, 10 edges | 0.0245 | 0.0268 | 0.1026 | 0.0453 |
| 200 reopened scopes, 20,100 edges | 0.0960 | 0.1580 | 0.5187 | 0.3005 |
| 2,000 port-bearing edges | 0.0127 | 0.0130 | 0.0714 | 0.0365 |
| First 1,000 edges of a 5,000 × 5,000 product | 0.0444 | 0.0441 | 0.1017 | 0.0538 |

Safe and Small, median ms, without a hook:

| Input | Safe direct | Safe 4096 | Safe 1 | Small direct | Small 4096 | Small 1 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Connections | 0.0155 | 0.0129 | 0.0635 | 0.0184 | 0.0125 | 0.0782 |
| Three-member sets | 0.0184 | 0.0210 | 0.0850 | 0.0263 | 0.0216 | 0.1047 |
| Strict overlap | 0.0260 | 0.0310 | 0.0946 | 0.0781 | 0.0866 | 0.1742 |
| Reopened | 0.0908 | 0.1610 | 0.4720 | 0.1669 | 0.1803 | 0.5341 |
| Ports | 0.0155 | 0.0129 | 0.0619 | 0.0173 | 0.0121 | 0.0772 |
| Product prefix | 0.0313 | 0.0554 | 0.1019 | 0.0475 | 0.0354 | 0.1031 |

- Without a hook, the session takes a combined path for one-to-one connections,
  for edges between endpoints it has already prepared, and for small
  non-strict sets in a single body. It charges exactly the same credits. Budget
  1, an active hook, strict duplicate removal and scratch growth use the
  step-by-step path.
- On the three-member sets, the Fast budget-4096 session takes 1.32 times the
  direct time. The two-edge nested input is too short to time.
- **Memory:** direct and session peaks match: 0 bytes for one-to-one and port
  edges, 4,144 for small sets, 608 for strict overlap, 144 for nested scopes and
  100,456 for the product prefix. Reopened scopes use 2,516 bytes in Fast and
  Small, 1,884 in Safe. The session object is 488 bytes in Fast and Small, 512
  in Safe. Non-strict streams keep no output array; strict streams keep node
  pairs and a hash table, so they aren't constant-memory.

#### Query sessions

`IR.hasEdgeSession` and `IR.containsSession` answer edge-existence and
membership questions in steps.
`zig build bench-ir-query-sessions -Doptimize=fast` (also `safe` / `small`)
compares direct calls, session `run()`, budgets 1, 64 and 4096, an active
interval-1 hook and run-time settings. Each row is 32 queries that alternate a
miss on an isolated node with a query on the input's target, checked against
the other routes. Times are **ms per 32 queries**, direct → session at budget
4096, no hook:

| Query input | Fast | Safe | Small |
| --- | ---: | ---: | ---: |
| 2,000 directed one-to-one connections, existence | 0.0711 → 0.0998 | 0.0794 → 0.1285 | 0.1138 → 0.1242 |
| 2,000 small-set connections, existence | 0.0719 → 0.1001 | 0.0798 → 0.1285 | 0.1182 → 0.1247 |
| 2,000 undirected connections, existence | 0.1025 → 0.1707 | 0.1164 → 0.2327 | 0.1705 → 0.2140 |
| 1,000 reopened scopes, existence | 16.2089 → 30.8768 | 16.6495 → 24.8773 | 67.5405 → 51.8537 |
| Final reopened membership, contains | 0.0321 → 0.0639 | 0.0331 → 0.0528 | 0.1353 → 0.0932 |

- Fast budget-4096 sessions take about 1.4–2.0 times the direct time, Safe
  1.5–2.0 times and Small 0.7–1.3 times.
- Fast `run()` / budget 1, same rows: 0.0997 / 0.1848, 0.1021 / 0.1852, 0.1705
  / 0.2989, 30.9763 / 51.0120, 0.0640 / 0.1087 ms.
- Safe reopened existence: `run()` 26.07 ms, budget 64 27.22 ms, budget 1 58.30
  ms, run-time settings at budget 4096 27.25 ms. Reopened membership: budget 1
  0.0875 ms, run-time settings 0.0540 ms.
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

`zig build bench-ir-attribute-sessions -Doptimize=fast` (also `safe` / `small`)
compares direct calls, session `run()`, budgets 1, 64 and 4096, an active
interval-1 hook and run-time settings. Building the source, parsing, lowering,
materializing and finding the handle are outside timing; setting up the
session, scratch and cleanup are inside. Times are **ms per 32 completed
operations**; "all" reads the whole effective attribute list:

| Operation / input | Fast, direct → budget 4096 | Safe, direct → budget 4096 | Session scratch bytes |
| --- | ---: | ---: | ---: |
| All 129 indexed node attributes | 0.05779 → 0.10046 | 0.06129 → 0.11713 | 0 |
| One attribute, 2 KiB quoted key | 0.02788 → 0.04175 | 0.02813 → 0.04258 | 0 |
| One attribute, 2,000 strict updates | 0.31158 → 0.89979 | 0.30967 → 0.90538 | 0 |
| All attributes, 2,000 strict updates | 0.27433 → 1.33008 | 0.34663 → 1.29279 | 24 |
| All attributes, 1,000 reversed port updates | 0.17063 → 0.60667 | 0.20842 → 0.61188 | 12 |
| All attributes, 1,000 reopened subgraph contributions | 0.30921 → 1.28338 | 0.43858 → 1.37171 | 12 |
| All two already-folded attributes | 0.00025 → 0.00154 | 0.00025 → 0.00158 | 0 |

- With fixed settings and no hook, a session compares plain key bytes in
  batches; the 32 long-key lookups take 66,848 credits. Budget 1 can't batch:
  Fast takes 0.41 ms. With run-time settings it takes 0.27 ms in Fast. In
  Small, the long-key session took 0.371 ms.
- Large edge inputs cost roughly 2.9–4.8 times the direct operations. Strict
  edges still walk their contributions.
- Strict-update reads, Fast / Safe: `run()` 1.329 / 1.292 ms, budget 1 4.117 /
  3.850 ms, run-time settings at budget 4096 1.302 / 1.451 ms.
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

`zig build bench-ir-fixed -Doptimize=fast` (or `safe` / `small`).
Building the source, parsing, sizing, allocating the caller's buffers and
cleanup are outside timing. Allocation counts come from a separate untimed run.

`fixed used` reserves exactly what a previous run of the same input used. It
shows what fixed storage can save when you know the sizes; it isn't a cheap
sizing pass or a promise for edited input. `fixed bounds` reserves the full
bounds worked out from counts instead. No route expands the 25-million-pair
product.

| Input | Direct Fast: growable → fixed used (ms) | Direct Safe: growable → fixed used (ms) | Fixed session `run`: Fast / Safe (ms) |
| --- | ---: | ---: | ---: |
| 2,000 one-to-one connections | 0.1659 → 0.1548 | 0.2148 → 0.1713 | 0.3249 / 0.4048 |
| 2,000 nodes with attributes | 0.2293 → 0.1869 | 0.3269 → 0.2406 | 0.6966 / 0.8279 |
| 400 reopened-scope statements | 0.0996 → 0.0875 | 0.1398 → 0.1067 | 0.1719 / 0.2160 |
| 2,000 nested scopes | 0.0670 → 0.0592 | 0.1031 → 0.0646 | 0.0892 / 0.0903 |
| 64 KiB comment inside a concatenated name | 0.0173 → 0.0173 | 0.0167 → 0.0165 | 0.1139 / 0.1455 |
| 5,000 × 5,000 symbolic product | 0.3742 → 0.2951 | 0.5170 → 0.3087 | 0.5318 / 0.6704 |

Fixed storage removes copying while lists grow, not name reading or other
semantic work.

Memory, in bytes. Growable peak is live requested memory; fixed peak is the
whole graph-plus-scratch reservation, used or not. Fixed routes make no
allocator calls while building. Inline objects and the borrowed source and
Document are excluded:

| Input | Fast allocator calls: growable → fixed | Retained: growable → fixed used | Peak: growable → fixed used | Full-bounds peak |
| --- | ---: | ---: | ---: | ---: |
| 2,000 one-to-one connections | 33 → 0 | 241,828 → 232,488 | 256,396 → 232,736 | 608,936 |
| 2,000 nodes with attributes | 50 → 0 | 445,440 → 440,624 | 502,636 → 440,720 | 5,810,120 |
| 400 reopened-scope statements | 48 → 0 | 166,848 → 157,960 | 199,348 → 158,232 | 116,056,008 |
| 2,000 nested scopes | 44 → 0 | 194,012 → 192,464 | 281,236 → 265,032 | 505,256 |
| 64 KiB comment inside a concatenated name | 13 → 0 | 400 → 272 | 912 → 520 | 520 |
| 5,000 × 5,000 symbolic product | 41 → 0 | 811,384 → 811,320 | 860,276 → 811,608 | 811,720 |

Observed sizes cut the peak by about **6–43%** on these inputs. Full bounds can
be far larger: the reopened input reserves about **116 MB** with bounds,
against **158 KB** with observed sizes. Most of that is the safe upper bound
for attribute history, not live records. That is why bounds are an explicit
choice, not automatic.

The fixed session object is **2,304 bytes in Fast and 2,368 in Safe**, beside
its buffers. Supporting borrowed storage makes the ordinary graph handle 8
bytes larger; nothing is added per record.

#### Fixed scratch for streaming and queries

The `...In` operations run the existing streaming and query algorithms on
caller-owned scratch. Ordinary operations don't reserve bounds, track scratch
high-water marks or check which storage they use, and no graph or record fields
were added.

`zig build bench-ir-fixed-queries -Doptimize=fast` (also `safe` or `small`)
compares growable scratch, observed sizes, explicit bounds, and fixed sessions
at budgets 1 and 4096. Parsing, lowering, sizing and allocating the buffers are
untimed; setting up, walking and cleanup are timed. `fixed used` reuses a
previous run's high-water counts, as above.

| Input | Direct Fast: growable → fixed used (ms) | Direct Safe: growable → fixed used (ms) |
| --- | ---: | ---: |
| 2,000 one-to-one connections | 0.01433 → 0.01633 | 0.01604 → 0.01729 |
| 1,000 three-member sets | 0.01708 → 0.02067 | 0.01938 → 0.02275 |
| 400 overlapping strict products | 0.02321 → 0.02167 | 0.02713 → 0.02496 |
| 200 reopened-scope connections | 0.09488 → 0.11158 | 0.09575 → 0.12033 |
| First 1,000 edges of a 5,000 × 5,000 product | 0.04446 → 0.02075 | 0.03933 → 0.02113 |
| 32 reads of all attributes over 2,000 strict updates | 0.45338 → 0.33817 | 0.39554 → 0.35454 |

In Small, the reopened row took 0.241 ms with fixed scratch.

Fixed scratch is a guarantee about allocation and ownership, **not a speedup**:
the reopened input is slower with it. Fixed edge sessions at budget 4096 take
0.0087 / 0.0088 ms for one-to-one connections and 0.1080 / 0.1195 ms for
reopened scopes (Fast / Safe). Fixed attribute sessions take 1.2736 / 1.2131 ms
at budget 4096 and 4.9045 / 4.9095 ms at budget 1 for the 32 reads.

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

Caller-owned output and scratch cover complete and partial materialization,
with and without attributes, direct and in sessions. The input IR stays
symbolic. Run one report with:

```sh
zig build bench-ir-fixed-materialization -Doptimize=fast
# Also -Doptimize=safe or -Doptimize=small.
```

Parsing, lowering, allocating the caller's buffers and sizing are outside the
build timing; sizing time is reported separately. Building includes checking
the buffer description and setting up tables. The output is read and checked
against the growable output. Routes: growable, observed sizes, scanned bounds,
and fixed sessions at budgets 4096 and 1.

Selected Fast results with attributes, **observed sizes**:

| Input | Edges | Growable ms | Fixed ms | Growable peak KiB | Fixed output + scratch KiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| One-to-one connections | 2,000 | 0.02200 | 0.01596 | 61.9 | 31.2 |
| Eight explicit keys per edge | 2,000 | 0.16425 | 0.11962 | 741.7 | 414.1 |
| Repeated strict set products | 1,024 | 1.29546 | 1.17029 | 502.6 | 220.5 |
| Reopened strict subgraphs | 250 | 0.29029 | 0.29733 | 21.5 | 14.7 |
| Endpoint ports | 2,000 | 0.05500 | 0.03554 | 257.0 | 132.8 |

- Observed sizes cut peak bytes by 32–56% here. Fixed building never allocates
  or falls back to an allocator, even after running out of room or being
  cancelled. Defaults stay shared with the IR; the output stores only explicit
  and derived winning values and its key list.
- **Bounds aren't sizing advice.** Scanning doesn't remove strict duplicates:
  the reopened input reserves 1,644,656 bytes with scanned bounds, against
  15,060 with observed sizes and a 21,988-byte growable peak. Strict overlap
  reserves 901,664 bytes scanned against 225,824 observed. One-to-one inputs
  have much tighter bounds. The scan took 0.024 ms on the reopened input and
  0.0003–0.0042 ms on the others, with its own work and cancellation allowance.
  Pass your own upper bounds or previous counts when memory matters.
- **Off:** ordinary lowering's machine code is byte-identical with and
  without fixed materialization in all three builds, and allocation peaks,
  credits and graph and session sizes are unchanged. Materialized results are
  56 bytes for topology and 176 bytes with attributes in Fast and Small (200
  in Safe).

### Event construction versus Document construction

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

Each process alternates Document and event construction. Timing covers parsing,
default validation and graph construction, including Document release on that
route, but not loading the source or destroying the result. Timing uses
unwrapped `std.heap.smp_allocator`, with growable and shared-Arena storage.

Three separate memory probes per process include parser scratch,
active-statement staging, validation scratch, growth, publication and IR
output. Peaks below are the largest observed **live requested bytes**,
excluding source, stack state and allocator metadata; they are not RSS. Arena
capacity is reported separately. The finished graph is the same, but the event
route often keeps slightly fewer bytes: up to 7% fewer on these inputs, and
never more.

**Time.** Over the 14 generated files (geometric mean, growable storage),
building from events took 8.9% more time than building through a Document in
Fast, 11.1% more in Safe and 18.6% more in Small.

Fast, growable storage; the last six rows are the built-in shapes:

| Input | Document ms | Events ms | Document peak MiB | Events peak MiB |
| --- | ---: | ---: | ---: | ---: |
| nodes | 6.657 | 8.198 | 11.12 | 9.81 |
| edges | 13.480 | 13.253 | 16.64 | 14.53 |
| edge_chains | 63.324 | 64.906 | 97.64 | 92.10 |
| node_attrs | 23.888 | 28.162 | 32.87 | 28.54 |
| edge_attrs | 26.364 | 28.196 | 29.61 | 25.90 |
| attr_stmts | 11.577 | 13.990 | 15.93 | 12.12 |
| subgraphs_flat | 9.586 | 10.893 | 11.93 | 9.62 |
| subgraphs_nested | 10.316 | 12.625 | 11.94 | 10.06 |
| subgraph_endpoints | 9.432 | 11.515 | 14.68 | 11.77 |
| identifiers | 17.075 | 16.083 | 20.81 | 17.82 |
| comments | 15.985 | 15.601 | 16.64 | 14.53 |
| ports | 20.129 | 21.257 | 29.96 | 26.41 |
| minified | 13.117 | 13.275 | 16.64 | 14.53 |
| mixed | 23.544 | 24.598 | 24.42 | 20.24 |
| deep_nesting | 3.946 | 5.902 | 12.54 | 21.71 |
| reopened | 0.210 | 0.242 | 0.29 | 0.20 |
| strict_reopened | 0.209 | 0.241 | 0.29 | 0.20 |
| giant_chain | 6.425 | 7.541 | 13.93 | 16.82 |
| giant_attributes | 14.624 | 15.108 | 11.75 | 13.67 |
| symbolic_product | 6.703 | 9.209 | 11.12 | 18.76 |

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

**Off (the default):** with no observer bound, the ordinary builder is
selected at compile time. Fast and Safe code was byte-identical with and
without observer support, and retained bytes, live peaks, Arena capacity and
allocation counts matched exactly.

**On** (**development measurement**, November 2026, commit `dc6f4f4`). A
counting observer that selects identifiers, statement heads,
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

```sh
zig build bench-ir-event-sessions -Doptimize=fast
zig build bench-ir-event-sessions -Doptimize=safe
zig build bench-ir-event-sessions -Doptimize=small
```

The reporter compares one-shot event construction with `Session.run()`, grants
of 4,096 and of 1, the block scanner, and cancellation intervals of 1 and 64
under compile-time and run-time policies. Cancellation rows use grants of
4,096 and attach a counting hook to both phases. No observer is attached.

Times include parsing, checking, graph construction and scratch cleanup. Source
generation and freeing the returned graph are outside the timer. Separate
untimed runs measure requested allocation peaks and verify retained bytes.
These are nine small synthetic shapes, not the 14 generated files above.

Fast, milliseconds; the session columns use the scalar scanner:

| Input | One-shot | Grant 4,096 | Grant 1 |
| --- | ---: | ---: | ---: |
| 2,000 edges | 0.222 | 0.613 | 1.501 |
| 2,000 nodes with attributes | 0.453 | 1.526 | 3.546 |
| 400 reopened subgraphs | 0.197 | 0.502 | 1.128 |
| 2,000 nested scopes | 0.177 | 0.388 | 0.734 |
| Concatenated name with a 64 KiB comment | 0.050 | 0.146 | 0.889 |
| 5,000 × 5,000 symbolic product | 0.724 | 1.830 | 4.268 |
| Sparse ports | 0.229 | 0.623 | 1.532 |
| Dense ports | 0.331 | 0.897 | 1.960 |
| 1,000 eight-node chains with ports | 0.701 | 1.839 | 3.955 |

The long-comment case, scalar scanner, grants of 4,096:

| Build | Session | One-shot | Session / one-shot |
| --- | ---: | ---: | ---: |
| Fast | 0.146 ms | 0.050 ms | 2.91× |
| Safe | 0.171 ms | 0.050 ms | 3.43× |
| Small | 0.235 ms | 0.046 ms | 5.14× |

Within one grant, a session runs scanner and name-hashing steps in a loop up to
the remaining grant, polling allowance and IR work limit, stopping at phase
changes and event handoffs. Credits stay one per step. The fixture is a comment
inside a concatenated name, not a Unicode-name benchmark.

Sessions are an explicit scheduling choice, not a faster replacement for
`parse`. One-credit grants return to the caller after each credit, and
interval-one cancellation can't batch across polls.

**Memory.** Final graph bytes match the one-shot route on every input. For
2,000 nested scopes the session peak is **893,228** requested bytes against
893,088 for one-shot. All nine shapes stay 0–140 bytes above one-shot.

The nesting stack grows only before an opening brace that may need another
frame, doubling like ordinary DOT parsing, and is freed before the graph is
returned; the 2,000-level case reserves 2,048 frames. Copies advance by at most
64 bytes per credit.

Doubling has a cost: peaks jump just past a growth boundary. In a sweep of 17
depths from 64 to 20,000 (**development measurement**, November 2026), the
session peak was 279,104 bytes at depth 513 and 9,561,488 bytes at depth
20,000, where the Arena reserved 27,634,756 bytes. These are temporary capacity
and copy costs; retained graph bytes don't change. `max_bytes` still bounds
peak live requested bytes, including old and new buffers. It does not bound
allocator-internal Arena retention or process RSS.

The inline session is 4,816 bytes in Fast and Small and 4,984 in Safe, separate
from the heap figures.

### Fixed-storage event construction

Fixed event construction is opt-in; ordinary `IR.parse` still builds through a
Document. Both routes keep edge sets symbolic.

```sh
zig build bench-ir-fixed-events -Doptimize=fast -- --corpus /path/to/generated
```

Repeat with `safe` and `small`; `--case NAME` selects one input. The reporter
alternates fixed Document → validation → fixed IR with fixed event
construction. Allocations, source loading and capacity probes are outside
timing. The CSV gives total time, separate Document-route phases, an optional
counting pass, retained bytes, scratch, source hash and graph counts. Event
construction interleaves scanning, checking and building, so its phase columns
are zero rather than separate passes.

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
| fast | +0.6% | −26.5% |
| safe | +4.4% | −26.5% |
| small | +3.0% | −26.5% |

The effect depends on the input. Small, exact-fit reservations:

| Input | Events ms | Fixed Document ms | Event peak MiB |
| --- | ---: | ---: | ---: |
| nodes | 10.232 | 8.286 | 7.49 |
| edges | 18.636 | 20.517 | 11.30 |
| edge chains | 76.093 | 85.922 | 71.32 |
| node attributes | 47.925 | 43.651 | 21.22 |
| subgraph endpoints | 14.318 | 11.475 | 10.83 |
| dense ports | 28.012 | 28.487 | 18.78 |
| mixed | 38.882 | 38.110 | 16.97 |
| deep nesting, 50,000 levels | 5.941 | 4.469 | 15.76 |
| giant chain, 100,000 nodes | 8.101 | 8.894 | 14.35 |
| 50,000 × 50,000 symbolic product | 10.543 | 8.235 | 15.88 |

Flat statement staging is reused; giant statements must stay staged until they
can be replayed safely. Avoiding a Document therefore doesn't guarantee lower
memory or faster construction: deep nesting reserves 10.87 MiB through a
Document and 15.76 MiB from events, and the symbolic product 9.77 and 15.88
MiB. The product remains one symbolic connection, not 2.5 billion edges.

Sizing is an explicit choice. Across the same generated files:

| Reservation | Event memory versus fixed Document |
| --- | ---: |
| Exact counts and observed high-water scratch | −26.5% |
| Twice those counts | −14.9% |
| Count-derived graph and scratch bounds | +24.2% |

`parseBounds` deliberately covers whole-input staging. It does not reserve
anything automatically, and can cost substantially more than an application
budget or previous peaks from the same constructor. In the ordinary edges case,
exact reservations are 15.50 / 11.30 MiB (Document / events); bounds reserve
33.66 / 33.28 MiB. Counting is not free either: in Fast, `measureIn` takes
3.027 ms there. If you need that pass first, add it to construction: 13.832 /
12.351 ms for Document / events. Callers with earlier counts or explicit limits
don't pay it.

**Partial bookkeeping** (**development measurement**, November 2026). A
separate Fast probe uses identical valid input with complete and partial
constructors, reserving the larger one-shot or session scratch peak for each.
Flat 2,000-edge input adds 40 scratch bytes when partial bookkeeping is
selected (224 → 264 B); 2,000 nested scopes add 72,040 B, and the 10,000-node
symbolic-set input adds 280,056 B. Recovery records follow the active
statement, not the whole flat file. On a broken 2,000-edge input with 40 bad
attribute statements, partial fixed events keep later edges and use 234,032 B
of graph plus scratch. No storage failure publishes a partial graph.

**Sessions** (**development measurement**, November 2026). On nine small valid
shapes with cancellation at interval one in both stages, complete Small
sessions cost 2.20×, 2.19× and 4.42× direct cancellable event construction for
`run()`, grants of 4,096 and one-credit grants. The fixed route removes
allocations, not the scheduling and checkpoint work. Exact scratch counts can
differ between one-shot and session construction; use peaks from the same
constructor. Fixed storage doesn't relax metering or cancellation.

## Cost of opt-in features

**Partial DOT results**
([editors](EDITORS.md#keep-the-finished-part-of-a-dot-file)). The
compile-time-settings figures here are **development measurements** from before
0.5.0, on the same machine:

- **Off:** with compile-time settings, no measurable change (−1.0% to +0.5%
  across scanners, storage and both builds). The off cost with run-time
  settings wasn't measured.
- **On:** parsing is a few percent slower. Scalar scanner, Fast build:

| Input | Fixed buffers | Growing buffers |
| --- | ---: | ---: |
| Nodes | −6.0% | −2.5% |
| Edges | −5.3% | −6.9% |
| Subgraph edge ends | −7.9% | −8.9% |

- **On, with run-time settings:** −2.8% to +2.8% time against the same profile
  with it off (`runtime_partial` against `runtime_baseline` in the [settings
  tables](#compile-time-and-run-time-settings)).
- **Memory, on:** fixed buffers use nothing extra. Growing buffers use 104 bytes
  more at their peak, and keep 26–34% more memory afterwards, because the lists
  aren't trimmed when parsing ends. Exact size hints or fixed buffers avoid that.

**Keeping label trees** costs memory for every kept tree; how much depends on
the labels. It hasn't been timed yet.

**Other opt-in features**, in short:

| Feature | When off | When on | Details |
| --- | --- | --- | --- |
| Cancellation interval above 1 | Interval 1 is the default | Same credits, fewer cancel checks | [Cancellation intervals](#cancellation-intervals) |
| Attribute string checks | Same profile type; identical machine code | Each checked value can be read again; no extra allocation | [Attribute string processing](#attribute-string-processing) |
| Early outline events | Identical machine code; no storage | One credit per extra callback | [Early outline events](#early-outline-events) |
| Unfinished-token previews | Identical machine code | 16 bytes per event session; callbacks depend on the budget | [Unfinished-token previews](#unfinished-token-previews) |
| Delimiter events, commit extents and coverage | Same memory, session sizes and cancel checks | One credit per delimiter; 24 or 40 bytes per event session | [Delimiter events, commit extents and coverage](#delimiter-events-commit-extents-and-coverage) |
| Graph IR | Identical machine code when unused | Lowering time and memory | [Lowering a Document](#lowering-a-document) |
| Typed and custom value reads | Identical machine code when unused | Code for each read you call; no allocation | [Typed value reads](#typed-value-reads) |
| Graphviz attribute reads | Identical code when unused | No allocation; fixed-size sessions | [Numeric Graphviz attributes](#numeric-graphviz-attributes) |
| Label port lookup | Identical machine code | Some construction time; no allocation per lookup | [Label port lookup](#label-port-lookup) |
| Partial IR | No work in complete lowering | 32 bytes per gap; slower known/unknown lookups | [Partial IR](#partial-ir) |
| Folded attributes | Topology-only output runs no folding code | Builds winning values once; faster repeated reads | [Streaming and materializing edges](#streaming-and-materializing-edges) |
| Materialized adjacency | Default `.none`; nothing built | Rows take exact extra memory and build time | [Optional materialized adjacency](#optional-materialized-adjacency) |
| IR query indexes | Identical machine code | Extra arrays and lowering time; much faster `hasEdge` | [Optional query indexes](#optional-query-indexes) |
| IR sessions | Direct calls without metering or cancellation don't use them | Slower than direct; bounded steps and cancellation | [Resumable sessions](#resumable-sessions) |
| Fixed IR storage | Ordinary calls do no sizing | No allocator calls; reservation can exceed use | [Fixed storage](#fixed-storage) |
| Building the IR from events | `IR.parse` builds through a Document | More time on most inputs; often a lower live peak, not always | [Event construction versus Document construction](#event-construction-versus-document-construction) |
| Event observers | Ordinary builder; identical Fast and Safe code | 3–10% more time with a counting observer (development measurement) | [Observers](#observers) |

## How these were measured

- **Machine:** Apple M4 Pro, 14 CPU cores, 48 GiB RAM, native aarch64 macOS
  27.2.1 (26B131). The CPU was not pinned and its speed was not fixed.
- **Builds:** Zig 0.17.0, `-Doptimize=fast`, `safe` and `small`.
- **Running:** the [benchmark programs](../bench/) were built before timing and
  ran one at a time. A run was kept only if everything else on the machine
  together used fewer than three CPU cores while it ran; otherwise it was
  thrown away and repeated.
- **Repeats:** each time is the median of five runs, and each run reports the
  median of its own timed rounds. The order of benchmarks and builds changed
  between repeats. So did the size of the environment variables: that moves the
  program's stack, and an unlucky position made one short loop take twice as
  long.
- **Memory:** byte counts, allocation counts and credits come from the same
  runs. Byte counts were the same in every repeat. A few allocation and credit
  counts differed slightly, because the system allocator can't always grow a
  block in place.
- **Rounding:** numbers are rounded as the benchmark programs print them. DOT
  speeds in the first sections are worked out from the source size and the
  time.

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
inputs) and report the time per call.

**What isn't timed:** building the test input, reading files, and storing or
printing diagnostics. Diagnostics are counted but thrown away. Fixed-buffer
benchmarks also leave out sizing and setting up the buffers.

**What isn't covered:** real-world files, markup parsing in Graphviz mode, the
peak memory of markup trees built with an allocator, and comparisons with older
releases.

**How much runs varied.** The five DOT parse-and-validate runs fell within
these ranges. They are just the lowest and highest results, not confidence
intervals:

| Build / scanner | Growing (ms) | Hinted (ms) |
| --- | ---: | ---: |
| Fast / scalar | 5.69–6.15 | 4.99–5.18 |
| Fast / block | 7.33–7.65 | 6.58–6.74 |
| Safe / scalar | 6.70–6.95 | 5.40–5.47 |
| Safe / block | 8.54–8.81 | 7.16–7.36 |
| Small / scalar | 8.36–8.71 | 7.48–7.91 |
| Small / block | 10.45–10.80 | 9.67–9.91 |

Short tests varied more. The `plain` label-checking case ranged from 0.016 to
0.020 ms in the Fast build, and 1,000 sibling subgraphs from 0.023 to 0.024 ms.
Across every timed case, the runs were typically within 3% of each other. Even
identical machine code can time differently from one process to the next,
depending on where the code lands in memory. Treat small differences between
settings or builds as noise, not as dependable speedups.

In the settings benchmark, run-time settings are read in a way the compiler
can't see in advance, so it can't optimize them away. That reading happens
outside the timer.

## Running the benchmarks

Run one benchmark at a time, with no builds or other heavy work running. Pick
the build with `-Doptimize=fast`, `safe` or `small`, run each one several times
and take the median.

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
| `bench-cancellation` | Cancellation intervals for both parsers | |
| `bench-metering` | DOT and markup parsing: default, tiny and batched budgets, cancellation, run-time settings | |
| `bench-identifiers` | Checked against parser-recognized names in an event-only index | |
| `bench-linking` | Default parsing with lexer or name helpers linked, each in a separate program; CSV | |
| `bench-previews` | Unfinished-token previews: time, callbacks, credits, session size | |
| `bench-event-boundaries` | DOT delimiters, commit extents and coverage: time, callbacks, credits and session size; CSV | |
| `bench-string` | Standalone exact, ASCII-insensitive, Unicode and custom checks | `--csv` |
| `bench-string-sessions` | String metering and cancellation | `--csv` |
| `bench-logical-strings` | String checks through DOT, markup and plain readers | `--csv` |
| `bench-string-integration` | Attribute string checks in DOT and markup, with allocator totals | `--csv` |
| `bench-string-passthrough` | Real DOT quote scanning, then simulated string checks | |
| `bench-ir` | IR lowering, expansion, attributes, values and bulk attributes (four programs, one after another) | |
| `bench-ir-pipeline` | Parse/check/lower phase times, whole-route live peaks, growth and Arena capacity; CSV | `--corpus PATH`, `--case NAME` |
| `bench-ir-events` | Whole-route Document and event construction: time, live peaks and Arena capacity; CSV | `--corpus PATH`, `--case NAME` |
| `bench-ir-fixed-events` | Fixed Document and event construction: exact, bounded and roomy reservations, counting cost and total memory; CSV | `--corpus PATH`, `--case NAME` |
| `bench-ir-event-sessions` | One-shot event construction against shared-budget sessions: time, memory, allocations and credits; CSV | |
| `bench-ir-materialized` | Folded attributes against compact reads | |
| `bench-ir-partial` | Partial IR lowering, lookups, mentions and pair queries | `--attributes-only` |
| `bench-ir-partial-edges` | Complete against partial edge streaming, folding and memory | |
| `bench-ir-sessions` | Direct against resumable materialization | |
| `bench-ir-lowering-sessions` | Direct against resumable lowering | |
| `bench-ir-edge-sessions` | Direct against resumable edge streaming | |
| `bench-ir-query-sessions` | Direct against resumable `hasEdge` and membership queries | |
| `bench-ir-attribute-sessions` | Direct against resumable attribute lookups and reads | |
| `bench-ir-reads` | Typed reads, bounded reads, sessions and conversion of owned text; CSV | |
| `bench-ir-custom-reads` | Both custom reader forms, bounded calls and sessions compared with a manual scalar loop; CSV | |
| `bench-ir-enum` | Direct and sorted incremental tag matching; CSV | |
| `bench-ir-graphviz` | Numeric and enum Graphviz reads against manual lookup and conversion; CSV | |
| `bench-ir-label-ports` | Retained-label construction cost with and without ports, and port lookups | |
| `bench-ir-query-indexes` | Optional query indexes: lowering, memory, repeated queries | |
| `bench-ir-adjacency` | Optional adjacency: building, walking, memory | |
| `bench-ir-fixed` | Fixed-storage lowering: sizing, allocator calls, memory, time | |
| `bench-ir-fixed-queries` | Fixed scratch for streaming and queries | |
| `bench-ir-fixed-materialization` | Growable against fixed materialization | |
| `test-phase-memory` | Tests the requested-byte and Arena accounting that several IR benchmarks use (also part of `zig build test`) | |
| `perf-string` | Compares string benchmarks against a Git revision; see below | see below |
| `string-size-probes` | Installs the Wasm size probes | |
| `check-wasm` | Runs the Wasm probes and checks which keep the folding table (needs Node) | |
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

> **Available since 0.6.0.**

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
