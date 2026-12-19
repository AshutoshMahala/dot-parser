# Bringing your own processor

The DOT parser finds every HTML-like `<...>` value and can hand each one to a
*processor* to check what is inside. The built-in processor is the markup
parser, `markup.Profile(...)`. You can bind your own instead, for example to:

- allow only your own tags and attributes
- check a different markup dialect
- add your own checks before or after the built-in ones

Processors are chosen at compile time. There is no plugin registry, and nothing
can be swapped while the program runs. In return, the compiler checks the
wiring and leaves out anything you don't use.

## Binding a processor

```zig
const Parser = dot.Profile(.{ .processors = .{ .markup = MyLabels } });

var bag = Parser.GrowableDiagnosticBag.init(allocator, .{});
defer bag.deinit();
var result = try Parser.parseAndValidate(allocator, source, bag.sink(), .{
    .markup = .{}, // your processor's Options
    .markup_resources = .{}, // your processor's ParseResources
});
defer result.deinit(allocator);
```

Everything else works as in [checking every label](LABELS.md#check-every-label-while-parsing):
one bag for DOT and your diagnostics, `result.dot`, `result.markup`, and
`result.documentValid()`.

Binding your processor turns checking on: DOT's `markup` setting defaults to
`.process`. If a caller sets `markup = .passthrough` or `.none`, DOT doesn't run
your processor during parsing. With `.passthrough` and `retention.markup`,
DOT can still run it later on
[labels you choose](EDITORS.md#check-chosen-labels-later-in-the-same-result).
See [turning checking on or off](LABELS.md#turning-checking-on-or-off).
Your processor's own settings don't need a `mode` field; that is just how the
built-in markup parser describes what it checks.

## What your processor must declare

The compiler checks that your processor type declares all of these:

| Declaration | Requirement |
| --- | --- |
| `Policies` | Its settings binding. See [giving your processor settings](#giving-your-processor-settings). |
| `Options` | Per-call options. The caller passes them as `.markup`. Every field needs a default value. |
| `prepare(options)` | Returns `Prepared`, or an error union with `Policies.Error`. Must not scan, allocate or call back. DOT calls it on every `parseAndValidate`, even when checking is off, so bad settings are always reported. |
| `Prepared.initWorkspace(allocator, resources)` | Returns a `Workspace`. Must not scan, allocate or call back; buffers grow later. DOT calls it only when `markup` is `.process` and label trees aren't kept (`retention.markup` off). |
| `Workspace.parseAndValidate(fragment, sink)` | Checks one value. Returns `InputError!Result`. |
| `Workspace.deinit()` | Frees the workspace's buffers. DOT calls it exactly once for each workspace it created, on every exit, including failures. |
| `Diagnostic` | Your diagnostic type. It must have a `span` field or a `span()` method. |
| `DiagnosticSink` | `dot.reporting.Sink(Diagnostic)` |
| `ParseResources` | Passed to `initWorkspace`. The caller supplies them as `.markup_resources`. Every field needs a default value. |
| `InputError` | Errors for bad fragment input, such as `markup.Fragment.Error`. DOT returns it from `parseAndValidate` if your processor returns it. |
| `console.Adapter` | Optional. Needed only if the caller uses `Parser.console` to print diagnostics. |

`Result` needs these members, with the same meaning as
[markup results](MARKUP.md#checking-many-fragments):

| Member | Meaning |
| --- | --- |
| `has_errors` | A `bool` field: errors were found in this value |
| `documentValid()` | The value was fully checked and has no errors |
| `stopped()` | A stop that isn't about the input: cancel, a memory or buffer failure, or the sink stopping or failing |
| `subtreeComplete()` | Optional. Whether the whole value was parsed into a tree, valid or not. DOT uses it for `result.subtreeComplete()`, `result.state()` and `result.markup.representation`. Without it, DOT counts a value as complete only when `documentValid()` is true. |

## Rules it must follow

1. **Report in original positions.** DOT passes each value as a
   [fragment](MARKUP.md#parsing-part-of-a-larger-file) with its offset in the
   DOT file. Turn every span you report (main, related, and fix spans) into an
   original position with `fragment.rebase(span)`, exactly once.
2. **Respect the sink.** After the sink returns `.stop` or an error, report
   nothing more and return. `stopped()` must then be true.
3. **Follow your own `on_error` setting.** DOT decides whether to check the
   next value only after you return.
4. **Never turn unsupported input into success.** Reporting it quietly is fine;
   treating it as checked is not.
5. **Keep results alive as long as promised.** A workspace result only needs
   to stay valid until the next call or the workspace's `deinit()`. An
   [owned result](#optional-owned-results) must stay valid until its own
   `deinit()`.

### Optional owned results

> **Available since 0.5.0.** Only needed for DOT's `retention.markup`, which
> [keeps label trees](EDITORS.md#keep-the-label-trees-from-a-dot-file) and
> checks chosen labels later. Processors without it work as before.

To let DOT keep each label's result, also declare:

| Declaration | Requirement |
| --- | --- |
| `CheckResult` | A result that owns its buffers. Same members as `Result`, including the optional `subtreeComplete()`, plus `deinit()` with no arguments. It may point into the unchanged source. |
| `Prepared.parseAndValidate(allocator, fragment, sink, resources)` | Checks one value and returns `InputError!CheckResult`. Don't return views into a workspace from here. |

- DOT takes ownership of each `CheckResult` and calls its `deinit()` exactly
  once.
- While `retention.markup` is on, DOT uses this call for every value and
  creates no workspace.
- The rules above still apply: report in original positions, and respect the
  sink.
- When checking chosen labels later, DOT calls `prepare` again with that call's
  options before it starts. It never swaps the processor bound at compile time.
- Without these declarations, `retention.markup = true` in the compiled
  settings is a compile error, and in per-call settings the call returns
  `error.MarkupRetentionUnsupported`.

### Optional port provider

A processor with [owned results](#optional-owned-results) can expose a
`pub const PortProvider` type for [IR port lookup](IR.md#resolve-label-ports).
The IR supplies the effective port name and selects the label operands.
The provider describes declarations in a single retained operand.
Use `dot.processor` for `Fragment`, `PortComparison`, `PortStep` and
`PortAvailability`.

| Provider member | Contract |
| --- | --- |
| `comparison` | Compile-time `.case_sensitive` or `.ascii_case_insensitive` over decoded scalars |
| `accepts_concatenation` | If true, the IR visits each markup operand in source order. Otherwise it only visits a standalone markup label. |
| `Context` | Use `void` for fixed rules. Otherwise supply `capture(*const Prepared) Context` for an immutable copy of the actual batch settings. |
| `init(*const CheckResult, Fragment, Context) Cursor` | Open a cursor on the retained result and its input. |
| `Cursor.step(*Cursor) PortStep` | Return `.pending` after one bounded advance, `.{ .declaration = .{ .id = id, .name = span } }` or `.{ .end = status }`. |
| `Declaration` and `declaration(*const CheckResult, u32) ?Declaration` | Return a borrowed view for an emitted ID. A null view for that ID is an error. |
| `Reader(comptime actual: dot.encoding.Actual) type` | Choose a logical reader whose `step()` returns `dot.logical.Step`. |
| `reader(comptime actual: dot.encoding.Actual, Fragment, Context) Fragment.Error!Reader(actual)` | Open it on the inner name fragment. The IR may replay the same name to confirm a hash match. |

Emit each declaration once with a stable ID local to this result. Name spans
are disjoint, in source order, aligned to code units and relative to the
operand's inner bytes. Exclude quotes. Invalid spans, failed reader admission
or unknown IDs return `error.InvalidPortProvider`. A decoding failure while
reading a name leaves the answer uncertain.

Finish with `.available` only when the entire search is trustworthy.
Use `.rejected` for a proven invalid label, `.incomplete` for missing evidence
and `.unsupported` for a mode you can't interpret. Earlier matches remain
provisional until the final status is known.

Use movable inline state without allocations or I/O. Keep initialization
and declaration lookup constant time. Each cursor and
reader step must make bounded progress so the caller can pause or cancel.
Never borrow a temporary prepared object in `Context`. The built-in
[Graphviz provider](../src/markup/ports.zig) and the small `Slots` processor in
[the tests](../tests/ir_label_ports.zig) show both comparison modes.

### Supporting other source encodings

> **Available since 0.5.0.** Only needed if the DOT profile reads
> [UTF-16 or UTF-32](ENCODINGS.md).

A processor that only declares the items above works with UTF-8 DOT files. To
check labels in other encodings, it also declares two functions that return
types:

| Declaration | Requirement |
| --- | --- |
| `withSourceEncodings(capabilities)` | Optional. Returns a version of your processor for the readers the DOT profile compiled in. |
| `forSourceEncoding(actual)` | Returns the processor that reads labels in one encoding. DOT also asks for the `.utf8` one. |
| `declared_source_encodings` | Optional. A `?[]const dot.SourceEncoding`, like the `source_encodings` option. DOT adds these readers to its own, as it does for `markup.Profile(.{ .source_encodings = ... })`. |

- DOT picks the encoding once for the file and uses the matching processor for
  every label. Nothing is swapped at run time.
- The processor for each encoding must use the same `Diagnostic`,
  `DiagnosticSink` and `CheckResult` types, so the DOT result has one fixed
  type.
- The returned processors don't need these two functions themselves.
- These functions only serve labels inside a DOT file. DOT has already chosen
  the reader and checked that the file is made of whole code units. DOT's own
  encoding check skips labels, so checking that a label's text is valid is up
  to your processor, with its own setting and diagnostics. Treat a byte order
  mark at the start of a label as content. For parsing markup on its own, use
  `markup.Profile(.{ .source_encodings = ... })`.

Without `forSourceEncoding`, a DOT profile that reads anything other than UTF-8
fails to compile.

## A starting point

The simplest way to meet all of this is to wrap the built-in markup parser and
add your own checks around it:

```zig
const MyLabels = struct {
    const Base = markup.Profile(.{});
    pub const Policies = Base.Policies;
    pub const Options = Base.Options;
    pub const Diagnostic = markup.Diagnostic;
    pub const DiagnosticSink = markup.DiagnosticSink;
    pub const InputError = markup.Fragment.Error;
    pub const ParseResources = struct {};
    pub const console = markup.console;

    pub const Prepared = struct {
        inner: Base.Prepared,
        pub fn initWorkspace(self: @This(), allocator: std.mem.Allocator, _: ParseResources) Workspace {
            return .{ .inner = self.inner.initWorkspace(allocator, .{}) };
        }
    };

    pub const Workspace = struct {
        inner: Base.Workspace,
        pub fn parseAndValidate(self: *@This(), input: markup.Fragment, sink: DiagnosticSink) InputError!markup.FixedFragmentResult {
            // Add your own checks here, reporting rebased spans.
            return self.inner.parseAndValidate(input, sink);
        }
        pub fn deinit(self: *@This()) void {
            self.inner.deinit();
        }
    };

    pub fn prepare(options: Options) Prepared {
        return .{ .inner = Base.prepare(options) };
    }
};
```

[custom_processor.zig](../examples/custom_processor.zig) is a runnable version
that also uses `ParseResources` to count the labels it checks.

A processor that doesn't wrap the markup parser needs its own diagnostic type,
its own result type with the members above, and, if you want console
output, its own `console.Adapter`.

## Giving your processor settings

A processor's settings use the same system as DOT and markup: compiled
defaults, with optional run-time changes. `dot.processor.PolicyBinding` builds
that from a *schema* you write:

| Schema member | Requirement |
| --- | --- |
| `Policy` | The settings a caller can pass. Fields are optional; `null` means "keep the default". |
| `Effective` | The fully resolved settings |
| `defaults` | An `Effective` value |
| `resolve(baseline, patch)` | Combines the defaults with a patch. No allocation, no side effects. |
| `check(effective, patch)` | Returns `.valid`, or `.invalid` with an `Issue`. No side effects. |
| `Error` | `error{}` if every combination is valid |
| `Check`, `Issue` | When nothing can fail, `Check` is `enum { valid }` or `union(enum) { valid }`. Otherwise `Check` is `union(enum) { valid, invalid: Issue }`, where `Issue` is an enum with an `asError()` method. |

`PolicyBinding(Schema, .{ .policy = patch, .runtime_policy = true })` takes two
options. `.policy` changes the compiled defaults; it is checked at compile time,
so an invalid one is a compile error. `.runtime_policy = true` lets each call
pass a patch, which `prepare` checks. The binding gives you `Options`,
`prepare`, `Error` and `validatePolicy` to use in your processor.

```zig
const Schema = struct {
    pub const Policy = struct { target: ?u8 = null };
    pub const Effective = struct { target: u8 };
    pub const defaults: Effective = .{ .target = '!' };
    pub const Error = error{};
    pub const Check = union(enum) { valid };
    pub fn resolve(baseline: Effective, patch: Policy) Effective {
        return .{ .target = patch.target orelse baseline.target };
    }
    pub fn check(_: Effective, _: Policy) Check {
        return .valid;
    }
};

const Marker = struct {
    pub const Policies = dot.processor.PolicyBinding(Schema, .{ .runtime_policy = true });
};
```

## Preparing settings for several processors

`dot.processor.PolicySet` prepares the settings of several named processors at
once. Sets can nest, for example DOT → markup → your own string checker. Each
run-time setting is checked once, before any work starts. A set with only
compile-time settings takes no space.

```zig
const Labels = markup.Profile(.{ .runtime_policy = true });
const Group = dot.processor.PolicySet(.{ .parser = Labels, .marker = Marker });
const App = dot.processor.PolicySet(.{ .dot = dot.Profile(.{}), .markup = Group });

const state = try App.prepare(.{ .markup = .{
    .parser = .{ .policy = .{ .validation = .{ .duplicate_attribute = .warning } } },
    .marker = .{ .policy = .{ .target = '?' } },
} });
const ready: Labels.Prepared = .{ .policies = state.markup.parser };
// Reuse `ready` without preparing again.
```

A set only prepares settings. It doesn't run processors or decide their order.
Your code calls each one, and `fragment.child(span)` keeps positions correct for
a value nested inside another.

## String checks

> **Unreleased.** Not in 0.5.0.

DOT and markup profiles also take `.processors.string`, for
[string checks](STRINGS.md#attribute-processing-in-dot-and-markup) on
attribute values. That slot takes a `string_processor.Profile(...)`; its
interface isn't a contract for other types. To add your own string rules, give
that profile a [custom validator](STRINGS.md#custom-validators).

## Limits

- During DOT parsing, label processing runs to completion. A profile with a
  bound processor has no step-by-step `Session`.
- Processors only see the inside of existing `<...>` values. They can't add new
  DOT name syntax or statements.
- Binding a processor doesn't sandbox it. It runs with the same access as the
  rest of your program.

## Examples

- [custom_processor.zig](../examples/custom_processor.zig): bind your own
  processor and pass it resources
- [composed_markup.zig](../examples/composed_markup.zig): the built-in processor
  bound the same way
- [attached_markup.zig](../examples/attached_markup.zig): owned results kept in
  the DOT result and checked later
- [string_processor.zig](../examples/string_processor.zig): a string checker
  bound to DOT and markup (unreleased)

Run them with `zig build examples`. Each program is also installed in
`zig-out/bin/`.
