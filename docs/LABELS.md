# Checking HTML-like labels

Graphviz lets you write labels in a small HTML-like language:

```dot
digraph {
    a [label=<<b>Bold</b> and <i>italic</i>>];
}
```

This page shows how to check what is inside those labels while you parse DOT
files. To parse HTML-like markup without DOT, see
[Parsing markup on its own](MARKUP.md).

To check ordinary string values, in DOT or in markup attributes, see
[string checks](STRINGS.md#attribute-processing-in-dot-and-markup)
(unreleased). They are off unless you turn them on, and can share the same
diagnostic bag as label checking.

> **Available since 0.4.0.** Label checking and the `markup_parser` module
> are included in the package.

## What happens by default

The DOT parser always finds where a `<...>` value ends, the same way Graphviz
does: by counting `<` and `>` until they balance. These values can appear
anywhere a name can, not just in `label`. What happens next depends on the
`markup` setting:

| `markup` | What happens | It is the default when… |
| --- | --- | --- |
| `.passthrough` | The value is kept exactly as written. Nobody looks inside, so `label=<<b>Bold</i>>` parses without complaint. | no label checker is bound |
| `.process` | A label checker checks what is inside. | a label checker is bound |
| `.none` | HTML-like values are reported as [unsupported](ERRORS.md#unsupported-is-not-invalid). | never |

So to check labels, bind a label checker, as shown below. Checking is then on
automatically.

The `markup` setting decides **whether** labels are checked. The label
checker's own settings decide **how**, through its [mode](MARKUP.md#two-modes):

- In 0.4.0 the built-in checker uses `.structural`: tags must match and
  attributes must be well-formed.
- Since 0.5.0 it defaults to `.graphviz`, which also checks
  [Graphviz's tags and attributes](MARKUP.md#graphviz-vocabulary) and matches
  tag names ignoring ASCII case.
- Graphviz mode also checks where content may go (a `TD` only inside a `TR`,
  for example), attribute values and named references (unreleased). It doesn't
  check colors, fonts, image files or layout.

Neither mode is a browser HTML parser. Checking every label while parsing
covers **every** `<...>` value, not only labels. To check only labels, pick
them yourself, as shown [below](#check-the-labels-you-choose).

## Two ways to check labels

| | Check every label while parsing | Check the labels you choose, afterwards |
| --- | --- | --- |
| How | Add a label checker to your DOT profile | Parse DOT, then pass selected values to the markup parser |
| Which values | Every `<...>` value in the file | Only the ones your code picks, such as `label` |
| Diagnostics | One bag for DOT and labels together | Your choice of bag, separate from DOT's |
| Label trees | Thrown away by default; [can be kept](#keeping-label-trees) | Kept, if you want them |
| Memory | Allocator | Allocator or fixed buffers |
| Best for | "Is this whole file OK?" | Tools that need control or the parsed labels |

Both report errors at their real line and column in the DOT file.

## Check every label while parsing

Give your DOT profile a label checker. Every HTML-like value is then checked
during the same parse:

```zig
const dot = @import("dot_parser");
const markup = @import("markup_parser");

const Parser = dot.Profile(.{
    .processors = .{ .markup = markup.Profile(.{}) },
});

var bag = Parser.GrowableDiagnosticBag.init(allocator, .{});
defer bag.deinit();
var result = try Parser.parseAndValidate(allocator, source, bag.sink(), .{});
defer result.deinit(allocator);

if (!result.documentValid()) {
    const locations = try allocator.alloc(dot.location.Location,
        try Parser.console.locationCapacity(bag.items()));
    defer allocator.free(locations);
    try Parser.console.renderBoxedList(bag.items(), 0, .{ .source = source }, locations, writer);
}
```

The result has two parts:

- `result.dot`: the ordinary DOT result, including the document. You still get
  the DOT document even when a label is wrong.
- `result.markup`: a summary of the labels: whether checking was on
  (`requested`), how many labels were checked (`visited`), how many were fine
  (`valid`), and whether every label was reached (`complete`).

`result.documentValid()` is true when the DOT is valid and every label was
checked and is fine. A file with no labels counts as fine.

If checking is off (`.passthrough` or `.none`), `documentValid()` only reflects
the DOT and says nothing about the labels. `result.markup.requested` is then
`false`, and `result.markup.allValid()` is also `false`, because nothing was
checked. Look at `requested` before relying on `allValid()`.

Each label is checked as soon as the parser has read the whole value, before it
reads any further. A value cut off by the end of the file isn't checked.
Everything runs in your thread, and your source is never copied.

Errors inside labels look like any other error, at their place in the DOT file:

```text
┌─ Error 1: repeated attribute name on one element
│ example.dot:1:39
│
│ 1 │ digraph { a [label=<<FONT COLOR='red' COLOR='blue'>Hello</FO…
│   │                           ──┬──       ^^^^^ same name as the earlier attribute
│   │                             └──── first attribute with this name
│
│ Hint: keep one attribute with the intended value, or change the duplicate-attribute policy
└─ E1 ─ [markup_parser:E.Validation.Attribute.006]
```

`parseAndValidate`'s last argument groups options for each side:

| Option | What it holds |
| --- | --- |
| `.dot` | The ordinary DOT options: run-time `.policy`, size hints in `.parse`, validation scratch in `.validation`, `.cancellation` |
| `.markup` | The label checker's options, such as a run-time `.policy` |
| `.markup_resources` | Resources for the label checker, such as `.scratch_allocator` |

### Turning checking on or off

Checking is on as soon as a label checker is bound. To bind one but keep
checking off, set `markup` in the DOT policy:

```zig
const Parser = dot.Profile(.{
    .policy = .{ .markup = .passthrough }, // bound, but not checked
    .processors = .{ .markup = markup.Profile(.{}) },
});
```

- **Presets don't change it.** Using `dot.presets.standard` or
  `dot.presets.lenient` keeps checking on. Set `markup` yourself to change it.
- **Per call.** With `.runtime_policy = true` on the DOT profile, each call can
  choose: `.dot = .{ .policy = .{ .markup = .passthrough } }` turns checking off
  for that call, and `.process` turns it back on. Each call starts again from
  the profile's compiled settings.
- **Off means not run.** When checking is off, the label checker isn't called
  and sets up no buffers. Its settings are still checked before parsing
  starts.
- **The checker's own settings are separate.** Turning checking on or off never
  changes them. To change them per call (`.markup = .{ .policy = ... }`), the
  label checker's profile needs `.runtime_policy = true` too.
- **`.process` needs a checker.** Without a bound label checker, `.process` in
  the compiled settings is a compile error. In per-call settings, the call
  returns `error.MarkupProcessorRequired` before reading any input.

Good to know:

- DOT and label settings are separate. Give each its own limits, as in the
  [composed example](../examples/composed_markup.zig).
- If DOT collects errors (the default), a bad label doesn't stop the rest of
  the file being checked. If DOT is set to fail fast, it stops after the first
  bad label, once that label has been fully checked.
- Label findings arrive when the parser reaches each label, before DOT's
  validation findings. See [order of diagnostics](ERRORS.md#order-of-diagnostics).
- This mode runs to completion. It can't run in [small steps](EXECUTION.md) yet.
- The checker reuses one set of buffers for all labels. That avoids thousands
  of small allocations, but the buffers stay as big as the largest label until
  the parse ends. [Kept label trees](EDITORS.md#keep-the-label-trees-from-a-dot-file)
  each have their own buffers instead.

### Keeping label trees

> **Available since 0.5.0.**

With `retention.markup = true`, the result keeps each checked label's tree
instead of throwing it away:

- **Editors** can keep the trees, or queue chosen labels and
  [check them later](EDITORS.md#check-chosen-labels-later-in-the-same-result)
  as part of the same result. See
  [Using it in an editor](EDITORS.md#keep-the-label-trees-from-a-dot-file).
- **The graph layer** (unreleased) can hand you the kept tree for an
  attribute value, such as a node's effective `label`. With
  `markup.Profile(.{ .ports = true })` it can also follow an edge port such as
  `a:p` to the table cell that declares it. See
  [graph attribute values](IR_VALUES.md) and
  [label port eligibility](MARKUP.md#label-port-eligibility).

Keeping trees needs a label checker that can hand over results it owns. The
built-in `markup.Profile` can. With [your own checker](CUSTOM_PROCESSORS.md#optional-owned-results)
that can't, `retention.markup = true` in the compiled settings is a compile
error, and in per-call settings the call returns
`error.MarkupRetentionUnsupported`. Without any bound checker, it is treated
like `.process`: a compile error, or `error.MarkupProcessorRequired`.

## Check the labels you choose

For more control, parse the DOT first, then check the values you pick:

```zig
const Labels = markup.Profile(.{ .policy = markup.presets.untrusted });
const ready = Labels.prepare(.{}); // prepare once, reuse for every label

labels: for (document.attributes) |attribute| {
    if (!std.mem.eql(u8, document.text(attribute.key), "label")) continue;

    // A value can join several parts with `+`, so look at each part.
    var parts = try dot.identifier.parts(source, attribute.value);
    while (parts.next()) |part| {
        if (part.form != .html) continue;
        var checked = try ready.parseAndValidate(allocator, try part.fragment(source), bag.sink(), .{});
        defer checked.deinit();
        // checked.parse.document is this label's tree, if it parsed.
        if (checked.shouldStop(.collect)) break :labels; // stop the whole batch
    }
}
```

- `dot.identifier.parts` splits a value like `<<b>x</b>> + " text"` into its
  parts. `part.form` is `.html` for `<...>` parts.
- `part.fragment(source)` remembers where the part sits in the DOT file, so
  errors point at the right place.
- `checked.shouldStop(...)` says whether to stop checking labels
  **altogether**. It is true after a cancel, a full bag, or a memory or buffer
  failure, so break out of every loop, not just the inner one. Pass
  `.fail_fast` instead of `.collect` to also stop at the first label with
  errors.

Other ways to run each check:

- To avoid allocating for every label, use one reusable
  [workspace](MARKUP.md#checking-many-fragments).
- To use fixed buffers instead of an allocator, call
  `ready.parseAndValidateIn(...)`.

The table of result fields is in
[checking many fragments](MARKUP.md#checking-many-fragments).

## Use your own checker

Instead of `markup.Profile(...)`, you can bind your own label processor, for
example one for a different dialect or an application-specific vocabulary.
See [Bringing your own processor](CUSTOM_PROCESSORS.md).

## Not available yet

- Automatically picking the values Graphviz treats as labels, instead of every
  `<...>` value
- Checking labels in small steps, or with one budget for DOT and its labels

See the [roadmap](ROADMAP.md).

## Examples

- [composed_markup.zig](../examples/composed_markup.zig): check every label
  while parsing, with one bag
- [delayed_markup.zig](../examples/delayed_markup.zig): check only `label`
  values after parsing
- [attached_markup.zig](../examples/attached_markup.zig): queue chosen labels,
  check them later and keep their trees in the same result
- [graph_markup.zig](../examples/graph_markup.zig): read the kept label trees
  through the graph layer (unreleased)
- [graph_label_ports.zig](../examples/graph_label_ports.zig): follow an edge
  port to the table cell that declares it (unreleased)
- [custom_processor.zig](../examples/custom_processor.zig): bind your own label
  checker

Run them with `zig build examples`. Each program is also installed in
`zig-out/bin/`.
