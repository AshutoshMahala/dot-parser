# Graph memory, small steps and events

> **Unreleased.** Not in 0.5.0.

The [semantic graph](IR.md) normally allocates what it needs and runs each call
to the end. This page is for programs that need more control:

- **fixed buffers**: build and query graphs in memory you provide, with no
  allocator;
- **small steps**: do a bounded amount of work per call, so an editor or server
  can pause, resume and cancel;
- **events**: build the graph straight from DOT events, without keeping a
  Document, and optionally feed the same events to your own consumer.

Words such as *lowering*, *materializing*, *profile* and *session* are explained
in the [word list](IR.md#words-used-in-these-guides). Limits and errors are
listed in [limits, memory and costs](IR.md#limits-memory-and-costs).

## Find your task

| I want to… | Read |
| --- | --- |
| Lower a Document into buffers I own | [Fixed-storage lowering](#fixed-storage-lowering) |
| Size those buffers | [Three ways to size](#three-ways-to-size) |
| Query or stream a fixed graph without any allocator | [Queries after fixed lowering](#queries-after-fixed-lowering), [Fixed scratch for streaming and queries](#fixed-scratch-for-streaming-and-queries) |
| Expand all edges into buffers I own | [Fixed-storage materialization](#fixed-storage-materialization) |
| Understand a pool shortfall | [What a shortfall names](#what-a-shortfall-names) |
| Pause, resume or cancel an operation | [Small steps and cancelling](#small-steps-and-cancelling) |
| Know how much work one credit buys | [What a credit buys](#what-a-credit-buys) |
| Build the graph from DOT events | [Build from events](#build-from-events) |
| Keep a graph from a file that has syntax errors, from events | [Keep partial graph facts from events](#keep-partial-graph-facts-from-events) |
| Build an editor outline and the graph in one pass | [Build an outline alongside the graph](#build-an-outline-alongside-the-graph) |
| Pause event construction, or use fixed buffers for it | [Pause event construction](#pause-event-construction), [Construct events into caller-owned storage](#construct-events-into-caller-owned-storage) |

## Fixed buffers, no allocator

Lowering, edge streaming, attribute iteration and materialization each have an
`In` form that uses buffers you provide. It gives the same graphs, views and
answers. **Nothing is sized or reserved for you**: you pick capacities, or ask
for bounds explicitly.

| Allocator-backed | Caller-owned buffers |
| --- | --- |
| `IR.lowerComplete(allocator, document, options)` | `IR.lowerCompleteIn(document, memory, options)` |
| `IR.lowerPartial(allocator, document, options)` | `IR.lowerPartialIn(document, memory, options)` |
| `IR.loweringSession(allocator, document, options)` | `IR.loweringSessionIn(document, memory, options)` |
| `IR.partialLoweringSession(allocator, document, options)` | `IR.partialLoweringSessionIn(document, memory, options)` |
| `graph.edgeIterator(options)` | `graph.edgeIteratorIn(scratch, options)` |
| `IR.edgeSession(graph, options)` | `IR.edgeSessionIn(graph, scratch, options)` |
| `view.attributes(options)` | `view.attributesIn(scratch, options)` |
| `IR.attributesSession(view, options)` | `IR.attributesSessionIn(view, scratch, options)` |
| `graph.materialize(options)` | `graph.materializeIn(memory, options)` |
| `graph.materializationSession(options)` | `graph.materializationSessionIn(memory, options)` |
| `EventIR.parse(allocator, source, options)` | [`EventIR.parseIn(source, memory, options)`](#construct-events-into-caller-owned-storage) |

The `In` calls never allocate, grow or fall back to an allocator. The scratch
and materialization forms also work on allocator-built graphs.

### Fixed-storage lowering

```zig
// Our application's envelope, not an automatic reservation or sizing pass.
const Retained = IR.FixedGraphStorage(.{
    .nodes = 8,
    .scopes = 1,
    .occurrences = 1,
    .mentions = 16,
    .connections = 8,
    .declarations = 8,
});
const Scratch = IR.FixedLoweringScratch(Retained, .{
    .nesting = 2,
    .edge_nesting = 1,
    .pending_endpoints = 2,
});
var retained: Retained = .{};
var scratch: Scratch = .{};
const lowered = IR.lowerCompleteIn(doc, .{
    .graph = retained.storage(),
    .scratch = scratch.storage(),
}, .{ .interpretation = Dot.interpretation(doc, .{}) });
if (lowered.outcome == .failure) {
    if (lowered.shortfall) |missing|
        std.debug.print("{t}: capacity {d}, needs at least {d}\n", .{
            missing.resource, missing.limit, missing.required_at_least,
        });
    return lowered.outcome.failure;
}
var nodes = lowered.graph.?.nodeIterator();
while (nodes.next()) |node| std.debug.print("node {f}\n", .{node.name()});
```

This is [fixed_graph.zig](../examples/fixed_graph.zig) (for
`digraph { a->b; b->c }`).

- `FixedGraphStorage` and `FixedLoweringScratch` hold inline byte arrays (left
  undefined) and have a `byte_size`. They don't allocate or clear anything. Put
  large ones in memory you manage, not on a small stack.
- Zero capacity means zero, not "automatic".
- Storage types belong to the profile's representation (attributes, encodings,
  indexes). Use one profile's `FixedLoweringScratch` with the same profile's
  `FixedGraphStorage`; mixing them is a compile error. Policies and limits don't
  change these types.

`dot.ir.GraphCapacities` (all `u32`, default 0):

| Fields | What uses them |
| --- | --- |
| `nodes`, `scopes` | Unique nodes and scopes, including the root scope |
| `occurrences`, `mentions` | Written scope bodies (including the root), and node mentions |
| `connections` | Connections, **not** expanded edges |
| `endpoint_ports` | Ported edge endpoints; a chain's middle endpoint uses one record; node-statement ports use none |
| `declarations`, `attributes` | Declarations, and written attributes and assignments |
| `attribute_keys`, `attribute_states` | Distinct keys, and attribute-map cells including update history |
| `coverage_gaps` | Partial-input gaps; complete lowering needs none |
| `left_offsets`, `right_offsets` | Connection index offsets: `nodes + 1` per indexed side |
| `left_entries`, `right_entries` | Connection index entries: `connections` per indexed side |
| `scope_memberships` | Scope index: one per scope |

`dot.ir.LoweringScratchCapacities` (all `u32`, default 0): `nesting` (open scope
**and edge** frames, including the root), `edge_nesting` (open edge statements)
and `pending_endpoints` (buffered endpoints, never their product). The scratch
also holds hash tables and scope cursors sized from the graph capacities
(`nodes`, `scopes` and `attribute_keys`). That is why `FixedLoweringScratch`
takes the `Retained` type, and why its size grows with those counts.

- Pools for features the profile leaves out must be zero. A nonzero one is a
  compile error in `FixedGraphStorage`, or `error.InvalidStorage` from
  `loweringLayout` and binding.
- Ports use the existing mention and byte limits; there's no separate port
  limit.

#### Three ways to size

1. Pick an envelope for your application and handle shortfalls.
2. Reuse `graph.capacities()` from an earlier run: the counts actually used, with
   no slack, so only a hint for changed input. Fixed direct results report
   `scratch_peak`; fixed sessions have `scratchPeak()`. An allocator-backed run
   has no scratch peak.
3. Ask for conservative bounds and bind your own buffers:

```zig
const options = .{ .interpretation = Dot.interpretation(doc, .{}) };
const bounds = try IR.loweringBounds(doc.capacities(), options); // Or partialLoweringBounds.
const layout = try IR.loweringLayout(bounds.graph, bounds.scratch);
// Buffers of at least layout.graph_bytes / layout.scratch_bytes,
// aligned to layout.alignment.
const retained = try gpa.alignedAlloc(u8, .@"16", layout.graph_bytes);
defer gpa.free(retained);
const scratch = try gpa.alignedAlloc(u8, .@"16", layout.scratch_bytes);
defer gpa.free(scratch);
const lowered = IR.lowerCompleteIn(doc, try layout.bind(retained, scratch), options);
if (lowered.outcome == .failure) return lowered.outcome.failure;
```

- `loweringBounds` and `partialLoweringBounds` do checked arithmetic on Document
  counts (`doc.capacities()` or a compile-time envelope). They don't read the
  source or parse again. They use the limits in `options` (or the profile's) and
  ignore other options without calling hooks; pass the same options to sizing and
  lowering.
- Bounds guarantee no pool shortfall for a valid parser-built Document within
  the envelope, unless another limit or stop comes first. They don't guarantee
  acceptance or override memory and work limits.
- Bounds can reserve far more than needed, especially attribute cells:
  `min((h(A) + 5) × A × (S + 2), max_attribute_states)`, where `A` is attributes
  plus assignments, `S` subgraphs and `h` the AVL height bound. Index bounds may
  reserve a side that a graph of only set endpoints won't use.
- You can use the scratch bounds without reserving the graph-storage bounds.

#### Failures and lifetimes

`FixedLoweringResult` and `FixedPartialLoweringResult` have `graph`, `outcome`,
`shortfall` and `scratch_peak`. A graph exists exactly when
`outcome == .success`.

- A full pool fails with `error.PoolExhausted`; `shortfall` names the first full
  `resource`, its `limit` and `required_at_least` (for what was read so far, not
  the whole input). Other failures have no shortfall. See
  [what a shortfall names](#what-a-shortfall-names).
- Nothing falls back to an allocator, drops records or returns a half-built
  graph. Start a new operation with more storage. Semantic limits are checked
  before each write, including attribute cells.
- On runtime-policy profiles the direct call returns an error union for an
  invalid policy only; other failures are in `outcome`. Fixed-policy profiles
  need no `try`.
- `loweringLayout` and `bind` check arithmetic, sizes, alignment and overlap in
  every build mode: a short buffer is `error.BufferTooSmall`; a misaligned,
  overlapping or altered descriptor is `error.InvalidStorage`. Lowering also
  rejects buffers that overlap the source or Document. Extra buffer bytes are
  unused. Layouts are specific to the build, not a file format.
- `max_bytes` is checked against the **whole bound reservation** (graph storage
  plus scratch, with padding) before any write. `peakBytes()` reports that
  reservation and `retainedBytes()` the graph storage. Oversized pools waste
  memory too; fixed storage removes growth copies, not the cost of large pools.

**Lifetimes.** Keep the source and graph storage alive and unchanged while the
graph and its views are used. The Document and scratch are needed only until the
direct call returns or the session is destroyed; the graph keeps no pointer to
them. Don't lower into the same storage again while an old graph still uses it.
The fixed result owns no memory and has no `deinit`. Calling the graph's
`deinit()` is safe but unnecessary: it frees nothing.

Sessions are `IR.FixedLoweringSession` and `IR.FixedPartialLoweringSession`,
with `shortfall()` and `scratchPeak()` added; see
[lower a Document in small steps](#lower-a-document-in-small-steps). Their setup
checks a fixed number of descriptors without clearing pools or reading input;
clearing hash tables is charged work, so larger envelopes can need more
credits. `@sizeOf(IR.FixedLoweringSession)` is the inline session size.

### Queries after fixed lowering

A fixed graph has no allocator for later operations. Add one with the fixed
lowering option `.query_allocator = allocator`; lowering itself never uses it,
and it must outlive the operations that use it. It defaults to null, with no
fallback.

| Without `query_allocator` | Result |
| --- | --- |
| Names, values, node iteration, attribute lookup, `findNode`, `hasEdge`, `contains`, `scopeMembership` | Work as usual |
| Non-strict streaming with single-node endpoints | Works; needs no scratch |
| Streaming a non-empty set endpoint, or a strict graph's pairs | `error.StorageRequired` when scratch is needed, possibly after earlier edges |
| Strict edge attribute iteration | `error.StorageRequired` when winner scratch is needed; single-key lookup still works |
| `materialize`, `materializationSession` | `error.StorageRequired` as soon as output must be stored, topology-only too |
| `toString(allocator)` and other calls that take an allocator | Use the allocator you pass |

`error.StorageRequired` ends the operation; it is never an empty answer. Use the
`In` forms below to stay allocation-free.

### Fixed scratch for streaming and queries

```zig
const layout = try IR.edgeScratchLayout(graph, try IR.edgeScratchBounds(graph, .{}));
const bytes = try gpa.alignedAlloc(u8, .@"16", layout.byte_size);
defer gpa.free(bytes);
var edges = try graph.edgeIteratorIn(try layout.bind(bytes), .{});
defer edges.deinit();
var attributes: IR.FixedAttributeScratch(.{ .winners = 1 }) = .{};
while (try edges.next()) |edge| {
    std.debug.print("{f} -> {f}\n", .{ edge.from().name(), edge.to().name() });
    var values = try edge.attributesIn(attributes.storage(), .{});
    defer values.deinit();
    while (try values.next()) |value|
        std.debug.print("  {f}={f}\n", .{ value.key(), value });
}
```

This is [fixed_edge_stream.zig](../examples/fixed_edge_stream.zig). It works the
same on allocator-built and fixed graphs.

| Capacity | Used for |
| --- | --- |
| `members` (`EdgeScratchCapacities`) | Distinct members of the current left and right endpoints, not their product; single nodes stay inline. `{a b c d}->x` needs 4; `{a b c d}->{a b c d}` needs 8. |
| `strict_pairs` (`EdgeScratchCapacities`) | One key per unique strict edge emitted, plus derived hash slots. Non-strict streams need none. |
| `winners` (`AttributeScratchCapacities`) | Every edge key in the graph, for strict edge attribute iteration. Node, scope, non-strict and materialized edges need none. |

- Compile-time helpers: `IR.FixedEdgeScratch(Retained, capacities)` (node marks
  sized from `Retained`, a `FixedGraphStorage` type) and
  `IR.FixedAttributeScratch(capacities)`, each with `.storage()` and
  `byte_size`. Runtime: `IR.edgeScratchLayout(graph, capacities)` (marks sized
  from the graph's node count) and `IR.attributeScratchLayout(capacities)`, each
  with `bind(buffer)`. Descriptors are `IR.EdgeScratch` and `IR.AttributeScratch`.
- There's no marks capacity to guess. With `members > 0`, a graph with more
  nodes than the envelope is `error.InvalidStorage`. With `members = 0`, no marks
  are reserved and single-node and empty endpoints work at any size; a non-empty
  set reports a member shortfall.
- `IR.edgeScratchBounds(graph, options)`: `members = 2N` when there are
  connections, and for strict graphs `strict_pairs = min(max_edges, max_pairs, N²)`
  (directed) or `min(max_edges, max_pairs, N(N+1)/2)` (undirected); all zero with
  no connections. It gives `error.IndexLimit` when a size doesn't fit.
- `IR.attributeScratchBounds(graph)` can't fail: `winners` is the number of
  keys in the graph for strict graphs (node and graph keys too, so it can
  over-reserve), else zero.
- Both bounds helpers read only metadata, accept complete and partial graphs and
  may reserve too much.
- `attributesIn` takes compact, partial and adjacency views.
  `attributesSessionIn` also takes materialized edge views. The attribute
  helpers are compile errors on topology-only profiles.
- The fixed iterators add `shortfall()` and `scratchPeak()` to `peakBytes()`.

**Rules.**

- An operation borrows its scratch exclusively until `deinit`, even after it
  fails. Keep the bytes alive and unmoved; the descriptor variable may go away.
  `deinit` never frees your memory. Reuse starts fresh. Two operations at once
  need separate scratch.
- Emitted views borrow the graph and source, not the scratch, and survive scratch
  reuse.
- Binding and starting the operation check length, alignment, the node
  envelope and overlap with the graph's own memory. Pointer lifetimes and
  scratch already lent to another operation are your responsibility.
- `peakBytes()` and `max_bytes` count the **whole bound reservation**.
  `scratchPeak()` reports the most members, pairs or winner slots used; it
  doesn't predict unvisited input.

| Failure | What happens |
| --- | --- |
| Buffer too short | `error.BufferTooSmall` before any work |
| Misaligned, altered or overlapping descriptor, or node envelope too small | `error.InvalidStorage` before any work |
| Reservation above `max_bytes` | `error.MemoryLimit` before any work |
| A needed slot is missing | Final `error.PoolExhausted`; `shortfall()` names `.members`, `.strict_pairs` or `.attribute_winners` |
| Limit, work or cancellation stop | The usual error, no shortfall |

- A full strict-pair pool still skips duplicates. For a new pair, `EdgeLimit`
  comes before the pool shortfall.
- Edges or attributes already returned stay usable, but they are a prefix. Retry
  with more storage from the start; the prefix will be emitted again. Strict
  attribute iteration resolves its winners before the first entry, so a winner
  shortfall emits nothing.
- There is no eviction, hidden growth or enlarge-and-resume.

### Fixed-storage materialization

```zig
// Retained is the input graph's IR.FixedGraphStorage(...) type.
const Output = IR.FixedMaterializedStorage(.{
    .edges = 256,
    .attribute_states = 512,
    .attribute_keys = 32,
}, .{});
const Scratch = IR.FixedMaterializationScratch(Retained, Output, .{ .members = 128 }, .{});
var output: Output = .{};
var scratch: Scratch = .{};
const memory: IR.MaterializationMemory(.{}) = .{ .output = output.storage(), .scratch = scratch.storage() };
const built = graph.materializeIn(memory, .{});
if (built.outcome == .failure) {
    if (built.shortfall) |missing|
        std.debug.print("{t}: capacity {d}, needs at least {d}\n", .{
            missing.resource, missing.limit, missing.required_at_least,
        });
    return built.outcome.failure;
}
var materialized = built.materialized.?;
defer materialized.deinit();
var edges = materialized.edgeIterator();
while (edges.next()) |edge|
    std.debug.print("{f} -> {f}\n", .{ edge.from().name(), edge.to().name() });
```

- Works on complete and partial graphs, fixed or allocator-built. It never calls
  an allocator, including a `query_allocator`.
- `IR.FixedMaterializedStorage(capacities, selection)`: `dot.ir.MaterializedCapacities`
  has `edges`, `attribute_states`, `attribute_keys`, `adjacency_offsets` and
  `adjacency_entries`. The selection takes `.attributes` (default: what the
  profile keeps; `false` needs zero attribute cells and keys) and `.adjacency`
  (`.none` needs zero adjacency counts). The operation reads the selection from
  the output type; repeating `.attributes` or `.adjacency` in its options must
  agree.
- `IR.FixedMaterializationScratch(Retained, Output, .{ .members = … }, .{})`:
  one member buffer serves both endpoints, node marks come from `Retained`, and
  the strict table is sized from the output edge capacity and points into the
  output. `.{ .strict = false }` leaves the table out; strict input (even an
  empty strict graph) then fails with `error.InvalidStorage` in `outcome`
  before anything is written. With `members > 0`, a graph with more nodes than
  `Retained` also gives `error.InvalidStorage`.
- For runtime sizes or allocator-built input, compute a layout:

```zig
// An explicit scan; binding and building never do this for you.
const bounds = try IR.scanMaterializationBounds(graph, .{});
const layout = try IR.materializationLayout(graph, bounds.output, bounds.scratch, .{});
const output_bytes = try gpa.alignedAlloc(u8, .@"16", layout.output_bytes);
defer gpa.free(output_bytes);
const scratch_bytes = try gpa.alignedAlloc(u8, .@"16", layout.scratch_bytes);
defer gpa.free(scratch_bytes);
const built = graph.materializeIn(try layout.bind(output_bytes, scratch_bytes), .{});
if (built.outcome == .failure) return built.outcome.failure;
var materialized = built.materialized.?;
defer materialized.deinit();
```

| Where capacities come from | Cost and meaning |
| --- | --- |
| Your own envelope | Chosen by you; a shortfall is possible |
| `materialized.capacities()` | Counts used by an earlier result (ordinary or fixed); enough to replay the same input and options |
| `built.scratch_peak` / `session.scratchPeak()` | Member capacity used, for replay |
| `IR.materializationBounds(graph, options)` | Constant-time arithmetic on graph counts; no hooks, walks or allocation |
| `IR.scanMaterializationBounds(graph, options)` | A scan of connections and body ranges, without expanding pairs, reading names or folding |

- Both bounds helpers return `{ output, scratch }`, use the graph's limits unless
  `options.limits` replaces them, and never shrink to fit a byte budget.
- Metadata bounds cap products by the pair and edge limits, strict output by the
  number of possible node pairs, and cells by edges × keys (plus port keys) and
  `max_attribute_states`. They can be much larger than the output. Scanned bounds
  use each connection's endpoint sizes and contributions; repeated mentions and
  strict duplicates still make them conservative.
- Adjacency bounds: entries up to twice the edge bound, offsets three or four
  times (nodes + 1); none when the edge bound is zero. The two adjacency
  capacities are combined pools, not per direction.
- The scan charges one work unit per connection and per body-range visit and
  checks cancellation as it goes; reopened subgraphs can repeat visits. It
  finishes or fails, with its own budget separate from building. Sizes that
  don't fit give `error.IndexLimit`.
- `IR.MaterializationMemory(selection)`, `IR.MaterializedStorage(selection)` and
  `IR.MaterializationScratch(selection)` name the descriptor types.
- Binding checks sizes, alignment and overlap without clearing or reading the
  input; building also rejects overlap with the source, the graph and its gap
  storage.
- **Result.** `materializeIn` returns `FixedMaterializationResult(selection)` by
  value: `materialized`, `outcome`, `shortfall`, `scratch_peak`; no error union.
  Semantic limits come before pool checks; a strict duplicate or a replaced
  attribute needs no new slot.
- A failure returns no result, even if every edge was written. Restart with new
  storage, or stream edges if a prefix is enough.
- All reserved output bytes count in `retainedBytes()`. `peak_bytes` and the
  up-front `max_bytes` check count the whole output and scratch reservation.
- The result is the ordinary materialized type. Its `deinit()` only invalidates
  the handle. Keep the output storage alive while the result is used; results
  with attributes or adjacency also borrow the graph and source (and gap storage
  for partial graphs). Scratch can be reused after the call returns or the
  session is destroyed.

### What a shortfall names

A `dot.ir.StorageShortfall` has `resource` (a `dot.ir.Resource`), `limit` (the
capacity you gave) and `required_at_least` (what the work so far needed).
Derived tables are reported against the capacity they are sized from.

| `resource` | Capacity to raise |
| --- | --- |
| `node_pool`, `scope_pool`, `occurrence_pool`, `mention_pool`, `connection_pool`, `endpoint_port_pool`, `declaration_pool`, `attribute_pool`, `attribute_key_pool`, `attribute_state_pool`, `coverage_gap_pool` | The `GraphCapacities` field of the same name (`nodes`, `scopes`, …, `coverage_gaps`) |
| `left_offsets`, `right_offsets`, `left_entries`, `right_entries`, `scope_memberships` | The `GraphCapacities` index field of the same name |
| `nesting_frames`, `edge_frames`, `pending_endpoints` | `nesting`, `edge_nesting` and `pending_endpoints` in the lowering or event scratch |
| `members`, `strict_pairs`, `attribute_winners` | `members`, `strict_pairs` and `winners` in the query or materialization scratch |
| `materialized_edges`, `materialized_attribute_states`, `materialized_attribute_keys`, `adjacency_offsets`, `adjacency_entries` | The `MaterializedCapacities` field without the `materialized_` prefix |
| `stage_statements`, `stage_scopes`, `stage_attributes`, `stage_links`, `stage_ports`, `replay_frames`, `validation_keys` | The [event scratch](#choose-an-envelope-or-measure-explicitly) field of the same name |

## Small steps and cancelling

Ordinary calls run to completion. Sessions let you do a bounded amount of work
per call, so an editor or server can pause, resume and cancel. There are no
threads, clocks or callbacks inside: you call `advance` from your own scheduler.

### Turn on metering or cancellation

Sessions on a profile (`IR.loweringSession`, `IR.edgeSession`, the query,
attribute, read and label-port sessions) use **that profile's** execution
policy. The settings are the same as the [parser's](EXECUTION.md):

| Setting | Default | Meaning |
| --- | --- | --- |
| `.policy.execution.metering` | off | Sessions allow `advance(budget)`. Direct lowering also runs the step-by-step engine to completion. |
| `.policy.execution.cancellation` | off | Honor the `.cancellation` hook in the call's options |
| `.policy.execution.cancellation_interval` | `1` | Most work credits between hook calls; positive. Every resume also checks, even with budget 0. |
| `.runtime_policy` | `false` | Allow a `.policy` option per call, applied before any work |

The three `execution` fields are optional. A field you leave out of a per-call
`.policy` keeps the profile's value.

```zig
const Request = struct {
    stop: bool = false,
    fn poll(context: ?*anyopaque) bool {
        const self: *@This() = @ptrCast(@alignCast(context.?));
        return self.stop;
    }
};
const IR = dot.ir.Lowering(.{
    .policy = .{ .execution = .{ .cancellation = true } },
    .runtime_policy = true,
});
var request: Request = .{};
const options = .{
    .interpretation = Dot.interpretation(doc, .{}),
    .cancellation = dot.ir.Cancellation{ .context = &request, .is_requested = Request.poll },
    .policy = .{ .execution = .{ .metering = true, .cancellation_interval = 64 } },
};
var graph = try IR.lowerComplete(gpa, doc, options);
defer graph.deinit();
// To pause and resume instead: IR.loweringSession(gpa, doc, options).
```

- Nothing is inherited from the parser that made the Document, or from an
  earlier operation. Document parsing and lowering have separate budgets;
  [event sessions](#pause-event-construction) share one grant.
- A hook never enables cancellation. A fixed profile without cancellation
  rejects a hook at compile time; a runtime policy with cancellation off ignores
  it. A `void` hook means none. Typed and anonymous hooks are accepted.
- With cancellation on, the interval applies even without metering.
- Fixed policies are checked at compile time. With `runtime_policy`,
  `IR.validatePolicy(policy)` checks an override ahead of time, and each call
  checks once before hooks, allocation or writes
  (`error.InvalidCancellationInterval`). A policy can't change mid-operation.
- `advance` with metering off is a compile error on a fixed policy. On a
  runtime-policy profile, `advance` returns an error union: write
  `(try session.advance(64)).outcome`. It gives `error.MeteringDisabled`, with
  no work done, when metering is off.
- With metering or cancellation on, direct `lowerComplete`, `lowerPartial`,
  `lowerCompleteIn` and `lowerPartialIn` run the step-by-step engine to the end
  and return only a finished graph. With both off they use the faster direct
  path and build no session.
- Graph methods (`edgeIterator`, `hasEdgeWith`, `materialize`,
  `materializationSession`, `attributeWith` and the others) take `.limits` and
  `.cancellation` as plain options and always honor a hook; no policy is
  involved. Graphs don't store a policy.
- A hook may call the session's own `cancel()` and return `false`; the session
  still stops. A hook may not call `advance`, `run` or `deinit`, and
  cancellation from an allocator callback isn't supported. See
  [EXECUTION.md](EXECUTION.md#cancelling).

### What every session has in common

| Call | What it does |
| --- | --- |
| `advance(budget: u32)` | Does at most `budget` work credits and returns a progress record. Running out of budget is a pause, not a result. Needs metering on profile sessions. |
| `run()` | Drives to the end (streams: to the next item), within the total limits. Works without metering. |
| `cancel()` | Stops an active session for good; a finished outcome is not replaced |
| `takeResult()` | Lowering and materialization only. Moves the result out once: `error.NotReady` while active, `error.AlreadyTaken` after, or the actual failure |
| `peakBytes()` | Peak requested bytes, including scratch and overlapping old and new buffers during growth. Fixed sessions report their whole bound reservation. |
| `deinit()` | Frees scratch, growth buffers and any result not taken. Required on every path, also after `takeResult()`. Fixed (`In`) sessions free nothing; `deinit()` only ends the session. |

- A progress record has `work_used` (this call), `total_work` (all calls) and
  `outcome`: null while active, then `.success` or `.failure` with the error.
- `advance(0)` does no work but checks cancellation (when a hook is enabled).
  Any positive budget makes progress, even 1. Outcomes latch: later calls do no
  work and return the same outcome.
- Total limits such as `max_work` never refill when you pause. Running out of a
  call's budget pauses; running out of a total limit, allocation failure and
  cancellation end the session.
- `run().work_used` is the count of its last internal advance; `total_work` is
  the full count.
- Construction checks options and handles and polls cancellation, but doesn't
  scan or allocate.
- Keep the session, its inputs and the source alive and unmoved between calls.
  Don't copy an active session or an owning result.
- A pause is not a partial graph, and nothing is handed out before success.
- Work credits are not wall time. Allocator calls, hook calls and destruction
  are outside the budget, and the allocator may do its own work. This is a
  cooperative work bound, not a deadline.
- **Work credits and cancellation checks.** With the same allocator behavior,
  the results and the total work credits don't depend on how you split the
  budget. Credits include real copying, so an allocator that grows in place can
  use fewer. Cancellation checks are different: every resume checks, so
  smaller budgets mean more checks. Session credits are finer than the direct
  calls' work counts, so the same tight `max_work` need not suit both; results
  agree when both finish.

### Lower a Document in small steps

```zig
const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });

var operation = try IR.loweringSession(gpa, doc, .{ .interpretation = Dot.interpretation(doc, .{}) });
defer operation.deinit();
while (operation.advance(64).outcome == null) {
    // Return to your scheduler here. Keep the operation, Document and source
    // alive and unmoved until a later call to advance finishes lowering.
}
var ir = try operation.takeResult();
defer ir.deinit();
```

This is [resumable_graph.zig](../examples/resumable_graph.zig).

- `IR.loweringSession` and `IR.partialLoweringSession` take the same options and
  prerequisites as `lowerComplete` and `lowerPartial`, and give the same `Graph`
  or `PartialGraph`. They don't parse again, expand edges, run label checks or
  change validation results.
- `IR.LoweringSession` and `IR.PartialLoweringSession` are the types. Progress
  (`dot.ir.LoweringProgress`) adds `nodes_created` and `connections_created`;
  these are counts, not a finished graph.
- After `takeResult()` the graph borrows only the source; free the Document and
  the session.
- The fixed forms are `IR.loweringSessionIn` and `IR.partialLoweringSessionIn`;
  see [fixed-storage lowering](#fixed-storage-lowering).

### Materialize in small steps

```zig
var operation = try ir.materializationSession(.{});
defer operation.deinit();
while (operation.advance(64).outcome == null) {
    // Return to your scheduler here; keep the operation, IR and source alive.
}
var graph = try operation.takeResult();
defer graph.deinit();
```

This is [resumable_edges.zig](../examples/resumable_edges.zig).

- `materializationSession(options)` is a graph method, so it needs no profile
  policy: `advance` always works, never returns an error union, and a
  `.cancellation` hook is always honored. Options are the same as `materialize`:
  compile-time `.attributes` and `.adjacency`, runtime `.limits` (default: the
  graph's) and `.cancellation`.
- `takeResult()` returns the same type as `materialize`. Session types are
  `Graph.MaterializationSession(.{ .attributes = …, .adjacency = … })`, also on
  `PartialGraph`.
- Progress (`dot.ir.MaterializationProgress`) adds `pairs_visited` (including
  strict duplicates) and `edges_created`. These are progress, not finished edges;
  `edges_created` can be final while adjacency is still being built.
- Cancellation is checked at every resume and before every credit. A session at
  its `max_work` limit checks cancellation before reporting `WorkLimit`.
- A rejected product is detected before its edges are allocated. No failure
  returns a partial result. The result owns its buffers and, with attributes
  or adjacency, still borrows the graph and source.

### Stream edges in small steps

```zig
const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });

var stream = try IR.edgeSession(graph, .{});
defer stream.deinit();
while (true) {
    const progress = stream.advance(64);
    if (progress.edge) |edge|
        std.debug.print("{f} -> {f}\n", .{ edge.from().name(), edge.to().name() });
    if (progress.outcome) |outcome| switch (outcome) {
        .success => break,
        .failure => |err| return err,
    };
    // Yield to your scheduler here. No edge does not mean end of stream.
}
```

This is [resumable_edge_stream.zig](../examples/resumable_edge_stream.zig).

- Takes this profile's `Graph` or `PartialGraph`; types are `IR.EdgeSession` and
  `IR.PartialEdgeSession` (fixed: `IR.FixedEdgeSession`,
  `IR.FixedPartialEdgeSession`). Options: `.limits` (default: the graph's),
  `.cancellation` and `.policy` as the profile allows.
- `advance` returns early once one edge is ready. `progress.edge` holds at most
  one edge, delivered once. `run()` runs to the next edge or the end; it doesn't
  drain the stream.
- **No edge doesn't mean the end**: preparing a large endpoint, rehashing or
  skipping strict duplicates can use the whole budget. Only `.success` means the
  stream is finished. A budget of 0 never replays an edge.
- Progress adds `pairs_visited` and `edges_emitted`.
- There is no `takeResult`. Edges borrow the graph and source, not the session,
  and stay usable after `deinit()`.
- Order, deduplication, orientation and first connections match `edgeIterator`.
  Attribute and port queries on a delivered edge are separate operations with
  their own limits, not charged to `advance`.
- Memory as for `edgeIterator`. The pair limit counts duplicates; a stream may
  deliver a prefix of a product larger than `max_pairs` and stops at the pair
  that would go over. A failure doesn't take back delivered edges, but they are
  not a finished stream.

### Edge and membership queries in small steps

```zig
const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });

var query = try IR.hasEdgeSession(graph, from, to, .{});
defer query.deinit();
while (true) {
    const progress = query.advance(64);
    if (progress.outcome) |outcome| switch (outcome) {
        .success => |found| {
            std.debug.print("a -> c: {}\n", .{found});
            break;
        },
        .failure => |err| return err,
    };
    // Yield to your scheduler. No outcome yet does not mean "no edge".
}
```

This is [resumable_query.zig](../examples/resumable_query.zig).
`IR.containsSession(graph, membership, node, options)` works the same way.

| Result | Meaning |
| --- | --- |
| Null `outcome` | Still searching; not false, not absent |
| `.success` on a `Graph` | A `bool`, as from the direct call |
| `.success` on a `PartialGraph` | `Knowledge(bool)`, with the same rules as the direct call |
| `.failure` | The real cause, such as `WorkLimit` or `Cancelled`; no answer |

- Types: `IR.HasEdgeSession`, `IR.ContainsSession`, `IR.PartialHasEdgeSession`,
  `IR.PartialContainsSession`. Outcome types: `dot.ir.QueryOutcome` and
  `dot.ir.PartialQueryOutcome`.
- Only `max_work` applies: these queries don't allocate (`peakBytes()` is 0) or
  visit pairs, so `max_bytes = 0` and `max_pairs = 0` are fine.
- Handles are checked for range at construction; handles from another graph
  can't be detected. Finding a node by name first (`findNode`) is a separate,
  direct call.
- A found edge can finish early; "no" means finishing the search. The state is a
  small inline cursor, even across reopened scopes. Each `advance` is bounded,
  but total cost still grows with the connections and body ranges searched.

### Attribute lookups in small steps

| Object | Ordinary | Bounded, runs to the end | In small steps |
| --- | --- | --- | --- |
| Node or scope | `view.attribute(key)` | `try view.attributeWith(key, options)` | `try IR.attributeSession(view, key, options)` |
| Streamed edge | `try edge.attribute(key)` | `try edge.attributeWith(key, options)` | `try IR.attributeSession(edge, key, options)` |
| Materialized edge with attributes | `edge.attribute(key)` | `try edge.attributeWith(key, options)` | `try IR.attributeSession(edge, key, options)` |

```zig
const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });

var stream = try IR.attributesSession(edge, .{});
defer stream.deinit();
while (true) {
    const progress = stream.advance(64);
    if (progress.attribute) |attribute|
        std.debug.print("{f}={f}\n", .{ attribute.key(), attribute.value() });
    if (progress.outcome) |outcome| switch (outcome) {
        .success => break,
        .failure => |err| return err,
    };
    // Yield to your scheduler here, even if an entry was delivered.
}
```

This is [resumable_attributes.zig](../examples/resumable_attributes.zig).

| Session type | Answer | Progress fields |
| --- | --- | --- |
| `IR.AttributeSession` | `?AttributeView` in `outcome.success` | `work_used`, `total_work`, `outcome` |
| `IR.PartialAttributeSession` | `Knowledge(?AttributeView)` in `outcome.success` | The same |
| `IR.AttributesSession` | `AttributeView` in `progress.attribute` | The same plus `attribute`, `attributes_emitted` |
| `IR.PartialAttributesSession` | `Knowledge(AttributeView)` in `progress.attribute` | The same as `AttributesSession` |
| `IR.ReadSession(T)` | `T` in `outcome.success` for [typed reads](IR_VALUES.md#bounded-reads-and-sessions) on either graph | `work_used`, `total_work`, `outcome` |
| `IR.ReadAsSession(R)` | `R.Value` in `outcome.success` for a [custom reader](IR_VALUES.md#custom-value-readers) | `work_used`, `total_work`, `outcome` |
| `IR.GraphvizReadSession(key)` | Optional number or enum for [Graphviz reads](IR_VALUES.md#graphviz-read-behavior) | `work_used`, `total_work`, `outcome` |
| `IR.PartialGraphvizReadSession(key)` | `Knowledge(?graphviz.Reading(key))` | The same |

`IR.readSession` and `IR.readAsSession` take a value after lookup; see
[bounded reads and sessions](IR_VALUES.md#bounded-reads-and-sessions). Label
port lookups have their own sessions; see
[resolve label ports](IR_VALUES.md#resolve-label-ports). The following rules
apply to lookup and listing.

- The view is passed by value and the session type is picked from it. Node,
  scope, streamed-edge, materialized-edge (with attributes) and adjacency views
  are accepted. For IDs, make a checked view first.
- `attributesSession` gives the same entries in the same order as the direct
  iterator, at most one per `advance`; `run()` stops at the next entry. Only
  `outcome = .success` means the list is finished. Entries delivered before a
  failure stay usable but aren't a full list.
- **The key is borrowed until `deinit()`**, unlike the direct call. If you queue
  a session, keep the key bytes somewhere stable (a string literal, or an owned
  copy stored with the session). Keys are logical UTF-8 whatever the source
  encoding.
- There is no `takeResult`: answers borrow the graph and source and outlive the
  session and any materialized owner. A materialized view's owner must stay
  alive until the session is destroyed.
- Single-key lookups use only inline state (`peakBytes() == 0`). Strict streamed
  edge iteration allocates the 12-byte-per-edge-key winner table when needed,
  bounded by `max_bytes`; everything else allocates nothing. `max_pairs = 0` is
  fine. Fixed forms: `IR.attributesSessionIn` with `IR.FixedAttributesSession`
  and `IR.FixedPartialAttributesSession`.
- Sessions return `tailport` and `headport` as ordinary attributes. The
  structured `tailPort()`/`headPort()` helpers and value formatting stay direct.
- Attribute sessions are compile errors on topology-only profiles.

### What a credit buys

Lowering:

| Work | At most, per credit |
| --- | --- |
| Counting, traversal, indexing | One order slot, chain link, scope, mention or phase step |
| Name hashing and comparison | One byte (UTF-8, ASCII), one character (UTF-16/32, up to two code units), one `+` glue unit, one pending UTF-8 output byte, or one hash probe |
| Attribute maps | One tree visit or ancestor update, with at most two rotations and five cell writes |
| Buffer growth and setup | 64 bytes copied or cleared, or one bounded storage step |
| Query-index building | One connection or occurrence, one offset, or one allocation or phase step |

Materialization and edge streaming:

| Work | At most, per credit |
| --- | --- |
| Endpoint traversal | One body or mention, or one single-node or phase step |
| Pair expansion and deduplication | One candidate pair, one hash probe, or one rehash entry |
| Attribute folding | One attribute, tree visit or ancestor update (at most two rotations) |
| Port-key comparison | One source code unit, including `+` glue and comments |
| Buffer copying and setup | 64 bytes |
| Storage preparation | One step with an allocation, resize or free call |
| Adjacency | One edge (at most two incidences), one offset, or one phase step or allocation |

Queries: one connection, single node, membership body or binary-search probe,
with small fixed transitions and the final coverage check folded in.

Attribute sessions: hashing up to 64 key bytes, decoding one name or glue unit or
pending UTF-8 byte, one table, map, membership or coverage probe, one
contribution or attribute visit, setting up one winner, or one small phase step.

[Value reads](IR_VALUES.md#bounded-reads-and-sessions) count one reader step,
one bounded step of exact float rounding or one
[custom finalization](IR_VALUES.md#custom-value-readers) step per credit.
[Label port sessions](IR_VALUES.md#resolve-label-ports) count one attribute,
name, lookup, reader, comparison or phase step per credit.

Event construction: a grant covers scanning, event dispatch, staging,
validation, semantic replay, copying and final indexes. Copying nesting state
costs one credit per 64 bytes. With one-credit grants or a cancellation
interval of one, sessions step one credit at a time.

Long names, comments in concatenations, rehashing, scope-default overlays,
reopened membership and partial checks all pause at budget 1. Hash matches are
still confirmed by comparing names, and that check is charged under the same
limit.

## Build from events

`IR.FromEvents(Dot)` builds the graph straight from the
[DOT event parser](EVENTS.md) instead of from a Document. You get the same graph
types, views and queries as `dot.ir.parse`; the result keeps no Document.
`dot.ir.parse` and `IR.parse` don't use this route.

```zig
const Dot = dot.Profile(.{});
const IR = dot.ir.Lowering(.{});
const EventIR = IR.FromEvents(Dot);

var result = try EventIR.parse(gpa, source, .{ .diagnostics = bag.sink() });
defer result.deinit();
const graph = result.ir() orelse return error.GraphUnavailable;
var nodes = graph.nodeIterator();
while (nodes.next()) |node| std.debug.print("node {f}\n", .{node.name()});
```

| Option | Meaning |
| --- | --- |
| `.diagnostics` | One DOT diagnostic sink, defaulting to discard |
| `.dot` | The bound DOT event parser's options: runtime policy, cancellation and source encoding when compiled in |
| `.lowering` | This IR profile's limits and execution options (`.limits`, `.cancellation`, `.policy` as the profile allows), independent of DOT |

- The result owns its graph and borrows the unchanged source.
- Construction stages the current top-level statement (with any nested
  subgraphs), applies it in the same order as Document lowering, then reuses
  that staging space for the next statement. Flat files need little temporary
  space; one giant statement needs space proportional to that statement. This
  route doesn't promise lower memory or faster execution for every input. Edges
  stay symbolic.
- Large tables grow in pages and are copied into the final graph storage before
  `parse` returns. That copy counts against the work and memory limits and
  checks cancellation. See the
  [measured costs](PERFORMANCE.md#event-construction-versus-document-construction).
- Both policies are checked before any work. The IR profile must have a reader
  for the source encoding DOT selects; no reader or transcoding is enabled
  implicitly.
- Full and topology-only profiles and optional indexes work with this route.
  Removing IR attributes doesn't turn off DOT attribute validation.
- Only an outer DOT profile can be bound. A profile with a markup or string
  processor is a compile error, because this route doesn't schedule label or
  string checks.

**What you get back.** `result.checking` has the usual parse, validation and
delivery summary, plus `coverage` with the parser's `retained_end` and
`root_closed` facts. These facts don't certify the graph. A syntax error never
gives a complete graph, and a validation rejection or a diagnostic stop also
leaves `ir()` null. On `parse`, construction limits, allocation failures,
unsupported IR semantics and cancellation are returned as errors; cancellation
returns `error.Cancelled` with no result. (`parsePartial` treats unsupported
semantics differently; see below.) Parser resource and storage failures keep
their normal `checking` outcomes.

### Keep partial graph facts from events

```zig
var result = try EventIR.parsePartial(gpa, source, .{ .diagnostics = bag.sink() });
defer result.deinit();
const graph = result.ir() orelse return error.GraphUnavailable;
const answer = try graph.findNode("b"); // known or unknown, just like partial Document lowering
```

- `parsePartial` turns on partial retention itself; no DOT `retention.partial`
  setting is needed. DOT's `on_error` still decides whether parsing continues.
- Under `.collect`, finished later statements survive, and so do finished
  child subgraphs of an abandoned statement. The abandoned statement adds no
  invented node, edge or attributes. Skipped ranges and unfinished input become
  the same gaps and qualified answers as
  [partial Document lowering](IR.md#partial-graphs-for-editors).
- On complete input this still returns a `PartialGraph`, with complete coverage
  and known answers.
- Partial construction keeps extra records for staged statements, scopes and
  gaps. The complete `parse` route doesn't compile that bookkeeping in.
- An unfinished string or comment can stop parsing; only facts certified before
  it are kept. A rejected graph header may leave no graph at all.
- Cancellation, work and memory limits, allocation failure and diagnostic
  delivery stops never publish a graph from unfinished construction.
- A strict graph whose kind is mixed or unresolved gives a result with no graph
  when it is found at the end, and `error.UnsupportedSemantics` when it is found
  while events are still arriving.
- Non-strict kept facts may still have validation errors; strict admission
  follows the Document route.
- Checks also cover the finished prefix of an abandoned edge statement, without
  turning it into graph connections. Validation reports incomplete coverage for
  broken input and checks encoding only up to the last kept byte.

### How the event route differs

- Attribute, operator and reference checks run while parsing; whole-source
  encoding and final graph-kind checks run afterward. Diagnostic order, and the
  first error under `.fail_fast`, can differ from Document checking. When both
  routes finish validation, they agree on the findings and on acceptance. A
  later syntax error may follow validation findings this route has already
  delivered.
- An early validation error under `.fail_fast` sets `checking.outcome` to
  `.processor_stopped`, with `.validation.outcome = .error_stopped`. It isn't
  counted as a syntax error. A diagnostic stop or failure keeps the sink's
  reason.
- IR work and memory limits cover construction, staging, validation scratch and
  indexes. DOT nesting scratch has its own parser limits. Neither is a
  process-memory (RSS) cap. Because allocations and work totals differ from the
  Document route, limits can be reached at different points.
- Parser credits are unchanged. Graph building and validation have their own
  total work accounting and cancellation checks; an event callback's credit
  doesn't pay for graph work. Turning on metering doesn't make `parse` pause;
  use [`Session` or `PartialSession`](#pause-event-construction).

### Build an outline alongside the graph

Bind an existing [DOT event consumer](EVENTS.md#writing-a-consumer) at compile
time, then pass your instance with the required `observer` option.

```zig
const EditorIR = IR.FromEvents(Dot).Observe(Outline);
var outline = Outline{};
var result = try EditorIR.parse(gpa, source, .{
    .observer = &outline,
    .diagnostics = bag.sink(),
});
defer result.deinit();
```

- The consumer uses the same `onEvent` and `onAbort` methods and declarations as
  standalone DOT events: its observation selection, commit extents, begin
  notifications, output recovery and optional scope context apply.
- Each event reaches your consumer before the graph uses it. An editor can keep a
  provisional node name from a rejected statement and receive later commits
  when recovery continues.
- Syntax errors still leave `result.ir()` null on `parse`. Use
  `EditorIR.parsePartial` to keep qualified graph facts alongside the outline.
  The graph's partial retention doesn't depend on the consumer's
  `recover_statements`: with `false`, the consumer gets its usual abort at the
  first syntax error and nothing after it, while graph building can continue
  under DOT `.collect`.
- `result.checking.coverage` is always available, with or without `Observe` and
  whatever the consumer's `coverage` declaration says. (Standalone DOT events
  still need that declaration to report coverage.) Coverage describes what the
  graph kept, even after delivery to the consumer has ended.
- You own the consumer and its allocations. Keep it alive and unmoved through
  `parse`; kept spans and names borrow the original source. Forwarding adds no
  event log. Each forwarded event costs one extra IR work unit and checks
  cancellation before calling the consumer.

How it ends:

- Returning `.stop` ends the whole operation with `error.ObserverStopped`.
- A consumer error is returned unchanged. Its error set is part of this
  binding's error set.
- Either stop discards the graph being built. The consumer keeps what it saw,
  and the diagnostic sink keeps delivered findings.
- A failure while events are still arriving follows the usual abort lifecycle.
  After a successful `end_document`, a later graph checking or building failure
  is reported by `parse`. Check the operation's result before treating the
  whole pipeline as successful.

With matching subscriptions and parsing settings, the consumer sees the same
events and aborts as standalone DOT events, up to any stop. IR limits and
validation can stop construction earlier than standalone parsing would. The
graph builder always needs statement-begin events, even when your consumer
turns them off, so parser credit totals can differ.

### Pause event construction

`EventIR.Session` gives the same result as `parse`, and `EventIR.PartialSession`
the same result as `parsePartial`. Turn on metering in both profiles to use
`advance`. Sessions accept UTF-8 and ASCII source; the one-shot calls also read
UTF-16 and UTF-32.

```zig
const Dot = dot.Profile(.{ .policy = .{ .execution = .{ .metering = true } } });
const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
const EventIR = IR.FromEvents(Dot);
var session = try EventIR.PartialSession.init(gpa, source, .{
    .diagnostics = bag.sink(),
});
defer session.deinit();
while (session.advance(256).outcome == null) {
    // Return to your scheduler here; keep the source alive and unchanged.
}
var result = try session.takeResult();
defer result.deinit();
const graph = result.ir() orelse return error.GraphUnavailable;
```

One grant covers the whole job: scanning, event dispatch, staging, validation,
graph building, copying and final indexes. There is no measuring pass or hidden
Document. `init` checks policies and the source encoding without scanning the
document or allocating.

| Member | Meaning |
| --- | --- |
| `advance(budget: u32)` | Uses at most that many credits in total; metering must be enabled in both profiles |
| `run()` | Runs to the end, also with metering off |
| `Progress.work_used`, `.total_work` | Work in this call and over the operation; `run().work_used` saturates at `maxInt(u32)` |
| `.phase` | Next work: `parse`, `stage`, `validate`, `replay`, `finalize` or `terminal`; phases can alternate |
| `.source_frontier` | How far scanning reached; not how far the graph is finished |
| `.outcome` | `success` (graph available), `rejected` (result available with no graph), or `failure` carrying the binding's error |
| `takeResult()` | Moves the owning result out once: `NotReady` before the end, `AlreadyTaken` after, or the failure |
| `cancel()` | Stops the whole operation, even when hook polling is off; a finished outcome stays |
| `peakBytes()` | Peak live requested bytes, including DOT nesting scratch; excludes the source and the session itself |

- `success` on a partial session means graph building succeeded; check
  `checking` and the graph's coverage to see whether the source was valid and
  complete. A rejection keeps its checking summary and diagnostics; a failure
  never publishes a graph.
- Fixed profiles without metering in both reject `advance` at compile time.
  Runtime policies are resolved once, at `init`; `advance` then returns
  `error.MeteringDisabled` if either profile has metering off.
- Cancellation is set separately in `.dot` and `.lowering`. Pass the same
  request to both to cancel the whole job. Enabled hooks are checked on every
  resume, including a budget of 0, and at their own intervals during their
  phase's work. A hook can call its session's `cancel()` and return false; no
  further work follows. Other calls back into the session aren't supported.
- Keep the session unmoved during a call. The source, hook contexts and an
  optional consumer stay borrowed until the session finishes or is destroyed.
- With `Observe`, each event still reaches the consumer before graph work, and
  costs the parser's usual dispatch credit. Pause previews are queued only
  where an `advance` call actually ends, and delivering one later costs a
  credit. `run()` makes no previews.
- Diagnostic order and work totals can differ from the one-shot calls; graph
  results and source coverage follow the same rules. IR `max_work` covers
  construction and validation; it doesn't absorb the parser's credits. Session
  `max_bytes` also covers the growing nesting scratch.
- One-shot calls and sessions differ in speed and peak memory; the final graph
  storage is the same. See the
  [measured session overhead](PERFORMANCE.md#shared-budget-event-construction).

### Construct events into caller-owned storage

`EventIR.parseIn` and `parsePartialIn` write the same graph types into buffers
you provide. They allocate nothing, copy no source and never fall back to the
heap. Graph storage comes from `IR`; scratch comes from `EventIR`, because it
also holds DOT parser state and any consumer's saved scope context.

```zig
const IR = dot.ir.Lowering(.{});
const EventIR = IR.FromEvents(dot.Profile(.{}));
const Retained = IR.FixedGraphStorage(.{
    .nodes = 8, .scopes = 1, .occurrences = 1,
    .mentions = 16, .connections = 8,
});
const Scratch = EventIR.FixedParseScratch(Retained, .{
    .stage_statements = 1, .stage_scopes = 1, .replay_frames = 1,
});
var retained: Retained = .{};
var scratch: Scratch = .{};
const result = EventIR.parseIn("digraph { a -> b; b -> c }", .{
    .graph = retained.storage(), .scratch = scratch.storage(),
}, .{});
switch (result.outcome) {
    .success => {},
    .rejected => return error.InvalidInput,
    .failure => |err| return err,
}
const graph = result.graph.?;
// graph borrows retained and source. Scratch can now be reused.
```

There is no result `deinit()` or owning `ir()` wrapper. Copy the graph value out
if needed; views borrow that stable value, its retained bytes and the source.
You release your buffers. A `.lowering.query_allocator` may enable later
allocating graph operations; construction never uses it.

`FixedOptions` has the same `.dot`, `.lowering`, `.diagnostics` and required
`.observer` options as allocator-backed event construction, plus the query
allocator. Runtime-policy configurations add `try` to the one-shot calls for
policy errors. Operational failures are reported in the result instead:

| Result member | Meaning |
| --- | --- |
| `outcome` | `success`, `rejected`, or `failure` with the binding's error |
| `graph` | Borrowed `Graph` / `PartialGraph` on success only |
| `checking` | Always present on success or rejection; on failure, present when a final DOT summary was reached |
| `shortfall` | On pool exhaustion: `resource`, `limit`, `required_at_least` |
| `scratch_peak` | High-water counts reached, also on failure, plus the selected `partial_bookkeeping` flag; a sizing hint, not a prediction for changed input |

#### Select partial bookkeeping explicitly

`ParseScratchCapacities.partial_bookkeeping` defaults to `false`. Set it to
`true` when calling `parsePartialIn` or `FixedPartialSession.init`; otherwise
initialization reports `InvalidStorage` before writing. It reserves extra
statement and scope recovery records but doesn't enable partial parsing by
itself. Complete constructors accept either setting and do no partial work.
Consumer recovery stays independent of graph retention.

#### Choose an envelope or measure explicitly

Scratch counts are `u32`, default to zero, and describe records needed at the
same time. Flat statements reuse staging space; a giant statement may need
space proportional to that statement.

| Scratch capacity | What it reserves |
| --- | --- |
| `nesting` | Open DOT nesting frames, including consumer scope contexts |
| `stage_statements`, `stage_scopes` | Open staged statements and scopes, including the root staging scope |
| `stage_attributes`, `stage_links`, `stage_ports` | Staged attributes, edge links and qualified references |
| `replay_frames`, `pending_endpoints` | Graph-building traversal and pending edge endpoints |
| `validation_keys` | Duplicate-attribute checking, when that check is enabled |
| `partial_bookkeeping` | Optional recovery records, sized from the statement and scope capacities |

- Name tables, scope cursors and body-grouping scratch are sized from the graph
  capacities.
- `EventIR.parseLayout(graph_capacities, scratch_capacities)` returns checked
  byte sizes (`graph_bytes`, `scratch_bytes`) and `alignment`.
  `layout.bind(graph_buffer, scratch_buffer)` makes the same descriptors as the
  inline storage types. Binding checks capacity consistency, alignment, lengths
  and overlap (`BufferTooSmall` or `InvalidStorage`). Construction also rejects
  overlap with the source.
- `max_bytes` includes the full graph and scratch reservation, including unused
  space. It excludes your callback allocations and inline operation state.

`try EventIR.parseBounds(counts, options)` is an explicit sizing helper that
reads only counts. Pass the `capacities` from a successful `Dot.measure` or
`Dot.measureIn` (`counted.capacities.?`) and the same fixed options as
construction, including `.observer` on an `Observe` binding. It returns
`{ graph, scratch }` with partial bookkeeping off. It doesn't allocate, read the
source or call hooks.

- Graph bounds are the same as `IR.loweringBounds`; staging bounds
  conservatively cover the whole counted input, so they can reserve much more
  than a flat file needs. Observed graph capacities and `scratch_peak` are good
  sizes for later parses.
- Reuse scratch counts from the same kind of call (one-shot or session); the
  two can need different temporary high-water counts.
- Measuring is a pass of its own, and `measureIn` needs nesting scratch you
  choose.
- For the same valid input, turning on `bounds.scratch.partial_bookkeeping` also
  allows partial construction. A broken or changed file can stage abandoned
  syntax that the counts don't include: choose your own envelope or retry with
  larger pools.

#### Storage failure and fixed sessions

A shortfall is terminal. No graph prefix is published, including on the partial
route. Observations and diagnostics already delivered stay with you. Enlarge
the storage and start again; the report names the first shortage, not every
capacity a later run will need. A shortage of `nesting` is reported as
`nesting_frames`, and a shortage of partial bookkeeping as `stage_statements`
or `stage_scopes` (see [what a shortfall names](#what-a-shortfall-names)). A
semantic limit is checked before the capacity needed for the same write.
Exact-fit pools succeed.

`EventIR.FixedSession.init(source, memory, options)` and
`EventIR.FixedPartialSession.init(...)` work like the allocator-backed event
sessions above.

- `init` doesn't walk the source, clear pools or call callbacks. Each
  table-clear, validation and graph-building step is charged; unused reserved
  memory isn't initialized up front.
- Hooks and metering are set separately for DOT and IR. Sessions accept
  UTF-8 and ASCII; the fixed one-shot calls also accept enabled UTF-16/32
  encodings.
- `takeResult()` returns the fixed report on success or rejection, or the
  failure. `shortfall()` and `scratchPeak()` stay available after failure.
  `peakBytes()` reports the full bound reservation.
- Keep buffers, source and consumer alive while paused; `deinit()` releases no
  caller storage. Neither the memory descriptor nor the scratch needs to outlive
  a finished graph.

See the [measured costs](PERFORMANCE.md#fixed-storage-event-construction) of
exact, bounded and roomy reservations.

## Examples

- [fixed_graph.zig](../examples/fixed_graph.zig): lower into caller-owned storage
- [fixed_edge_stream.zig](../examples/fixed_edge_stream.zig): stream edges and
  attributes with caller-owned scratch
- [resumable_graph.zig](../examples/resumable_graph.zig): lower a Document in
  small steps
- [resumable_edges.zig](../examples/resumable_edges.zig): materialize in small
  steps
- [resumable_edge_stream.zig](../examples/resumable_edge_stream.zig): stream
  edges in small steps
- [resumable_query.zig](../examples/resumable_query.zig): an edge query in small
  steps
- [resumable_attributes.zig](../examples/resumable_attributes.zig): a strict
  edge's attributes in small steps

There is no runnable example for event construction yet; the snippets in
[build from events](#build-from-events) show each call. Run the examples with
`zig build examples`.
