# Semantic graph (IR)

> **Unreleased.** Not in 0.5.0.

`dot.ir` is an optional layer above the parser. It works out what a DOT file
means as a graph. You get:

- **one node per name**: `a`, `"a"` and `"a" + ""` are the same node;
- **subgraphs** and the nodes in them, with a reopened named subgraph merged
  into one;
- **effective attributes**: the value each node, edge or graph ends up with
  after defaults, inheritance and later updates, and where that value came from;
- **edge statements as written**: `{a b} -> {c d}` is kept as one connection.
  Its four edges are produced only when you ask for them.

Ordinary parsing never runs this layer or allocates anything for it. The graph
keeps attribute values as they were written, and you choose how to read them.

This page covers getting a graph and reading it. Two more pages cover the rest:

- [Reading graph attribute values](IR_VALUES.md): numbers, enums, your own
  formats, Graphviz attributes, ports and label trees.
- [Graph memory, small steps and events](IR_CONTROL.md): fixed buffers,
  pausing and cancelling, and building the graph straight from DOT events.

## Find your task

| I want to… | Read |
| --- | --- |
| Parse a file and get a graph | [Start here](#start-here) |
| Look up nodes and names, list subgraph members | [Nodes, names and subgraphs](#nodes-names-and-subgraphs) |
| Ask whether an edge exists, without expanding edges | [Ask about connections](#ask-about-connections-without-expanding-edges) |
| Get every edge, one at a time or as an array | [Expand edges](#expand-edges) |
| Walk the edges at each node | [Walk the edges at a node](#walk-the-edges-at-a-node) |
| Read the attributes of a node, edge or graph | [Read effective attributes](#read-effective-attributes) |
| Read a value as a number, an enum, my own type or a Graphviz attribute | [Reading graph attribute values](IR_VALUES.md) |
| Walk a label tree, or follow an edge port into a table cell | [Reuse markup results](IR_VALUES.md#reuse-markup-results), [Resolve label ports](IR_VALUES.md#resolve-label-ports) |
| Keep only topology, add indexes, read UTF-16/32 | [Choose what the graph keeps](#choose-what-the-graph-keeps) |
| Use my own DOT settings, or a Document I already parsed | [Use your own DOT profile](#use-your-own-dot-profile) |
| Show a graph while the user is still typing | [Partial graphs for editors](#partial-graphs-for-editors) |
| Use fixed buffers and no allocator | [Fixed buffers, no allocator](IR_CONTROL.md#fixed-buffers-no-allocator) |
| Work in small steps, pause, cancel | [Small steps and cancelling](IR_CONTROL.md#small-steps-and-cancelling) |
| Build the graph from DOT events, or keep an outline alongside it | [Build from events](IR_CONTROL.md#build-from-events) |
| Know the limits, the errors and what each call costs | [Limits, memory and costs](#limits-memory-and-costs) |
| Look up a call or option | [Reference](#reference) |

## Words used in these guides

| Word | Meaning |
| --- | --- |
| IR | "Intermediate representation": the graph this layer builds. `Graph` for complete input, `PartialGraph` for input with errors. |
| Lowering | Building the IR from a parsed `Document`. `dot.ir.parse` does it for you; `lowerComplete` and `lowerPartial` do it for a Document you already have. |
| Connection | One written edge link and its two endpoints. `a -> b -> c` has two connections; `a -> {b c}` has one. An endpoint is a node or a set of nodes (a subgraph). |
| Expanding edges | Turning connections into individual edges (node pairs), one at a time or all at once. |
| Materializing | Expanding every edge into an array the result owns. It can also work out each edge's attributes once ("folding") and build per-node edge lists ("adjacency"). |
| Effective attribute | The final value after defaults, inheritance and later assignments. |
| Scope | The root graph or a subgraph. A named subgraph written twice is one scope. |
| Profile | A type made by `dot.ir.Lowering(config)`: compile-time choices about what the graph keeps and how its operations run. |
| Session | An operation you drive in small steps with `advance(budget)`, so you can pause, resume and cancel it. |

## Start here

```zig
fn printGraph(gpa: std.mem.Allocator, source: []const u8, sink: dot.DiagnosticSink) !void {
    var result = try dot.ir.parse(gpa, source, .{ .diagnostics = sink });
    defer result.deinit();
    const ir = result.ir() orelse return error.GraphUnavailable;

    // a and "a" are one node; x is a node with no edges.
    var nodes = ir.nodeIterator();
    while (nodes.next()) |node| std.debug.print("node {f}\n", .{node.name()});

    // Expand one edge at a time, without storing the whole edge list.
    var edges = try ir.edgeIterator(.{});
    defer edges.deinit();
    while (try edges.next()) |edge|
        std.debug.print("edge {f} {s} {f}\n", .{ edge.from().name(), edge.edge.operator.lexeme(), edge.to().name() });
}
```

This is [build_graph.zig](../examples/build_graph.zig). For
`digraph { a -> { b c }; "a" -> d; subgraph s { x } }` it prints:

```text
node a
node b
node c
node d
node x
edge a -> b
edge a -> c
edge a -> d
```

What `dot.ir.parse` does:

- It parses and validates with the default UTF-8 DOT settings, builds the graph
  if the input is accepted, and frees the parsed Document. It doesn't copy the
  source or expand edges.
- The result owns the graph. The graph borrows the source: keep the source
  bytes alive and unchanged until `result.deinit()`.
- `result.ir()` points into the result. Keep the result alive and don't move it
  while you use that pointer.
- Diagnostics go to your sink. Print them on success too: warnings don't stop
  the graph.
- `ir()` is null when DOT checking rejected the input **or stopped** (a limit,
  a stop from the diagnostic sink, a check that didn't finish). `result.checking`
  says which. It keeps the parse outcome and completion, the syntax-error,
  warning and accepted-deviation counts, the validation result, and how
  diagnostics were delivered or why they stopped. A null graph on its own
  doesn't prove the input is invalid.
- A failure while building the graph (a limit, out of memory) is returned as an
  error, and nothing stays allocated. You never get a half-built graph. For
  input with errors, use [`parsePartial`](#partial-graphs-for-editors).

## Nodes, names and subgraphs

### One node per name

Nodes are identified by their **logical name**: the value left after DOT's
quoting is undone (quotes, escaped quotes, `+` joins, and the outer `<...>` of
an HTML-like name). `a`, `"a"` and `"a" + ""` are one node. There is no case
folding, Unicode normalization, number normalization (`1` and `1.0` are
different nodes) or HTML entity expansion. If a UTF-8 profile accepted invalid
bytes, the name keeps those bytes.

`try ir.findNode("a b")` takes the logical name as UTF-8 bytes, not a DOT
spelling, and returns `?NodeId`. It finds `"a b"`. Hash matches are always
confirmed by comparing the names.

### Reading names

| Call | Gives |
| --- | --- |
| `node.name()` | A formatter for `{f}` that prints the logical name |
| `try ir.nodeName(id)` | The same formatter for a node ID; checks the ID |
| `try ir.nodeSpelling(id)` | The first written spelling, in the source's encoding, with quotes and `+` |
| `try ir.writeNodeName(id, writer)` | Writes the logical name to a writer, within the graph's limits |
| `try ir.writeNodeNameWith(id, writer, options)` | The same, with your own [limits and cancellation](#passing-limits-and-cancellation) |

- UTF-16 and UTF-32 names are written as UTF-8. UTF-8 and ASCII names keep
  their bytes.
- Nothing is escaped for an output format, and HTML entities are not expanded.
- Nothing is allocated or cached. Decoding happens while printing.
- `{f}` follows ordinary writer rules: writer errors pass through and there is
  no IR work budget. `writeNodeName` charges the name against the graph's
  `max_work`; `writeNodeNameWith` uses the options you pass. A failed write may
  have written a prefix.

### Order

- **Nodes** are in order of first appearance, including a left endpoint seen
  before a subgraph endpoint. `nodeIterator()` follows this order. It allocates
  nothing and needs no `deinit`.
- **Connections** are in the order DOT runs them: connections inside an
  endpoint subgraph come before the edge statement that contains it. So node
  order and connection order can differ.
- Source ranges are byte offsets in the original source.

### Subgraphs and membership

- Named subgraphs with the same name under the same parent are one scope.
  Anonymous subgraphs are always separate. `ScopeId.root` is the graph itself.
- Each written body `{ ... }` is an **occurrence**. Each occurrence has a
  `Membership` handle: a read-only snapshot of the scope's members at that
  point. Reopening the subgraph later doesn't change an earlier snapshot.
- Edge endpoints are taken after the whole edge statement has run. In
  `subgraph s { a } -> subgraph s { b }`, both ends contain `a` and `b`.
- `try ir.scopeMembership(scope)` gives the final snapshot.
  `try ir.contains(membership, node)` checks one node.

### The stored tables

A `Graph` keeps these arrays. They are read-only, and every ID indexes into
them.

| Field | Holds |
| --- | --- |
| `nodes` | `Node`: name range, first mention, hash |
| `scopes` | `Scope`: parent, optional name range, first occurrence |
| `occurrences` | `Occurrence`: scope, parent occurrence, source range, membership |
| `mentions` | `Mention`: each written node reference, its source range and occurrence |
| `connections` | `Connection`: two `Endpoint`s (membership and `PortId`), written and effective operator, operator range, occurrence, raw attribute range |
| `attributes` | The written attributes, including `key=value` statements |
| `declarations` | Node statements, `node`/`edge`/`graph` defaults and graph assignments, in the order they run |
| `endpoint_ports` | Written edge-endpoint ports, one per ported endpoint; a chain's middle endpoint shares one |
| `strict`, `kind`, `declared_kind`, `name` | The graph header |

- `ir.text(range)` returns the source bytes of a range from this graph, like
  `Document.text`. `ir.attributeSlice(range)` returns the written attributes of
  a raw attribute range.
- `connection.left.portSyntax(ir)` (or `.right`) returns the written port of an
  endpoint, or null.
- IDs (`NodeId`, `ScopeId`, `ConnectionId`, `Membership`) and `Edge` records
  belong to one graph. Don't make them up or mix graphs. Public calls check that
  a handle is in range (`error.InvalidHandle`), but an in-range ID from another
  graph can't be detected.
- `PartialGraph` doesn't expose these arrays; use its views and counts.

## Ask about connections without expanding edges

`{ a b } -> { x y }` is stored as one connection, not four edges. A set endpoint
points at shared mention ranges and a scope snapshot; a single-node endpoint
holds its node ID. These calls answer questions straight from the connections:

```zig
const from = (try ir.findNode("a")) orelse return error.MissingNode;
const to = (try ir.findNode("c")) orelse return error.MissingNode;
std.debug.print("a -> c: {}\n", .{try ir.hasEdge(from, to)});
```

| Call | Answers | Cost |
| --- | --- | --- |
| `hasEdge(from, to)` | Does any connection cover this pair? Undirected connections count both ways. | Scans the connections, or uses the [connection index](#optional-query-indexes) |
| `hasEdgeWith(from, to, options)` | The same, with your own limits and cancellation | The same |
| `contains(membership, node)` | Is the node in that snapshot? | Per-node posting list and a binary search per body range |
| `scopeMembership(scope)` | The scope's final snapshot | Scans occurrences from the end, or uses the [scope index](#optional-query-indexes) |

- None of these allocate or build edges. A 50,000 × 50,000 set product is
  searched without making its 2.5 billion edges.
- `contains` and `scopeMembership` take no options; they use the limits the
  graph was built with. (A partial graph also has `containsWith`.)
- Asking `scopeMembership` for every scope can be quadratic without the index.
- For a search you want to pause, use a
  [query session](IR_CONTROL.md#edge-and-membership-queries-in-small-steps).

## Expand edges

### One edge at a time

`ir.edgeIterator(options)` streams edge views without keeping an edge array.
The [Start here](#start-here) example uses it. An edge view has `.edge` (the
`Edge` record: `from`, `to`, `operator`, `first_connection`), `from()` and
`to()` node views, and attribute access.

- `next()` returns an edge, null at the end, or an error. An error is final:
  later calls return the same error, not null.
- You can `break` early. Always call `deinit()`; it frees the scratch without
  visiting the rest. Don't copy a live iterator.
- Edges already returned stay usable after a failure, but they are only a
  prefix. If you need all or nothing, collect them yourself or use
  [`materialize`](#all-edges-in-an-array).
- One `next()` can do a lot of work before it returns: skip strict duplicates,
  or read a whole endpoint set. It can be stopped between edges, but it is not a
  fixed amount of work per call. For that, use an
  [edge session](IR_CONTROL.md#stream-edges-in-small-steps).
- Order: connections in the order they run, endpoint members in first-mention
  order. Streaming and materializing give the same edges in the same order.
- Memory: scratch is allocated on first need. Single-node non-strict endpoints
  need none. Set endpoints reuse two member buffers and one `u32` mark per node,
  sized to the largest endpoint seen, never to the product. Strict graphs also
  remember every emitted pair (two `u32` node IDs each, plus a hash table), so
  strict streaming is **not** constant memory. `edges.peakBytes()` reports the
  peak.

### Strict graphs, parallel edges and orientation

- **Non-strict:** every written occurrence is its own edge, including parallel
  edges between the same nodes.
- **Strict:** one edge per pair. Directed pairs are ordered; undirected pairs
  aren't. The edge keeps the first covering connection's orientation and
  `first_connection`. Later connections still update its attributes.
- Ports don't change edge identity.
- Every written contribution stays in `ir.connections`.
- Lowering rejects, with `error.UnsupportedSemantics`, a strict graph whose kind
  is mixed (generic) or that keeps an operator that doesn't match its kind.
  Non-strict mixed graphs keep both edge kinds.

### All edges in an array

```zig
var graph = try ir.materialize(.{ .attributes = false });
defer graph.deinit();
for (graph.edges) |edge| {
    std.debug.print("{f} -> {f}\n", .{ try ir.nodeName(edge.from), try ir.nodeName(edge.to) });
}
```

- `.attributes = false` gives a `dot.ir.MaterializedTopology` that owns
  `edges: []const Edge`. The IDs refer to `ir`: keep `ir` to read names.
- The default, `materialize(.{})`, also folds every edge's attributes. See
  [read edge attributes in bulk](IR_VALUES.md#read-edge-attributes-in-bulk).
- `.adjacency` adds per-node edge lists. See
  [walk the edges at a node](#walk-the-edges-at-a-node).
- It's all or nothing. Success returns every edge. Any failure frees the output
  and returns the error. A connection whose product is over the pair limit is
  rejected before its edges are allocated.
- Strict deduplication uses a collision-checked pair table that indexes the
  output itself; there is no second edge list.
- `.attributes` and `.adjacency` are compile-time values because they change the
  result type. `.limits` and `.cancellation` are runtime values. Unknown fields
  are compile errors.
- `graph.retainedBytes()` is the output's allocated size. `graph.peak_bytes`
  also counts temporary growth and scratch, but not `ir`.

### Walk the edges at a node

Ask for adjacency when you need the edges at each node. It is off by default,
and parsing and lowering never build it.

```zig
var graph = try ir.materialize(.{ .adjacency = .all });
defer graph.deinit();

var nodes = graph.nodeIterator();
while (nodes.next()) |node| {
    std.debug.print("{f}: {} incident edges\n", .{ node.name(), node.edgeCount(.{}) });
    var edges = node.edges(.{ .direction = .forward });
    while (edges.next()) |entry|
        std.debug.print("  forward to {f}\n", .{entry.neighbor().name()});
}
```

This is [graph_adjacency.zig](../examples/graph_adjacency.zig). Each entry has:

- `entry.neighbor()`: the node at the other end;
- `entry.edge()`: the edge, with its stored `from()`/`to()`, attributes and ports;
- `entry.directions()`: `incoming`, `outgoing` and `undirected` flags relative
  to this node. A directed self-loop is both incoming and outgoing, but appears
  once per walk.

Parallel edges stay separate, and neighbors are not deduplicated.

| `node.edges(.{ .direction = … })` | Includes |
| --- | --- |
| `.all` (default) | Every incident edge |
| `.outgoing` | Directed edges leaving the node |
| `.incoming` | Directed edges entering the node |
| `.undirected` | Undirected edges touching the node |
| `.forward` | Outgoing and undirected edges |
| `.backward` | Incoming and undirected edges |

In an undirected graph, `.forward`, `.backward` and `.all` give the same edges,
and the directed-only filters are empty. `node.edgeCount(options)` uses the same
filters and counts a loop once; it is an edge count, not graph-theory degree.

Choose the storage your queries need. A filter the storage can't answer is a
compile error, including `.all` on forward-only storage.

| `.adjacency =` | Filters you can use |
| --- | --- |
| `.none` (default) | None; the ordinary result types |
| `.forward` | `.outgoing`, `.undirected`, `.forward` |
| `.backward` | `.incoming`, `.undirected`, `.backward` |
| `.all` | All |

- Every node view you reach from the result has adjacency: `nodeIterator()`,
  `nodeView(id)`, `entry.neighbor()` and `edge.from()`/`to()`. With `.all`,
  `entry.edge().to().edges(.{})` keeps walking.
- `Graph.MaterializedFor(.{ .attributes = …, .adjacency = … })` names the result
  type.
- `.attributes` stays independent. With `.attributes = false`, edge attributes
  are read the compact way (if the graph keeps attributes). Attribute sessions
  accept adjacency views.
- **Cost:** building takes O(nodes + edges) work. `next()` and `edgeCount()` do
  O(1) work and allocate nothing; walking keeps materialized-edge order.
- **Memory:** with N nodes, E edges, U undirected non-loop edges and L loops,
  forward or backward storage has E + U entries and `.all` has 2E − L, each a
  `u32` edge index. Offsets take C × (N + 1) `u32`s, where C is the number of
  non-empty edge categories (at most three for one direction, four for `.all`).
  A purely undirected graph shares one table for both directions. Isolated
  nodes still get offsets.
- `max_bytes`, `max_work` and cancellation cover expansion and adjacency
  together; `max_pairs` counts expanded pairs, not adjacency entries.
- The result borrows `ir` and its source, even without attributes, because node
  views need names. Keep it unmoved while its views or iterators are in use.
- On a [partial graph](#partial-graphs-for-editors), adjacency covers the edges
  that were kept. `edgeCount()` returns `Knowledge(u32)`: unknown when input is
  missing, with the kept count as the candidate. A failure returns no result,
  even if expansion finished before adjacency failed.

## Read effective attributes

### One attribute

```zig
// digraph { node[color=red]; a; node[color=blue]; b; a[shape=box] }
const node = try ir.nodeView((try ir.findNode("a")).?);
if (node.attribute("color")) |color| {
    std.debug.print("color={f}\n", .{color}); // red: the default when a was created
}
```

- Get views with `ir.nodeView(id)`, `ir.scopeView(id)` (`.root` is the graph)
  and `ir.edgeView(edge)`. Iterators already return views.
- **Node and scope** `attribute(key)` can't fail. It uses the key index and a
  balanced map: no history scan, no allocation, no work budget. Use
  `attributeWith(key, options)` when you want limits and cancellation.
- **Edge** `attribute(key)` on a streamed edge needs `try`: it resolves
  contributions across connections, within the graph's limits. A non-strict
  edge reads its own connection and its creation defaults. A strict edge scans
  the connections (or uses the [connection index](#optional-query-indexes)).
  Repeated per-edge queries can cost edges × connections; for bulk reads,
  [materialize](IR_VALUES.md#read-edge-attributes-in-bulk).
- Keys are case-sensitive logical UTF-8 names, like `findNode`.
- ID-based calls return the details directly: `nodeAttribute(id, key)`,
  `scopeAttribute(id, key)`, `edgeAttribute(edge, key)` and their `With` forms
  return `?ResolvedAttribute`. `ir.attributeValue(resolved)` gives its value.
  Edge lookups need an `Edge` from iteration or materialization, not just a node
  pair, so they can't pick the wrong parallel edge.
- An attribute view has `.key()` (a formatter), `.value()` (a
  [value view](#values-basics)) and `.resolved` (the
  [details](#what-a-result-tells-you)). `{f}` on the view prints the value.
  `{?f}` on an optional view prints `null` when the key is absent and nothing
  for an empty value.

### All attributes of a node, subgraph or edge

```zig
var nodes = ir.nodeIterator();
while (nodes.next()) |node| {
    var attributes = try node.attributes(.{});
    defer attributes.deinit();
    while (try attributes.next()) |attribute|
        std.debug.print("node {f}: {f}=\"{f}\"\n", .{ node.name(), attribute.key(), attribute.value() });
}
```

This is from [graph_attributes.zig](../examples/graph_attributes.zig). For
`node [color=red]; a; node [color=blue]; b; a [shape=box]` it prints
`a: color="red"`, `a: shape="box"`, `b: color="blue"` and `b: shape=""`.

- You get **one final value per key**, in the order keys were first written for
  that kind of object (not alphabetical). Inherited defaults and implicit empty
  values are included, even when the key was written on another object. Repeated
  assignments are not; read `ir.attributes` and `ir.declarations` for history.
- For edges, written keys come first, then `tailport` and `headport` if only
  endpoint ports introduced them.
- `next()` returns an entry, null at the end, or an error. Limits and
  cancellation count across the whole iterator; an error is final and repeats.
- Always `deinit()`, also on early exit or error. Don't copy a live iterator.
  Entries borrow the graph and source, not the iterator, so they stay usable
  after `deinit()`.
- Node, scope and non-strict edge iteration allocate nothing. A strict edge
  scans its contributions once before the first entry. If it has explicit
  assignments, it uses a table of 12 bytes per distinct edge key in the graph,
  bounded by `max_bytes` and reported by `peakBytes()`. Endpoint sets are never
  expanded.
- Root graph attributes: `(try ir.scopeView(.root)).attributes(.{})`.

### What a result tells you

On a view, these fields live under `.resolved`; the ID-based calls return the
`ResolvedAttribute` itself.

| Result | Meaning |
| --- | --- |
| `null` | The key was never introduced for that kind of object (graph, node or edge) |
| `.kind = .explicit` | An explicit assignment supplies the final value |
| `.kind = .inherited` | A creation-time default or the parent graph's snapshot supplies it |
| `.kind = .derived` | An endpoint port supplies an effective `tailport` or `headport` |
| `.kind = .empty` | The key exists, but DOT gives this object an implicit empty value |

- `.value` is `.written` (a source range), `.port` (a reference to an
  endpoint's port syntax) or `.empty`. An explicit `color=""` is `.explicit` with
  `.value = .written`. A language-defined empty is `.value = .empty`; no source
  range is made up.
- `.attribute` is an index into `ir.attributes`. It is null for port-derived
  values and the empties they introduce; `.port_key` names those.
- `.origin` is the declaration, the connection, or the written left/right port
  endpoint (`.written_left_port`, `.written_right_port`) that supplied the
  value. Port sides name the written statement; tail and head follow the stored
  edge. `.scope` is that origin's scope.
- For an implicit empty, these name the assignment that first introduced the
  key (or the first port that did), not an assignment of an empty string.
- A chain shares one written attribute list, but an explicit edge result names
  the link that applies.
- Key and value ranges keep quotes and HTML-like delimiters, as source byte
  offsets.
- No Graphviz renderer defaults (such as a default `shape`) are added.

### Default and update rules

- Node and edge defaults apply when the object is created. Changing a default
  later doesn't change existing objects. Introducing a new key gives existing
  objects without it an implicit empty value.
- A later explicit assignment updates only the keys it names. Within one list,
  the last value of a repeated key wins.
- A subgraph takes a snapshot of its parent's **graph attributes** when it is
  first created; reopening it doesn't refresh that snapshot. Node and edge
  defaults are different: a subgraph sees the parent's current defaults unless it
  overrides them, and new objects use those current defaults. Existing objects
  keep their creation-time values.
- A strict edge uses the first covering connection's defaults, then applies
  explicit contributions in the order they run, including overlapping endpoint
  sets and reversed undirected statements. There is no priority by specificity.
- Non-strict parallel edges are independent.
- Endpoint ports become effective `tailport` and `headport` values; see
  [endpoint ports](IR_VALUES.md#endpoint-ports).

These rules are compared with Graphviz on focused cases; this is not full cgraph
compatibility. Graphviz 16.1.0 differs in these known cases:

| Case | This IR | Graphviz 16.1.0 |
| --- | --- | --- |
| Edge `key` | An ordinary attribute | cgraph treats `key` as part of edge identity: repeated non-strict keys, a strict statement with a different key (dropped by cgraph) and `edge [key=x]` (ignored by cgraph) all differ |
| Undirected set products after earlier node declarations | First-mention endpoint order sets the stored orientation | Node creation order can pick the opposite orientation and port side |
| New grandchild of a reopened subgraph | Inherits its parent's stored graph-attribute snapshot | Can see a later ancestor value despite the parent's older one |
| `<a>` versus `a` or `"a"` as a node or subgraph name | Merged by logical contents | HTML-like and text names can be distinct |

The IR keeps spellings, contributions and origins, so you can apply these cgraph
rules yourself if you need them.

### Values basics

An attribute view's `.value()` is a **value view**. Reading or printing it never
rewrites the spelling or parses markup.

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

| You want | Call |
| --- | --- |
| The text with DOT quoting removed and `+` joined | `{f}` on the value (or on the attribute view) |
| The original spelling | `value.raw()`; null for an implicit empty |
| Each quoted, bare or HTML-like piece | `value.parts()` |
| A number, boolean, enum or your own type | `try value.read(T)` |

The full list of value calls, and every other way to read a value, is in
[Reading graph attribute values](IR_VALUES.md).

## Choose what the graph keeps

`dot.ir.Lowering(config)` makes a profile. `dot.ir.parse` uses
`dot.ir.Lowering(.{})`.

| `dot.ir.Config` field | Default | Effect |
| --- | --- | --- |
| `capabilities.attributes` | `true` | Keep attributes, defaults and effective values. `false` keeps only topology. |
| `indexes.connections` | `false` | Build an index that speeds up `hasEdge` and strict edge attribute queries |
| `indexes.scope_memberships` | `false` | Store each scope's final membership |
| `source_encodings` | `null` (UTF-8) | Readers to compile in; see [other source encodings](#other-source-encodings) |
| `limits` | `dot.ir.Limits{}` | Baseline [limits](#limits) for this profile's lowering |
| `policy.execution.metering` | off | Allow `advance(budget)` on this profile's sessions; see [small steps](IR_CONTROL.md#small-steps-and-cancelling) |
| `policy.execution.cancellation` | off | Honor a cancellation hook |
| `policy.execution.cancellation_interval` | `1` | Most work steps between hook calls; must be positive |
| `runtime_policy` | `false` | Let each call override `policy` with a `.policy` option |

- `capabilities`, `indexes` and `source_encodings` change the graph type.
  Policies and limits don't: graphs from profiles that differ only in those are
  the same type. So a graph from `dot.ir.parse` works with a metering profile's
  sessions, as in [resumable_attributes.zig](../examples/resumable_attributes.zig).
  `IR.capabilities`, `IR.Graph.capabilities` and `IR.Graph.indexes` report the
  choice. `IR.Node` and `IR.Connection` are this profile's record types;
  `dot.ir.Node` and `dot.ir.Connection` describe the default profile.
- Every profile has its own `IR.parse` and `IR.parsePartial`. They work like the
  module calls, with this profile's representation, limits and policy. The
  profile's `source_encodings` also picks the DOT reader; other DOT settings are
  the defaults. For other DOT settings, [use your own DOT
  profile](#use-your-own-dot-profile).
- Options for `IR.parse`: `.diagnostics` (default: discard), `.dot` (the DOT
  `CheckOptions`, including `.encoding` for native-encoding profiles) and
  `.lowering` (`.limits`, plus `.cancellation` when the profile enables
  cancellation and `.policy` when it allows runtime overrides). Parsing and
  lowering have separate limits; there is no shared budget.
- A hook never turns cancellation on by itself. On a profile, enable
  `policy.execution.cancellation` first. Without it, passing a hook is a compile
  error; with `runtime_policy` and cancellation turned off, the hook is ignored.
  The module-level `dot.ir.parse` and `parsePartial` are the exception: their
  `.lowering.cancellation` hook is always honored.

### Topology only

```zig
const Topology = dot.ir.Lowering(.{ .capabilities = .{ .attributes = false } });
var result = try Topology.parse(gpa, source, .{ .diagnostics = sink });
defer result.deinit();
const graph = result.ir() orelse return error.GraphUnavailable;
var edges = try graph.edgeIterator(.{});
defer edges.deinit();
while (try edges.next()) |edge|
    std.debug.print("{f} -> {f}\n", .{ edge.from().name(), edge.to().name() });
```

The graph keeps nodes, scopes, mentions, connections, written ports and partial
coverage, and drops attributes, declarations, keys, defaults and effective maps.
Disabled record fields are zero-sized `void`, not empty allocations.

| Operation | With attributes off |
| --- | --- |
| Node and scope views, names, mentions, membership, `hasEdge` | Same as the full profile |
| `edgeIterator`, `IR.edgeSession`, and their `In` forms | Same order, strict merging and orientation; no attribute folding |
| `materialize(.{})`, `materializationSession(.{})` | Topology output: plain `Edge` records |
| Attribute lookup and iteration, attribute sessions and scratch, `tailPort()`/`headPort()`, materializing with `.attributes = true` | Compile error |

- Input is still fully validated; only what is kept changes.
- Written ports remain readable with `connection.left.portSyntax(graph)`. They
  never stand in for effective port values.
- Partial topology graphs still show gaps and unknown answers, and partial
  materialization keeps its `Knowledge` answers.
- Fixed storage works too; keep `declarations`, `attributes`, `attribute_keys`
  and `attribute_states` at zero (see
  [fixed buffers](IR_CONTROL.md#fixed-buffers-no-allocator)).
- `max_attributes` and `max_attribute_states` don't apply; other limits do.
- Dropped attributes can't be recovered from the graph. Keep the Document and
  lower it again with a full profile if you need them later.
- Savings depend on the input; attribute-heavy files gain most. Smaller pools
  don't guarantee lower process memory (RSS).

### Optional query indexes

```zig
const Indexed = dot.ir.Lowering(.{
    .indexes = .{ .connections = true, .scope_memberships = true },
});
var result = try Indexed.parse(gpa, source, .{ .diagnostics = sink });
defer result.deinit();
const graph = result.ir() orelse return error.InvalidInput;
const from = (try graph.findNode("a")) orelse return error.MissingNode;
const to = (try graph.findNode("b")) orelse return error.MissingNode;
const members = try graph.scopeMembership(.root);
std.debug.print("a -> b: {}, a in the graph: {}\n", .{
    try graph.hasEdge(from, to), try graph.contains(members, from),
});
```

Both are off by default. Turn them on when repeated queries are worth extra
build work and memory. The query calls stay the same.

| Index | Speeds up | Array size |
| --- | --- | --- |
| `connections` | `hasEdge`, strict edge attribute lookup and iteration, and their sessions | `4 × (nodes + 1 + connections)` bytes per endpoint side that has single-node endpoints |
| `scope_memberships` | `scopeMembership` | `4 × scopes` bytes |

- The connection index stores connection IDs only, never endpoint sets or node
  pairs. A query takes the shorter candidate list for its two nodes, adds
  connections with set endpoints, and checks candidates in order. Undirected
  queries look both ways. When the index wouldn't narrow the search, the
  ordinary scan runs under the same budget.
- Small graphs (fewer than 8 connections) and sides with no single-node
  endpoints get no connection-index arrays.
- Non-strict edge lookups and materialized attributes keep their direct paths.
- The scope index stores only each scope's final membership handle; occurrence
  snapshots are unchanged.
- Indexes never change answers. On a partial graph, coverage still decides
  whether an answer is known. Queries never build or change an index.
- Building counts against lowering's memory and work limits, and sessions build
  it in charged steps. A failure returns no graph. Disabled indexes add no
  arrays, work or branches. Sizes exclude descriptors and allocator overhead.

### Other source encodings

UTF-8 is the default; ASCII files are read by it too. To lower UTF-16 or UTF-32
Documents, compile those readers in:

```zig
const Native = dot.ir.Lowering(.{ .source_encodings = &.{ .utf8, .utf16, .utf32 } });
```

- The Document supplies the actual encoding, and ranges stay in its original
  bytes. Readers you don't list are left out of the program. `&.{}` means
  ASCII only. A Document in an encoding the profile doesn't read gives
  `error.UnsupportedEncoding`.
- UTF-8 and ASCII profiles keep a name's or value's bytes as they are.
- For UTF-16 and UTF-32, names and values are decoded while lowering, before
  you can print them. Malformed code units give `error.InvalidIdentifier`. This
  can happen with the DOT `invalid_encoding` check off (the default), and
  **also with `invalid_encoding = .err`**, because that check skips the inside
  of HTML-like `<...>` strings. See [ENCODINGS.md](ENCODINGS.md#checking-that-the-text-is-valid).

## Use your own DOT profile

`dot.ir.parse` and `IR.parse` use the default DOT settings. There are two ways
to use your own [DOT profile](POLICIES.md): one call that parses and lowers,
or lowering a Document you parsed yourself.

### Parse and lower with your profile

`IR.From(Dot)` binds an IR profile to a DOT profile. Its `parse` and
`parsePartial` work like `IR.parse`, but parse with `Dot`, including its policy
and any bound label or string processors. The Document is freed after lowering.

```zig
const Dot = dot.Profile(.{ .policy = .{ .on_error = .fail_fast } });
const Source = dot.ir.Lowering(.{}).From(Dot);

var result = try Source.parse(gpa, source, .{ .diagnostics = sink });
defer result.deinit();
const graph = result.ir() orelse return error.GraphUnavailable;
```

- Options: `.diagnostics` (the profile's sink type, default discard), `.dot`
  (the profile's `CheckOptions`) and `.lowering` (as for `IR.parse`).
- `Source.parsePartial` needs a DOT profile that keeps partial syntax: set
  `.retention.partial = true`. A fixed profile without it is a compile error at
  the call; a runtime policy with it off returns
  `error.PartialRetentionDisabled` before parsing. (`IR.parsePartial` and
  `dot.ir.parsePartial` turn it on for you.)
- With a markup processor bound, the result can also keep each checked label
  tree for you; see [reuse markup results](IR_VALUES.md#reuse-markup-results).

### Lower a Document you already have

Use this when you want to keep the Document, or already have one.

```zig
const Dot = dot.Profile(.{}); // The profile that accepts the Document.
const IR = dot.ir.Lowering(.{});

var parsed = Dot.parseAndValidate(gpa, source, sink, .{});
defer parsed.deinit(gpa);
if (!parsed.documentValid()) return error.InvalidInput;
const doc = &parsed.document.?;

var ir = try IR.lowerComplete(gpa, doc, .{
    .interpretation = Dot.interpretation(doc, .{}),
});
defer ir.deinit();
```

- `.interpretation` is required. Take it from the **same profile and runtime
  options** that accepted the Document (with `try` on runtime-policy DOT
  profiles), so settings like conforming operators can't silently change the
  meaning.
- The Document must be complete, accepted and built by the parser, unchanged.
  Lowering doesn't repeat DOT syntax or validation checks. A partial Document
  gives `error.IncompleteDocument`. Building or editing Document records by hand
  is outside this contract: the range checks are a safety net, not full
  validation.
- Whether optional label (child-processor) checks must pass is your decision.
- After lowering you may free the Document; the graph borrows only the source.
- Options: `.interpretation`, `.limits` (null or omitted means the profile's
  limits), `.cancellation` (only if the profile enables cancellation) and
  `.policy` (only with `runtime_policy`). Unknown fields are compile errors. On
  runtime-policy profiles the call can also return
  `error.InvalidCancellationInterval`.
- `IR.lowerPartial(gpa, doc, options)` lowers a partial or complete Document
  into a `PartialGraph`; see [below](#lower-a-partial-document-yourself).
- To lower into your own buffers or in small steps, see
  [fixed-storage lowering](IR_CONTROL.md#fixed-storage-lowering) and
  [lower a Document in small steps](IR_CONTROL.md#lower-a-document-in-small-steps).

## Partial graphs for editors

`dot.ir.parsePartial` keeps what it can around recoverable syntax errors. It uses
the default DOT settings with [partial results](EDITORS.md#keep-the-finished-part-of-a-dot-file)
turned on. `parse` and `lowerComplete` don't change.

```zig
var bag: dot.reporting.FixedBag(dot.Diagnostic, 100, .omit) = .{};
var result = try dot.ir.parsePartial(gpa, source, .{ .diagnostics = bag.sink() });
defer result.deinit();
const ir = result.ir() orelse return error.GraphUnavailable;

var edges = try ir.edgeIterator(.{});
defer edges.deinit();
while (try edges.next()) |edge| {
    switch (try edge.attribute("color")) {
        .known => |color| std.debug.print("{f} -> {f}: color={?f}\n", .{ edge.from().name(), edge.to().name(), color }),
        .unknown => |answer| std.debug.print("{f} -> {f}: color={?f} (may change)\n", .{ edge.from().name(), edge.to().name(), answer.retained }),
    }
}
std.debug.print("coverage: {t}\n", .{ir.state()});
```

This is [partial_graph.zig](../examples/partial_graph.zig). For

```dot
digraph {
    a -> b [color=red];
    broken -> ;
    b -> c [color=blue];
}
```

it prints both edges with known colors, then `coverage: partial`, then the
syntax error. The abandoned `broken` endpoint is not made into a node.

- `result.ir()` is null when no snapshot is available, which doesn't mean the
  input is invalid. `result.checking` keeps the original parse and validation
  results; a snapshot never makes rejected input valid.
- No graph is built after a resource or storage failure, a diagnostic stop or
  incomplete delivery, a processor stop, an unfinished validation, or (for a
  strict graph) any validation error. A strict graph whose kind is mixed or
  unresolved also leaves `ir()` null, keeping the diagnostics. Calling
  `lowerPartial` yourself reports `error.UnsupportedSemantics` instead.
- The `.omit` bag keeps the first 100 diagnostics and lets work continue. The
  default `FixedBag` **stops** when it accepts its last slot, and a stop means
  no graph. Print `bag.omitted` too. Diagnostic capacity is not a work limit.
- Parsing and lowering have separate options and budgets, as in `parse`. For
  cancellable, runtime-policy or native-encoding needs, use a profile's
  `IR.parsePartial`, [your own DOT profile](#parse-and-lower-with-your-profile)
  or [lower the Document yourself](#lower-a-partial-document-yourself).
- Partial graphs can also be built [from DOT events](IR_CONTROL.md#keep-partial-graph-facts-from-events).

### Known and unknown answers

Answers that missing input could change come back as `dot.ir.Knowledge(T)`:

- `.known: T`: the answer holds for the kept input.
- `.unknown`: `.uncertainty` (why), and `.retained`, the answer from the kept
  input, if any.

For attributes the candidate is already optional, not a double optional. Known
`null` means the key is proven absent; unknown `null` does **not**. An implicit
empty is a non-null view with `.resolved.kind = .empty`.

`Uncertainty` has a `.reason` (`.skipped_input`, `.unfinished_input` or
`.unresolved_kind`) and a `.span`: the earliest relevant gap in the source. The
span is null for `.unresolved_kind` and zero-length at the end of input.

What stays known:

- Things the kept input shows: a found node, an existing edge, a member.
- An explicit node or graph assignment with no gap after it. In
  `a [color=red]; broken -> ; b [color=blue]`, `b`'s blue is known, while `a`'s
  red is unknown with red as the candidate: the missing statement could have
  changed it.
- A non-strict edge's own explicit values and ports, because no other statement
  can update that occurrence.
- A strict edge's explicit value with no gap after its winning connection,
  unless a **later kept connection has a set endpoint**. Missing members could
  join that set and overwrite the value. For example,
  `subgraph s { broken -> ; }; a->b[color=red]; subgraph s {}->b[color=blue]`
  keeps red, but filling the gap with `a` makes blue win. The check is
  conservative: any later set connection makes the value unknown, even when it
  can't touch this pair.
- Strict undirected `tailport` and `headport` values (except on self-loops)
  stay unknown whenever there is a gap, because a missing earlier connection
  could reverse the edge.

Everything else is unknown when any gap exists: "not found" and `false`
answers, absent keys, defaults and inherited values. Node identity is graph-wide,
scopes can reopen, and missing input can add keys or create objects earlier.
Answers replay DOT rules over the snapshot; no repaired or cached values from an
earlier version are used.

**Known answers assume each gap is filled with whole statements.** Typing more
text keeps them true. Editing kept text, or replacing a gap with text that
continues the statement before it (for example `[color=blue];` right after
`a -> b [color=red] c`), can change them. Parse again after such edits.

Coverage doesn't check validity or label contents. Strict mixed-kind graphs and
strict graphs whose kind can't be resolved are refused rather than guessed.

### Partial API

| Call | Gives |
| --- | --- |
| `result.ir()` | `?*const PartialGraph`, borrowed from the result |
| `ir.state()` | `.complete` or `.partial`; a complete empty graph is complete |
| `ir.kind()` | `Knowledge(GraphKind)`; can be unknown when the kind depends on missing input |
| `ir.gaps()` | The gaps in execution order: `reason`, source `range` and owning `occurrence` when known |
| `ir.nodeIterator()` / `scopeIterator()` | Kept node and scope views; scopes include the root and merged reopened subgraphs |
| `ir.nodeView(id)` / `scopeView(id)` | Checked views for IDs you hold |
| `node.name()` / `scope.name()` | Logical-name formatter; a scope name is optional |
| `node.mentions()` | Each kept mention: source range and occurrence. O(1) to start and per entry |
| `node.attribute(key)` / `scope.attribute(key)` | `Knowledge(?AttributeView)`, can't fail; `attributeWith(key, options)` adds limits |
| `node.attributes(options)` / `scope.attributes(options)` | Iterator of `Knowledge(AttributeView)`, one per kept key; needs `deinit` |
| `try scope.membership()` | The last kept snapshot, not proof of the final contents |
| `findNode(name)`, `hasEdge(from, to)`, `contains(membership, node)` | `Error!Knowledge(…)`; `findNodeWith`, `hasEdgeWith` and `containsWith` add limits |
| `edgeIterator(options)` / `edgeView(edge)` | Edge views over the kept connections |
| `edge.attribute(key)` / `edge.attributes(options)` / `edge.attributesWith(options)` | Edge lookup and iteration with `Knowledge` answers (fallible on streamed edges) |
| `edge.orientation()` / `edge.firstConnection()` | `Knowledge` of the stored `{ from, to }` and of the first connection |
| `materialize(options)` | All kept edges or an error; see below |
| `nodeCount()` / `scopeCount()` / `connectionCount()` | Counts of kept records, never of missing input |
| `retainedBytes()` / `peakBytes()` / `capacities()` | Memory and counts, including gap records |

- Every iterator ends after **the kept entries**, not all possible entries. An
  empty attribute iterator doesn't prove absence.
- IDs and order belong to this snapshot and can change when missing input is
  filled in. Ranges use the original source encoding.
- Node and scope attribute iteration uses the same key catalog and order as a
  complete graph, allocates nothing (`peakBytes() == 0`) and shares one budget
  across `next()` calls; errors are final and repeat. Unknown entries always
  have a `.retained` candidate.
- Completed child subgraphs inside an abandoned edge are kept, once, without
  that edge.
- Views and candidates borrow the graph: keep it alive and unmoved. `_data` and
  `_coverage` are internal.

### Partial edges

Stay on `PartialGraph` for both complete and incomplete input. Its edge views
use the same expansion, strict merging and folding as a complete graph, and show
uncertainty instead of hiding it. An unfinished statement never creates a
guessed edge.

- An edge's `from()`, `to()` and `.edge` record use the **snapshot's**
  orientation and first connection. Missing earlier input can change a strict
  pair's first contribution, including undirected orientation. Use
  `edge.orientation()` and `edge.firstConnection()` when that matters; their
  unknown answers carry the snapshot's values. When there is any gap,
  `orientation()` is unknown for a strict undirected edge between two different
  nodes, and `firstConnection()` is unknown for every strict edge. Otherwise
  both are known.
- `tailPort()` and `headPort()` return `Knowledge` answers. A candidate belongs
  to the snapshot's `from()`/`to()`.
- `materialize(.{})` finishes the **operation**, not the missing input:
  `graph.state()` and `graph.kind()` repeat the graph's own. Complete input gives
  complete coverage and known answers. The default folds attributes, so lookups
  and iteration can't fail (they still return `Knowledge`); `attributeWith` and
  `attributesWith` add limits, and the known/unknown check counts against the
  same budget.
  `.attributes = false` keeps the partial views and answers attribute queries
  the compact way.

```zig
var graph = try ir.materialize(.{});
defer graph.deinit();
var stored = graph.edgeIterator();
while (stored.next()) |edge| {
    switch (edge.attribute("color")) {
        .known => |color| std.debug.print("color={?f}\n", .{color}),
        .unknown => |answer| std.debug.print("color={?f} (may change)\n", .{answer.retained}),
    }
}
```

### Lower a partial Document yourself

```zig
const PartialDot = dot.Profile(.{ .policy = .{ .retention = .{ .partial = true } } });
const IR = dot.ir.Lowering(.{});

var parsed = PartialDot.parseAndValidate(gpa, source, sink, .{});
defer parsed.deinit(gpa);
if (parsed.document == null) return error.NoDocument;
const doc = &parsed.document.?;
var ir = try IR.lowerPartial(gpa, doc, .{
    .interpretation = PartialDot.interpretation(doc, .{}),
});
defer ir.deinit();
```

- Take the interpretation from the accepting profile and options, as for
  `lowerComplete`. Complete Documents work too.
- This can lower the Document kept by a stopped parse, as a **new** operation;
  it never resumes parsing.
- Lowering failures are errors, never unknown answers or a half-built graph.
- Gap records count against lowering's work and memory limits and appear in
  `retainedBytes()` and `peakBytes()`. Complete lowering stores no gap records.

## Limits, memory and costs

### Limits

`dot.ir.Limits`. Every limit is a finite default, not a promise about acceptable
graph sizes. There is no "zero means unlimited".

| Field | Default | Counts | Error |
| --- | ---: | --- | --- |
| `max_nodes` | 1,000,000 | Unique nodes | `NodeLimit` |
| `max_scopes` | 100,000 | Written scopes, including the root | `ScopeLimit` |
| `max_mentions` | 4,000,000 | Node mentions | `MentionLimit` |
| `max_connections` | 2,000,000 | Connections | `ConnectionLimit` |
| `max_attributes` | 2,000,000 | Written attributes and assignments | `AttributeLimit` |
| `max_attribute_states` | 8,000,000 | Attribute-map cells while lowering (including history), or per-edge winner cells while materializing | `AttributeStateLimit` |
| `max_edges` | 1,000,000 | Edges emitted or materialized | `EdgeLimit` |
| `max_pairs` | 4,000,000 | Candidate pairs visited, duplicates included (`u64`) | `PairLimit` |
| `max_work` | 100,000,000 | Work units per operation (`u64`) | `WorkLimit` |
| `max_bytes` | 256 MiB | Peak live requested bytes per operation (`usize`) | `MemoryLimit` |

- Counts are `u32`. Sizes that don't fit give `error.IndexLimit`. Products use
  checked arithmetic.
- `max_bytes` includes temporary old and new buffers during growth. Fixed
  operations count their whole bound reservation. It excludes the borrowed
  input, inline operation state, allocator overhead and process memory (RSS).
- Limits are totals for one operation (or one iterator's whole life), not
  refilling credits or deadlines.

### Passing limits and cancellation

Not every call is metered. Plain accessors that can't fail, such as
`node.attribute(key)`, `node.name()`, `{f}` on a value, `value.raw()` and
`value.parts()`, take no limits and no cancellation: their cost is bounded by
what they read. Building the graph, expanding edges and the `With` and session
forms take limits and cancellation.

- **Lowering:** set a profile baseline with `Lowering(.{ .limits = … })`, or pass
  `.limits` per call. Omitted or null means the profile's limits.
  `dot.ir.parse` takes `.lowering = .{ .limits = …, .cancellation = … }`.
- **Graph operations** take `dot.ir.Options { limits: ?Limits, cancellation:
  ?Cancellation }`: `findNodeWith`, `writeNodeNameWith`, `hasEdgeWith`,
  `nodeAttributeWith`, `scopeAttributeWith`, `edgeAttributeWith`, the views'
  `attributeWith` and `attributes`, value `With` calls, `edgeIterator`,
  `materialize` and `materializationSession`. Omitted limits mean the limits the
  graph was built with. Explicit limits replace them as a whole; fields are not
  merged.
- **Plain calls that can fail** (`findNode`, `writeNodeName`, `hasEdge`,
  `contains`, `scopeMembership`, a streamed edge's `attribute`, `tailPort` and
  `headPort`, and `value.toString`) use the limits the graph was built with and
  no cancellation hook.
- **Iterators** count across all `next()` calls; limits don't reset per edge.
- Streaming may use a small prefix of a product larger than `max_pairs` and
  fails at the pair that would go over; materialization rejects that product
  before allocating it.
- A limit or cancellation is always an error, **never** `false`, absence, or a
  shorter graph presented as complete. A failed one-shot call frees what it
  allocated; an iterator still needs `deinit()`.
- Bounded reads and read sessions use the same
  [reader credits](IR_VALUES.md#bounded-reads-and-sessions). A `readWith` or
  `readAsWith` hook is checked before each step. A session follows its
  profile's cancellation interval.
- Direct graph queries and pull iterators use coarser work units (table probes,
  comparisons, traversal steps) than sessions. Name operations are charged by
  their byte length and checked around each call. Allocation, copying during
  growth and a single name operation can't be interrupted. An iterator checks
  cancellation during endpoint traversal, pair visits and deduplication, but one
  `next()` may read whole endpoint sets first.
- None of this changes the parser's own metering or cancellation.

### Errors

Core graph operations use `dot.ir.Error`. [Typed reads](IR_VALUES.md#typed-value-reads)
have a separate `dot.ir.ReadError` set. [Custom readers](IR_VALUES.md#custom-value-readers)
add their own errors only where selected. [Graphviz reads](IR_VALUES.md#graphviz-read-behavior)
use `dot.ir.graphviz.Error` on complete graphs and `dot.ir.graphviz.QueryError`
on partial graphs.

| Error | Meaning |
| --- | --- |
| `OutOfMemory` | The allocator failed |
| `MemoryLimit`, `WorkLimit`, `NodeLimit`, `ScopeLimit`, `MentionLimit`, `ConnectionLimit`, `AttributeLimit`, `AttributeStateLimit`, `EdgeLimit`, `PairLimit` | A [limit](#limits) was reached |
| `IndexLimit` | A count or size doesn't fit its integer type |
| `Cancelled` | The cancellation hook or `cancel()` stopped the operation |
| `IncompleteDocument` | `lowerComplete` was given a partial Document |
| `InvalidDocument` | The Document's records are inconsistent (not built by the parser, or changed) |
| `InvalidIdentifier` | A UTF-16 or UTF-32 name or value has malformed code units |
| `InvalidHandle` | An ID, membership or edge is out of range, or an edge isn't one of this graph's edges |
| `UnsupportedEncoding` | The Document's encoding isn't compiled into this profile |
| `UnsupportedSemantics` | A strict graph with mixed or unresolved kind, or an operator that doesn't match its kind |
| `PoolExhausted` | A fixed pool is full; see the `shortfall` |
| `BufferTooSmall` | A caller buffer is shorter than its layout |
| `InvalidStorage` | A caller buffer is misaligned, overlaps, has an altered descriptor, or reserves a pool the profile leaves out |
| `StorageRequired` | A fixed graph without `query_allocator` needed scratch |

Also:

- `error.InvalidCancellationInterval`: a runtime policy with interval 0.
- `error.MeteringDisabled`: `advance` while runtime metering is off.
- `error.NotReady` and `error.AlreadyTaken`: from `takeResult()`.
- `error.PartialRetentionDisabled`: `IR.From(Dot).parsePartial` with partial
  retention turned off in a runtime policy.
- Event construction's error set also includes the bound DOT profile's
  source-admission and policy errors, and `ObserverStopped`; see
  [build from events](IR_CONTROL.md#build-from-events).
- [Markup lookups and label port queries](IR_VALUES.md#reuse-markup-results)
  also check the markup owner, source and encoding, and report a processor that
  emits an invalid port declaration as `error.InvalidPortProvider`.

### What each operation costs

| Operation | Allocates | Work |
| --- | --- | --- |
| `dot.ir.parse` | The Document (freed after) and the graph | Parse and validation, then lowering; the Document overlaps the graph while it is built |
| Lowering | Graph tables only | One pass over the Document's records, with name hashing and O(log K) attribute-map updates; reopening a subgraph after its parent's defaults change reapplies that subgraph's own overrides |
| `nodeIterator`, names, node and scope `attribute` | Nothing | O(1) per step; one key lookup and O(log K) map lookup per attribute |
| `findNode` | Nothing | Name length plus hash probes |
| `hasEdge` | Nothing | Scans connections and membership (or the index) |
| `contains` | Nothing | Bodies in the snapshot × a binary search |
| `scopeMembership` | Nothing | Scans occurrences (or the index); for every scope, can be quadratic |
| Streamed edge `attribute(key)` | Nothing | Non-strict: its own connection. Strict: all connections and membership. Repeating for every edge can cost edges × connections. |
| [Label port lookup](IR_VALUES.md#resolve-label-ports) | Nothing | Effective port, shape and label queries, a scan of the selected label and its declarations, and exact comparisons of possible matches. Each query repeats this work. |
| Strict undirected compact `tailPort()` / `headPort()` | Nothing | Can repeat first-contribution searches: O(C²) for C connections, and can exhaust `max_work` on modest output. Materialize for bulk access. |
| Node, scope, edge `attributes(options)` | Strict edges: 12 bytes per edge key | Scans the key catalog; a strict edge scans its contributions once |
| `edgeIterator` | Member buffers and marks; strict pairs | Visits every candidate pair, duplicates included |
| `materialize(.{ .attributes = false })` | The edge array and strict pair table | Every candidate pair |
| `materialize(.{})` | Edges, winner cells and key list: O(E + A + K) for E edges, A explicit winners, K edge keys, plus scratch | Every pair plus O(log K) map work per explicit write; never a dense edges × keys table |
| Adjacency | Row tables | O(nodes + edges) |

- **Lowering memory.** The declaration and port tables are allocated at their
  exact size. Node storage grows as needed, capped by the remaining mentions and
  `max_nodes`, so repeated names don't reserve one node per mention. Connections
  and port records share one checked allocation.
- **Attribute maps.** Effective node and graph values live in balanced maps that
  point at the written attributes. Snapshots are read-only and share branches,
  so no node or subgraph copies the whole default table. A new map with K keys
  keeps K cells; updating a finished map copies its O(log K) path. Older cells
  aren't garbage-collected. Attribute-free input allocates no attribute-map
  storage. A node record is 24 bytes on 64-bit targets.
- **Ports.** Written edge ports are stored once per ported endpoint and referred
  to by `PortId`. Equal spellings at different places stay separate.
- **Memory numbers.** `retainedBytes()` is the allocated payload including spare
  capacity. `peak_bytes` (or `peakBytes()`) also counts temporary scratch and
  growth buffers, but not the source, the Document, allocator metadata or RSS. A
  materialization peak excludes the graph it reads. Arenas can keep freed blocks
  and extra chunk capacity, so fewer retained bytes don't always mean a smaller
  arena or process. Use a bounded backing allocator for a hard cap.

Measured numbers are in [Performance](PERFORMANCE.md).

## Reference

### `dot.ir` module

| Name | What it is |
| --- | --- |
| `parse(allocator, source, options)` | Parse, validate and lower with the default profile; returns `ParseResult` |
| `parsePartial(allocator, source, options)` | The same with partial results; returns `PartialResult` |
| `ParseOptions` | `.diagnostics`, `.dot` (DOT `CheckOptions`), `.lowering` (`Options`) |
| `ParseResult`, `PartialResult` | `.checking`, `ir()`, `deinit()` |
| `Lowering(config)` | Makes a profile; see [Choose what the graph keeps](#choose-what-the-graph-keeps) |
| `Config`, `Capabilities`, `Indexes`, `Policy` | Profile settings |
| `Limits`, `Options`, `Cancellation`, `Error` | Limits, per-call options, the hook type and the error set |
| `NodeId`, `ScopeId`, `OccurrenceId`, `ConnectionId`, `Membership`, `PortId` | Handles |
| `Node`, `Scope`, `Occurrence`, `Mention`, `Connection`, `Declaration`, `Edge` | Record types; `Node` and `Connection` are the default profile's (use `IR.Node` and `IR.Connection` for others) |
| `MaterializedTopology` | Topology-only materialized result |
| `ResolvedAttribute`, `AttributeValue`, `AttributeOrigin`, `PortReference`, `PortAttributeKey` | Attribute details |
| `ValueKind`, `OperandKind`, `EncodedFragment`, `Compass` | Value and port helpers |
| `ReadError`, `ReadProblem` | [Typed conversion](IR_VALUES.md#typed-value-reads) reasons and source locations |
| `graphviz` | [Numeric](IR_VALUES.md#numeric-graphviz-attributes) and [enum](IR_VALUES.md#graphviz-enum-attributes) attributes, including `read`, `readWith`, `Reading` and `Problem` |
| `Knowledge`, `Uncertainty`, `CoverageGap` | Partial answers |
| `GraphCapacities`, `LoweringScratchCapacities`, `EdgeScratchCapacities`, `AttributeScratchCapacities`, `MaterializedCapacities`, `MaterializationScratchCapacities` | [Fixed-storage](IR_CONTROL.md#fixed-buffers-no-allocator) capacities |
| `StorageShortfall`, `Resource` | [Shortfall details](IR_CONTROL.md#what-a-shortfall-names) |
| `Adjacency`, `EdgeDirection`, `IncidentEdgeOptions` | Adjacency selection and filters |
| `LoweringProgress`, `LoweringOutcome`, `MaterializationProgress`, `MaterializationOutcome`, `EdgeStreamingOutcome`, `QueryOutcome`, `PartialQueryOutcome` | Session progress and outcomes |

### Profile `IR = dot.ir.Lowering(config)`

| Name | What it is |
| --- | --- |
| `capabilities`, `Node`, `Connection`, `Graph`, `PartialGraph` | This profile's choices and types |
| `parse`, `parsePartial`, `ParseOptions`, `ParseResult`, `PartialResult` | One-call parsing with this profile |
| `lowerComplete`, `lowerPartial` | Lower a Document |
| `From(Dot)` | Parse with your own DOT profile; see [below](#irfromdot) |
| `FromEvents(Dot)` | Build from DOT events; see [below](#irfromeventsdot) |
| `loweringSession`, `partialLoweringSession`, `LoweringSession`, `PartialLoweringSession` | [Lower in small steps](IR_CONTROL.md#lower-a-document-in-small-steps) |
| `lowerCompleteIn`, `lowerPartialIn`, `FixedLoweringResult`, `FixedPartialLoweringResult` | [Fixed-storage lowering](IR_CONTROL.md#fixed-storage-lowering) |
| `loweringSessionIn`, `partialLoweringSessionIn`, `FixedLoweringSession`, `FixedPartialLoweringSession` | Fixed-storage lowering in small steps |
| `FixedGraphStorage`, `FixedLoweringScratch`, `GraphStorage`, `LoweringScratch`, `LoweringMemory`, `loweringLayout`, `loweringBounds`, `partialLoweringBounds` | Lowering storage and sizing |
| `FixedMaterializedStorage`, `FixedMaterializationScratch`, `MaterializedStorage`, `MaterializationScratch`, `MaterializationMemory`, `materializationLayout`, `materializationBounds`, `scanMaterializationBounds` | [Materialization storage and sizing](IR_CONTROL.md#fixed-storage-materialization) |
| `FixedEdgeScratch`, `FixedAttributeScratch`, `EdgeScratch`, `AttributeScratch`, `edgeScratchLayout`, `attributeScratchLayout`, `edgeScratchBounds`, `attributeScratchBounds` | [Query scratch and sizing](IR_CONTROL.md#fixed-scratch-for-streaming-and-queries); the attribute ones are compile errors on topology-only profiles |
| `edgeSession`, `edgeSessionIn`, `EdgeSession`, `PartialEdgeSession`, `FixedEdgeSession`, `FixedPartialEdgeSession` | [Edge streams in small steps](IR_CONTROL.md#stream-edges-in-small-steps) |
| `hasEdgeSession`, `containsSession`, `HasEdgeSession`, `PartialHasEdgeSession`, `ContainsSession`, `PartialContainsSession` | [Queries in small steps](IR_CONTROL.md#edge-and-membership-queries-in-small-steps) |
| `attributeSession`, `attributesSession`, `attributesSessionIn`, `AttributeSession`, `PartialAttributeSession`, `AttributesSession`, `PartialAttributesSession`, `FixedAttributesSession`, `FixedPartialAttributesSession` | [Attribute access in small steps](IR_CONTROL.md#attribute-lookups-in-small-steps) |
| `readSession(value, T, options)`, `ReadSession(T)` | [Read a single value in small steps](IR_VALUES.md#bounded-reads-and-sessions) |
| `readAsSession(value, R, options)`, `ReadAsSession(R)` | Read a single value with a caller-selected [reader](IR_VALUES.md#custom-value-readers) |
| `graphvizReadSession(view, key, options)`, `GraphvizReadSession(key)`, `PartialGraphvizReadSession(key)` | Look up and check one [Graphviz attribute](IR_VALUES.md#graphviz-read-behavior) |
| `validatePolicy(policy)` | Check a runtime override (runtime-policy profiles only) |

### `IR.From(Dot)`

| Name | What it is |
| --- | --- |
| `parse`, `parsePartial`, `Options`, `Result`, `PartialResult` | [Parse and lower with your profile](#parse-and-lower-with-your-profile) |
| `result.checking`, `result.ir()`, `result.deinit()` | As for `dot.ir.parse` |
| `result.markup`, `result.string` | The markup and string processor reports, when those processors are bound |
| `result.markupResults()`, `result.lookupMarkup(part)` | [Retained label results](IR_VALUES.md#reuse-markup-results) |
| `result.resolveTailPort`, `result.resolveHeadPort`, `result.portMatches` | [Label port lookup](IR_VALUES.md#resolve-label-ports) |
| `bindMarkup(&graph, &checked)`, `MarkupBinding` | [Borrow a checked result](IR_VALUES.md#borrow-results-and-check-labels-later) |
| `MarkupLookup`, `PortBinding`, `PortTarget`, `AssociationError` | Lookup answers and their error set |
| `resolvePortSession`, `portMatchesSession` | Label port lookup in small steps |

The markup members exist only when the DOT profile binds a markup processor.

### `IR.FromEvents(Dot)`

| Name | What it is |
| --- | --- |
| `parse`, `parsePartial`, `Options`, `Result`, `PartialResult`, `Checking`, `Error` | [Build from events](IR_CONTROL.md#build-from-events) |
| `Observe(Consumer)` | [Forward events to your consumer](IR_CONTROL.md#build-an-outline-alongside-the-graph) |
| `Session`, `PartialSession`, `Phase` | [Pause event construction](IR_CONTROL.md#pause-event-construction) |
| `parseIn`, `parsePartialIn`, `FixedOptions`, `FixedResult`, `FixedPartialResult`, `FixedSession`, `FixedPartialSession` | [Caller-owned storage](IR_CONTROL.md#construct-events-into-caller-owned-storage) |
| `FixedParseScratch`, `ParseScratchCapacities`, `ParseScratch`, `ParseMemory`, `ParseLayout`, `parseLayout`, `ParseBounds`, `parseBounds` | [Event scratch and sizing](IR_CONTROL.md#choose-an-envelope-or-measure-explicitly) |

### `Graph`

| Call | Notes |
| --- | --- |
| `nodeIterator()`, `nodeView(id)`, `scopeView(id)`, `edgeView(edge)` | Views; constructors check handles |
| `findNode(name)`, `findNodeWith(name, options)` | `?NodeId` |
| `nodeName(id)`, `nodeSpelling(id)`, `writeNodeName(id, writer)`, `writeNodeNameWith(id, writer, options)` | Names |
| `text(range)`, `attributeSlice(range)` | Source bytes; a raw attribute range |
| `nodeAttribute[With]`, `scopeAttribute[With]`, `edgeAttribute[With]`, `attributeValue(resolved)` | ID-based attribute access |
| `hasEdge[With]`, `contains`, `scopeMembership` | Connection queries |
| `edgeIterator(options)`, `edgeIteratorIn(scratch, options)` | Edge streams |
| `materialize(options)`, `materializeIn(memory, options)`, `materializationSession(options)`, `materializationSessionIn(memory, options)` | Edge arrays |
| `retainedBytes()`, `capacities()`, `peak_bytes`, `limits`, `deinit()` | Memory, used counts, limits used, cleanup |
| `NodeView`, `ScopeView`, `EdgeView`, `AttributeView`, `AttributeIterator`, `FixedAttributeIterator`, `ValueView`, `OperandView`, `PortView`, `PortSyntaxView`, `GraphvizPortParts`, `PortText`, `CompassStatus`, `NodeIterator`, `EdgeIterator`, `FixedEdgeIterator` | View and iterator types |
| `Materialized`, `MaterializedFor(selection)`, `MaterializationSession(selection)`, `FixedMaterializationResult(selection)`, `FixedMaterializationSession(selection)` | Result and session types |

Views on a `Graph`:

| View | Has |
| --- | --- |
| Node view | `.id`, `name()`, `attribute(key)`, `attributeWith(key, options)`, `attributes(options)`, `attributesIn(scratch, options)` |
| Scope view | `.id`, `attribute`, `attributeWith`, `attributes`, `attributesIn` |
| Streamed edge view | `.edge`, `from()`, `to()`, `attribute`, `attributeWith`, `tailPort`, `headPort`, `tailPortWith`, `headPortWith`, `attributes(options)`, `attributesIn` (lookups need `try`) |
| Materialized edge view | `.edge`, `from()`, `to()`, `attribute`, `tailPort`, `headPort` (can't fail), `attributeWith`, `tailPortWith`, `headPortWith`, `attributes()` (no `deinit`), `attributesWith(options)` |
| Adjacency node view | The node view's calls plus `edges(.{ .direction })` and `edgeCount(.{ .direction })`; `mentions()` on partial results |
| Adjacency entry | `neighbor()`, `edge()`, `directions()` |
| Attribute view | `key()`, `value()`, `{f}`, `.resolved` |
| Value view | [Spelling, operands and joined text](IR_VALUES.md#spelling-operands-and-joined-text), `read(T)`, `readWith(T, options)`, `readAs(R)`, `readAsWith(R, options)` |
| Attribute and edge iterators | `next()`, `deinit()`, `peakBytes()`; the fixed (`In`) iterators add `shortfall()` and `scratchPeak()` |

`PartialGraph` calls are in the [partial API](#partial-api) table.

## Testing and benchmarks

```sh
zig build test-ir
zig build test-ir -Doptimize=safe
zig build fuzz-ir -Doptimize=safe -- --cases 10000 --seed 1
```

`test-ir` runs the IR tests and checks the exact output of every IR example.
`fuzz-ir` is a deterministic runner that generates and mutates inputs; it is not
coverage-guided. It covers complete and partial lowering, fixed storage, edge
expansion, adjacency, strict merging, query indexes, streaming and attribute
sessions. It compares direct and step-by-step results under random budgets,
checks adjacency against a separate scan of the edge array, injects memory and
work limits and cancellation, and checks undersized pools and leaks. Inputs and
limits are bounded so the run itself can't expand huge products. A failure
prints the seed, case number and input bytes; replay it with
`zig build fuzz-ir -Doptimize=safe -- --seed 1 --start N --cases 1`. Leave out
`-Doptimize` for Debug, or use `fast`. Generated inputs are UTF-8; UTF-16 and
UTF-32 are covered by the unit tests. Passing is evidence of robustness on those
inputs, not a security guarantee.

Benchmarks (add `-Doptimize=fast`; most also run with `safe` or `small`):

| Step | Measures |
| --- | --- |
| `bench-ir` | Lowering, streaming, materialization, attribute queries and value access |
| `bench-ir-pipeline` | Document-route time and peak memory by phase |
| `bench-ir-events` | Whole-route Document and event construction: time, live peaks and Arena capacity. Pass `-- --corpus /path/to/generated` to use your own files. |
| `bench-ir-event-sessions` | One-shot versus paused event construction: time, peak and final memory, allocations and credits |
| `bench-ir-fixed-events` | Fixed Document and event construction with exact, bounded and roomy reservations; counting is timed separately. Accepts `-- --corpus`. |
| `bench-ir-materialized` | Bulk attribute folding against compact edge queries |
| `bench-ir-sessions` | Direct and step-by-step materialization, budgets and memory |
| `bench-ir-lowering-sessions` | Direct, metered, cancellable and runtime-policy lowering against sessions; direct calls report no credit counts |
| `bench-ir-edge-sessions` | Direct and step-by-step edge streaming |
| `bench-ir-query-sessions` | Direct and step-by-step `hasEdge` and `contains` |
| `bench-ir-attribute-sessions` | Direct and step-by-step attribute access |
| `bench-ir-reads`, `bench-ir-custom-reads`, `bench-ir-enum` | Built-in and custom reads, allocation costs and enum matching strategies |
| `bench-ir-graphviz` | Graphviz numeric and enum reads compared with manual attribute lookup and conversion |
| `bench-ir-label-ports` | Retained labels with ports off and on, lookup cost, work and session size |
| `bench-ir-query-indexes` | Index build cost, memory and repeated queries |
| `bench-ir-partial` | Partial lowering and queries; `-- --attributes-only` for node and scope iteration |
| `bench-ir-partial-edges` | Partial streaming and folding |
| `bench-ir-fixed` | Fixed lowering: observed capacities, bounds and sessions (sizing and buffer allocation are not timed) |
| `bench-ir-fixed-queries` | Fixed query scratch: throughput, reservation against use, state sizes |
| `bench-ir-fixed-materialization` | Fixed materialization: reservations, build and sizing time, session budgets |
| `bench-ir-adjacency` | Adjacency build, traversal and memory |

Measured results are in [Performance](PERFORMANCE.md).

## Not available yet

- Event sessions for UTF-16 and UTF-32 input. One-shot
  [event construction](IR_CONTROL.md#build-from-events) and fixed one-shot
  event construction read them; sessions accept UTF-8 and ASCII.
- Record-shaped label ports and layout geometry
- Finding a node by name (`findNode`) in small steps
- Structured `tailPort()`/`headPort()` and value formatting in small steps
- Parsing a Document and lowering it under one shared budget (the event route
  already shares one)
- Full cgraph compatibility; see the [known differences](#default-and-update-rules)

See the [roadmap](ROADMAP.md).

## Examples

- [build_graph.zig](../examples/build_graph.zig): one-call parse, nodes and
  streamed edges
- [graph_attributes.zig](../examples/graph_attributes.zig): effective node
  attributes, defaults and implicit empties, and edge values
- [graph_values.zig](../examples/graph_values.zig): value spelling, operands and
  joined text
- [materialized_attributes.zig](../examples/materialized_attributes.zig):
  materialize once, then read edge attributes directly
- [graph_adjacency.zig](../examples/graph_adjacency.zig): walk the edges at each
  node
- [partial_graph.zig](../examples/partial_graph.zig): a partial graph from input
  with a syntax error, its edge colors as known/unknown answers, and its coverage

Examples for typed values, Graphviz attributes and labels are listed in
[Reading graph attribute values](IR_VALUES.md#examples). Examples for fixed
buffers and small steps are in
[Graph memory, small steps and events](IR_CONTROL.md#examples).

Run them with `zig build examples`. Each program is also installed in
`zig-out/bin/`.
