# Why it works this way

This page records the main design decisions and the reasons for them. It is
for anyone who wonders "why does it do that?", and for contributors deciding
whether a change fits.

Some sections end with tags such as `R-MEM-004`. Comments in the source code
use these tags to point back here. Plans that aren't built yet are in the
[roadmap](ROADMAP.md).

## What the library is for

### A parser, not a graph library

The parser hands back DOT's own structure. It doesn't lay out graphs, doesn't
depend on any graph library, and doesn't convert into a node-and-edge model.
The optional [graph layer](#the-graph-layer) (unreleased) is a separate step
on top, and ordinary parsing never runs it.

**Why:** people want very different things from a DOT file: a layout engine, a
linter, a formatter, a converter into their own types. A parser built around
one graph model makes everyone else convert twice. Building a graph is a
separate layer that can sit on top.

Tags: R-FUNC-003

### Record what was written; don't interpret it

Defaults are not applied. `a -> { b c }` is not expanded into edges. Repeated
subgraphs are not merged. Numbers stay text. Duplicate attributes are kept.
Ports are not resolved. This is what the parser and its `Document` do; the
optional [graph layer](#the-graph-layer) (unreleased) applies DOT's rules only
when you call it, and still keeps edge sets compact.

**Why:** three reasons.

- **Safety.** `{ a b c } -> { d e f }` is one statement but nine edges.
  Expanding eagerly lets a small hostile file use huge amounts of memory.
- **Correctness.** In DOT every value is a string, and Graphviz interprets it
  differently per attribute. Guessing here would be wrong for some users.
- **Tools.** Linters and formatters need what the author wrote, not a
  processed version.

### Parsing and validation are separate steps

Parsing checks the grammar and builds the document. Validation checks rules
about the finished document, such as "a `digraph` uses `->`". You can validate
later, or validate again with different settings.

**Why:** a tool often wants to keep a document that breaks a rule, so it can
show or fix it. Each check also costs time, and different users want
different checks. "Validation finished" and "the document is valid" are kept as
separate facts.

Tags: R-FUNC-008

### Both edge operators always parse

`digraph { a -- b }` parses successfully. Validation then reports the wrong
operator, as an error by default.

**Why:** a wrong operator is a common, local mistake. Rejecting it while
parsing would throw away the whole document and the chance to suggest the
one-character fix. Settings can downgrade it to a warning, or read the operator
as the correct one.

### Bytes in, nothing else

The core takes a byte slice. It doesn't open files or use the OS, threads,
environment variables, global setup or standard output. The parsers never use
floating point; the graph layer produces an `f32` or `f64` only when you ask
for one (unreleased). Nothing in the input is ever run or fetched. The one
exception is the optional `printDiagnostics` helper (unreleased): when you
call it, it writes to standard error through the `Io` you pass in.

**Why:** the same code has to run on a microcontroller, in WebAssembly and on a
server. How to read files, which paths are allowed and how big files may be are
decisions for the application. It also keeps the attack surface small.

Tags: R-MOD-003, R-PORT-001

### Text is bytes, not checked Unicode

In UTF-8 input, the default, names can contain any byte from 0x80 to 0xFF and
are kept exactly. Checking the encoding is optional and off by default, in
every encoding. Nothing is normalised or converted. Columns count bytes.

UTF-16 and UTF-32 input only has to be made of whole code units.
DOT's encoding check skips the inside of HTML-like labels; the label checker
checks those with its own setting.

**Why:** real DOT files aren't always valid UTF-8, and Graphviz accepts them.
Checking would cost every user, even those who don't need it. Keeping bytes
exact also keeps every error position exact. UTF-16 and UTF-32 follow the same
rule. The parser needs whole code units to find its way, and that is only a
length check. Whether each one is valid is the same optional check as for
UTF-8. Labels are left to the label checker so that a bad character there is
reported once, under the setting for labels.

Tags: R-PORT-006

### Other encodings are read as they are

> **Available since 0.5.0.**

UTF-16 and UTF-32 readers are chosen at compile time. They read the original
bytes; nothing is converted to UTF-8 first. A byte order mark or the
`.encoding` call option picks the reader for a file. Without either, the
library doesn't guess.

**Why:**

- Converting first would mean allocating a copy and keeping a map from the copy
  back to the file. Reading in place keeps every position, length and limit in
  the original bytes, with no extra memory.
- Readers you don't choose aren't compiled in, so a UTF-8 program carries no
  extra code and behaves exactly as before.
- Guessing from patterns of zero bytes can be wrong, and a wrong guess shows up
  as confusing syntax errors. A byte order mark is a clear signal; otherwise
  the caller says which encoding it is.
- An explicit `.encoding` wins over a byte order mark, because the caller knows
  their data. Conflicting signals aren't settled by guessing.
- One reader is chosen for the whole file, and labels inside it use the same
  one, so a file never mixes encodings.

## Memory

### You provide all memory

Every operation that needs memory is given an allocator or buffers. There is no
global allocator. A fixed-buffer mode works with no allocation at all, and
fails clearly when a buffer is too small. The design supports three lifetimes:
temporary scratch, one document, and longer-lived data.

**Why:** embedded targets may have no heap, servers want arenas, and only the
caller knows how long things must live. Most other DOT parsers (pydot,
graphlib-dot, Gonum's) build their language's usual objects for convenience.
This one is meant to sit underneath other code, so it stays out of the way.

Tags: R-MEM-001, R-MEM-002, R-MEM-003

### Results point into your source

Names are ranges into your source text, not copies. Every piece of text is
either borrowed from your input or stored in memory you supplied.

**Why:** no copying means no allocation and less work. The cost is that your
source must outlive the document. Because a finished document is never
changed, several threads can read it at once.

Tags: R-MEM-004, R-CON-003

### Flat lists instead of pointer trees

The document is a set of flat arrays indexed by integers. Rarer features
(ports, chains, subgraph edge ends) live in their own arrays.

**Why:** freeing a document is a handful of frees, or one arena reset, never a
walk over every node. A 32-bit index is half the size of a pointer and stays
valid when the data is copied. Keeping rare features separate means a plain
node reference stays 8 bytes, so simple files don't pay for features they don't
use.

Tags: R-MEM-005, R-MEM-006

### Store offsets; work out lines and columns only when needed

A position is a byte offset and a length: 8 bytes. Line and column are
calculated only when something is displayed. Offsets are 32-bit, which limits
input to 4 GiB.

**Why:** tracking line and column for every byte costs about a fifth of the
scanning time and makes every record bigger, yet most positions are never
shown. 32-bit offsets halve the size of every position, and 4 GiB is far
beyond any realistic DOT file.

Tags: R-MEM-008

## Safety and predictability

### No recursion, one pass when parsing

The parser is a loop with its own bounded stack. It never backtracks, rescans
input, or expands anything.

**Why:** deeply nested input can't overflow the call stack, and hostile input
can't make *parsing* do slow, quadratic work. Parsing cost grows roughly in step
with the size of the input.

This is a property of parsing, not of everything. Optional validation checks
have their own costs: the encoding check is another pass over the input, and
the repeated-attribute check sorts each statement's keys. Limits are also off by
default. So the library *supports* safe handling of untrusted input, but you
still choose the budgets. See [untrusted input](POLICIES.md#untrusted-input).

Tags: R-PERF-001, R-PERF-002, R-SEC-003

### Running out of room is not a syntax error

Every limit is visible and tested. Hitting one gives `resource_exhausted` or
`storage_failure`, naming what filled up. It never gives `invalid_syntax` and
never crashes.

**Why:** "your file is wrong" and "my buffer is too small" need completely
different fixes. The caller must be able to tell them apart.

Tags: R-ROB-002

### Same input, same result

There is no global mutable state; each parser owns its own state. The document
keeps source order. Diagnostics come in a fixed, repeatable order, but they are
**not** sorted by position across the whole run:

- Each step reports in its own order. Validation, for example, reports in
  source order.
- Steps run one after another. `parseAndValidate` reports parse findings first,
  then validation findings.
- With label checking during parsing, each label's findings appear when the
  parser reaches that label, before any DOT validation findings. So a DOT
  finding early in the file can appear after a label finding later in the file.

Nothing depends on hash order, locale or timing.

**Why:** reproducible output and tests, and many parsers can safely run in
parallel. Sorting everything by position would mean holding back findings until
the end, which costs memory and delays reporting. Callers who want a sorted list
can sort the bag by `span`.

Tags: R-ROB-003, R-PORT-005

## Errors

### Errors are data

Each operation returns a small outcome value for your control flow. The
details go to a diagnostic destination you own. Whether delivery worked is a
third, separate fact. The library never prints unless you call a printing
helper, never exits, and doesn't use Zig errors for bad input.

**Why:** Zig error values can't carry details like where the problem is and
what was expected. A library that prints takes control of output away from you.
Keeping the three facts separate means a broken log destination can't hide a
syntax error, and an empty bag can't be mistaken for success.

Tags: R-FUNC-005, R-DIAG-003

### Collect errors by default; no partial document unless you ask

After a syntax error the parser skips to the next `;` or `}` and keeps looking.
It stops where there is no safe place to continue, such as an unclosed quote
or comment. By default a failed parse returns no document at all. DOT and markup
can keep the finished part, but only when you ask (see
[partial documents for editors](#partial-documents-for-editors)).
`.fail_fast` is available, and removes the recovery code when chosen at compile
time.

**Why:** seeing every problem at once is much more useful in an editor or CI.
A partial document could look valid to code that doesn't check carefully, so
it is never the default. An unclosed quote has already swallowed the rest of
the file, so there is nowhere safe to resume.

Tags: R-FUNC-007

### Unsupported is not invalid

Input that uses a feature you turned off gets its own outcome,
`unsupported_feature`, never `invalid_syntax`.

**Why:** telling a user their valid file is "invalid" sends them to fix the
wrong thing. How it is reported can be changed, but it is never treated as
success.

Tags: R-MOD-006

### Structured error codes

Codes like `E.Syntax.Grammar.003` follow the Waddling Diagnostic Protocol
(WDP), pinned to version 0.1.0-draft. They are grouped by the kind of problem
(`Syntax`, `Validation`, `Resource`, `Profile`), not by source file. One code
means one condition; where it happened goes in the details. Message text and
the console renderer are optional. Tests check that codes are unique and
consistent.

**Why:** grouping by problem lets users filter, say, every syntax error at
once, and moving code between files doesn't change any code. Grouping by
module would split one user-visible problem between "lexer" and "parser"
codes. Small devices can leave out message text entirely.

Tags: R-DIAG-001, R-DIAG-004, R-DIAG-005, R-DIAG-006

### Fixes are suggestions

A diagnostic can carry a typed edit marked `machine_applicable` or `maybe`. The
library never applies it.

**Why:** a likely repair is not proof of what the author meant. The tool or the
user decides.

## Configuration

### One typed policy, fixed at compile time by default

All behaviour lives in one typed `Policy`. It is compiled in by default.
Runtime changes are opt-in per profile, and accept the same fields and values.
Presets are ordinary policy values. Combinations that make no sense fail the
build. Every mode uses the same single grammar engine.

**Why:** a compile-time policy lets the compiler drop features you don't use:
the other scanner, the recovery code, the cancel checks. That makes "you don't
pay for what you don't use" real, and each such claim must name what
disappears (code, branches, state or memory). Rejected alternatives: boolean
flags, string-keyed options, and a separate lenient parser, since two grammars
drift apart.

Tags: R-ARCH-001, R-MOD-007, R-PERF-005

### Leniency is opt-in, counted and warned

Three mistakes that Graphviz rejects can be accepted: a stray `;` (`a;;`), a
long operator (`-->`, or `---` when no number follows), and a lone `-`. They
are rejected by default; the lenient preset accepts them with warnings. Every
accepted mistake is counted, even when accepted quietly. `a---1` is not one of
them: Graphviz reads it as `a -- -1`, and so does this library. The default
preset is called `standard`, because `strict` is already a DOT keyword.

**Why:** these are common in hand-written files, but accepting them silently
would hide real mistakes. A lone `-` takes its direction from the written
`graph`/`digraph` keyword, never from a guess.

### "undigraph", not "graph"

The undirected kind is called `undigraph`. A third kind, `generic`, allows both
operators.

**Why:** in this library "graph" means any graph. The written keyword is kept
as written; settings can choose a different *effective* kind without changing
the document.

## Execution

### Work is measured in credits, not time

Step-by-step sessions are optional. One credit is one tiny step: one byte
looked at, one grammar step, or one item added. A session pauses when its
budget runs out and resumes exactly where it stopped. Cancelling is a callback
you provide, checked between steps; with `cancellation_interval` (unreleased)
it is checked at most that many steps apart instead of between every step. Parser
sessions only use fixed buffers. The same state machine runs both one-call
parsing and sessions.

**Why:** a clock isn't available on bare metal and isn't repeatable. Credits
are predictable and testable: the result is the same however the budget is
split. Allocation and your callbacks are outside the parser's control, so they
aren't metered. Fixed buffers are required because growing a list could copy a
lot of data in what should be one small step. Calling the cancel callback
costs time on every check; the interval lets you trade a slower response to a
cancel for fewer calls. The default of 1 still checks between every step.

Tags: R-MOD-010

### The scalar scanner is the default

There are two scanners with identical results. Scalar reads one byte at a
time. Block reads 64-byte blocks with vector instructions.

**Why:**

- End to end, scalar parses ordinary input faster, both in one call and in
  sessions with normal budgets.
- It has smaller state and less code, and it doesn't rely on vector
  instructions, so it doesn't slow down on targets without them, such as
  wasm32.
- Block is faster on long runs, such as very long names and labels, and at
  tiny session budgets, so it stays an option.
- Scalar is the reference that block is tested against.

See [two scanners](EXECUTION.md#two-scanners) for how to choose, and
[Performance](PERFORMANCE.md) for measurements.

### One event contract builds the document or consumer-defined output

The grammar emits the same events to our document builders, the sizing sink or
a consumer you provide. All use `onEvent` and an `onAbort` that can't fail;
there is no separate builder protocol or translation layer.
[DOT events](EVENTS.md) (unreleased) describe that contract. Pool indices,
reservations and saved scope state belong to the builder, not to the events.
Because the consumer is chosen at compile time, builders can inline event
handling and skip statement-begin notifications they don't need, with no
run-time observer layer.

**Why:** one grammar can then feed every builder: allocator-backed, fixed
buffers, and the counting pass behind `measure`. A consumer might act before a
later error is found, so it needs an abort signal to throw away staged work.
That is how ordinary parsing avoids returning a partial document. With partial
results on, the builder instead keeps what was finished when the
abort comes. Public events also bracket tentative statements with commit/abort,
so a collecting consumer can retain later statements without buffering an
entire large attribute list before receiving it.

Tags: R-MOD-011

### Early names and previews are opt-in, and never guess

> **Unreleased.** Not in 0.5.0.

An event consumer can ask, with `observations`, for names and statement starts
before a statement finishes, and for a preview of an unfinished token at a
pause or at the end of the input. Both are off by default.

**Why:**

- An editor's outline needs names while the user is still typing, before the
  statement is complete or valid.
- Consumers that don't ask get no extra callbacks and spend no extra work
  credits.
- One typed `dot.events.Observations` value selects them, either one
  observation at a time or with presets such as `.previews`. It is one place,
  shared by the library's own consumers and yours, so each observation can be
  turned on without the others.
- They report only what has been read. `graph { a` gives the name `a`, but
  not a guess about what kind of statement it will become, and a preview is
  never repaired. Like a [repaired tree](#markup-recovery-never-guesses-a-tree),
  a guess could quietly differ from what the author meant.

### Delimiters, statement ranges and coverage are separate choices

> **Unreleased.** Not in 0.5.0.

An event consumer can ask for brace and bracket events
(`observations.delimiter`), for each finished statement's source range
(`statement_extents`), and for how far the result covers the file
(`coverage`). Each is off by default and independent of the others.

**Why:**

- Each choice changes one thing: a new kind of event, extra data on statement
  commits, or extra data on the final result. A consumer that only folds
  braces doesn't pay for statement tracking it didn't ask for.
- A statement's range travels on its commit event rather than in an event of
  its own, so it adds no callback or work credit.
- Braces and brackets skipped while recovering from an error are still
  reported, marked as skipped, so an editor sees the punctuation that is
  really in a broken file.

### Names the parser recognized have their own type

> **Unreleased.** Not in 0.5.0.

Complete names in events, and the names that document views return, are
`dot.Name` values, not plain spans. `identifier.fromName` can hash and compare
a `Name` without checking its spelling again.

**Why:**

- The parser already checked the spelling. Checking it again for every lookup
  in an index is wasted work, but the general `identifier.hash` and `eql`
  helpers must check, because they accept any bytes.
- A separate type keeps spans that aren't complete names (previews, keywords,
  skipped regions) from reaching the unchecked path by accident.
- It protects against mistakes, not against deliberate misuse: a `Name` built
  by hand isn't checked, and a changed source of the same size can't be
  detected.

## HTML-like labels

### A separate, extensible markup parser

DOT always finds where a `<...>` value ends with Graphviz's own rule (count `<`
and `>`). Unless a label checker is bound, it keeps the value as written and
doesn't look inside. Checking the inside is the job of a separate module,
`markup_parser`. Its built-in grammar is XML-like: closing tags must match,
attributes must be quoted, and entities aren't expanded.

**Why:** DOT users who never check labels pay nothing, and markup users don't
need DOT. The parser is meant to be a general base that several HTML-like
dialects can build on: Graphviz labels first, and also HTML subsets, SVG, or
custom ones like XAML. So it doesn't copy any one dialect's rules. In
particular, it is not a browser HTML parser. Keeping text unexpanded keeps error
positions exact.

### Optional rules never leak between dialects

Checks such as UTF-8, XML 1.0 names and the list of known references are
separate choices. Each is off by default, except duplicate attributes and, in
Graphviz mode, the Graphviz checks. Turning one on never turns on
another. A whole processor can be
[replaced with your own](CUSTOM_PROCESSORS.md) at compile time.

**Why:** a dialect that reuses the parser must not inherit restrictions from a
different dialect just because they share code. A dialect that needs different
*parsing*, such as HTML's `<br>` with no closing tag, needs an explicit,
compile-time dialect rule. Switching a check off can never make rejected input
parse. Such dialect rules are proposed, not built. See
the [roadmap](ROADMAP.md#markup).

### Graphviz is the default dialect

> **Changed in 0.5.0.** In 0.4.0 the default was `.structural`.

The built-in markup parser has two modes. `.graphviz`, the default, checks
Graphviz's tags and attributes and matches tag names ignoring ASCII case.
`.structural` checks only the grammar and matches tag names exactly.

**Why:**

- Graphviz labels are the parser's first and most important use, so the default
  should catch the mistakes people actually make in them, such as an unknown
  tag or `COLOR` on `<B>`.
- Graphviz itself treats element and attribute names as case-insensitive, so
  Graphviz mode does the same. Structural mode stays exact, because other
  dialects, like XML, are case-sensitive.
- Other dialects choose `.structural`, and get none of Graphviz's rules, so
  [optional rules still never leak between dialects](#optional-rules-never-leak-between-dialects).
- Passing the checks doesn't mean Graphviz will accept the label, and the
  docs never present it that way. Graphviz mode checks tag and attribute
  names, and (unreleased) which elements may contain which, attribute values
  and named references. Some differences from Graphviz remain on purpose; see
  [Graphviz vocabulary](MARKUP.md#graphviz-vocabulary).

### Markup recovery never guesses a tree

After an error the markup parser keeps looking for more problems, but it never
invents closing tags and never returns a repaired tree. Searching back for a
matching open tag is capped by the input length.

**Why:** a guessed tree could quietly differ from what the author meant, and
code downstream might trust it. The cap stops hostile input from causing
quadratic work.

### A small typo in a closing tag is treated as a typo

> **Available since 0.5.0.** 0.4.0 behaves like `.exact`.

By default (`closing_tag_recovery = .one_edit`), a closing tag that matches no
open element, but is one edit away from the current element's name, is treated
as closing that element while recovering.

**Why:**

- Typos like `</TABEL>` for `<TABLE>` are common in hand-written labels. Without the guess,
  the element stays open and later closing tags are reported too, which hides
  the one real mistake.
- The guess only steers how parsing carries on. The mismatch is still reported,
  the result is still invalid, and nothing is rewritten or offered as a fix. So
  [markup recovery still never guesses a tree](#markup-recovery-never-guesses-a-tree),
  and a partial markup document still stops before the first error.
- An exact match always wins, and only the current element is considered, so
  correct markup is never affected and a guess can't reach far.
- Short names are left out, because almost any short name is one edit away
  from another.
- The work is small and capped. It shares the existing search allowance and
  allocates nothing.
- It can guess wrong, for example a stray `</item>` inside `<items>`. `.exact`
  is there for anyone who prefers no guesses. `.two_edits` is opt-in because
  more edits mean more wrong guesses.

### Partial documents for editors

> **Available since 0.5.0.**

With `retention.partial = true`, a DOT or markup parse that fails can still
return completed syntax. With `.collect`, DOT also keeps the statements it
safely recovered after an error, and marks the gaps (unreleased); markup keeps
only the part before the first error. The document says whether it is
complete, and so does each DOT subgraph and each markup node.
`unrepresented()` gives the unfinished end of the file; DOT's
`skippedRanges()` gives the gaps inside it (unreleased). Keeping label trees
from a DOT file is a separate choice.

**Why:**

- Editors need it. While someone is typing, the file is unfinished most of
  the time, and an outline or highlighting still needs the part that is done.
- Markup keeps only the part before the first error. DOT can resume at
  statement boundaries it knows are safe, keeping completed syntax and marking
  the gaps. Neither returns a guessed or repaired tree.
- It is opt-in and clearly marked, because a partial tree could pass for a
  complete one. The parse outcome still reports the failure, and
  `documentValid()` is always false for a partial document.
- Keeping it needs no extra scanning: the parser hands back what it had already
  built. The only extra allocation is one small record for DOT with growing
  storage; see [memory costs](EDITORS.md#memory).

### Two ways to check labels, both reporting in DOT positions

Labels can be checked automatically during the DOT parse (one call, one bag),
or afterwards on values you choose. Either way, errors point at the line and
column in the DOT file. The DOT settings and the label settings stay
independent: a label finishes under its own error setting, and only then does
the DOT side decide whether to continue.

**Why:** "is this whole file OK?" and "check just these labels, keep their
trees" are both common needs. Labels are passed as raw slices with their
starting offset, so moving positions back into the DOT file is a simple, exact
addition. Keeping the two error settings independent means each one means
exactly what it says.

### Label checkers are wired in at compile time

There is no plugin registry and no swapping at run time. Settings for every
processor are checked once, before any work starts. During the one-call check,
the label checker reuses one set of buffers, unless label trees are kept
(`retention.markup`); then each label has its own.

**Why:** compile-time wiring lets the compiler type-check the connection and
remove anything unused. Reusing buffers means checking many labels doesn't
allocate again for each one. The trade-off is that the largest label's buffers
stay alive until the parse ends, so peak memory can be higher.

### DOT decides *whether* labels are checked; the checker decides *how*

DOT's `markup` setting only chooses whether labels are checked: `.process`,
`.passthrough` or `.none`. How they are checked belongs to the label checker's
own settings, such as the built-in parser's `mode`. Binding a checker turns
checking on by default, and DOT's presets don't touch `markup`.

**Why:**

- A caller can turn checking off for one call without knowing anything about
  the checker's settings, and turning it off never changes them.
- Checkers you write yourself aren't forced to share the built-in parser's idea
  of a `mode`.
- Adding a preset such as `lenient` for its syntax rules can't silently switch
  label checking off, as it could if the two were tied together.

## String checks

> **Unreleased.** Not in 0.5.0.

### A separate string processor

`string_processor` checks string values by itself. DOT and markup can run it
on attributes you choose, but only for those you set to `.process`. Binding
the processor alone changes nothing: values pass through unchecked.

**Why:**

- Like the markup parser, it is its own module, so people who don't check
  strings pay nothing, and string checks don't need DOT or markup.
- DOT and markup own their quoting, escapes, references and recovery. The
  string processor only sees the value, so one validator works for standalone
  text, DOT names and markup attributes.
- The host decides whether a value is checked, and the processor decides how,
  as with [labels](#dot-decides-whether-labels-are-checked-the-checker-decides-how).
- The defaults differ from labels on purpose. Binding a string processor makes
  validators available, and the routing rules choose which values need them;
  passthrough is the chosen default. Binding a markup checker opts into
  checking an established markup grammar, so checking turns on. This is a
  choice of defaults, not a technical limit.

### Values are checked as decoded text, without a copy

Logical readers hand a validator the value that DOT or markup means, a piece at
a time: `"Sea" + "ttle"` is `Seattle`, and `A&amp;B` is `A&B`. Findings point
at the original bytes.

**Why:**

- A rule like "must be one of these cities" is about the value, not its
  spelling. The readers reuse each host's own decoding rules rather than a
  second, possibly different, interpretation.
- No decoded copy means no allocation, and positions stay exact, as with
  [results that point into your source](#results-point-into-your-source).

## The graph layer

> **Unreleased.** Not in 0.5.0.

### An optional graph layer on top of the parser

`dot.ir` turns an accepted `Document` into a graph: one node per name,
subgraph membership, and effective attributes after DOT's default and update
rules, with where each value came from. It is a separate step you call.
Building it from a `Document` is called *lowering*. It can also be
[built straight from parse events](#building-from-events-is-opt-in).

**Why:**

- The parser stays [a parser](#a-parser-not-a-graph-library). Ordinary parsing
  gets no extra work, storage or linked code from the graph layer.
- Linters, adapters and graph builders need the same answers: which nodes
  exist, which subgraphs they are in, which attribute value wins. The layer
  answers them once, and says where each fact came from.
- It reads the `Document` the parser already built, with the interpretation
  from the same profile that accepted it, so settings such as reading `graph`
  as generic can't silently change what the file means.

### The application chooses what an attribute means

The graph works out which value wins. Converting that value into a number, an
enum or your own type is a separate call, `value.read(T)`, made only when you
ask. For example, a workflow tool can read `rankdir=auto` with its own
`enum { auto, LR }`. The optional Graphviz reader, `dot.ir.graphviz.read`,
rejects `auto` because Graphviz expects one of four layout directions. Either
way, the original spelling and its source location stay available. See
[reading graph attribute values](IR_VALUES.md).

**Why:**

- Applications can share one graph without agreeing on a vocabulary. Nothing
  is converted, cached or checked until a caller asks, so building the graph
  never depends on how a value will later be read.
- The built-in conversions are strict: the whole value must match, with no
  trimming, unit suffixes or case folding. Graphviz reads each attribute in
  its own way (for example, it reads `width="3px"` as 3), and a general reader
  can't predict that. A strict reader gives one clear meaning, or one clear
  error with its location.
- The Graphviz reader is a separate, opt-in vocabulary for a few attributes.
  It reuses the ordinary lookup and conversion and adds only checks on where
  the key may be used and on its minimum. It never changes graph validity,
  never fills in Graphviz's defaults, and doesn't predict whether Graphviz
  will render a file.

### Your own value readers are plain types

A reader is a small struct with `feed` and `finish`. Declare it on your type
as `Reader` to use `value.read(T)`, or pass it to `value.readAs(R)` at the
call. The library hands it one decoded character at a time, with its position
in the file.

**Why:**

- The reader is chosen at compile time, so there is no registry, profile
  setting or run-time lookup, and a reader you don't use isn't compiled in, as
  with [label checkers](#label-checkers-are-wired-in-at-compile-time).
- `readAs` lets you read a type you don't own, or one type spelled in several
  ways, without wrapping it.
- Getting decoded characters means a reader never needs a joined copy of
  `"5" + "0%"`, and every error can point at the exact character in the file,
  as with [string checks](#values-are-checked-as-decoded-text-without-a-copy).
- The library keeps control of the work. In bounded calls and sessions it
  counts each character and each `finish` step and checks for cancellation
  between them. A reader that asks for more `finish` steps than it declared
  is rejected, and a reader that fails never falls back to another grammar.

### The graph reuses checked labels; it never parses them

`IR.From(Dot)` keeps the label results from the DOT parse next to the graph.
A value's markup part leads to its label tree (`lookupMarkup`), and an edge's
port leads to the table or cell that declares it (`resolveTailPort`,
`resolveHeadPort`). Both are opt-in: keeping label trees needs
`retention.markup`, and port lookup also needs `.ports = true` on the markup
profile.

**Why:**

- One written label has one tree, even when thousands of nodes inherit it.
  Lookup finds that tree by its position in the source. There is no second
  tree, no decoded copy and no parsing on lookup.
- The lookups live on the result, not on every value, so ordinary graphs,
  value views and `dot.ir.parse` neither change nor pay anything.
- Kept trees, and the facts port lookup needs about each label, cost memory,
  so keeping them stays your choice.
- The label checker decides which declarations count and how names compare;
  the graph layer only searches, applies the compass fallback and counts the
  work. So a [custom processor](CUSTOM_PROCESSORS.md) can supply its own
  ports, and neither DOT nor the graph layer imports `markup_parser`.
- When the evidence can't settle an answer, for example because a label
  wasn't checked or failed a required check, the answer is `.unknown`, not a
  guessed compass direction. Two declarations give `.ambiguous`, not a silent
  first pick.

### Edge sets stay compact until you ask for edges

`a -> { b c }` is kept as one connection. Individual edges exist only when you
stream them (`edgeIterator`) or build the edge list (`materialize`).

**Why:**

- **Safety.** `{ a b c } -> { d e f }` is nine edges, and the number grows as a
  product. Keeping sets compact means building the graph never needs memory
  for the product.
- Many questions, such as `hasEdge` and subgraph membership, can be answered
  from the compact form.
- Expanding is an explicit call, so its cost is visible and covered by limits.
- When you do want every edge, `materialize` builds them in one forward pass,
  with each edge's final attributes, instead of asking about each pair
  separately.

### Graph operations have finite default limits

Unlike parsing, where limits are off by default, building the graph starts
with finite limits on work, memory, nodes, edges and pairs (`dot.ir.Limits`),
and so does every operation that takes `dot.ir.Options`: expanding or
streaming edges, building the edge list, and the `With` forms of queries,
attribute lookups and value reads. Hitting a limit is an error; it is never
reported as a smaller answer or as "no such edge". Plain accessors such as
`node.attribute(key)` are deliberately unmetered and can't fail; use their
`With` forms when you need a bound.

**Why:** a small file can describe a huge number of edges, so the simple path,
`dot.ir.parse` with no options, has to be bounded without extra setup. You
can raise or lower each limit.

### Unfinished files give answers marked known or unknown

`dot.ir.parsePartial` builds a graph from a file with errors. An answer that
the missing text could still change comes back as `.unknown`, often with the
value seen so far.

**Why:**

- Editors need graph facts while the file is broken, just as they need
  [partial documents](#partial-documents-for-editors).
- DOT has no way to delete a node or an edge, so a fact that was written stays
  true. But whether something is absent, and which value finally wins, can
  still change. Marking those answers keeps a partial answer from being
  mistaken for a final one.
- It has its own entry points, so code for complete files never sees these
  answers.

### Optional parts are chosen at compile time

Keeping attributes (`.capabilities.attributes`), query indexes (`.indexes`) and
adjacency (`.adjacency` when building the edge list) are compile-time choices.
Attributes are on by default; indexes and adjacency are off.

**Why:**

- A part you don't choose has no storage, no construction work and no code.
- Asking for something only a missing part can give, such as an attribute on
  a graph without attributes, or incoming edges from forward-only adjacency,
  is a compile error, not an empty or incomplete answer. Without indexes, the
  same queries still work, only without the speed-up.
- The same calls work whichever parts you choose. There is one graph API, not
  a basic one and an extended one.
- Indexes cost construction time and memory, and pay off only when you ask
  many questions of the same graph, so they are opt-in.
- Adjacency is built only from an explicitly built edge list, so the compact
  graph never stores per-node edge lists.

### Fixed storage never falls back to the heap

The `In` calls (`lowerCompleteIn`, `materializeIn`, `edgeIteratorIn`, and
`parseIn` when building from events, …) build into caller-owned buffers. When
a buffer is too small, the operation stops with a shortfall that names the
resource. A graph or edge list that
didn't fit is never published (edges already streamed stay usable), and you
start again with more room. Sizing helpers compute safe sizes, but only when
you call them.

**Why:**

- Same reason as [you provide all memory](#you-provide-all-memory): some users
  need a hard memory ceiling and no allocator.
- A fixed-buffer allocator under the growable path would bound memory too, but
  it would still waste space on abandoned growth copies and mix temporary and
  kept data.
- Sizing is a separate step, so ordinary calls don't pay for it, and you can
  size from your own limits or from a previous result.
- Running out of room ends the operation; you can't resume it with bigger
  buffers. That keeps a failure final, and avoids a contract for swapping
  buffers under partly built state. Resuming with replacement storage would be
  possible, but it isn't worth the extra complexity.

### Graph work can pause, too

Building the graph (from a `Document` or from events), building the edge
list, streaming edges, edge and membership queries, attribute lookups, value
and Graphviz reads, and label port lookups each have a session. It runs in
credit-sized steps and can be cancelled, using the same execution settings as
parsing.

**Why:**

- The same reasons as [for parsing](#work-is-measured-in-credits-not-time).
  Graph work can also be much larger than the input, so an application may
  need control during it.
- A paused or stopped session never hands out a half-built graph or a guessed
  "no". Only a finished operation publishes its result.
- Sessions may use an allocator, but they copy growing buffers in small,
  charged chunks, so one step stays small.
- While metering and cancellation are off, direct calls keep their own fast
  path, so you pay for pausing only when you ask for it.

### Building from events is opt-in

`IR.FromEvents(Dot)` builds the same graph types straight from parse events,
without keeping a `Document`. `dot.ir.parse` still builds a `Document` first
and lowers it.

**Why:**

- The `Document` can be a sizable share of peak memory while the graph is
  built, especially for long, flat files. Skipping it avoids holding both.
- It isn't better everywhere, so it isn't the default. One huge statement
  still has to be held until it finishes, diagnostics can come in a different
  order, and the work is counted differently.
- An event can arrive before its statement turns out to be broken. So the
  builder holds the current statement and applies it only once it is finished
  and checked. Applying events at once would need a way to undo them.
- It reuses the [event contract](#one-event-contract-builds-the-document-or-consumer-defined-output)
  and the lowering rules: one grammar and one set of graph rules, not a second
  graph engine. An editor can build its outline from the same parse with
  `Observe(Consumer)`.
- Label and string checks can't run from events yet, so the DOT profile must
  not bind them. Skipping them silently would be worse.

## How the project is run

### API stability

The upcoming **0.6.0** release sets the baseline for source compatibility.
From that release onward, you should normally be able to upgrade without
changing your Zig code. This covers the public APIs of `dot_parser` (including
events and `dot.ir`), `markup_parser` and `string_processor`, along with their
documented behavior.

We prefer additions that keep existing callers working. We expect breaking
changes to be rare. When one is necessary, we'll mark it **Breaking** in the
[changelog](../CHANGELOG.md) and explain how to update your code. Even adding
an enum value can require a change if you use an exhaustive `switch`.

For tools, rely on [diagnostic codes](ERRORS.md#error-codes) and typed
details. Message wording and console formatting can change. Internal
implementation details, binary layouts and serialized copies of in-memory
data are outside the compatibility promise.

For reproducible builds, pin a release tag and use the Zig version listed
for that release. The development branch can change before a release.

Keeping the public surface small makes that commitment easier to maintain.
Convenience functions build on public components that callers can also use
directly. The parser's internal machinery stays private.

Tags: R-ARCH-006, R-ARCH-009

### Every layer can be tested alone

The lexer, parser, document builder and validator can each be tested on their
own, with recording sinks, failing allocators and undersized buffers.

**Why:** bugs in failure paths are only found by forcing those failures.

Tags: R-ARCH-005

### Performance is measured, not assumed

Throughput and memory have reproducible benchmarks, and results are recorded
in [Performance](PERFORMANCE.md).

**Why:** without numbers, "fast" and "small" are just claims.

Tags: R-PERF-004

## Deliberately left out

- Layout and rendering, including Graphviz's built-in defaults and its own
  reading of attribute values
- Full whitespace/separator retention and exact reformatting (comment retention is opt-in)
- Threads inside the library
- Running, including or fetching anything named in the input
- Re-parsing only the changed part of a file

## Not built yet

See the [roadmap](ROADMAP.md).
