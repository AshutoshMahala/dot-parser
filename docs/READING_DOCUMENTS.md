# Reading a parsed graph

A successful parse gives you a `dot.Document`. It is a faithful record of what
the file says, in the order it says it. This page shows how to read each part.

All the reading functions are cheap and allocate nothing. They return small
values that point into your source text.

| You want to… | Section |
| --- | --- |
| know the graph kind, name and encoding | [The document header](#the-document-header) |
| turn a name or value into text | [Names: spelling versus value](#names-spelling-versus-value) |
| visit every statement in order | [Statements](#statements) |
| read a node and its port | [Nodes and ports](#nodes-and-ports) |
| visit every edge, including chains and subgraph ends | [Edges](#edges) |
| read `key=value` pairs | [Attributes](#attributes) |
| walk subgraphs and what is inside them | [Subgraphs](#subgraphs) |
| compare or hash names without decoding them | [Comparing and indexing names](#comparing-and-indexing-names) (unreleased) |
| keep and read comments | [Comments](#comments) |
| get unique nodes or final attributes | [What you work out yourself](#what-you-work-out-yourself) |

## The document header

| Field | Meaning |
| --- | --- |
| `document.kind` | `.digraph` for `digraph`, `.undigraph` for `graph` |
| `document.strict` | `true` if the file starts with `strict` |
| `document.name` | The graph's name as a range, or `null` if it has none |
| `document.statementCount()` | Number of statements, including those inside subgraphs |
| `document.root_closed` | (unreleased) `true` once the parser has read the graph's closing `}`. Always `true` for a complete document. A [partial document](EDITORS.md#keep-the-finished-part-of-a-dot-file) can have gaps inside and still be `true`. |
| `document.source` | The source text the document points into |
| `document.source_info` | The source's encoding (`.encoding`) and whether it starts with a byte order mark (`.has_bom`). See [source encodings](ENCODINGS.md). |

Why `undigraph`? In this library "graph" means any graph, directed or not. So
the undirected kind needs its own name.

## Names: spelling versus value

Every name and value in the document is a *range*: a start offset and a length
in your source. There are two ways to turn a range into text:

- `document.text(range)` returns the exact spelling, including quotes.
- `document.decodeIdentifier(range, &buffer)` returns the actual value.
  `document.writeIdentifier(range, writer)` writes the value without a buffer.

| Written | `text` | Decoded value |
| --- | --- | --- |
| `sensor` | `sensor` | `sensor` |
| `"two words"` | `"two words"` | `two words` |
| `"sen" + "sor"` | `"sen" + "sor"` | `sensor` |
| `"say \"hi\""` | `"say \"hi\""` | `say "hi"` |
| `-01.50` | `-01.50` | `-01.50` (numbers stay text) |
| `<<b>bold</b>>` | `<<b>bold</b>>` | `<b>bold</b>` (outer brackets removed) |
| `東京` | `東京` | `東京` (bytes kept as they are) |

Decoding only undoes DOT's quoting. It does not turn `\n` into a newline,
expand HTML entities, or convert numbers. It also doesn't check that text is
valid UTF-8. That is an optional check in [settings](POLICIES.md#optional-checks).

Two more ways to read a value:

- **Its size first.** `try dot.identifier.decodedLen(document.text(range))`
  gives the decoded size for UTF-8 input. For other encodings, use
  `dot.identifier.ForEncoding(actual).decodedLen`.
- **One character at a time** (unreleased). `dot.identifier.LogicalReader(actual)`
  reads one name you choose, with each character's position in your source, a
  small fixed state and no buffer. Unlike decoding, it requires valid text in
  the source encoding, and it stops at an HTML-like part instead of returning
  its inside as text. See [logical readers](STRINGS.md#logical-readers).

To compare two names, or use them as keys, see
[comparing and indexing names](#comparing-and-indexing-names).

## Statements

`document.statements()` visits every statement in the order it was written.
Each one is a tagged union. You switch on its kind:

| You wrote | Kind | What it holds |
| --- | --- | --- |
| `a;` or `a [color=red];` | `.node` | `reference` (the node) and `attributes` |
| `a -> b;` | `.edge` | `left`, `operator`, `operator_range` (where the operator is written), `right`, `attributes` |
| `a -> b -> c;` | `.edge_chain` | `first` (the first edge) and `links` (the rest; see [Edges](#edges)) |
| `subgraph s { ... }` or `{ ... }` | `.subgraph` | the subgraph's id |
| `rankdir = LR;` | `.assignment` | `key` and `value` |
| `node [shape=box];` | `.attribute_statement` | `target` (`.graph`, `.node` or `.edge`), `keyword` (where the keyword is written) and `attributes` |

Statements inside a subgraph are in the same list. They come right after the
subgraph's own statement, so a simple loop never misses nested content. To
know which subgraph a statement is in, see [Subgraphs](#subgraphs).

## Nodes and ports

A node is stored as a small `NodeReference`. Ask the document for its parts:

```zig
const view = document.nodeReference(node.reference).?;
const name = document.text(view.identifier);
if (view.port) |port| {
    // `a:out` has port.first = "out"; `a:out:n` also has port.second = "n".
    _ = port.first;
    _ = port.second;
}
```

The parser records the port text only. It doesn't decide whether `n` is a
named port or a compass direction, because that depends on how the node is
defined elsewhere.

## Edges

`document.edgeIterator()` visits every edge in the file, in source order. A
chain `a -> b -> c` gives two edges: `a -> b`, then `b -> c`.

Each edge end is an `Endpoint`, which is either a node or a subgraph:

```zig
var edges = document.edgeIterator();
while (edges.next()) |edge| {
    switch (edge.right) {
        .node => |reference| {
            const node = document.nodeReference(reference).?;
            _ = node.identifier;
        },
        .subgraph => |id| {
            // `a -> { b c }`: the right end is a whole subgraph.
            const scope = document.scope(id).?;
            _ = scope;
        },
    }
    _ = edge.operator; // .directed (->) or .undirected (--)
    _ = edge.attributes; // shared by every edge of a chain
}
```

`a -> { b c }` is kept as one edge to a subgraph. It is **not** expanded into
`a -> b` and `a -> c`. You can expand it yourself by visiting the subgraph's
nodes (see [Subgraphs](#subgraphs)).

If you are walking statements and meet an `.edge_chain`, use
`document.edgeLinkCount(chain)` to count the edges after the first, and
`document.edgeLinks(chain)` to visit them.

## Attributes

Nodes, edges and attribute statements carry an `AttributeRange`. Turn it into
a list of key/value pairs with `attributeSlice`:

```zig
for (document.attributeSlice(node.attributes).?) |attribute| {
    const key = document.text(attribute.key);
    _ = key;
    try document.writeIdentifier(attribute.value, writer);
}
```

- Pairs keep their written order.
- Duplicates are kept. `[color=red, color=blue]` gives two pairs. Deciding
  which one wins is up to you.
- Several lists on one statement, like `a [x=1][y=2]`, become one list.
- Defaults are **not** applied. `node [shape=box]` is an
  `.attribute_statement`; nodes after it do not get a `shape` pair.

The [attributes example](../examples/attributes.zig) prints every pair in a
file.

## Subgraphs

Each subgraph written in the file gets its own id, a `ScopeId`. The whole
document is the *root* scope, `ScopeId.root`.

```zig
var scopes = document.subgraphs(); // every subgraph, in source order
while (scopes.next()) |scope| {
    const name = if (scope.name()) |range| document.text(range) else "(no name)";
    const parent = scope.parent().?; // the root has no parent
    _ = name;
    _ = parent;

    var edges = scope.edges(.direct); // edges written directly inside it
    while (edges.next()) |edge| _ = edge;
}
```

A scope can list four things, either `.direct` (only what is written directly
inside it) or `.recursive` (also what is inside nested subgraphs):

| Method | Lists |
| --- | --- |
| `scope.statements(mode)` | statements |
| `scope.subgraphs(mode)` | child subgraphs |
| `scope.edges(mode)` | edges |
| `scope.nodeReferences(mode)` | every place a node is mentioned |

Use `document.scope(id)` to look up a scope by id, and
`document.scope(.root).?` for the whole document.

To know which scope each statement is in while walking the full list, call
`nextScoped()` instead of `next()`:

```zig
var statements = document.statements();
while (statements.nextScoped()) |item| {
    // item.statement is the statement, item.scope the scope it is in,
    // and item.id the statement's id.
    _ = item;
}
```

Keep in mind:

- Two subgraphs with the same name get two different ids. They are not merged.
- `nodeReferences` lists every mention, so `{ a -> b; a }` mentions `a`
  twice. It is not a list of unique nodes.
- `cluster_` names have no special meaning to the parser.

See the [subgraphs example](../examples/subgraphs.zig) and the
[subgraph endpoints example](../examples/subgraph_endpoints.zig).

## Comparing and indexing names

> **Unreleased.** Not in 0.5.0.

`a`, `"a"` and `"a" + ""` name the same node. You can compare or hash their
values without decoding them into a buffer:

```zig
const same = try document.identifiersEqual(first_range, second_range);
const hash = try document.hashIdentifier(first_range);
```

- The document functions check that each range is one whole name inside the
  document, and read it in the document's encoding.
- For a name you have as UTF-8 bytes, use `dot.identifier.eql(a, b)` and
  `dot.identifier.hash(raw)`. They check that each one is a whole DOT name.
  `dot.identifier.ForEncoding(actual)` has the same functions for UTF-16 and
  UTF-32 text.
- In UTF-16 and UTF-32, a name hashes the same as its UTF-8 value, and a
  broken character gives `error.InvalidIdentifier`, as decoding does. In UTF-8,
  bytes that aren't valid UTF-8 are compared as they are, without an error.
- Equal names have equal hashes, but different names can have the same hash
  too, so compare the names after a hash match. Don't store hashes on disk,
  and don't rely on them against keys chosen by an attacker.
- Decoded names are compared exactly: no case folding, no Unicode
  normalization and no number conversion (`01` and `1` differ). `\n` stays two
  characters, as in decoding.
- The work grows with the length of the names and happens only when you call
  these functions. Nothing is cached in the document.

### Names already recognized by the parser

Names that come from the parser, through [events](EVENTS.md) or document
views, have already been checked. `fromName` uses them without checking the
spelling again:

```zig
// Default UTF-8 profile; dispatch on source_info.encoding for native input.
const first_name = document.nodeReference(document.nodes[0].reference).?.name();
const second_name = document.nodeReference(document.nodes[1].reference).?.name();
const first = dot.identifier.fromName(document.source, first_name);
const second = dot.identifier.fromName(document.source, second_name);
const hash = try first.hash();
const same = try first.eql(second);
```

- A `dot.Name` is an 8-byte handle (a start and a length) for a name the
  parser recognized. Document views give you one: `name()` on a node
  reference, `keyName()` and `valueName()` on an attribute pair, `firstName()`
  and `secondName()` on a port, and `recognizedName()` on a scope. You can keep
  these small handles and call `fromName` only when you need the value.
- `fromName(source, name)` returns a `dot.identifier.Parsed`: just the name's
  bytes, borrowed from `source`, with `hash()` and `eql()`. It doesn't
  allocate, decode or cache anything.
- A plain `Span`, including an unfinished
  [preview](EVENTS.md#unfinished-token-previews), is a different type, so you
  can't pass one by mistake. For a span you made yourself, use
  `try dot.identifier.check(source, span)`. It checks that the span is one
  whole name (not that it belongs to a document) and returns a `Name`.
- Keep the source alive, unchanged and in its original encoding. Using a name
  with another source, or building a `Name` or `Parsed` value by hand, breaks
  these rules, and the library can't always tell. It does check that a name
  lies inside the source, and panics if not, in every build. It can't notice
  a source of the same size that has changed, or the wrong encoding.
- Being recognized by the parser doesn't mean the text is valid Unicode. For
  UTF-16 and UTF-32, `hash()` and `eql()` still decode the text and return
  `error.InvalidIdentifier` for a broken character. For UTF-8, the bytes are
  used as they are.

For UTF-16 or UTF-32 input, use
`dot.identifier.ForEncoding(actual).fromName(source, name)` with the source's
encoding: `document.source_info.encoding`, or
`begin_document.source_info.encoding` with events. Both names given to `eql`
must use the same encoding. See
[indexing names from events](EVENTS.md#indexing-recognized-names).

## Comments

> **Available since 0.5.0.**

Comments are skipped by default. To keep them, turn on comment retention. The
parser then records where each comment is; it doesn't interpret or check them.

```zig
const Parser = dot.Profile(.{ .policy = .{
    .retention = .{ .comments = true },
    .limits = .{ .max_comments = 1000 }, // optional cap on kept comments
} });
var parsed = Parser.parseBorrowed(allocator, source, bag.sink(), .{});
defer parsed.deinit(allocator);
if (parsed.document) |document| {
    for (document.comments.?) |comment| {
        _ = comment.kind; // .slash_line, .block, or .hash_line
        _ = comment.span; // byte start and length in document.source
        _ = comment.raw(document.source); // with `//`, `/* */` or `#`
        _ = document.commentBody(comment); // without them, otherwise unchanged
        _ = comment.span.locate(document.source); // line and byte column
    }
}
```

- `document.comments` is `null` when retention is off, and an empty list when
  it is on but the file has no comments.
- Comments are listed in source order, separately from statements. They aren't
  attached to the statement next to them.
- `document.commentBody(comment)` works in any [source encoding](ENCODINGS.md).
  `comment.body(source)` does the same for UTF-8 only.
- Every comment is kept, wherever it is: before or after the graph, inside a
  header or attribute list, or between the parts of a joined name like
  `"a" /* note */ + "b"`.
- Nothing is copied, decoded or trimmed. A line comment's span stops before the
  line break; a block comment's span includes `/*` and `*/`. A `#` line is just
  a comment; it doesn't change line numbers.
- Text that only looks like a comment, inside quotes or an HTML-like value, is
  not a DOT comment. `<!-- ... -->` inside a label belongs to the markup parser.

**Settings.** With run-time settings, pass the same `.retention` in a call's
`.policy`, or in `.dot.policy` when checking labels. The `standard` and
`lenient` presets turn retention off. `parseAndValidate` keeps comments when
asked, but doesn't check them.

**When parsing fails**, there is no document by default. With
`retention.partial` also on, complete comments in the
[finished part](EDITORS.md#keep-the-finished-part-of-a-dot-file) are kept.
An unclosed `/*` is still a syntax error.

[Comment storage](MEMORY.md#comment-storage) covers sizing.

### Comments from the lexer

If you work with tokens directly, `dot.lexer.WithComments(.scalar)` (or
`(.block)`) also returns comments, as `comment_slash_line`, `comment_block` and
`comment_hash_line` tokens. `token.comment()` gives a `dot.Comment` for those,
and `null` for any other token. The ordinary `Lexer` and `For` still skip
comments.

- Each complete comment comes out exactly once, even while the lexer recovers
  from an error. An unclosed comment is reported as an error, not a token.
- A comment inside a joined name, like `"a" /* note */ + "b"`, comes out
  before the name's token. So the full token list **isn't sorted by position,
  and spans can overlap**. The comments on their own are in order, and
  skipping the comment tokens gives exactly the ordinary token list.
- This doesn't return whitespace or separators, so you can't rebuild the file
  exactly from the tokens.

## What you work out yourself

The document records the file. These questions need decisions that depend on
your program, so they are left to you:

- **Which nodes exist?** Decode node names and remove duplicates.
- **What are a node's final attributes?** Apply `node [...]` defaults and
  subgraph scoping in the order you need.
- **Which node pairs does `a -> { b c }` connect?** Walk the subgraph's
  `nodeReferences(.recursive)`.
- **What does a port mean?** Look at the node's shape or label.

(unreleased) The optional [semantic graph](IR.md) answers the first three for
you: it merges nodes by name, applies defaults and later statements to find
each attribute's value, and expands edges to subgraphs when you ask.

## Unfinished files

By default, a failed parse returns no document. Editors can keep the finished
part of a DOT file after an error. See
[Using it in an editor](EDITORS.md#keep-the-finished-part-of-a-dot-file).

## Lifetimes

- Keep the source text alive and unchanged while you use the document or any
  view from it.
- If you reuse the document's storage for another parse, earlier documents and
  views from that storage become invalid.
- A finished document is read-only. Several threads may read it at once.

[Memory](MEMORY.md) covers ownership in detail.

## Examples

- [identifiers.zig](../examples/identifiers.zig): spelling versus decoded value,
  joined strings, numbers and non-ASCII names
- [attributes.zig](../examples/attributes.zig): attribute lists, defaults and
  assignments
- [edge_chains.zig](../examples/edge_chains.zig): chains and the edge iterator
- [ports.zig](../examples/ports.zig): reading ports
- [subgraphs.zig](../examples/subgraphs.zig): scopes, direct and recursive views,
  and `nextScoped()`
- [subgraph_endpoints.zig](../examples/subgraph_endpoints.zig): edges whose end
  is a subgraph
- [comments.zig](../examples/comments.zig): keeping comments and reading their
  positions
- [string_processor.zig](../examples/string_processor.zig) (unreleased): among
  other string checks, `dot.identifier.LogicalReader` reading `"Sea" + "ttle"`
  as `Seattle`

Run them with `zig build examples`. Each program is also installed in
`zig-out/bin/`.
