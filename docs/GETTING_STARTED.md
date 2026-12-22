# Getting started

This guide takes you from an empty project to a program that parses a DOT
file, reports problems, and reads the result.

## 1. Add the package

The development version requires Zig 0.17.0.

```sh
zig fetch --save git+https://github.com/AshutoshMahala/dot-parser#main
```

This selects the development branch, which these docs follow. For the latest
tagged release, use `#v0.5.0` with Zig 0.16.0 instead. Anything these docs
mark as unreleased, including the move to Zig 0.17.0, isn't in that release.

The public API is [stable](DESIGN.md#api-stability) starting with 0.6.0. If
you're upgrading from 0.5.0, check the
[breaking changes](../CHANGELOG.md#unreleased) first. Once 0.6.0 is released,
use `#v0.6.0` to pin that API.

In your `build.zig`, import the `dot_parser` module into your program:

```zig
const dot_parser = b.dependency("dot_parser", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("dot_parser", dot_parser.module("dot_parser"));
```

The package has two more modules, imported the same way. You only need them
for these jobs:

- `markup_parser`, for HTML-like markup: to check labels like
  `label=<<b>Hi</b>>` ([Checking HTML-like labels](LABELS.md)), or to parse
  markup on its own ([Parsing markup on its own](MARKUP.md)).
- `string_processor` (unreleased), to check string values against exact
  matches, allowed lists or your own rules
  ([Standalone string checks](STRINGS.md)).

## 2. Parse and check

```zig
const dot = @import("dot_parser");

var bag = dot.GrowableDiagnosticBag.init(allocator, .{});
defer bag.deinit();

var result = dot.parseAndValidate(allocator, source, bag.sink(), .{});
defer result.deinit(allocator);

if (result.documentValid()) {
    const document = result.document.?;
    // ... read the document ...
}
```

Three things are going on here:

- **The bag** collects problems. The library never prints anything or returns
  error messages as strings. It hands each problem (a *diagnostic*) to the
  bag, and you decide what to do with them.
- **`parseAndValidate`** does two steps. *Parsing* checks that the text
  follows DOT's grammar and builds the document. *Validation* then checks
  rules that need the whole document, such as "a `digraph` uses `->`, not
  `--`".
- **`documentValid()`** is true when both steps succeeded. This is the one
  check most programs need.

`source` is a `[]const u8` with your DOT text. The library doesn't read files;
load the bytes however you like. **Keep `source` alive and unchanged while you
use the document**, because the document points into it rather than copying
it.

## 3. Show the problems

When `documentValid()` is false, the bag explains why. The built-in console
renderer prints each problem with the source line underneath:

```zig
for (bag.items(), 1..) |problem, number| {
    try dot.console.renderBoxed(problem, number, .{
        .source = source,
        .source_name = "graph.dot",
    }, writer);
}
```

For `digraph { a -- b }` this prints:

```text
┌─ Error 1: edge operator does not match the graph kind
│ graph.dot:1:13
│
│ 1 │ digraph { a -- b }
│   │ ───┬───     ^^ expected '->', found '--'
│   │    └──── the document is directed because of this keyword
│
│ Hint: change '--' to '->', or declare the document with 'graph'
│ Fix: replace '--' with '->' (one possible repair)
└─ E1 ─ [dot_parser:E.Validation.Operator.002]
```

To print the whole bag to stderr in one call, use `dot.console.printDiagnostics`
(unreleased); see [printing diagnostics](ERRORS.md#printing-diagnostics). You
can also read each diagnostic's fields yourself (its code, location and
suggested fix) to build your own output. See
[Errors and diagnostics](ERRORS.md).

## 4. Read the document

The document holds the statements in the order they were written. Each
statement is one of six kinds:

```zig
var statements = document.statements();
while (statements.next()) |statement| switch (statement) {
    .node => |node| {
        const name = document.nodeReference(node.reference).?.identifier;
        std.debug.print("node {s}\n", .{document.text(name)});
    },
    .edge => |edge| std.debug.print("edge using {s}\n", .{edge.operator.lexeme()}),
    .edge_chain => |chain| std.debug.print("chain of {d} edges\n", .{document.edgeLinkCount(chain) + 1}),
    .subgraph => |id| std.debug.print("subgraph #{d}\n", .{@backingInt(id)}),
    .assignment => |assignment| std.debug.print("{s} = {s}\n", .{
        document.text(assignment.key), document.text(assignment.value),
    }),
    .attribute_statement => |defaults| std.debug.print("{s} defaults\n", .{@tagName(defaults.target)}),
};
```

Names and values are stored as *ranges*: a start offset and a length inside
your source. `document.text(range)` returns those bytes exactly as written.

If you mostly care about edges, `document.edgeIterator()` is simpler. It
visits every edge, including each step of a chain like `a -> b -> c`:

```zig
var edges = document.edgeIterator();
while (edges.next()) |edge| {
    // edge.left and edge.right are each a node or a subgraph.
    if (edge.left == .node and edge.right == .node) {
        const from = document.nodeReference(edge.left.node).?.identifier;
        const to = document.nodeReference(edge.right.node).?.identifier;
        std.debug.print("{s} -> {s}\n", .{ document.text(from), document.text(to) });
    }
}
```

## 5. Get the real value of a name

`document.text` gives you the spelling, quotes and all. DOT lets you write the
same name in several ways, for example `sensor`, `"sensor"`, or
`"sen" + "sor"`. To get the actual value, decode it:

```zig
var buffer: [256]u8 = undefined;
const value = try document.decodeIdentifier(range, &buffer);
// `"sen" + "sor"` gives `sensor`
```

Or write it straight to a writer, with no buffer:
`try document.writeIdentifier(range, writer)`.

## 6. Or get the graph instead of the statements

> **Unreleased.** Not in 0.5.0.

The document is a record of what the file says. If you want the graph it
describes, with one node per name and edges to subgraphs expanded, ask the
optional [semantic graph](IR.md) to build it:

```zig
var result = try dot.ir.parse(allocator, source, .{ .diagnostics = bag.sink() });
defer result.deinit();
const graph = result.ir() orelse return error.GraphUnavailable;

// `a` and `"a"` are one node.
var nodes = graph.nodeIterator();
while (nodes.next()) |node| std.debug.print("node {f}\n", .{node.name()});

// `a -> { b c }` gives the edges a -> b and a -> c.
var edges = try graph.edgeIterator(.{});
defer edges.deinit();
while (try edges.next()) |edge|
    std.debug.print("edge {f} {s} {f}\n", .{ edge.from().name(), edge.edge.operator.lexeme(), edge.to().name() });
```

`dot.ir.parse` parses and checks the file first, so the bag gets the same
problems as in step 3. `ir()` is `null` when the file has errors or checking
stopped early. Ordinary parsing never builds this graph or allocates anything
for it.

## Where to go next

| You want to… | Read |
| --- | --- |
| read attributes, ports and subgraphs as written | [Reading a parsed graph](READING_DOCUMENTS.md) |
| get unique nodes, each node's final attributes, and individual edges | [Semantic graph](IR.md) (unreleased) |
| understand each result, or apply suggested fixes | [Errors and diagnostics](ERRORS.md) |
| accept common mistakes, add checks, or set limits for untrusted input | [Settings](POLICIES.md) |
| use an arena or fixed buffers, or parse with no allocator | [Memory](MEMORY.md) |
| check HTML-like labels | [Checking HTML-like labels](LABELS.md) |
| keep the finished part of a file that is still being typed | [Using it in an editor](EDITORS.md) |
| parse a little at a time, or cancel | [Parsing in small steps](EXECUTION.md) |
| build your own output straight from the parse | [DOT events](EVENTS.md) (unreleased) |

Every guide is listed in the [documentation index](README.md), and every
runnable example in the [README examples table](../README.md#examples).

## Examples

- [quick_start.zig](../examples/quick_start.zig): the program from the README:
  parse, show problems, list edges
- [parse_undigraph.zig](../examples/parse_undigraph.zig): parse, validate and
  print every kind of statement
- [diagnostics_demo.zig](../examples/diagnostics_demo.zig): print problems with
  the console renderer, with color when the terminal supports it
- [identifiers.zig](../examples/identifiers.zig): spelling versus decoded value
- [build_graph.zig](../examples/build_graph.zig) (unreleased): parse into a
  [semantic graph](IR.md), list its unique nodes and its edges, and print
  problems with `printDiagnostics`

Run them with `zig build examples`. Each program is also installed in
`zig-out/bin/`.
