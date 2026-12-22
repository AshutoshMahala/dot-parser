# Roadmap

What is planned but not built yet. Plans can change. Features that already
exist are described in their guides; the ones that are not in 0.5.0 are marked
"unreleased" there.

## DOT

- **Feeding input in pieces.** Today the whole input must be in memory before
  parsing starts. This applies to markup too.
- **A total budget across calls.** Each `advance(n)` call has its own budget.
  If you keep calling it, keep your own running total for now.
- **Validation in small steps**, and DOT validation that can be cancelled.
  Markup validation can already be cancelled, but isn't counted in steps.
- **A ready-made "untrusted input" preset** for DOT, like the one markup has.
- **More event output.** [DOT events](EVENTS.md) (unreleased) work in one call
  for every encoding, and in sessions for UTF-8. Still to do: validation for
  your own event consumers, a document and events from the same parse, label
  and string checks through events (also when building the graph from
  events), and a pull-style API where you ask for the next event. Sessions for
  UTF-16 and UTF-32 are listed under [encodings](#encodings).

## Graph layer

The [semantic graph](IR.md) (unreleased) already finds unique nodes and
subgraph membership, resolves effective attributes, reads values as typed
data, streams or builds edges, works on unfinished files, runs in small steps
or in fixed memory, and can be built straight from parse events. Still to do:

- **Record labels.** [Label port lookup](IR_VALUES.md) supports Graphviz
  tables and cells. The `record` and `Mrecord` shapes still need a provider
  for record fields.
- **Building from events in small steps for UTF-16 and UTF-32.** Building
  from events works in one call for every encoding, and in small steps for
  UTF-8 and ASCII input.
- **One budget for building a document and then the graph.** Today these are
  two steps with separate budgets. Building from events already uses one
  budget for parsing, checking and building.
- **More in small steps:** finding a node by name (`findNode`), structured
  `tailPort()` / `headPort()` views, and formatting values.
- **Walking the edges at a node without building the edge list first**, and
  filtering those edges by attribute.
- **Closer Graphviz compatibility.** A few cases still differ from Graphviz on
  purpose, such as the edge `key` attribute. They are listed in
  [default and update rules](IR.md#default-and-update-rules), and each needs its
  own decision.

## Markup

The markup parser is a general, extensible base for HTML-like markup. Graphviz
labels are its first and most important use. HTML subsets, SVG, and custom
dialects such as XAML should be able to build on it without inheriting each
other's rules.

- **Checking only the values Graphviz reads as labels.** Today DOT checks every
  `<...>` value as a label. For example, an HTML-like port `n:<p>` has the
  value `p`, not an opening tag.
- **A third mode, `extended`**, next to `.graphviz` (the default) and
  `.structural`.
- **More optional rules.** Name rules and reference lists stay separate,
  independent choices. More lists, and a way to supply your own, are planned.
- **Dialects that parse differently.** Some dialects need different parsing,
  not just different checks. HTML's `<br>` with no closing tag is the usual
  example. The plan is an explicit, compile-time dialect rule on the same
  engine, described as a defined subset, never as full browser HTML. This still
  needs its own design.
- **More string integration.** [String checks](STRINGS.md) (unreleased) already
  run on chosen DOT and markup attributes. Still to do: one shared budget for
  DOT, its labels and its strings; string checks without a kept document, for
  example from events; string checks in DOT sessions and with fixed storage;
  choosing per markup attribute; suggested fixes that edit the original DOT or
  markup text; and helpers that select ranges across the parts of a joined
  value.
- **More of a partial markup document.** Partial DOT results (unreleased) keep
  the statements after an error; partial markup still keeps only the part
  before the first error. Keeping later markup with its gaps marked, and
  pausing and resuming label checks, are still to do.

## Checking labels inside DOT

- **Small steps and shared budgets.** Checking labels in small steps, with one
  budget for DOT and its labels. Label work would count against DOT's budget.
- **Fixed buffers** for checking every label during the DOT parse. Today that
  mode uses an allocator. Checking selected labels afterwards already supports
  fixed buffers.

## Encodings

One-call parsing of UTF-16 and UTF-32 is available since 0.5.0; see
[source encodings](ENCODINGS.md). It reads the original bytes without
converting them. Still to do:

- step-by-step sessions for these encodings, for DOT, markup and DOT events
- splitting the encoding check into small steps, so it can share a budget
- source excerpts for them in boxed output
