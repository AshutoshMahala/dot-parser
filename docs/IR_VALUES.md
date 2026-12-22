# Reading graph attribute values

> **Unreleased.** Not in 0.5.0.

The [semantic graph](IR.md) gives each node, edge and graph its effective
attributes. This page is about the next step: getting a value in the form you
need. You can keep the text as written, convert it to a Zig type, read it with
your own grammar, check it against Graphviz rules, follow an edge port into a
label, or walk a label tree that DOT already checked.

Words such as *effective attribute*, *materializing* and *session* are
explained in the [word list](IR.md#words-used-in-these-guides). How to look up
an attribute in the first place is in
[read effective attributes](IR.md#read-effective-attributes).

Nothing on this page changes the graph, the source or the diagnostics. Reading
a value never re-parses DOT or runs a label processor.

## Find your task

| I want to… | Read |
| --- | --- |
| Pick the right call | [Choosing an attribute reader](#choosing-an-attribute-reader) |
| Print a value, get its spelling or its `+` pieces | [Spelling, operands and joined text](#spelling-operands-and-joined-text) |
| Get an integer, float, `bool` or enum | [Typed value reads](#typed-value-reads) |
| Read my own format, such as `"50%"` | [Custom value readers](#custom-value-readers) |
| Read `width`, `fontsize`, `rankdir`, `dir` and similar with Graphviz rules | [Graphviz attributes](#graphviz-attributes) |
| Read an edge's `tailport` and `headport`, or their compass point | [Endpoint ports](#endpoint-ports) |
| Walk a label tree without parsing it again | [Reuse markup results](#reuse-markup-results) |
| Find the table cell an edge port points at | [Resolve label ports](#resolve-label-ports) |
| Read every edge's attributes quickly | [Read edge attributes in bulk](#read-edge-attributes-in-bulk) |

## Choosing an attribute reader

| What you need | Call on a complete graph |
| --- | --- |
| Original spelling or individual operands | [`value.raw()` or `value.parts()`](#spelling-operands-and-joined-text) |
| The text with DOT quoting removed | [`{f}` or `value.toString(allocator)`](#spelling-operands-and-joined-text) |
| A number, boolean, enum or struct with a reader | [`try value.read(T)`](#typed-value-reads) |
| Your own grammar, including for a built-in type | [`try value.readAs(R)`](#custom-value-readers) |
| A supported Graphviz attribute with its target and value checks | [`try dot.ir.graphviz.read(view, key)`](#graphviz-read-behavior) |
| An edge's port, split the way Graphviz reads it | [`try edge.tailPort()`](#endpoint-ports) |
| The label cell that declares an edge's port | [`try result.resolveTailPort(edge, .{})`](#resolve-label-ports) |

To get a node's value, look up `node.attribute(key)` and call `attr.value()`
when present. If you use the bounded calls, `attributeWith` and `readWith`
each have their own budget. The Graphviz call combines lookup and conversion
under one budget for the [five numeric](#numeric-graphviz-attributes) and
[four enum](#graphviz-enum-attributes) keys listed below.

For example, given `a [width=0]`, reading the value as `f64` returns zero.
`dot.ir.graphviz.read(node, .width)` returns `error.BelowMinimum`. Both calls
leave the graph, the source and the diagnostic bag unchanged. The optional
[DOT catalog check](POLICIES.md#optional-graphviz-attribute-catalog) checks
names only. It never runs an IR value reader.

## Spelling, operands and joined text

```zig
var nodes = ir.nodeIterator();
while (nodes.next()) |node| {
    const label = node.attribute("label") orelse continue;
    const value = label.value();
    // raw() is the original spelling, in the source's encoding (UTF-8 here).
    std.debug.print("kind: {t}\nraw: {s}\njoined: {f}\n", .{
        value.kind(), value.raw() orelse "(implicit empty)", value,
    });
    var parts = value.parts();
    while (parts.next()) |part|
        std.debug.print("{t} operand: \"{f}\"\n", .{ part.kind(), part });
}
```

This is [graph_values.zig](../examples/graph_values.zig). For
`a [label="first " + "second"]` it prints kind `concatenation`, the raw
spelling, the joined text `first second` and two string operands. For
`b [label=<<b><i>bee</i></b>>]` it prints kind `markup` and one markup operand.

A value has one or more **operands**: the quoted, bare, numeral or HTML-like
pieces that `+` joins. Reading or printing a value never rewrites its spelling
or parses its markup.

| Value call | Gives |
| --- | --- |
| `kind()` | `.string` (numerals too), `.markup` or `.concatenation`; reads only the first operand, nothing stored |
| `raw()` / `span()` | The whole original spelling or byte range, with wrappers and `+`; null for an implicit empty |
| `encoding()` | The source's encoding and byte order, including ASCII |
| `parts()` | An operand iterator; `next()` can't fail, nothing allocated |
| `{f}` / `writeLogical(writer)` | The joined logical text; only writer errors |
| `toString(allocator)` | The joined text as owned bytes, within the graph's limits; you free them |
| `kindWith`, `partsWith`, `writeLogicalWith`, `toStringWith` | The same with your own [limits and cancellation](IR.md#passing-limits-and-cancellation) |
| `try value.read(T)` / `try value.readWith(T, options)` | A [typed value](#typed-value-reads) without allocating a joined string |
| `try value.readAs(R)` / `try value.readAsWith(R, options)` | A value of type `R.Value` using a [custom reader](#custom-value-readers) |

**Operands.** Each operand has `kind()` (`.string` or `.markup`), `raw()`,
`span()`, `innerSpan()`, `encoding()`, `form()` (bare, numeral, quoted or html),
`{f}` and `writeLogical[With]`. A value that isn't a concatenation has one
operand. An implicit empty value has one string operand with null spans and
form. Written `""` and `<>` have real spans and different kinds. Concatenation
keeps every operand, including empty ones and mixed forms.

**Markup operands.** `part.fragment()` is null for strings. For a markup operand
it returns `EncodedFragment { input, encoding }`: the inside of the `<...>`
(exactly one DOT angle pair removed), with its original file offset. Pass it to
a compatible [markup profile](MARKUP.md) yourself (with `.encoding` for UTF-16
or UTF-32 input), or [look up a retained result](#reuse-markup-results).
Reading the operand never invokes a processor.

**Joined text** removes DOT operand wrappers, `+`, quoted line continuations and
quote escapes. It keeps markup tags, entity spellings, unknown DOT escapes and
number spellings: DOT `"a&amp;b"` stays `a&amp;b`. There is no text extraction,
HTML escaping, rendering or `\N` substitution. UTF-16 and UTF-32 are written as
UTF-8; UTF-8 and ASCII bytes are kept.

**Costs.** `kind()`, `parts()`, `{f}` and `writeLogical` are not metered; they
read the value once. `toString` uses the graph's limits and can return
`WorkLimit`, `MemoryLimit`, `IndexLimit` or `OutOfMemory`. The four `With`
forms charge the source bytes they read or skip (including repeated
look-ahead) and the bytes they write, before doing the work, and check
cancellation inside long operands: a hook can be called as often as once per
source code unit, so keep it cheap. Writer calls and allocation can't be
interrupted. A `partsWith` budget covers the iterator's whole life; its errors
are final and repeat, and it needs no `deinit()`. `toString` makes two passes
(count, then write) and one exact allocation; both passes share the budget, and
on failure nothing is returned. Writer-based calls may have written a prefix
when they fail.

## Typed value reads

Use `read(T)` when your application knows the type. Given a node with
`priority="0" + "42"`, this prints `42` and leaves both operands intact.

```zig
if (node.attribute("priority")) |attr| {
    const priority = try attr.value().read(u8);
    std.debug.print("{d}\n", .{priority});
}
```

The same call works on effective values from scopes, nodes, streamed edges
and materialized edges with attributes. On a partial graph, reading an
`.unknown` answer's retained candidate leaves the answer uncertain.
Conversion never changes graph validity or diagnostics.

### Accepted text

| Destination `T` | Accepted logical text |
| --- | --- |
| Signed or unsigned integer, 1–128 bits | One or more ASCII decimal digits, including leading zeros. Only signed types accept a leading `-`, including `-0`. |
| `f32` or `f64` | ASCII decimal with an optional leading `-`, optional decimal point and at least one digit. An optional `e` or `E` exponent takes an optional `+` or `-` and one or more digits. |
| `bool` | Exactly `true` or `false` |
| Nonempty exhaustive enum | Exact UTF-8 tag names. For `enum { box, @"in progress" }`, `"in progress"` matches `.@"in progress"`. Case and Unicode spelling matter. |

A struct can supply a [custom reader](#custom-value-readers). Other types
and empty or malformed enum names are compile errors. Each built-in reader
uses the whole logical DOT string, including quote escapes and continuations.
It never trims spaces, guesses units, folds case or applies renderer rules.
For example, `"42px"` fails as an integer. A written markup operand requires
an explicit interpretation, even if its contents look numeric.

For `weight="1.25" + "e-2"`, `try attr.value().read(f64)` gives `0.0125`.
Quote scientific notation in DOT. The conversion also accepts ordinary DOT
numerals such as `-.5` and `5.`. A leading `+`, underscores, hexadecimal
literals, `NaN` and `Infinity` are invalid.

Float reads round directly to the requested precision, choosing the nearest
value and breaking ties toward the even significand. Signed zero and
subnormal results are preserved. For example, `"1e-46"` gives a nonzero
`f64` but reports `ValueUnderflow` as `f32`. Parsing and lowering keep the
expression as written; only the read converts it.

An [endpoint port](#endpoint-ports) is a derived string. Both `a:42` and
`a:<42>` give a `tailport` readable as `u8`. An explicit `tailport=<42>`
keeps its markup form and fails that read. All three can still [resolve
the same port](#resolve-label-ports).

### Read errors

A missing key gives no value to read. A present value can return one of these
`dot.ir.ReadError` reasons. The location is what a
[session](#bounded-reads-and-sessions) reports with the error.

| Reason | Location reported by a session |
| --- | --- |
| `ImplicitEmpty` | No written spelling, so no location |
| `EmptyValue` | The entire empty expression, such as `"" + ""` |
| `InvalidValue` | The first impossible character, or the whole expression for an incomplete spelling such as `"tru"` |
| `ValueOverflow` | The first overflowing integer digit, or the whole expression when a float rounds to infinity |
| `ValueUnderflow` | The whole expression when a nonzero decimal rounds to floating-point zero |
| `InvalidIdentifier` | Malformed encoded input, including raw bytes preserved by ASCII or UTF-8 lowering |
| `UnsupportedValueForm` | The opening `<` of the first markup operand |

Exhaustive switches on the shared `ReadError` set must include
`ValueUnderflow` even when the caller only reads integers.

The reader checks the remaining syntax after overflow. As `u8`, `"256"`
overflows at `6` and `"256x"` fails at `x`. A host reader failure takes
priority over either, so `"256x" + <2>` fails at `<`.

### Bounded reads and sessions

`read(T)` is not metered. For a bounded call, use
`try value.readWith(u8, .{ .limits = .{ .max_work = 256 } })`. It accepts
`dot.ir.Options`, checks a supplied cancellation hook before each step and uses
the graph's limits unless you replace them. Only `max_work` applies: no read
allocates.

To pause, or to get the location of a failure, use a read session. `run()`
works even with metering off. Sessions are explained in
[small steps and cancelling](IR_CONTROL.md#small-steps-and-cancelling).

```zig
var op = try IR.readSession(value, u8, .{});
defer op.deinit();
switch (op.run().outcome.?) {
    .success => |n| std.debug.print("priority {d}\n", .{n}),
    .failure => |err| {
        if (op.problem()) |problem| {
            if (problem.location) |loc|
                std.debug.print("priority at byte {d}\n", .{loc.span.start});
        }
        return err;
    },
}
```

- `IR.readSession(value, T, options)` and its type `IR.ReadSession(T)` take a
  value after lookup. The same session type handles confirmed values and
  partial-graph candidates, since you have already handled `Knowledge`.
- Keep the graph, storage and immutable source alive until `deinit()`. The
  returned scalar and copied `ReadProblem` need no storage from the graph.
- `problem()` returns a reason and optional `dot.logical.SourceLocation` only
  after a conversion failure. Spans and operand starts use original file bytes,
  including UTF-16/32. A synthesized port colon gets an enclosing span.
  Cancellation or exhausted work gives `Cancelled` or `WorkLimit` without a
  conversion problem or a partial answer.
- `peakBytes()` is zero.

**What a credit buys.** Each credit covers one bounded reader step, including
pending steps and the final end or failure. For a fully traversed written
string, count the source code units including quotes, comments and glue, add
one per separately emitted escape tail, then one for the end. `"4" + "2"` takes
10 credits: with metering on, `op.advance(9)` pauses before the end and
`op.advance(1)` finishes. An implicit empty takes one credit. Derived ports
count name-reader steps through each component's end, plus one step for a
joining colon. An enum step compares at most four UTF-8 bytes against the
compile-time tag set; each byte costs up to seven direct comparisons or two
binary searches within the remaining candidates. Batches stay within the grant,
the total work limit and the cancellation interval.

Most float reads finish at the end step. When a decimal lies close enough to a
rounding boundary to require an exact comparison, each extra credit processes
up to four groups of nine digits. A session can pause or be cancelled during
rounding. Keep advancing until the session has an outcome, even if it has
already consumed all input. The rounding state lives inside the session and
stays the same size for long values.

## Custom value readers

The [percentage example](../examples/custom_reader.zig) reads `progress="5" + "0%"`
as a `Percent` with `amount = 50`. It also reads inherited defaults. The
reader sees the three characters `5`, `0`, `%` with their original source
locations. It never needs a joined string.

If you own the destination struct, declare `pub const Reader = PercentReader;`
on it. For a third-party type or an alternate grammar, choose the reader at
the call site. Both forms select the same code and session type at compile time.

| Operation | Reader declared on the struct | Reader chosen by the caller |
| --- | --- | --- |
| Direct | `try value.read(Percent)` | `try value.readAs(PercentReader)` |
| Bounded | `try value.readWith(Percent, opts)` | `try value.readAsWith(PercentReader, opts)` |
| Start a session | `try IR.readSession(value, Percent, opts)` | `try IR.readAsSession(value, PercentReader, opts)` |
| Session type | `IR.ReadSession(Percent)` | `IR.ReadAsSession(PercentReader)` |

`read(T)` uses the built-in grammar for supported scalar types, even if an
enum declares a `Reader`. For a struct, its reader must produce exactly `T`.
`readAs(R)` always selects `R`, even for a scalar result. Neither call tries
another grammar on failure. On a partial graph a successful conversion of
a provisional candidate leaves its lookup status `.unknown`.

### Reader contract

Use a struct with defaults for every field. The host creates a fresh `R{}` per
read. Declare these members public.

| Member | Contract |
| --- | --- |
| `const Value` | Self-contained result returned by value |
| `const Error` | Finite error set, possibly `error{}` |
| `fn feed(*R, dot.logical.Scalar) Error!void` | Accept one decoded scalar or reject it. Use `item.codepoint` and `item.location`. |
| `fn finish(*R) Error!?Value` | Return the result, an error or `null` to request another step. |
| `const max_finish_steps` | Optional positive integer: the most `finish` calls, including the first. Defaults to 1. |

Keep each callback's work bounded independently of input length. Avoid
allocation, re-entry, I/O and external side effects. Calls run synchronously
and cannot be interrupted. Keep all state inline and return a copyable result
that outlives the graph and reader and needs no cleanup. The host checks
signatures and the finish bound. Reader authors are responsible for callback
cost and result lifetimes. Only calls selecting this reader carry its state.

### Work, cancellation and failures

**Work and cancellation.** Input [credits](#bounded-reads-and-sessions) are the
same as for built-in readers. A scalar step includes its `feed` call. A pending
decoder step runs no callback. The end of input pays for the first `finish`,
and every further call costs one credit. Returning `null` on the last
permitted call fails immediately with `InvalidReader`, even in a direct
read. Bounded calls and sessions keep checking work and cancellation during
these extra steps and while scanning the rest of a rejected value.

**Failures.** Empty values and written markup follow the
[built-in rules](#read-errors). The first `feed` error stops callbacks. The
host still scans the rest of the expression because a malformed encoding or
markup operand takes priority. For example, a bad digit followed by `+ <x>`
gives `UnsupportedValueForm`. On a session, `problem()` points at the rejected
scalar for a `feed` error or the whole expression for a `finish` error. A host
error has its own location. `InvalidReader`, `WorkLimit` and `Cancelled` have
no conversion problem. There is no partial result.

Direct custom reads can return `dot.ir.ReadError || R.Error || error{InvalidReader}`.
Bounded calls and session outcomes add `WorkLimit` and `Cancelled`.
`Session.Problem.reason` contains only `dot.ir.ReadError || R.Error`.
The following names are reserved in `R.Error` to keep host failures distinct.

* `Cancelled`, `WorkLimit`, `InvalidReader`, `InvalidCancellationInterval`, `MeteringDisabled`
* `ImplicitEmpty`, `EmptyValue`, `InvalidIdentifier`, `UnsupportedValueForm`

## Graphviz attributes

`dot.ir.graphviz` reads a few Graphviz attributes with Graphviz's value rules,
before any layout: it checks that the attribute applies to the object you ask
about, converts the effective value and checks its range. It never supplies a
renderer default, clamps a value, changes validity or emits diagnostics, and it
doesn't classify clusters. Only a missing attribute returns `null`.

### Numeric Graphviz attributes

For a complete node view, `width` is an optional number of inches.

```zig
const gv = dot.ir.graphviz;
const width: ?f64 = try gv.read(node, .width);
if (width) |n| std.debug.print("{d} inches\n", .{n});
```

The [runnable example](../examples/graphviz_numeric.zig) shows inherited
and split widths, a number below the minimum and a value with a suffix.
The lookup uses the [effective attribute](IR.md#read-effective-attributes).
For `a[width=-2]` followed by `a[width=3]`, the result is 3. The
[DOT catalog check](POLICIES.md#optional-graphviz-attribute-catalog) is
independent.

| Compile-time key | Supported views | Unit | Inclusive minimum |
| --- | --- | --- | ---: |
| [`.width`](https://graphviz.org/docs/attrs/width/) | Node | Inches | 0.01 |
| [`.height`](https://graphviz.org/docs/attrs/height/) | Node | Inches | 0.02 |
| [`.fontsize`](https://graphviz.org/docs/attrs/fontsize/) | Root scope, node, edge | Points | 1 |
| [`.penwidth`](https://graphviz.org/docs/attrs/penwidth/) | Node, edge | Points | 0 |
| [`.arrowsize`](https://graphviz.org/docs/attrs/arrowsize/) | Edge | Scale factor | 0 |

These five keys return `f64` values. The entire logical string must satisfy
the [`f64` grammar](#accepted-text). A spelling such as `"30pt"` gives
`InvalidValue`. The comparison uses the rounded finite number. A width of zero
gives `BelowMinimum`, while a pen width of `"-0"` keeps its sign. A plain
`value.read(f64)` accepts zero for either key.

### Graphviz enum attributes

For `digraph { rankdir=LR a -> b [dir=both] }`, the graph requests a
left-to-right layout and the edge requests arrowheads at both ends.
The graph still has one directed edge from `a` to `b`.

```zig
const gv = dot.ir.graphviz;
const root = try graph.scopeView(.root);
const rank: ?gv.RankDirection = try gv.read(root, .rankdir);
const arrows: ?gv.ArrowDirection = try gv.read(edge, .dir);
if (rank == .LR and arrows == .both) std.debug.print("LR, both ends\n", .{});
```

| Compile-time key | Supported views | `gv.Value(key)` | Accepted tags |
| --- | --- | --- | --- |
| `.rankdir` | Root scope | `gv.RankDirection` | `.TB`, `.BT`, `.LR`, `.RL` |
| `.dir` | Edge | `gv.ArrowDirection` | `.forward`, `.back`, `.both`, `.none` |
| `.outputorder` | Root scope | `gv.OutputOrder` | `.breadthfirst`, `.nodesfirst`, `.edgesfirst` |
| `.clusterrank` | Root scope | `gv.ClusterMode` | `.local`, `.global`, `.none` |

The [enum example](../examples/graphviz_enums.zig) reads an inherited
`dir=both` and an explicit `dir=none`. The latter returns `.none`.

Matching uses the entire decoded string, including case and whitespace.
`LR`, `"LR"` and `"L" + "R"` all give `.LR`. `lr`, `"LR "` and `L` give
`error.InvalidValue`. Use `attribute.value().raw()` for the original spelling.
Reading `.clusterrank` leaves cluster classification to the caller.

### Graphviz read behavior

Both numeric and enum reads take a compile-time `gv.Attribute` key. It selects
the return type `gv.Value(key)`. Each call checks only the requested effective
attribute. Names are case-sensitive. A split `"wi" + "dth"` matches `width`.

- Pass a view with attributes, including a streamed, materialized or
  adjacency view. Keys outside the two tables, incompatible targets and
  topology-only profiles give compile errors.
- Root and nested scopes share one view type. Use
  `try gv.read(try graph.scopeView(.root), .fontsize)` for the graph. A nested
  scope gives `error.UnsupportedScope`, even when the key is absent.

**Complete graphs.** The return type is `gv.Error!?gv.Value(key)`.
`gv.QueryError` includes `dot.ir.Error` and `UnsupportedScope`.
`gv.Reason` includes the [typed read errors](#read-errors) and
`BelowMinimum`. `gv.Error` combines both sets.

An implicit empty gives `ImplicitEmpty`, written `""` gives `EmptyValue` and
a markup operand gives `UnsupportedValueForm`. Only numeric reads can
return `BelowMinimum`.

**Partial graphs.** The same call returns
`gv.QueryError!dot.ir.Knowledge(?gv.Reading(key))`. A present reading
is a `.value` or a `.problem`. The original lookup determines certainty,
even when the value fails conversion.

| Lookup | Missing | Valid | Invalid |
| --- | --- | --- | --- |
| `.known` | `null` | `.value` | `.problem` |
| `.unknown` | `.retained = null` | Retained `.value` | Retained `.problem` |

For `digraph { a[width=0] broken -> ; b[width=2] }`, node `a` retains
`BelowMinimum` at `0` and the separate `.uncertainty` for the gap.
Node `b` has a known width of 2. For `digraph { rankdir=lr broken -> ; }`,
the root retains `InvalidValue` at `l` alongside the gap's uncertainty.
Cancellation, exhausted work and lookup errors always return errors,
even if there is a candidate.

**Limits and sessions.** `gv.read` uses the graph's limits. Supply
`dot.ir.Options` to `gv.readWith` to replace limits or check a hook before
each step. To pause, start a session from a profile with metering on.

```zig
const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
var job = try IR.graphvizReadSession(node, .width, .{ .limits = .{ .max_work = 4096 } });
defer job.deinit();
const first = job.advance(64);
// Keep the job to resume later, or finish it now.
const done = if (first.outcome == null) job.run() else first;
switch (done.outcome.?) {
    .success => |width| if (width) |n| std.debug.print("{d} inches\n", .{n}),
    .failure => |err| return err,
}
```

- The session types are `IR.GraphvizReadSession(key)` and
  `IR.PartialGraphvizReadSession(key)`.
- On a complete session, `job.problem()` returns a `gv.Problem` only for a
  conversion or minimum failure. Its `reason` and optional `location` refer
  to the winning spelling in original source bytes. `BelowMinimum` covers
  the whole expression, including an inherited default. An enum mismatch
  points to the first character that rules out every tag, or to the whole
  expression for an unfinished prefix such as `L`. An implicit empty has
  no location. Partial sessions carry the problem in the reading.
- Work is the sum of one attribute lookup and, only if a value is present, one
  `gv.Value(key)` read. The last step includes the numeric minimum check when
  applicable. Lookup and conversion share the work limit and cancellation
  interval.
- Compact strict edges can scan history on each call.
  [Folding edge attributes](#read-edge-attributes-in-bulk) avoids repeating
  that scan. No read allocates or expands edges.
- Keep the source, graph, materialized owner and hook context alive and stable
  through the call or `deinit()`. Returned numbers, tags and source
  coordinates are copied.

See [numeric costs](PERFORMANCE.md#numeric-graphviz-attributes) and
[enum costs](PERFORMANCE.md#graphviz-enum-attributes).

## Endpoint ports

Endpoint ports (`a:p:n`) count as effective `tailport` and `headport` edge
attributes. The written syntax is kept, and no fake assignments are added to
`ir.attributes`.

| Input | Effective result |
| --- | --- |
| `a:p:n -> b:q` | `tailport = "p:n"`, `headport = "q"` |
| `a:p -> b [tailport=q]` | The explicit `tailport=q` wins over the port |
| `strict digraph { a:p -> b:q; a -> b:r }` | Tail stays `p`; head becomes `r` |
| `strict graph { a:p -- b:q; b:r -- a:s }` | In the first edge's `a`–`b` orientation: tail `s`, head `r` |
| `strict graph { a:p -- b:q; b:r -- a:s [tailport=x] }` | Tail `x`, head `r`; explicit attribute names are not swapped |
| `a:p -> {}` | No edge, so no port attribute is introduced |

- Order: creation defaults, then ports, then the contribution's explicit
  attributes. Strict updates keep values they don't mention.
- Only ports are mapped to the first edge's orientation. On a self-loop, the left
  and right ports stay tail and head.
- In a chain, a middle endpoint's port applies to both links next to it.
- The effective value preserves the logical DOT name and its case. A lone
  `:n` stays the string `n`. The [label provider](#resolve-label-ports)
  decides how to compare names when you ask for a declaration.
- A port-derived attribute has `.resolved.kind == .derived` and
  `.resolved.value == .port`. Its value view has `kind() == .string` and one
  string operand. `raw()`/`span()` cover from the first port name through the
  second, including quotes, `+`, comments and the colon between, but not the
  node or the leading colon. `{f}`, `writeLogical` and `toString` join the parts
  with `:`. Its operand has null `form()`, `innerSpan()` and `fragment()`, even
  for `a:<p>`.

`edge.tailPort()` and `edge.headPort()` return small views of the **same
winners** as `attribute("tailport")` and `attribute("headport")`. Tail belongs to
`edge.from()` and head to `edge.to()`. They need `try` on streamed edges and
can't fail on materialized ones; `tailPortWith(options)` and
`headPortWith(options)` add limits. `null` means the key is absent; an empty
value is a view. The view's `.resolved` keeps the kind and origin, and `.value()`
gives the value view.

There are two readings of a port:

| Call | Gives |
| --- | --- |
| `port.syntax()` | The winning endpoint's written port, or `null` for an attribute, default or implicit empty |
| `syntax.first()` / `syntax.second()` | The first name and the optional second name, each kept whole |
| `syntax.spans`, `syntax.raw()`, `syntax.span()` | Source byte ranges, and the whole written port with everything between |
| `syntax.compass()` | `.absent`, `.recognized` (a `dot.ir.Compass`) or `.unrecognized` (the text) for the second name |
| `port.graphvizParts()` | The effective value split at its **first** colon, the way Graphviz reads it |
| `parts.name()` / `parts.compassText()` | The text before the colon, and the optional text after it; an empty suffix is not an absent one |
| `parts.compass()` | Compass status of the text after the colon |
| `syntax.first().asCompass()` / `parts.asCompass()` | A compass candidate, **not** layout resolution; `parts.asCompass()` only when there is no colon |

For `a:"x:y":n`, the syntax keeps `x:y` and `n`; the Graphviz reading gives
`x` and the unrecognized suffix `y:n`. For `tailport="x:y:n"` only the Graphviz
reading exists, because there is no written endpoint port.

```zig
if (try edge.tailPort()) |port| {
    if (port.syntax()) |syntax|
        std.debug.print("written first name: {f}\n", .{syntax.first()});
    const parts = port.graphvizParts();
    std.debug.print("name: {f}, compass text: {?f}\n", .{ parts.name(), parts.compassText() });
}
```

- Compass names are case-sensitive: `n`, `ne`, `e`, `se`, `s`, `sw`, `w`, `nw`,
  `c` and `_` (`.automatic`). Graphviz prefers a shape-defined port named `n`
  over the compass point; these helpers don't look at shapes. A missing second
  part stays missing.
- `<p>` in a port is the name `p`, not markup.
- Text views have `{f}`, `writeLogical(writer)` and
  `writeLogicalWith(writer, options)`. They re-read the value each time; their
  positions are not source spans. Nothing is allocated or cached.
- Splitting and compass checks read one value, can't fail by default, and have
  `graphvizPartsWith`, `compassWith` and `asCompassWith` for limits. Each `With`
  call has its own budget.
- Every way of reading agrees: compact queries, iteration and materialization.
  A port-only key introduced on one edge gives other edges an implicit empty.
  Compact lookups that find these empties may inspect other ported connections
  under the same limits; they don't allocate or expand products.
- This resolves endpoint values only. It doesn't parse labels, check that a
  named port exists, or compute geometry. Every connection keeps its written
  ports even when an explicit attribute overrides them. To find the label cell
  a port names, see [resolve label ports](#resolve-label-ports).

## Reuse markup results

When DOT checks HTML-like labels with a [markup processor](LABELS.md), it can
keep each checked tree. `IR.From(Dot)` builds the graph with that DOT profile
and keeps the trees, so you can walk a label from the node or edge that uses
it, even after the temporary DOT document has been freed. For example, two
nodes can inherit one label and you can visit the same tree through either node.

```zig
const Dot = dot.Profile(.{
    .processors = .{ .markup = markup.Profile(.{}) },
    .policy = .{ .markup = .process, .retention = .{ .markup = true } },
});
const IR = dot.ir.Lowering(.{});
const Source = IR.From(Dot);

var result = try Source.parse(gpa, source, .{ .diagnostics = bag.sink() });
defer result.deinit();
const graph = result.ir() orelse return error.GraphUnavailable;

var nodes = graph.nodeIterator();
while (nodes.next()) |node| {
    const label = node.attribute("label") orelse continue;
    var parts = label.value().parts();
    while (parts.next()) |part| {
        const entry = switch (try result.lookupMarkup(part)) {
            .retained => |child| child,
            else => continue,
        };
        const tree = entry.result.parse.document orelse continue;
        var roots = tree.roots();
        while (roots.next()) |root| std.debug.print("{s}\n", .{root.raw()});
    }
}
```

See [graph_markup.zig](../examples/graph_markup.zig) for a complete example
using `Dot.GrowableDiagnosticBag` and `root.children()`. It prints UTF-8.
`markup` is the `markup_parser` module.

- Each written operand has its own identity, even when two labels have
  identical text. An inherited label or a materialized edge refers to the
  winning operand. Use `parts()` for concatenations so string and markup
  operands remain separate.
- Binding a markup processor selects `.process` by default. Keeping the results
  requires `.retention.markup = true` and a processor that returns owned
  results. Each retained tree takes memory.
- Lookup binary-searches the existing entries and any pending selections by
  source span. It allocates nothing and never runs a processor or emits a
  diagnostic. Ordinary `IR.parse` and the event route do no association work.

| Lookup result | Meaning |
| --- | --- |
| `.retained` | Pointer to the existing entry in `markupResults()`. Check `entry.result.documentValid()` separately. A custom processor supplies its own result type. |
| `.not_markup` | String, implicit empty value or derived endpoint port |
| `.not_requested` | Passthrough operand that wasn't selected |
| `.pending` | Queued for a delayed batch that hasn't started |
| `.unavailable` | No result could be established, including a queued operand left behind by a stopped batch |

**Keep the owner alive.** The result owns the graph and the child entries.
Keep it unmoved while using views and keep the original source unchanged
until `result.deinit()`. Child tree positions are local to `entry.input.bytes`.
Add `entry.input.origin` once for file byte offsets. Diagnostics already use
file offsets, including on UTF-16 and UTF-32 input.

**Check each stage.** `result.checking` describes DOT. With `.collect`, invalid
markup can coexist with a complete graph. Inspect `result.markup` and each child
separately. A stop can prevent graph construction while `result.markupResults()`
still contains entries. With a string processor active, `result.string` holds its
report. Pass the bound profile's usual `CheckOptions` in `.dot` and independent
IR limits and execution options in `.lowering`. Each stage keeps its own
execution rules. This one-shot route has no shared work budget.

`Source.parsePartial` requires the bound DOT profile to keep partial syntax;
see [use your own DOT profile](IR.md#parse-and-lower-with-your-profile). Child
partial retention is independent. Looking up an `.unknown.retained` candidate
leaves its winner unknown. Entries from skipped statements cannot restore graph
facts.

### Borrow results and check labels later

Keep the DOT result if you want to [choose labels later](EDITORS.md#check-chosen-labels-later-in-the-same-result).
Use the same profile as above with `.markup = .passthrough` and retention on.
For a caller-owned `checked` result and its graph, bind once and ask again
after processing.

```zig
var checked = try Dot.parseAndValidate(gpa, source, bag.sink(), .{});
defer checked.deinit(gpa);
if (!checked.dot.documentValid()) return error.InvalidInput;
const doc = &checked.dot.document.?;
var graph = try IR.lowerComplete(gpa, doc, .{
    .interpretation = Dot.interpretation(doc, .{}),
});
defer graph.deinit();
const labels = try Source.bindMarkup(&graph, &checked);

// Select bare UTF-8 label keys in source order, including graph assignments.
var attrs = doc.attributes;
var assignments = doc.assignments;
while (attrs.len != 0 or assignments.len != 0) {
    const pool = if (assignments.len == 0 or
        (attrs.len != 0 and attrs[0].key.start < assignments[0].key.start))
        &attrs else &assignments;
    const pair = pool.*[0];
    pool.* = pool.*[1..];
    if (std.mem.eql(u8, doc.text(pair.key), "label"))
        try checked.requestMarkup(gpa, pair.value);
}
try Dot.processPendingMarkup(gpa, &checked, bag.sink(), .{});
const root = try graph.scopeView(.root);
if (root.attribute("label")) |title| {
    var parts = title.value().parts();
    while (parts.next()) |part| switch (try labels.lookup(part)) {
        .retained => |entry| std.debug.print("{s}\n", .{entry.input.bytes}),
        else => {},
    };
}
```

This selects overridden labels too. For winners only, collect their written
`value.span()` ranges, sort in source order and remove duplicates before
requesting them. With runtime policies, pass the same outer policy to
`try Dot.interpretation(doc, .{ .policy = policy })` that you used to parse.

- The binding (`Source.MarkupBinding`) borrows the checked result and needs no
  cleanup. The graph is checked once, when you bind: it must be built over the
  same source buffer, with the same encoding. Lookups then accept operands from
  any graph over that buffer and encoding.
- It works with proactive results, partial graphs and fixed-storage graphs.
- Reacquire entry pointers after selection or processing. A stopped batch
  cannot resume.
- Binding and lookup check the original buffer's address, length and actual
  encoding. A foreign buffer, different encoding or invalid operand span gives
  `SourceMismatch`, `EncodingMismatch` or `InvalidOperand`. Disabled retention
  gives `MarkupRetentionDisabled` on binding or owned lookup. A missing document
  at binding or missing graph at owned lookup gives `DocumentUnavailable`.

## Resolve label ports

In `a:output -> b`, which cell declares `output`? Enable ports on the markup
profile and keep the checked labels. The node can inherit its label or declare
it after the edge.

```zig
const Dot = dot.Profile(.{
    .processors = .{ .markup = markup.Profile(.{ .ports = true }) },
    .policy = .{ .retention = .{ .markup = true } },
});
const Source = dot.ir.Lowering(.{}).From(Dot);
```

For an edge from `result.ir()`, use `try result.resolveTailPort(edge, .{})`
for `edge.from()` or `try result.resolveHeadPort(edge, .{})` for `edge.to()`.
Both follow the effective port in the edge's stored orientation. They work on
streamed and materialized edge views with attributes, complete or partial.
See [graph_label_ports.zig](../examples/graph_label_ports.zig) for a full loop.

| `Source.PortBinding` | Meaning |
| --- | --- |
| `.absent` | The effective port is absent or empty. There's no label search. |
| `.resolved` | One declaration. Use `target.declaration().element()` for the table or cell and `.attribute()` on the declaration for its `PORT`. |
| `.ambiguous` | Several declarations. `first` and `second` are the first two matches in source order. |
| `.compass` | No declaration matched and the request was a lone compass spelling. |
| `.missing` | A complete search found no matching port or compass. |
| `.unknown` | The evidence can't settle the answer. Inspect `reason`, optional original `span`, partial-graph `uncertainty` and first provisional match `retained`. |

The built-in provider searches `TABLE` and `TD` in the node's **effective
standalone markup label**. A missing label, a string or a concatenation
contributes no declarations. It compares decoded names with ASCII case
folding, keeping spaces and non-ASCII case. For example, `a:output` matches
`PORT="Output"`. A declared `N` wins over the compass candidate in `a:n`.
Compass fallback is case-sensitive and only applies without a colon.
`a:p:n` looks up `p`. Inspect the suffix separately with `graphvizParts()`.

**When is a port unknown?** The `.unknown` payload has type
`Source.PortBinding.Unknown`. Its `reason` field has type
`Source.PortBinding.Reason`, shared across providers. For example, an editor
can check whether processing a pending label could help.

```zig
fn waitingForLabel(unknown: Source.PortBinding.Unknown) bool {
    return unknown.reason == .pending;
}
```

| Reason | What happened |
| --- | --- |
| `.not_requested`, `.pending`, `.unavailable` | A needed operand was never selected, is waiting for delayed processing, or has no usable result after processing stopped. |
| `.incomplete_label` | A tree or [required check](MARKUP.md#label-port-eligibility) is incomplete. Setting even one prerequisite to `.off` can cause this on a valid label. |
| `.rejected_label` | A check found a disqualifying problem, such as a cell outside a row. |
| `.unsupported_label`, `.unsupported_form` | The provider can't interpret the label (including `record` and `Mrecord` shapes), or the port has an empty prefix before a colon, as in `a:"":n`. |
| `.unreadable_name` | A name couldn't be decoded reliably. |
| `.orientation`, `.port`, `.shape`, `.label` | A gap in the partial graph could change this particular fact. An unrelated syntax error needn't stop a lookup. |

For example, `a:n` can refer to a cell named `n`. If the label search is
incomplete, the provider can't safely fall back to north. A provisional cell
can still be useful for navigation. A known absent or empty port needs no
label checks. To keep lookup working without displaying any diagnostics,
leave the checks enabled and use `try Source.parse(gpa, source, .{})`.
The default sink discards messages while preserving the result counts.

**Port names and label trees have different rules.** The request uses the
logical port name. With a cell declared as `PORT="42"`, all of `a:<42>`,
`tailport=<42>` and `tailport="" + <42>` can resolve to that cell. The
effective attribute keeps its value kind (`.string`, `.markup` and
`.concatenation`, respectively). The standalone markup requirement applies
to the node's label where the provider looks for declarations.

To visit **all** matches, including provisional ones, drain the iterator.

```zig
var matches = try result.portMatches(edge, .tail, .{});
defer matches.deinit();
while (try matches.next()) |target| {
    const span = target.nameSpan();
    std.debug.print("PORT at byte {d}\n", .{span.start});
}
std.debug.print("final answer {t}\n", .{matches.binding().?});
```

Only successful exhaustion publishes `binding()`. The iterator never parses
a label, emits diagnostics, builds an index or expands an endpoint set.
It scans the selected label on each call with no heap scratch. For custom
processors see [the provider contract](CUSTOM_PROCESSORS.md#optional-port-provider).

**Ownership.** `target.nameSpan()` covers the original name without quotes.
`target.envelope()` covers the whole DOT operand. Both use original file byte
offsets. The declaration's tree views use fragment-local offsets. Targets
(`Source.PortTarget`) borrow the retained entries and outlive the iterator.
Keep the owner, source, graph and any materialized edges alive and unmoved
during a query.

For [delayed processing](#borrow-results-and-check-labels-later), use the same
calls on `const labels = try Source.bindMarkup(&graph, &checked);`. Finish the
query before changing `checked`. Start a fresh lookup after processing and
reacquire any targets.

| Problem | Error |
| --- | --- |
| Label retention is off | `error.MarkupRetentionDisabled` |
| An owning result asked about an edge from another graph | `error.InvalidHandle` |
| A borrowed binding asked about a graph over another buffer or encoding | `error.SourceMismatch` or `error.EncodingMismatch` |
| A processor reported an invalid port declaration or name reader | `error.InvalidPortProvider` |

**Bounded work.** Direct calls take the usual IR limits and cancellation hook.
For [small steps](IR_CONTROL.md#small-steps-and-cancelling), use
`try Source.resolvePortSession(&result, edge, .tail, .{})` or
`try Source.portMatchesSession(&result, edge, .head, .{})`. Pass `&labels`
for a borrowed binding. The session shares one budget across attribute
lookups, operand scanning, association, decoding and comparison. Each credit
covers one single-key attribute step, bounded name step, operand lookup probe,
cursor or reader step, target check, scalar comparison or phase transition.
The match session yields `target` and tracks `matches_emitted`. Both finish
with the same binding or a terminal failure. Cancellation and work exhaustion
never turn into `.missing`.

## Read edge attributes in bulk

`materialize(.{})` expands every edge and works out each edge's attributes once,
in one forward pass:

```zig
var graph = try ir.materialize(.{});
defer graph.deinit(); // Before releasing ir or its source.
var edges = graph.edgeIterator();
while (edges.next()) |edge| {
    std.debug.print("{f} -> {f}: color={?f}, label=\"{?f}\"\n", .{
        edge.from().name(), edge.to().name(), edge.attribute("color"), edge.attribute("label"),
    });
}
```

This is [materialized_attributes.zig](../examples/materialized_attributes.zig).

- Building can fail; reading can't. `edge.attribute(key)`, `tailPort()`,
  `headPort()` and `edge.attributes()` are indexed lookups that never scan
  history or expand sets. The attribute iterator allocates nothing and needs no
  `deinit`. `attributeWith(key, options)` and `attributesWith(options)` add
  limits; the latter counts across all `next()` calls and repeats its error.
- Results are the same as compact queries: the same `edges` records, order,
  orientation, values, ranges and origins as `.attributes = false`, and the same
  key order with implicit empties.
- The pass applies every connection's explicit assignments to the pairs it
  covers, strict duplicates included. An existing strict edge keeps its creation
  defaults.
- The result owns its edge array and its per-edge winners. It borrows the
  default snapshots, keys, values and origins from `ir`: keep `ir` and its source
  alive, unchanged and unmoved, and the result unmoved while its views are in
  use. Attribute and value views borrow only `ir`.
- Only materialization builds these maps; parsing, lowering and streaming don't.
  Folding costs time and memory up front. If you only need connectivity, or a
  few reads, `.attributes = false` with compact queries can be cheaper.
- Defaults are shared. Each edge stores only its explicit or port-derived
  winners, and repeated updates to a key reuse its cell. `max_attribute_states`
  bounds those winner cells.
- `.attributes` defaults to what the graph keeps (`true` on the default profile).
  `true` returns `IR.Graph.Materialized`; `false` returns
  `dot.ir.MaterializedTopology` and adds no folding code. Requesting attributes
  the graph doesn't keep is a compile error. With `.adjacency` the result type
  is `IR.Graph.MaterializedFor(.{ .attributes = …, .adjacency = … })`; see
  [walk the edges at a node](IR.md#walk-the-edges-at-a-node).

## Examples

- [graph_values.zig](../examples/graph_values.zig): value spelling, operands and
  joined text
- [custom_reader.zig](../examples/custom_reader.zig): read `"5" + "0%"` as a
  percentage with a custom reader, including an inherited default
- [graphviz_numeric.zig](../examples/graphviz_numeric.zig): Graphviz widths,
  including inherited and split values, a width below the minimum and a value
  with a unit suffix
- [graphviz_enums.zig](../examples/graphviz_enums.zig): `rankdir` on the graph
  and `dir` on each edge
- [graph_markup.zig](../examples/graph_markup.zig): walk a shared, already
  checked label tree from each node that uses it
- [graph_label_ports.zig](../examples/graph_label_ports.zig): follow an edge's
  tail port to the cell that declares it
- [materialized_attributes.zig](../examples/materialized_attributes.zig):
  materialize once, then read edge attributes directly

`graph_markup` and `graph_label_ports` also import `markup_parser`. Run them
all with `zig build examples`.
